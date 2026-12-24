// Bridge helpers shared by the bundled pages. Native code calls window.desk.*; pages reply with post().
export const post = (type, data = {}) => window.webkit?.messageHandlers?.desk?.postMessage({ type, ...data });
window.addEventListener("error", e => post("error", { message: String(e.message) }));
window.addEventListener("unhandledrejection", e => post("error", { message: String(e.reason?.message ?? e.reason) }));
