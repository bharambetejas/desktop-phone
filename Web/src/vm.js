import { V86 } from "v86";
import { post } from "./shared.js";
let vm = null, poll = 0, last = 0;
const b64 = bytes => { let s = ""; for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode(...bytes.subarray(i, i + 0x8000)); return btoa(s); };
function fit() {
  const c = document.getElementById("screen"), canvas = c.querySelector("canvas"), text = c.querySelector("div");
  const el = canvas.style.display !== "none" ? canvas : text;
  c.style.transform = "none";
  const w = el.offsetWidth, h = el.offsetHeight;
  if (w && h) c.style.transform = `scale(${Math.min(innerWidth / w, innerHeight / h)})`;
}
window.desk = {
  async start(o) {
    const image = i => i && { url: i.url, async: true, size: i.size };
    const net = o.network === "none" ? undefined : { type: "ne2k", relay_url: o.network === "fetch" ? "fetch" : o.relayURL };
    vm = new V86({
      wasm_path: "v86.wasm", bios: { url: "bios/seabios.bin" }, vga_bios: { url: "bios/vgabios.bin" },
      memory_size: o.memoryMB << 20, vga_memory_size: o.videoMB << 20, boot_order: o.bootOrder, acpi: false,
      cdrom: image(o.cdrom), hda: image(o.hardDisk), fda: o.floppy && { url: o.floppy.url },
      screen: { container: document.getElementById("screen") }, net_device: net, disable_speaker: true, autostart: !o.state,
    });
    vm.keyboard_set_enabled(false); vm.mouse_set_enabled(false);
    vm.add_listener("emulator-ready", async () => {
      try {
        if (o.state) { await vm.restore_state(await (await fetch(o.state)).arrayBuffer()); await vm.run(); }
        post("started");
      } catch (e) { post("error", { message: "Could not restore the saved state: " + e.message }); }
    });
    vm.add_listener("download-error", e => post("error", { message: "Could not read " + (e?.file_name ?? "a disk image") }));
    vm.add_listener("screen-set-size", () => setTimeout(fit, 50));
    poll = setInterval(() => { const n = vm.get_instruction_counter(); post("speed", { mips: Math.max(0, ((n - last) >>> 0) / 2e6) }); last = n; fit(); }, 2000);
  },
  scancodes(codes) { vm?.keyboard_send_scancodes(codes); },
  mouse(dx, dy) { vm?.bus.send("mouse-delta", [dx, -dy]); },
  buttons(l, m, r) { vm?.bus.send("mouse-click", [l, m, r]); },
  wheel(dy) { vm?.bus.send("mouse-wheel", [dy, 0]); },
  async pause(p) { p ? await vm?.stop() : await vm?.run(); },
  reset() { vm?.restart(); },
  async screenText() { return vm?.screen_adapter?.get_text_screen?.().join("\n") ?? ""; },
  // The state goes to native code in chunks to keep each message small.
  async save() {
    const wasRunning = vm.is_running(); await vm.stop();
    const bytes = new Uint8Array(await vm.save_state()), step = 3 << 20;
    for (let i = 0; i < bytes.length; i += step)
      await window.webkit.messageHandlers.state.postMessage({ data: b64(bytes.subarray(i, i + step)), first: i === 0, last: i + step >= bytes.length });
    if (wasRunning) await vm.run();
    return bytes.length;
  },
  async shutdown() { clearInterval(poll); await vm?.destroy(); vm = null; },
};
window.addEventListener("resize", fit);
post("ready");
