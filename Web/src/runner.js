import { post } from "./shared.js";
// Each program runs in a Worker so that an endless loop can be stopped by terminating it.
let worker = null, ready = false;
const jsWorker = `
const fmt = v => { if (typeof v === "string") return v; if (v instanceof Error) return v.stack || String(v); try { const s = JSON.stringify(v, null, 2); return s === undefined ? String(v) : s; } catch { return String(v); } };
const out = s => (...a) => postMessage({ type: "output", stream: s, text: a.map(fmt).join(" ") + "\\n" });
console.log = console.info = console.debug = out("out"); console.error = console.warn = out("err");
onmessage = async e => {
  try {
    const AsyncFunction = (async () => {}).constructor;
    let f; try { f = new AsyncFunction("return (" + e.data.code + "\\n)"); } catch { f = new AsyncFunction(e.data.code); }
    const v = await f(); if (v !== undefined) out("out")(v);
    postMessage({ type: "done", ok: true });
  } catch (err) { out("err")(err); postMessage({ type: "done", ok: false }); }
};
postMessage({ type: "ready" });`;
let current = "", queue = [];
function start(language) {
  worker?.terminate(); ready = false; current = language;
  worker = language === "python" ? new Worker("python-worker.js", { type: "module" })
    : new Worker(URL.createObjectURL(new Blob([jsWorker], { type: "text/javascript" })));
  worker.onmessage = e => {
    if (e.data.type === "ready") { ready = true; for (const q of queue.splice(0)) worker.postMessage(q); }
    const { type, ...data } = e.data;
    post(type === "ready" ? "runtime-ready" : type, { language, ...data });
  };
  worker.onerror = e => { post("output", { stream: "err", text: (e.message || "The runtime failed to load.") + "\n" }); post("done", { ok: false }); };
}
window.desk = {
  run(language, code) { if (!worker || current !== language) start(language); ready ? worker.postMessage({ code }) : queue.push({ code }); },
  stop() { worker?.terminate(); worker = null; queue = []; post("done", { ok: false, stopped: true }); },
};
post("ready");
