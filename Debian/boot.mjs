// Boot the disk in the same emulator the phone uses. With "bench", time everyday tasks; otherwise save the snapshot the app starts from.
// node boot.mjs DIR [bench]
import { closeSync, fstatSync, openSync, readFileSync, readSync, writeFileSync, writeSync } from "node:fs";
import { join } from "node:path";
import { V86 } from "../Web/node_modules/v86/build/libv86.mjs";
const dir = process.argv[2], bench = process.argv[3] === "bench", web = new URL("../Web/node_modules/", import.meta.url).pathname;
const load = p => { const b = readFileSync(p); return { buffer: b.buffer.slice(b.byteOffset, b.byteOffset + b.length) }; };
const fd = openSync(join(dir, "disk.img"), "r+");
// Same shape as the app's disk, which writes straight to a file.
const disk = {
  byteLength: fstatSync(fd).size, load() { this.onload?.({}); },
  get(o, n, f) { const b = new Uint8Array(n); readSync(fd, b, 0, n, o); setImmediate(f, b); },
  set(o, d, f) { writeSync(fd, d, 0, d.length, o); setImmediate(f); },
  get_and_cache(o, n, f) { this.get(o, n, f); }, get_from_cache() {}, get_buffer(f) { f(); }, get_state() { return []; }, set_state() {},
};
const t0 = Date.now();
const vm = new V86({
  wasm_path: web + "v86/build/v86.wasm", bios: load(web + ".bios-seabios.bin"), vga_bios: load(web + ".bios-vgabios.bin"), bzimage: load(join(dir, "vmlinuz")), initrd: load(join(dir, "initrd.img")), hda: disk,
  cmdline: "root=/dev/sda rw console=ttyS1 loglevel=4 mitigations=off tsc=reliable nowatchdog init_on_free=1 net.ifnames=0",
  memory_size: 512 << 20, vga_memory_size: 2 << 20, acpi: false, virtio_console: true, net_device: { type: "virtio" }, uart1: true, disable_speaker: true, autostart: true,
});
let control = "", term = "", kernel = "";
vm.add_listener("serial0-output-byte", b => { control += String.fromCharCode(b); });
vm.add_listener("serial1-output-byte", b => { kernel += String.fromCharCode(b); });
const dec = new TextDecoder();
vm.add_listener("virtio-console0-output-bytes", b => { term += dec.decode(b); });
const until = async (f, limit, what) => {
  const end = Date.now() + limit * 1000;
  while (!f()) {
    if (Date.now() > end) { console.log(`FAIL ${what} after ${limit} s\ncontrol: ${control.slice(-500)}\nterminal: ${term.slice(-500)}\nkernel: ${kernel.slice(-3000)}`); process.exit(1); }
    await new Promise(r => setTimeout(r, 50));
  }
};
await until(() => control.includes("READY") && term.includes("$ "), 240, "boot");
console.log(`PASS boots to a shell in ${((Date.now() - t0) / 1000).toFixed(1)} s`);
if (bench) {
  let bad = 0;
  const run = async (name, cmd, limit = 250) => {
    control = ""; const t = Date.now(); vm.serial0_send(`RUN ${cmd}\n`); await until(() => /EXIT \d+/.test(control), limit, name);
    const ok = control.includes("EXIT 0"); if (!ok) bad++; console.log(`${ok ? "PASS" : "FAIL"} ${name}: ${((Date.now() - t) / 1000).toFixed(1)} s  ${control.trim().slice(-220)}`);
  };
  await run("system", "uname -m; . /etc/os-release; echo $PRETTY_NAME; free -m | sed -n 2p; df -h / | tail -1");
  await run("python", "python3 -c 'print(sum(i*i for i in range(1000000)))'");
  await run("C", "echo '#include <stdio.h>' > a.c; echo 'int main(){puts(\"hi\");}' >> a.c; gcc a.c -o a && ./a");
  await run("node", "node -p process.arch+process.version");
  await run("npm", "npm --version");
  await run("git", "git init -q r && cd r && git config user.email a@b && git config user.name a && echo x > f && git add f && git commit -qm x && git log --oneline");
  await run("claude --version", "DISABLE_AUTOUPDATER=1 node /opt/claude/package/cli.js --version");
  await run("claude --help", "DISABLE_AUTOUPDATER=1 node /opt/claude/package/cli.js --help | head -3");
  closeSync(fd); process.exit(bad ? 1 : 0);
}
control = ""; vm.serial0_send("TRIM\n"); await until(() => control.includes("TRIMMED"), 60, "trim");
await new Promise(r => setTimeout(r, 3000)); await vm.stop();
const s = new Uint8Array(await vm.save_state()); writeFileSync(join(dir, "state.bin"), s);
console.log(`PASS saved the snapshot, ${(s.length / 1048576).toFixed(0)} MB`);
closeSync(fd); process.exit(0);
