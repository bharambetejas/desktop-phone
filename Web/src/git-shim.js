import { Buffer } from "buffer";
globalThis.Buffer = Buffer; globalThis.window ??= globalThis; globalThis.self ??= globalThis;
globalThis.setTimeout ??= (f, ms = 0, ...a) => __timer(() => f(...a), ms); globalThis.clearTimeout ??= () => {};
globalThis.console ??= { log() {}, warn() {}, error() {}, info() {} };
globalThis.TextEncoder ??= class { encode(s = "") { return new Uint8Array(Buffer.from(s, "utf8")); } };
globalThis.TextDecoder ??= class { decode(b) { return Buffer.from(b).toString("utf8"); } };
