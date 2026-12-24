import { Backend, init, credentialsCallback, displayControl, enableServerPointer } from "@devolutions/iron-remote-desktop-rdp";
import { post } from "./shared.js";
const b64 = b => { let s = ""; for (let i = 0; i < b.length; i += 0x8000) s += String.fromCharCode(...b.subarray(i, i + 0x8000)); return btoa(s); };
const bytes = s => Uint8Array.from(atob(s), c => c.charCodeAt(0));

// The client expects a WebSocket to a gateway. Native code plays the gateway, so nothing listens on a port.
let socket = null;
class NativeSocket extends EventTarget {
  static CONNECTING = 0; static OPEN = 1; static CLOSING = 2; static CLOSED = 3;
  readyState = 0; binaryType = "arraybuffer"; bufferedAmount = 0; protocol = ""; extensions = "";
  constructor(url) { super(); this.url = url; socket = this; setTimeout(() => { if (this.readyState === 0) { this.readyState = 1; this.emit(new Event("open")); } }); }
  emit(e) { this["on" + e.type]?.(e); this.dispatchEvent(e); }
  // The client sends Blobs, which can only be read asynchronously; the chain keeps them in order.
  sending = Promise.resolve();
  send(d) { this.sending = this.sending.then(async () => post("out", { data: b64(new Uint8Array(await new Response(d).arrayBuffer())) })); }
  close(code = 1000) { if (this.readyState >= 2) return; post("hangup"); this.finish(code); }
  finish(code) { if (this.readyState === 3) return; this.readyState = 3; this.emit(new CloseEvent("close", { code, wasClean: code === 1000 })); }
}
window.WebSocket = NativeSocket;

let session = null, canvas = document.querySelector("canvas"), ready = null;
const { DeviceEvent, InputTransaction } = Backend;
const send = (...events) => { if (!session) return; const t = new InputTransaction(); for (const e of events) t.addEvent(e); session.applyInputs(t); };
const message = e => {
  const kinds = ["", "The password is wrong.", "The server refused this sign-in.", "This account may not sign in remotely.", "", "", "The server doesn't support a compatible security mode."];
  try { return kinds[e.kind()] || e.backtrace().split("\n")[0]; } catch { return String(e?.message ?? e); }
};
// Windows only takes even widths.
const size = (w, h) => new Backend.DesktopSize(Math.max(200, w & ~1), Math.max(200, h | 0));
window.desk = {
  async connect(o) {
    try {
      await (ready ??= init("warn"));
      let b = new Backend.SessionBuilder().username(o.username).password(o.password).destination(o.destination)
        .proxyAddress("ws://native/").authToken("native").desktopSize(size(o.width, o.height)).renderCanvas(canvas)
        .setCursorStyleCallbackContext(null).setCursorStyleCallback(() => {})
        .remoteClipboardChangedCallback(d => { for (const i of d.items()) if (i.mimeType() === "text/plain") post("clipboard", { text: i.value() }); })
        .forceClipboardUpdateCallback(() => session?.onClipboardPaste(new Backend.ClipboardData()))
        .canvasResizedCallback(() => {})
        .extension(displayControl(true)).extension(enableServerPointer(false))
        .extension(credentialsCallback(() => ({ username: o.username, password: o.password, domain: o.domain || undefined })));
      if (o.domain) b = b.serverDomain(o.domain);
      session = await b.connect();
      const d = session.desktopSize(); canvas.width = d.width; canvas.height = d.height;
      post("connected");
      const end = await session.run(); session = null; post("closed", { reason: end.reason() });
    } catch (e) { session = null; post("closed", { reason: message(e), failed: true }); }
  },
  receive(data) { if (socket?.readyState === 1) socket.emit(new MessageEvent("message", { data: bytes(data).buffer })); },
  hangup() { socket?.finish(1006); },
  disconnect() { try { session?.shutdown(); } catch {} },
  move(x, y) {
    const r = canvas.getBoundingClientRect(); if (!r.width) return;
    const at = (v, start, span, n) => Math.round(Math.min(Math.max((v - start) / span, 0), 1) * (n - 1));
    send(DeviceEvent.mouseMove(at(x, r.left, r.width, canvas.width), at(y, r.top, r.height, canvas.height)));
  },
  button(n, down) { send(down ? DeviceEvent.mouseButtonPressed(n) : DeviceEvent.mouseButtonReleased(n)); },
  wheel(dx, dy) { if (dy) send(DeviceEvent.wheelRotations(true, -dy, 0)); if (dx) send(DeviceEvent.wheelRotations(false, dx, 0)); },
  keys(down, up) { send(...down.map(DeviceEvent.keyPressed), ...up.map(DeviceEvent.keyReleased)); },
  text(s) { for (const c of s) send(DeviceEvent.unicodePressed(c), DeviceEvent.unicodeReleased(c)); },
  resize(w, h) { try { const s = size(w, h); session?.resize(s.width, s.height); } catch {} },
  // For the self-test: how many distinct colours the remote screen shows.
  colors() { const t = document.createElement("canvas"); t.width = t.height = 64; const g = t.getContext("2d"); g.drawImage(canvas, 0, 0, 64, 64); return new Set(new Uint32Array(g.getImageData(0, 0, 64, 64).data.buffer)).size; },
};
post("ready");
