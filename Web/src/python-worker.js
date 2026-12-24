import { loadPyodide } from "./pyodide/pyodide.mjs";
const send = (stream, text) => postMessage({ type: "output", stream, text });
let py;
try {
  py = await loadPyodide({ indexURL: new URL("./pyodide/", import.meta.url).href });
  const dec = { out: new TextDecoder(), err: new TextDecoder() };
  for (const [s, set] of [["out", "setStdout"], ["err", "setStderr"]])
    py[set]({ write: b => { send(s, dec[s].decode(b, { stream: true })); return b.length; }, isatty: false });
  py.setStdin({ error: true });
  postMessage({ type: "ready" });
} catch (e) { send("err", "Python could not start: " + e.message + "\n"); postMessage({ type: "done", ok: false }); }
onmessage = async e => {
  try {
    const v = await py.runPythonAsync(e.data.code);
    if (v !== undefined) { send("out", (v?.toString ? v.toString() : String(v)) + "\n"); v?.destroy?.(); }
    postMessage({ type: "done", ok: true });
  } catch (err) { send("err", err.message); postMessage({ type: "done", ok: false }); }
};
