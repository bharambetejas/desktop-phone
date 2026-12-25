// Bundles the offline web tools into App/Resources/Web. BIOS files are pinned by their git blob hash.
import { build } from "esbuild";
import { createHash } from "node:crypto";
import { cp, mkdir, readFile, rm, writeFile } from "node:fs/promises";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
const here = dirname(fileURLToPath(import.meta.url)), out = join(here, "../App/Resources/Web"), nm = join(here, "node_modules");
await rm(out, { recursive: true, force: true });
await mkdir(join(out, "pyodide"), { recursive: true }); await mkdir(join(out, "bios"), { recursive: true });
const opts = { bundle: true, minify: true, target: "safari18", outdir: out, logLevel: "warning", legalComments: "linked" };
await build({ ...opts, absWorkingDir: here, entryPoints: ["src/editor.js", "src/runner.js", "src/vm.js", "src/linux.js", "src/git.js", "src/rdp.js"], format: "iife", external: ["node:*", "fs", "path", "crypto", "perf_hooks"] });
await cp(join(here, "src/python-worker.js"), join(out, "python-worker.js"));
for (const f of ["pyodide.mjs", "pyodide.asm.mjs", "pyodide.asm.wasm", "python_stdlib.zip", "pyodide-lock.json"]) await cp(join(nm, "pyodide", f), join(out, "pyodide", f));
await cp(join(nm, "v86/build/v86.wasm"), join(out, "v86.wasm"));
await cp(join(nm, "v86/build/v86-fallback.wasm"), join(out, "v86-fallback.wasm"));
await cp(join(nm, "v86/LICENSE"), join(out, "v86-LICENSE.txt"));
const bios = { "seabios.bin": "8c9ab8ffea3b4e4d5fbbbe63a43ceaf2dcb501c7", "vgabios.bin": "bd393e2b5edb10c04a822fb9e7c02b7cb4ffa6f5" };
const sha = b => createHash("sha1").update(`blob ${b.length}\0`).update(b).digest("hex");
for (const [name, want] of Object.entries(bios)) {
  const cache = join(nm, ".bios-" + name);
  let b = await readFile(cache).catch(() => null);
  if (!b || sha(b) !== want) {
    // GitHub sometimes answers a build machine with an error page, so try a few times.
    for (let i = 0; i < 5; i++) {
      if (i) await new Promise(r => setTimeout(r, 2000 * 2 ** i));
      const r = await fetch(`https://raw.githubusercontent.com/copy/v86/master/bios/${name}`).catch(() => null);
      if (r?.ok) { b = Buffer.from(await r.arrayBuffer()); if (sha(b) === want) break; }
    }
    if (!b) throw new Error(`${name} could not be downloaded`);
    if (sha(b) !== want) throw new Error(`${name} does not match its pinned hash`);
    await writeFile(cache, b);
  }
  await writeFile(join(out, "bios", name), b);
}
const page = (body, css, script) => `<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><style>html,body{margin:0;height:100%;overflow:hidden;font-family:-apple-system,sans-serif}${css}</style>${body}<script src="${script}"></script>`;
await writeFile(join(out, "editor.html"), page('<div id="editor"></div>', "#editor{height:100%}body.dark{background:#282c34}.cm-editor.cm-focused{outline:none!important}", "editor.js"));
await writeFile(join(out, "runner.html"), page("", "", "runner.js"));
await writeFile(join(out, "vm.html"), page('<div id="screen"><div></div><canvas></canvas></div>', "body{background:#000;display:grid;place-items:center}#screen{line-height:14px;transform-origin:center}#screen>div{white-space:pre;font:14px Menlo,monospace;color:#ccc}#screen>canvas{display:none;image-rendering:auto}", "vm.js"));
await writeFile(join(out, "linux.html"), page("", "", "linux.js"));
await writeFile(join(out, "rdp.html"), page("<canvas></canvas>", "body{background:#000}canvas{width:100%;height:100%;object-fit:contain;display:block}", "rdp.js"));
console.log("Web tools built into App/Resources/Web");
