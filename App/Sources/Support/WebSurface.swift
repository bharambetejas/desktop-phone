import DeskCore
import UIKit
import WebKit

/// A web view driven by the desktop pointer and keyboard. Input runs as script in an isolated world, so pages cannot see or call it.
class WebSurface: UIView, PointerTarget, ScrollTarget, KeyTarget, WKUIDelegate {
    let web: WKWebView
    static let world = WKContentWorld.world(name: "desk")
    private var style: CursorStyle = .arrow, moving = false, frames: [WKFrameInfo] = []
    static let inputScript = WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world)
    var onNewWindow: ((URL) -> Void)?
    /// Asked before a page opens a window. Links the user middle-clicks don't go through here.
    var allowsWindow: ((WKNavigationAction) -> Bool)?
    var extraMenu: ((URL?, URL?, String) -> [MenuItem])?

    init(configuration c: WKWebViewConfiguration = .init()) {
        c.mediaTypesRequiringUserActionForPlayback = []; c.allowsInlineMediaPlayback = true
        c.preferences.javaScriptCanOpenWindowsAutomatically = true
        c.userContentController.addUserScript(Self.inputScript)
        web = WKWebView(frame: .zero, configuration: c)
        super.init(frame: .zero)
        c.userContentController.add(FrameSink(self), contentWorld: Self.world, name: "frame")
        web.uiDelegate = self; web.scrollView.contentInsetAdjustmentBehavior = .never; web.isOpaque = true
        pin(web)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: CGPoint, with e: UIEvent?) -> UIView? { !isHidden && bounds.contains(p) ? self : nil }

    private final class FrameSink: NSObject, WKScriptMessageHandler {
        weak var owner: WebSurface?
        init(_ o: WebSurface) { owner = o }
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            guard let o = owner else { return }
            if m.frameInfo.isMainFrame { o.frames = [] } else { o.frames.append(m.frameInfo); if o.frames.count > 100 { o.frames.removeFirst(50) } }
        }
    }

    /// Runs an input function in a frame. When the point is over an iframe, forwards to that frame.
    private func call(_ f: String, _ args: [String: Any], in frame: WKFrameInfo? = nil, depth: Int = 0, _ done: (([String: Any]) -> Void)? = nil) {
        web.callAsyncJavaScript("return window.__desk?.\(f)(a)", arguments: ["a": args], in: frame, in: Self.world) { [weak self] r in
            guard let self else { return }
            let v = (try? r.get()) as? [String: Any] ?? [:]
            if let src = v["frame"] as? String, depth < 4, let target = self.frame(for: src) {
                var a = args; a["x"] = v["x"]; a["y"] = v["y"]
                self.call(f, a, in: target, depth: depth + 1, done)
            } else { done?(v) }
        }
    }
    private func frame(for src: String) -> WKFrameInfo? {
        frames.last { $0.request.url?.absoluteString == src } ?? frames.last { $0.request.url?.host == URL(string: src)?.host && URL(string: src)?.host != nil }
    }

    func cursor(at p: CGPoint) -> CursorStyle? { style }
    func pointer(_ e: PointerEvent) -> Bool {
        let p = Desktop.shared.view.convert(e.location, to: self)
        var a: [String: Any] = ["x": p.x, "y": p.y, "button": e.button.rawValue, "clicks": e.clicks, "mods": e.modifiers.rawValue]
        switch e.phase {
        case .move, .drag, .enter:
            guard !moving else { return true }
            moving = true; a["phase"] = e.phase == .drag ? "drag" : "move"
            call("pointer", a) { [weak self] r in self?.moving = false; self?.style = CursorStyle(rawValue: r["cursor"] as? String ?? "") ?? .arrow }
        case .exit: a["phase"] = "exit"; call("pointer", a)
        case .down:
            a["phase"] = "down"
            call("pointer", a) { [weak self] r in
                guard let self else { return }
                if e.button == .right, r["prevented"] as? Bool != true { self.contextMenu(r, at: e.location) }
            }
        case .up:
            a["phase"] = "up"
            call("pointer", a) { [weak self] r in self?.handle(r, at: e.location) }
        }
        return true
    }
    private func handle(_ r: [String: Any], at p: CGPoint) {
        if let u = (r["open"] as? String).flatMap(URL.init(string:)) { onNewWindow?(u) }
        if let o = r["options"] as? [String] {
            let sel = r["selected"] as? Int
            Desktop.shared.view.showMenu(o.enumerated().map { i, t in MenuItem(t, checked: i == sel) { [weak self] in self?.broadcast("choose", ["index": i]) } }, at: p)
        }
        if r["file"] as? Bool == true { Desktop.shared.toast("File uploads aren't supported in the desktop browser yet", symbol: "exclamationmark.triangle") }
    }
    /// Sends to every frame; only the one with a pending element or focus reacts.
    private func broadcast(_ f: String, _ a: [String: Any]) { call(f, a); for x in frames { call(f, a, in: x, depth: 9) } }

    private func contextMenu(_ r: [String: Any], at p: CGPoint) {
        let link = (r["link"] as? String).flatMap(URL.init(string:)), img = (r["image"] as? String).flatMap(URL.init(string:)), text = r["selection"] as? String ?? ""
        var m = extraMenu?(link, img, text) ?? []
        if !text.isEmpty { m.append(MenuItem("Copy", "doc.on.doc") { UIPasteboard.general.string = text }) }
        if r["editable"] as? Bool == true { m.append(MenuItem("Paste", "doc.on.clipboard") { [weak self] in if let s = UIPasteboard.general.string { self?.insert(s) } }) }
        if !m.isEmpty { Desktop.shared.view.showMenu(m, at: p) }
    }
    func scroll(dx: CGFloat, dy: CGFloat) -> Bool {
        let p = Desktop.shared.view.convert(Desktop.shared.router.position, to: self)
        call("scroll", ["x": p.x, "y": p.y, "dx": dx, "dy": dy]) { [weak self] r in
            if r["stuck"] as? Bool == true { self?.call("scroll", ["x": p.x, "y": p.y, "dx": dx, "dy": dy, "chained": true]) }
        }
        return true
    }

    func key(_ k: KeyPress) -> Bool {
        let cmd = k.modifiers.contains(.command) || k.modifiers.contains(.control)
        if cmd, k.code == .letter("v") { if let s = UIPasteboard.general.string { insert(s) }; return true }
        if cmd, k.code == .letter("c") || k.code == .letter("x") {
            call("selection", ["cut": k.code == .letter("x")]) { r in if let s = r["text"] as? String, !s.isEmpty { UIPasteboard.general.string = s } }
            return true
        }
        call("key", ["type": "keydown", "key": k.code.domKey ?? k.characters, "code": k.code.domCode, "text": k.text ?? "", "mods": k.modifiers.rawValue])
        return true
    }
    func keyUp(_ k: KeyPress) { call("key", ["type": "keyup", "key": k.code.domKey ?? k.characters, "code": k.code.domCode, "text": "", "mods": k.modifiers.rawValue]) }
    func insert(_ s: String) { call("insert", ["text": s]) }

    // MARK: Dialogs and windows

    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = a.request.url, allowsWindow?(a) ?? true { onNewWindow?(u) }; return nil
    }
    func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) {
        Desktop.shared.alert(f.securityOrigin.host, m); completionHandler()
    }
    func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) {
        Desktop.shared.view.showDialog(DialogView(title: f.securityOrigin.host, message: m, buttons: [("Cancel", .plain, { completionHandler(false) }), ("OK", .filled, { completionHandler(true) })]))
    }
    func webView(_ w: WKWebView, runJavaScriptTextInputPanelWithPrompt m: String, defaultText d: String?, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void) {
        let field = DeskField("", text: d ?? "")
        Desktop.shared.view.showDialog(DialogView(title: f.securityOrigin.host, message: m, content: field, focus: field, buttons: [("Cancel", .plain, { completionHandler(nil) }), ("OK", .filled, { completionHandler(field.text) })]))
    }
    func webView(_ w: WKWebView, requestMediaCapturePermissionFor o: WKSecurityOrigin, initiatedByFrame f: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) { decisionHandler(.deny) }

    static let script = #"""
(() => {
  if (window.__desk) return;
  let hover = null, down = null, anchor = null, pending = null;
  const deep = (x, y) => { let e = document.elementFromPoint(x, y); while (e?.shadowRoot) { const n = e.shadowRoot.elementFromPoint(x, y); if (!n || n === e) break; e = n; } return e; };
  const editable = e => { for (; e; e = e.parentElement ?? e.getRootNode?.()?.host) { if (e.isContentEditable || e.tagName === "TEXTAREA" || (e.tagName === "INPUT" && !/^(button|submit|reset|checkbox|radio|range|file|image|color)$/.test(e.type))) return e; } return null; };
  const active = () => { let a = document.activeElement; while (a?.shadowRoot?.activeElement) a = a.shadowRoot.activeElement; return a; };
  const fire = (t, type, a, extra = {}) => {
    const o = { bubbles: !/enter|leave/.test(type), cancelable: true, composed: true, view: window, clientX: a.x, clientY: a.y, screenX: a.x, screenY: a.y, button: type.endsWith("move") ? 0 : a.button, buttons: extra.buttons ?? 0, detail: a.clicks || 0,
      shiftKey: !!(a.mods & 1), ctrlKey: !!(a.mods & 2), altKey: !!(a.mods & 4), metaKey: !!(a.mods & 8) };
    return t.dispatchEvent(type.startsWith("pointer") ? new PointerEvent(type, { ...o, pointerId: 1, pointerType: "mouse", isPrimary: true }) : new MouseEvent(type, o));
  };
  const caret = (x, y) => document.caretRangeFromPoint?.(x, y);
  const passFrame = (e, a) => { if (e?.tagName !== "IFRAME" && e?.tagName !== "FRAME") return null; const r = e.getBoundingClientRect(); return { frame: e.src, x: a.x - r.left - e.clientLeft, y: a.y - r.top - e.clientTop }; };
  const cursor = e => { const c = e ? getComputedStyle(e).cursor : ""; if (c === "none") return "hidden"; if (c === "pointer" || e?.closest?.("a[href],button,select,label,summary")) return "hand"; if (c === "text" || (c === "auto" && editable(e))) return "text"; if (/^(ew|col)-resize/.test(c)) return "resizeH"; if (/^(ns|row)-resize/.test(c)) return "resizeV"; return "arrow"; };
  const setValue = (el, v) => { const p = el.tagName === "SELECT" ? HTMLSelectElement : el.tagName === "TEXTAREA" ? HTMLTextAreaElement : HTMLInputElement; Object.getOwnPropertyDescriptor(p.prototype, "value").set.call(el, v); };
  window.__desk = {
    pointer(a) {
      if (a.phase === "exit") { if (hover) { fire(hover, "pointerout", a); fire(hover, "mouseout", a); } hover = null; return {}; }
      const e = a.phase === "drag" && down ? (deep(a.x, a.y) ?? down) : deep(a.x, a.y);
      if (!e) return {};
      if (a.phase !== "drag") { const f = passFrame(e, a); if (f) return f; }
      if (a.phase === "move" || a.phase === "drag") {
        if (e !== hover) { if (hover?.isConnected) { fire(hover, "pointerout", a); fire(hover, "mouseout", a); fire(hover, "mouseleave", a); } hover = e; fire(e, "pointerover", a); fire(e, "mouseover", a); fire(e, "mouseenter", a); }
        const buttons = a.phase === "drag" ? [1, 4, 2][a.button] : 0;
        fire(e, "pointermove", a, { buttons }); fire(e, "mousemove", a, { buttons });
        if (a.phase === "drag" && down?.tagName === "INPUT" && down.type === "range") { slide(down, a.x); }
        else if (a.phase === "drag" && anchor && a.button === 0) { const r = caret(a.x, a.y); if (r) getSelection().setBaseAndExtent(anchor.startContainer, anchor.startOffset, r.startContainer, r.startOffset); }
        return { cursor: cursor(e) };
      }
      if (a.phase === "down") {
        down = e; anchor = null;
        const ok = fire(e, "pointerdown", a, { buttons: [1, 4, 2][a.button] }) & fire(e, "mousedown", a, { buttons: [1, 4, 2][a.button] });
        if (a.button === 2) {
          const prevented = !fire(e, "contextmenu", a), link = e.closest?.("a[href]");
          return { prevented, link: link?.href, image: e.tagName === "IMG" ? e.currentSrc : undefined, selection: String(getSelection()), editable: !!editable(e) };
        }
        if (ok) {
          const ed = editable(e), foc = ed ?? e.closest?.("a[href],button,select,input,[tabindex]");
          if (foc) foc.focus({ preventScroll: true }); else active()?.blur?.();
          if (e.tagName === "INPUT" && e.type === "range") slide(e, a.x);
          const r = caret(a.x, a.y);
          if (r && !(ed && "value" in ed)) { anchor = r; getSelection().collapse(r.startContainer, r.startOffset); if (a.clicks === 2) { getSelection().modify("move", "backward", "word"); getSelection().modify("extend", "forward", "word"); } if (a.clicks >= 3) { getSelection().modify("move", "backward", "paragraphboundary"); getSelection().modify("extend", "forward", "paragraphboundary"); } }
          else if (ed && a.clicks >= 2) ed.select?.();
        }
        return {};
      }
      const d = down; down = null; fire(e, "pointerup", a); fire(e, "mouseup", a);
      if (!d?.isConnected || a.button === 2) return {};
      let t = e; while (t && !t.contains(d)) t = t.parentElement;
      if (!t) return {};
      if (anchor && !getSelection().isCollapsed && a.clicks < 2 && !t.closest?.("a[href],button")) return {};
      const link = t.closest?.("a[href]");
      if (link && (a.button === 1 || a.mods & 10)) return { open: link.href };
      const sel = t.closest?.("select");
      if (sel && !sel.disabled) { pending = sel; return { options: [...sel.options].map(o => o.text), selected: sel.selectedIndex }; }
      if (t.tagName === "INPUT" && t.type === "file") return { file: true };
      if (a.clicks === 2) fire(t, "dblclick", a);
      // click() on HTML elements runs default actions; SVG and others only get the event.
      const label = t.closest?.("label"), video = t.tagName === "VIDEO" && t.controls ? t : null;
      const before = new MouseEvent("click", { bubbles: true, cancelable: true, composed: true, view: window, clientX: a.x, clientY: a.y, detail: a.clicks, shiftKey: !!(a.mods & 1) });
      t.dispatchEvent(before);
      if (video && !before.defaultPrevented) video.paused ? video.play() : video.pause();
      if (label && !before.defaultPrevented && label.control?.type === "file") return { file: true };
      return {};
    },
    choose(a) { const s = pending; pending = null; if (!s) return {}; s.selectedIndex = a.index; s.dispatchEvent(new Event("input", { bubbles: true })); s.dispatchEvent(new Event("change", { bubbles: true })); return {}; },
    scroll(a) {
      let e = deep(a.x, a.y); const f = a.chained ? null : passFrame(e, a); if (f) return f;
      if (e && !e.dispatchEvent(new WheelEvent("wheel", { bubbles: true, cancelable: true, composed: true, deltaX: a.dx, deltaY: a.dy, clientX: a.x, clientY: a.y }))) return {};
      for (; e && e !== document.body && e !== document.documentElement; e = e.parentElement ?? e.getRootNode?.()?.host) {
        const s = getComputedStyle(e), y = /auto|scroll/.test(s.overflowY) && e.scrollHeight > e.clientHeight, x = /auto|scroll/.test(s.overflowX) && e.scrollWidth > e.clientWidth;
        if (y || x) { const t = e.scrollTop, l = e.scrollLeft; e.scrollBy({ left: a.dx, top: a.dy, behavior: "instant" }); if (e.scrollTop !== t || e.scrollLeft !== l) return {}; }
      }
      const px = scrollX, py = scrollY; window.scrollBy({ left: a.dx, top: a.dy, behavior: "instant" });
      // At its limit, an iframe hands the scroll back to the page around it.
      return { stuck: scrollX === px && scrollY === py };
    },
    key(a) {
      const t = active() ?? document.body, f = t.tagName === "IFRAME" ? t : null;
      if (f) return { frame: f.src, x: 0, y: 0 };
      const codes = { Enter: 13, Escape: 27, Backspace: 8, Tab: 9, ArrowLeft: 37, ArrowUp: 38, ArrowRight: 39, ArrowDown: 40, Delete: 46, Home: 36, End: 35, PageUp: 33, PageDown: 34, " ": 32 };
      const ev = new KeyboardEvent(a.type, { key: a.key, code: a.code, bubbles: true, cancelable: true, composed: true, shiftKey: !!(a.mods & 1), ctrlKey: !!(a.mods & 2), altKey: !!(a.mods & 4), metaKey: !!(a.mods & 8) });
      const n = codes[a.key] ?? (a.key.length === 1 ? a.key.toUpperCase().charCodeAt(0) : 0);
      for (const p of ["keyCode", "which"]) Object.defineProperty(ev, p, { get: () => n });
      if (!t.dispatchEvent(ev) || a.type === "keyup") return {};
      const ed = editable(t), field = ed && "value" in ed ? ed : null, shift = !!(a.mods & 1), cmd = !!(a.mods & 10), S = getSelection();
      if (a.text && !cmd) { if (ed) document.execCommand("insertText", false, a.text); else if (a.key === " ") { if (/^(BUTTON|INPUT|SUMMARY)$/.test(t.tagName)) t.click(); else scrollBy(0, innerHeight * 0.85 * (shift ? -1 : 1)); } return {}; }
      if (cmd && a.code === "KeyA") { field ? field.select() : document.execCommand("selectAll"); return {}; }
      if (cmd && a.code === "KeyZ") { document.execCommand(shift ? "redo" : "undo"); return {}; }
      const move = (d, g) => { if (field) { const b = d === "backward", p = b ? field.selectionStart : field.selectionEnd; let q = p + (b ? -1 : 1);
          if (g === "lineboundary") q = b ? field.value.lastIndexOf("\n", p - 1) + 1 : (field.value.indexOf("\n", p) + field.value.length + 1) % (field.value.length + 1) || field.value.length;
          if (g === "line") { const s = field.value.lastIndexOf("\n", p - 1) + 1, col = p - s; if (b) { const ps = field.value.lastIndexOf("\n", s - 2) + 1; q = s ? Math.min(ps + col, s - 1) : 0; } else { const ns = field.value.indexOf("\n", p) + 1; const ne = ns ? (field.value.indexOf("\n", ns) + field.value.length + 1) % (field.value.length + 1) || field.value.length : 0; q = ns ? Math.min(ns + col, ne) : field.value.length; } }
          q = Math.max(0, Math.min(field.value.length, q)); shift ? (b ? field.setSelectionRange(q, field.selectionEnd) : field.setSelectionRange(field.selectionStart, q)) : field.setSelectionRange(q, q); }
        else S.modify(shift ? "extend" : "move", d, g); };
      switch (a.key) {
        case "Enter": if (field?.tagName === "INPUT") { const form = field.form; if (form) { const b = form.querySelector("button:not([type=button]):not([type=reset]),input[type=submit]"); b ? b.click() : form.requestSubmit(); } field.dispatchEvent(new Event("change", { bubbles: true })); } else if (field) document.execCommand("insertText", false, "\n"); else if (ed) document.execCommand(shift ? "insertLineBreak" : "insertParagraph"); else t.click?.(); break;
        case "Backspace": if (ed) document.execCommand("delete"); break;
        case "Delete": if (ed) document.execCommand("forwardDelete"); break;
        case "Tab": { const q = [...document.querySelectorAll("a[href],button,input,select,textarea,[tabindex]")].filter(x => x.tabIndex >= 0 && !x.disabled && x.offsetParent); const i = q.indexOf(t); const nx = q[(i + (shift ? -1 : 1) + q.length) % q.length]; nx?.focus(); nx?.select?.(); break; }
        case "Escape": t.blur?.(); break;
        case "ArrowLeft": ed ? move("backward", cmd ? "lineboundary" : a.mods & 4 ? "word" : "character") : scrollBy(-60, 0); break;
        case "ArrowRight": ed ? move("forward", cmd ? "lineboundary" : a.mods & 4 ? "word" : "character") : scrollBy(60, 0); break;
        case "ArrowUp": ed ? move("backward", "line") : scrollBy(0, -60); break;
        case "ArrowDown": ed ? move("forward", "line") : scrollBy(0, 60); break;
        case "Home": ed ? move("backward", "lineboundary") : scrollTo(0, 0); break;
        case "End": ed ? move("forward", "lineboundary") : scrollTo(0, document.documentElement.scrollHeight); break;
        case "PageUp": scrollBy(0, -innerHeight * 0.85); break;
        case "PageDown": scrollBy(0, innerHeight * 0.85); break;
      }
      return {};
    },
    insert(a) { const t = active(); if (t?.tagName === "IFRAME") return { frame: t.src, x: 0, y: 0 }; if (editable(t)) document.execCommand("insertText", false, a.text); return {}; },
    selection(a) { const t = active(); if (t?.tagName === "IFRAME") return { frame: t.src, x: 0, y: 0 }; const f = t && "value" in t && t.type !== "password" && t.selectionStart != null; const text = f ? t.value.slice(t.selectionStart, t.selectionEnd) : String(getSelection()); if (a.cut && editable(t)) document.execCommand("delete"); return { text }; },
  };
  function slide(el, x) { const r = el.getBoundingClientRect(), lo = +(el.min || 0), hi = +(el.max || 100), st = +(el.step || 1) || 1; setValue(el, lo + Math.round((Math.min(Math.max((x - r.left) / r.width, 0), 1) * (hi - lo)) / st) * st); el.dispatchEvent(new Event("input", { bubbles: true })); el.dispatchEvent(new Event("change", { bubbles: true })); }
  window.webkit.messageHandlers.frame.postMessage(location.href);
})();
"""#
}

/// Serves the bundled tools and the user's disk images to our own pages over desk://.
final class DeskScheme: NSObject, WKURLSchemeHandler {
    /// Extra files exposed under desk://app/user/<name>.
    var files: [String: URL] = [:]
    /// Answers desk://app/native/<name>. Returning nil reports a failure to the page.
    var native: ((_ name: String, _ query: [String: String], _ body: Data?) async -> Data?)?
    private var live: Set<ObjectIdentifier> = []
    static let bundle = Bundle.main.resourceURL!.appendingPathComponent("Web", isDirectory: true)

    func webView(_ w: WKWebView, start t: WKURLSchemeTask) {
        let id = ObjectIdentifier(t); live.insert(id)
        guard let u = t.request.url else { return }
        if u.path.hasPrefix("/native/") {
            let q = Dictionary((URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { a, _ in a }
            let body = t.request.httpMethod == "POST" ? t.request.httpBody ?? Data() : nil
            Task {
                let r = await native?(u.lastPathComponent, q, body)
                guard live.remove(id) != nil else { return }
                t.didReceive(HTTPURLResponse(url: u, statusCode: r == nil ? 500 : 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/octet-stream", "Content-Length": "\(r?.count ?? 0)", "Cache-Control": "no-store"])!)
                if let r, !r.isEmpty { t.didReceive(r) }
                t.didFinish()
            }
            return
        }
        let file = u.path.hasPrefix("/user/") ? files[u.lastPathComponent] : StaticFiles.resolve(u.path(percentEncoded: true), root: Self.bundle)
        guard let file, let h = try? FileHandle(forReadingFrom: file) else {
            t.didReceive(HTTPURLResponse(url: u, statusCode: 404, httpVersion: nil, headerFields: nil)!); t.didFinish(); return
        }
        let size = Int((try? h.seekToEnd()) ?? 0), range = StaticFiles.range(t.request.value(forHTTPHeaderField: "Range"), size: size), r = range ?? 0..<size
        var head = ["Content-Type": StaticFiles.mime(file.pathExtension), "Content-Length": "\(r.count)", "Accept-Ranges": "bytes", "Cache-Control": "no-store"]
        if range != nil { head["Content-Range"] = "bytes \(r.lowerBound)-\(r.upperBound - 1)/\(size)" }
        t.didReceive(HTTPURLResponse(url: u, statusCode: range == nil ? 200 : 206, httpVersion: "HTTP/1.1", headerFields: head)!)
        Task {
            var at = r.lowerBound
            while at < r.upperBound, live.contains(id) {
                let offset = at, n = min(1 << 20, r.upperBound - at)
                let d = await Task.detached { () -> Data? in try? h.seek(toOffset: UInt64(offset)); return try? h.read(upToCount: n) }.value
                guard live.contains(id) else { break }
                guard let d, !d.isEmpty else { t.didFailWithError(URLError(.cannotDecodeRawData)); live.remove(id); return }
                t.didReceive(d); at += d.count
            }
            try? h.close()
            if live.remove(id) != nil { t.didFinish() }
        }
    }
    func webView(_ w: WKWebView, stop t: WKURLSchemeTask) { live.remove(ObjectIdentifier(t)) }
}

/// A bundled tool page (editor, runner, VM) with a message channel.
final class ToolPage: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    let web: WKWebView, scheme = DeskScheme()
    var onMessage: ((String, [String: Any]) -> Void)?
    private var ready = false, queue: [() -> Void] = []
    init(_ page: String, extra: (WKWebViewConfiguration) -> Void = { _ in }) {
        let c = WKWebViewConfiguration()
        c.setURLSchemeHandler(scheme, forURLScheme: "desk"); extra(c)
        web = WKWebView(frame: .zero, configuration: c)
        super.init()
        c.userContentController.add(Weak(self), name: "desk")
        web.isOpaque = false; web.backgroundColor = .clear; web.scrollView.isScrollEnabled = false; web.scrollView.contentInsetAdjustmentBehavior = .never
        web.navigationDelegate = self
        web.load(URLRequest(url: URL(string: "desk://app/\(page)")!))
    }
    private final class Weak: NSObject, WKScriptMessageHandler {
        weak var o: ToolPage?; init(_ o: ToolPage) { self.o = o }
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { o?.userContentController(c, didReceive: m) }
    }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let b = m.body as? [String: Any], let t = b["type"] as? String else { return }
        if t == "ready", !ready { ready = true; queue.forEach { $0() }; queue = [] }
        onMessage?(t, b)
    }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { onMessage?("crashed", [:]) }
    /// These pages are local; nothing should ever navigate them elsewhere.
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) { decisionHandler(a.request.url?.scheme == "desk" ? .allow : .cancel) }

    /// Calls window.desk.<f>(...args), waiting for the page to load first.
    func call(_ f: String, _ args: Any..., done: ((Any?) -> Void)? = nil) {
        let run = { [web] in
            web.callAsyncJavaScript("return await window.desk[f](...args)", arguments: ["f": f, "args": args], in: nil, in: .page) { r in done?((try? r.get()) ?? nil) }
        }
        ready ? run() : queue.append(run)
    }
}
