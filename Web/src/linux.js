// Runs the Debian system. The disk, saved state and network all live in native code.
import { V86 } from "v86";
import { post } from "./shared.js";
const native = (path, body) => fetch("desk://app/native/" + path, body === undefined ? {} : { method: "POST", body });
const b64 = b => { let s = ""; for (let i = 0; i < b.length; i += 0x8000) s += String.fromCharCode(...b.subarray(i, i + 0x8000)); return btoa(s); };
const fail = e => post("error", { message: String(e?.message ?? e) });

// Every write reaches the file before Debian is told it finished.
class Disk {
  constructor(size) { this.byteLength = size; }
  load() { this.onload?.({}); }
  get(o, n, f) { native(`disk?o=${o}&n=${n}`).then(r => r.arrayBuffer()).then(b => { if (b.byteLength !== n) throw new Error("The disk could not be read."); f(new Uint8Array(b)); }).catch(fail); }
  set(o, d, f) { native(`disk?o=${o}`, d.slice()).then(r => { if (!r.ok) throw new Error("The disk could not be written. The phone may be full."); f(); }).catch(fail); }
  get_and_cache(o, n, f) { this.get(o, n, f); }
  get_from_cache() {} get_buffer(f) { f(); } get_state() { return []; } set_state() {}
}

// The emulator opens one WebSocket for all its connections. Native code answers it, so nothing goes through a relay server.
class NativeSocket {
  constructor() { this.out = []; this.busy = false; this.open = true; this.poll(); }
  send(d) { this.out.push(new Uint8Array(d)); if (!this.busy) this.flush(); }
  async flush() {
    this.busy = true;
    while (this.out.length) {
      const f = this.out.splice(0, 256), all = new Uint8Array(f.reduce((n, x) => n + 4 + x.length, 0)), v = new DataView(all.buffer); let i = 0;
      for (const x of f) { v.setUint32(i, x.length, true); all.set(x, i + 4); i += 4 + x.length; }
      await native("net", all).catch(() => {});
    }
    this.busy = false;
  }
  async poll() {
    while (this.open) {
      const b = await native("net").then(r => r.arrayBuffer()).catch(() => null);
      if (!b) { await new Promise(r => setTimeout(r, 300)); continue; }
      const v = new DataView(b);
      for (let i = 0; i + 4 <= b.byteLength;) { const n = v.getUint32(i, true); try { this.onmessage?.({ data: b.slice(i + 4, i + 4 + n) }); } catch { /* a packet for a stream Debian already closed */ } i += 4 + n; }
    }
  }
  close() { this.open = false; }
}
window.WebSocket = NativeSocket;

let vm = null, control = "", output = [], timer = 0;
const flush = () => { timer = 0; const n = output.reduce((a, x) => a + x.length, 0), all = new Uint8Array(n); let i = 0; for (const x of output) { all.set(x, i); i += x.length; } output = []; post("term", { data: b64(all) }); };
const wait = async (word, ms) => { const end = Date.now() + ms; while (!control.includes(word)) { if (Date.now() > end) return false; await new Promise(r => setTimeout(r, 30)); } return true; };
const say = s => { control = ""; vm.serial0_send(s + "\n"); };

// The emulator throws typing away when Debian has no buffer free, so hold it until there is one.
let typed = [], typing = 0;
const type = b => { for (const x of b) typed.push(x); if (!typing) feed(); };
const feed = () => {
  typing = 0;
  while (typed.length) {
    const c = vm?.v86.cpu.devices.virtio_console; if (!c) { typed = []; return; }
    if (!c.virtio.queues[0].has_request()) { typing = setTimeout(feed, 4); return; }
    vm.bus.send("virtio-console0-input-bytes", new Uint8Array(typed.splice(0, 256)));
  }
};

window.desk = {
  async start(o) {
    vm = new V86({
      wasm_path: "v86.wasm", bios: { url: "bios/seabios.bin" }, vga_bios: { url: "bios/vgabios.bin" }, bzimage: { url: "desk://app/user/vmlinuz" }, initrd: { url: "desk://app/user/initrd.img" }, hda: new Disk(o.diskSize),
      cmdline: "root=/dev/sda rw console=ttyS1 loglevel=4 mitigations=off tsc=reliable nowatchdog init_on_free=1 net.ifnames=0",
      memory_size: 512 << 20, vga_memory_size: 2 << 20, acpi: false, virtio_console: true, net_device: { type: "virtio", relay_url: "wisp://phone/" }, uart1: true, disable_speaker: true, autostart: !o.state,
    });
    vm.add_listener("serial0-output-byte", b => { control = (control + String.fromCharCode(b)).slice(-2000); });
    vm.add_listener("virtio-console0-output-bytes", b => { output.push(b.slice()); timer ||= setTimeout(flush, 8); });
    vm.add_listener("download-error", () => fail("Part of Debian is missing. Reinstall it."));
    vm.add_listener("emulator-ready", async () => {
      try {
        if (o.state) {
          await vm.restore_state(await (await fetch("desk://app/user/state")).arrayBuffer());
          await vm.run(); say("WAKE"); await wait("AWAKE", 15000);
          vm.bus.send("virtio-console0-resize", [o.cols, o.rows]);
          type([12]);
        } else { if (!await wait("READY", 240000)) throw new Error("Debian didn't finish starting."); vm.bus.send("virtio-console0-resize", [o.cols, o.rows]); }
        post("started");
      } catch (e) { fail(e); }
    });
  },
  input(s) { type(Uint8Array.from(atob(s), c => c.charCodeAt(0))); },
  resize(c, r) { vm?.bus.send("virtio-console0-resize", [c, r]); },
  // Stops Debian and writes its memory out. Empty stretches are skipped, so little is written when it is idle.
  async save() {
    say("TRIM"); await wait("TRIMMED", 6000); await vm.stop();
    const s = new Uint8Array(await vm.save_state()), step = 1 << 20;
    await native(`state?begin=${s.length}`, new Uint8Array(1));

    for (let i = 0; i < s.length; i += step) {
      const p = s.subarray(i, i + step), w = new BigUint64Array(s.buffer, i, p.length >> 3);
      if (w.every(x => x === 0n) && !p.subarray(w.length << 3).some(Boolean)) continue;
      const r = await native(`state?o=${i}`, p.slice()); if (!r.ok) throw new Error("There may not be enough free space.");
    }
    if (!(await native("state?end=1", new Uint8Array(1))).ok) throw new Error("The saved state could not be written.");
    return s.length;
  },
  async wake() { await vm.run(); say("WAKE"); },
  async off() { say("OFF"); await wait("BYE", 3000); await new Promise(r => setTimeout(r, 6000)); await vm.stop(); },
  async run(cmd) { say("RUN " + cmd); await new Promise(r => setTimeout(r, 50)); for (let i = 0; i < 6000 && !/EXIT \d+/.test(control); i++) await new Promise(r => setTimeout(r, 50)); return control.trim(); },
};
post("ready");
