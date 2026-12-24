// isomorphic-git inside JavaScriptCore. Native code supplies __fs, __http, __timer and __progress.
import "./git-shim.js";
import git from "isomorphic-git";
import { Buffer } from "buffer";

const fail = r => { const e = new Error(`${r.code}: ${r.message}`); e.code = r.code; return e; };
const call = (op, ...args) => { const r = __fs(op, ...args); if (r && r.code) throw fail(r); return r?.value; };
const enc = o => (typeof o === "string" ? o : o?.encoding);
const stat = s => ({ ...s, ctimeMs: s.mtimeMs, uid: 501, gid: 20, dev: 1,
  isFile: () => s.type === "file", isDirectory: () => s.type === "dir", isSymbolicLink: () => s.type === "symlink" });
const promises = {
  readFile: async (p, o) => { const b = Buffer.from(call("readFile", p)); return enc(o) ? b.toString(enc(o)) : b; },
  writeFile: async (p, d, o) => call("writeFile", p, typeof d === "string" ? new Uint8Array(Buffer.from(d, "utf8")) : new Uint8Array(d), (o && o.mode) || 0),
  unlink: async p => call("unlink", p), readdir: async p => call("readdir", p),
  mkdir: async p => call("mkdir", p), rmdir: async p => call("rmdir", p),
  stat: async p => stat(call("stat", p)), lstat: async p => stat(call("lstat", p)),
  readlink: async p => call("readlink", p), symlink: async (t, p) => call("symlink", t, p),
  chmod: async (p, m) => call("chmod", p, m),
};
const fs = { promises };
const http = {
  async request({ url, method = "GET", headers = {}, body }) {
    const parts = []; if (body) for await (const c of body) parts.push(Buffer.from(c));
    const r = await new Promise((ok, no) => __http(url, method, headers, new Uint8Array(Buffer.concat(parts)), ok, m => no(new Error(m))));
    const data = new Uint8Array(r.body);
    return { url: r.url, method, headers: r.headers, statusCode: r.status, statusMessage: String(r.status), body: [data] };
  },
};
const auth = a => a?.token ? { onAuth: () => ({ username: a.username || "x-access-token", password: a.token }), onAuthFailure: () => ({ cancel: true }) } : {};
const onProgress = p => __progress(p.phase, p.loaded, p.total || 0);
const base = a => ({ fs, http, dir: a.dir, cache: {}, onProgress, ...auth(a) });
const ops = {
  init: a => git.init({ fs, dir: a.dir, defaultBranch: "main" }),
  clone: a => git.clone({ ...base(a), url: a.url, depth: a.depth || undefined, singleBranch: !!a.depth }),
  status: async a => (await git.statusMatrix({ ...base(a) })).filter(r => !(r[1] === 1 && r[2] === 1 && r[3] === 1))
    .map(([path, head, work, stage]) => ({ path, state: work === 0 ? "deleted" : head === 0 ? "added" : "modified", staged: stage !== head && (stage === work || stage === 3), partial: stage === 3 })),
  stage: async a => { for (const f of a.paths) await (f.deleted ? git.remove({ ...base(a), filepath: f.path }) : git.add({ ...base(a), filepath: f.path })); },
  unstage: async a => { for (const f of a.paths) await git.resetIndex({ ...base(a), filepath: f.path }); },
  discard: a => git.checkout({ ...base(a), force: true, filepaths: a.paths.map(f => f.path) }),
  commit: a => git.commit({ ...base(a), message: a.message, author: { name: a.name, email: a.email } }),
  log: async a => { try { return (await git.log({ ...base(a), depth: a.depth || 50 })).map(c => ({ oid: c.oid, message: c.commit.message, author: c.commit.author.name, time: c.commit.author.timestamp })); } catch (e) { if (e.code === "NotFoundError") return []; throw e; } },
  branch: async a => (await git.currentBranch({ ...base(a) })) || "",
  branches: a => git.listBranches({ ...base(a) }),
  createBranch: a => git.branch({ ...base(a), ref: a.ref, checkout: true }),
  checkout: a => git.checkout({ ...base(a), ref: a.ref }),
  remotes: a => git.listRemotes({ ...base(a) }),
  addRemote: a => git.addRemote({ ...base(a), remote: "origin", url: a.url, force: true }),
  fetch: a => git.fetch({ ...base(a) }),
  pull: a => git.pull({ ...base(a), author: { name: a.name, email: a.email }, singleBranch: true }),
  push: async a => { const r = await git.push({ ...base(a) }); if (!r.ok) throw new Error(r.error || "The server rejected the push."); return true; },
  original: async a => { try { const oid = await git.resolveRef({ ...base(a), ref: "HEAD" }); const { blob } = await git.readBlob({ ...base(a), oid, filepath: a.path }); return Buffer.from(blob).toString("utf8"); } catch (e) { if (e.code === "NotFoundError") return ""; throw e; } },
};
globalThis.deskgit = (op, json, ok, no) => {
  Promise.resolve().then(() => ops[op](JSON.parse(json))).then(v => ok(JSON.stringify(v ?? null)), e => no(e?.message ? String(e.message) : String(e)));
};
