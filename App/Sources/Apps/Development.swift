import DeskCore
import Network
import UIKit
import WebKit

/// Routes desktop input to one of our bundled pages through its own functions.
class ToolSurface: UIView, PointerTarget, ScrollTarget {
    let page: ToolPage
    init(_ p: ToolPage) { page = p; super.init(frame: .zero); pin(p.web) }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: CGPoint, with e: UIEvent?) -> UIView? { !isHidden && bounds.contains(p) ? self : nil }
    func local(_ e: PointerEvent) -> CGPoint { Desktop.shared.view.convert(e.location, to: self) }
    func pointer(_ e: PointerEvent) -> Bool { e.phase == .down }
    func scroll(dx: CGFloat, dy: CGFloat) -> Bool { page.call("scroll", dx, dy); return true }
}

// MARK: Code editor

final class CodeSurface: ToolSurface, KeyTarget {
    var menu: (() -> [MenuItem])?
    func cursor(at p: CGPoint) -> CursorStyle? { .text }
    override func pointer(_ e: PointerEvent) -> Bool {
        let p = local(e)
        switch e.phase {
        case .down:
            if e.button == .right { if let m = menu?() { Desktop.shared.view.showMenu(m, at: e.location) }; return true }
            page.call("pointer", "down", p.x, p.y, e.modifiers.contains(.shift), e.clicks)
        case .drag where e.button == .left: page.call("pointer", "drag", p.x, p.y, false, 1)
        default: break
        }
        return true
    }
    func insert(_ s: String) { page.call("insert", s) }
    func copy(cut: Bool) { page.call(cut ? "cut" : "selection") { if let s = $0 as? String, !s.isEmpty { UIPasteboard.general.string = s } } }
    func paste() { if let s = UIPasteboard.general.string { page.call("paste", s) } }
    func key(_ k: KeyPress) -> Bool {
        let cmd = !k.modifiers.isDisjoint(with: [.command, .control])
        if cmd {
            switch k.code {
            case .letter("c"): copy(cut: false); return true
            case .letter("x"): copy(cut: true); return true
            case .letter("v"): paste(); return true
            case .letter("s"), .letter("p"), .letter("w"), .letter("b"): return false
            default: break
            }
        }
        if k.text != nil { return false }
        let codes: [KeyCode: Int] = [.enter: 13, .escape: 27, .backspace: 8, .tab: 9, .left: 37, .up: 38, .right: 39, .down: 40, .delete: 46, .home: 36, .end: 35, .pageUp: 33, .pageDown: 34]
        let ch = k.characters.first ?? Character(k.code.domCode.last.map { String($0).lowercased() } ?? " ")
        // CodeMirror's "Mod" is Command on Apple platforms; Control works the same here.
        var m = k.modifiers; if m.contains(.control) { m.remove(.control); m.insert(.command) }
        page.call("key", k.code.domKey ?? String(ch), k.code.domCode, codes[k.code] ?? Int(String(ch).uppercased().unicodeScalars.first!.value), m.rawValue)
        return true
    }
}

final class EditorApp: DeskApp {
    private final class Doc { var url: URL?; var text: String; var dirty = false; init(_ u: URL?, _ t: String) { url = u; text = t }; var name: String { url?.lastPathComponent ?? "Untitled" } }
    private let surface = CodeSurface(ToolPage("editor.html")), tree = ListView(empty: "Open a folder to see its files", rowHeight: 26), tabs = UIStackView(), info = label("", size: 12, color: Theme.dim)
    private var root: URL?, open: Set<String> = [], docs: [Doc] = [], current = 0, side: UIView!, wrap = false
    private var doc: Doc? { docs.indices.contains(current) ? docs[current] : nil }

    override init(frame: CGRect) {
        super.init(frame: frame)
        tabs.spacing = 3
        let bar = toolbar([DeskButton(symbol: "sidebar.left", help: "Show or hide files (⌘B)") { [weak self] in self?.side.isHidden.toggle() }, DeskButton(symbol: "folder", help: "Open folder") { [weak self] in self?.chooseFolder() },
                           DeskButton(symbol: "doc.badge.plus", help: "New file (⌘N)") { [weak self] in self?.newDoc() }, tabs, spacer(),
                           DeskButton(symbol: "play.fill", help: "Run (⌘R)") { [weak self] in self?.run() }, DeskButton(symbol: "square.and.arrow.down", help: "Save (⌘S)") { [weak self] in self?.save() }, DeskButton(symbol: "ellipsis", help: "More") { [weak self] in guard let self else { return }; self.desktop.view.showMenu(self.menu(), at: self.desktop.router.position) }])
        side = stack(.vertical, [tree]); side.width(220); side.backgroundColor = Theme.panel
        pin(stack(.vertical, [bar, stack(.horizontal, [side, surface], spacing: 0), stack(.horizontal, [info], insets: .init(top: 3, left: 12, bottom: 4, right: 12))], spacing: 0))
        tree.singleClickOpens = true
        tree.onOpen = { [weak self] r in self?.pick(URL(fileURLWithPath: r.id)) }
        tree.onMenu = { [weak self] r in r.map { r in [MenuItem("Show in Files", "folder") { let u = URL(fileURLWithPath: r.id); self?.desktop.open(Files.isFolder(u) ? u : u.deletingLastPathComponent(), with: "files") }] } ?? [] }
        surface.menu = { [weak self] in [MenuItem("Cut", "scissors") { self?.surface.copy(cut: true) }, MenuItem("Copy", "doc.on.doc") { self?.surface.copy(cut: false) }, MenuItem("Paste", "doc.on.clipboard") { self?.surface.paste() }, .divider] + (self?.menu() ?? []) }
        surface.page.onMessage = { [weak self] t, m in
            guard let self else { return }
            switch t {
            case "changed": if self.doc?.dirty == false { self.doc?.dirty = true; self.sync() }
            case "cursor": self.info.text = "Line \(m["line"] as? Int ?? 1), column \(m["column"] as? Int ?? 1)" + (self.doc?.url.map { "   \(Files.relative($0))" } ?? "")
            case "crashed": self.desktop.alert("The editor stopped", "Unsaved changes in this window may be lost. Reopen the file to continue.")
            default: break
            }
        }
        keyTarget = surface; options()
        NotificationCenter.default.addObserver(self, selector: #selector(reloadTree), name: Files.changed, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func appearanceChanged() { options() }
    private func options() { surface.page.call("options", ["dark": isDark, "fontSize": Settings.shared.editorSize, "wrap": wrap]) }

    override func opened(_ a: String?) {
        guard let a else { newDoc(); return }
        let u = Files.url(a)
        if Files.isFolder(u) { setRoot(u); newDoc() } else { if root == nil { setRoot(u.deletingLastPathComponent()) }; load(u) }
    }
    private func setRoot(_ u: URL) { root = u; open = []; setArgument(Files.relative(u)); reloadTree() }
    private func chooseFolder() { FileChooser.show("Open a folder", folders: true, start: Files.projects) { [weak self] u in self?.setRoot(u) } }
    @objc private func reloadTree() {
        guard let root else { return }
        var rows: [ListRow] = []
        func walk(_ d: URL, _ depth: Int) {
            for u in Files.list(d, hidden: true) where ![".git", ".DS_Store"].contains(u.lastPathComponent) && rows.count < 3000 {
                let dir = Files.isFolder(u), on = open.contains(u.path)
                rows.append(ListRow(id: u.path, title: u.lastPathComponent, symbol: dir ? (on ? "chevron.down" : "chevron.right") : Files.symbol(u), indent: depth))
                if dir, on { walk(u, depth + 1) }
            }
        }
        walk(root, 0); tree.rows = rows
    }
    private func pick(_ u: URL) {
        if Files.isFolder(u) { if open.remove(u.path) == nil { open.insert(u.path) }; reloadTree() } else if ["photo", "film", "doc.richtext", "music.note"].contains(Files.symbol(u)) { desktop.open(u) } else { load(u) }
    }
    private func load(_ u: URL) {
        if let i = docs.firstIndex(where: { $0.url?.path == u.path }) { select(i); return }
        guard Files.size(u) < 5_000_000 else { desktop.alert("This file is too large to edit", "Files up to 5 MB can be opened in Code."); return }
        guard let d = try? Data(contentsOf: u), let t = String(data: d, encoding: .utf8) else { desktop.alert("Can't open \(u.lastPathComponent)", "It isn't a UTF-8 text file."); return }
        let fresh = Doc(u, t)
        if docs.count == 1, docs[0].url == nil, !docs[0].dirty { docs = [fresh]; current = 0; show() } else { stash { self.docs.append(fresh); self.current = self.docs.count - 1; self.show() } }
    }
    private func newDoc() { stash { self.docs.append(Doc(nil, "")); self.current = self.docs.count - 1; self.show() } }
    /// Copies the live editor text back into the current document before switching away.
    private func stash(_ then: @escaping () -> Void) {
        guard let d = doc, d.dirty else { then(); return }
        surface.page.call("text") { if let s = $0 as? String { d.text = s }; then() }
    }
    private func show() { guard let d = doc else { return }; surface.page.call("load", d.text, d.url?.pathExtension.lowercased() ?? ""); info.text = d.url.map(Files.relative) ?? ""; focus(surface); sync() }
    private func select(_ i: Int) { guard i != current else { return }; stash { self.current = i; self.show() } }
    private func sync() {
        tabs.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, d) in docs.enumerated() {
            let b = DeskButton((d.dirty ? "• " : "") + d.name) { [weak self] in self?.select(i) }; b.isActive = i == current; b.widthAnchor.constraint(lessThanOrEqualToConstant: 160).isActive = true
            tabs.addArrangedSubview(stack(.horizontal, [b, DeskButton(symbol: "xmark", help: "Close \(d.name)") { [weak self] in self?.closeDoc(i) }], spacing: 0))
        }
        setTitle(doc?.name ?? "Code")
    }
    private func closeDoc(_ i: Int) {
        guard docs.indices.contains(i) else { return }
        let go = { self.docs.remove(at: i); if self.docs.isEmpty { self.docs = [Doc(nil, "")] }; self.current = min(self.current > i ? self.current - 1 : self.current, self.docs.count - 1); self.show() }
        docs[i].dirty ? desktop.confirm("Close “\(docs[i].name)” without saving?", "Your changes will be lost.", action: "Close without saving", destructive: true, go) : go()
    }
    private func save(_ then: ((URL) -> Void)? = nil) {
        guard let d = doc else { return }
        surface.page.call("text") { v in
            guard let s = v as? String else { return }
            let write = { (u: URL) in attempt("Couldn't save") { try s.write(to: u, atomically: true, encoding: .utf8); d.text = s; d.url = u; d.dirty = false; self.sync(); Files.touch(); then?(u) } }
            if let u = d.url { write(u); return }
            self.desktop.prompt("Save as", "Saved in \(self.root.map { Files.relative($0).isEmpty ? "Home" : Files.relative($0) } ?? "Home")", value: "untitled.txt", action: "Save") { n in
                guard FileNames.isValid(n) else { return }
                write(Files.free(n, in: self.root ?? Files.home))
            }
        }
    }
    private func run() {
        save { [weak self] u in
            switch u.pathExtension.lowercased() {
            case "js", "mjs", "py": self?.desktop.launch("runner", argument: Files.relative(u))
            case "html", "htm", "css": self?.desktop.open(u.deletingLastPathComponent(), with: "server")
            default: self?.desktop.alert("Can't run this file here", "Runner supports JavaScript and Python, and Web Preview shows HTML. For other languages, use Terminal to run them on a remote machine.")
            }
        }
    }
    private func menu() -> [MenuItem] {
        let c = { (n: String) in { [weak self] in self?.surface.page.call("command", n) } as () -> Void }
        return [MenuItem("Find and replace", "magnifyingglass", action: c("find")), MenuItem("Toggle comment", "text.bubble", action: c("comment")), MenuItem("Undo", "arrow.uturn.backward", action: c("undo")), MenuItem("Redo", "arrow.uturn.forward", action: c("redo")),
                MenuItem("Go to line", "number") { [weak self] in self?.desktop.prompt("Go to line", action: "Go") { if let n = Int($0) { self?.surface.page.call("goto", n) } } }, .divider,
                MenuItem("Wrap lines", checked: wrap) { [weak self] in self?.wrap.toggle(); self?.options() }, MenuItem("Larger text", "textformat.size.larger") { Settings.shared.editorSize = min(28, Settings.shared.editorSize + 1) }, MenuItem("Smaller text", "textformat.size.smaller") { Settings.shared.editorSize = max(9, Settings.shared.editorSize - 1) }]
    }
    override func preempt(_ k: KeyPress) -> Bool {
        guard !k.modifiers.isDisjoint(with: [.command, .control]), !k.modifiers.contains(.option) else { return false }
        switch k.code {
        case .letter("s"): save()
        case .letter("n"): newDoc()
        case .letter("b"): side.isHidden.toggle()
        case .letter("r"): run()
        case .letter("w"): closeDoc(current)
        default: return false
        }
        return true
    }
    override func willClose(_ proceed: @escaping () -> Void) {
        let n = docs.filter(\.dirty).count
        n == 0 ? proceed() : desktop.confirm("Close without saving?", n == 1 ? "One file has unsaved changes." : "\(n) files have unsaved changes.", action: "Close without saving", destructive: true, proceed)
    }
}

// MARK: Runner

final class RunnerApp: DeskApp {
    private let page = ToolPage("runner.html"), code = textArea(), output = textArea(editable: false), status = label("Ready", size: 12, color: Theme.dim), picker = UISegmentedControl(items: ["JavaScript", "Python"])
    private var runButton: DeskButton!
    private var running = false { didSet { runButton.configuration?.title = running ? "Stop" : "Run"; runButton.configuration?.image = UIImage(systemName: running ? "stop.fill" : "play.fill") } }
    override init(frame: CGRect) {
        super.init(frame: frame)
        picker.selectedSegmentIndex = 0
        runButton = DeskButton("Run", symbol: "play.fill", kind: .filled, help: "Run (⌘Return)") { [weak self] in self?.toggle() }
        let bar = toolbar([picker, runButton, status, spacer(), DeskButton("Open file", symbol: "folder") { [weak self] in FileChooser.show("Open a script", kinds: ["chevron.left.forwardslash.chevron.right"], start: Files.projects) { self?.load($0) } }, DeskButton("Clear output") { [weak self] in self?.output.text = "" }])
        let split = stack(.horizontal, [code, output], spacing: 1); split.distribution = .fillEqually; split.backgroundColor = Theme.line
        page.web.isHidden = true; addSubview(page.web); page.web.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        pin(stack(.vertical, [bar, split], spacing: 0))
        page.onMessage = { [weak self] t, m in
            guard let self else { return }
            switch t {
            case "output": self.append(m["text"] as? String ?? "", error: m["stream"] as? String == "err")
            case "runtime-ready": self.status.text = "Running"
            case "done": self.running = false; self.status.text = m["stopped"] != nil ? "Stopped" : m["ok"] as? Bool == true ? "Finished" : "Finished with an error"
            case "crashed": self.running = false; self.status.text = "The runtime ran out of memory"
            default: break
            }
        }
        keyTarget = TextViewDriver.driver(for: code)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func opened(_ a: String?) { if let a { load(Files.url(a)); toggle() } else { code.text = "console.log(\"Hello from your phone\");\n" } }
    override func closed() { page.call("stop") }
    private func load(_ u: URL) { guard let s = try? String(contentsOf: u, encoding: .utf8) else { return }; code.text = s; picker.selectedSegmentIndex = u.pathExtension.lowercased() == "py" ? 1 : 0; setTitle(u.lastPathComponent); setArgument(nil) }
    private func toggle() {
        if running { page.call("stop"); return }
        running = true; let py = picker.selectedSegmentIndex == 1; status.text = py ? "Starting Python" : "Running"
        page.call("run", py ? "python" : "javascript", code.text ?? "")
    }
    private func append(_ s: String, error: Bool) {
        let t = NSMutableAttributedString(attributedString: output.attributedText ?? .init())
        t.append(NSAttributedString(string: s, attributes: [.font: Theme.mono, .foregroundColor: error ? Theme.danger : Theme.text]))
        if t.length > 200_000 { t.deleteCharacters(in: NSRange(location: 0, length: t.length - 150_000)) }
        output.attributedText = t; output.layoutIfNeeded(); output.contentOffset.y = max(0, output.contentSize.height - output.bounds.height)
    }
    override func preempt(_ k: KeyPress) -> Bool {
        guard k.code == .enter, k.modifiers.contains(.command) || k.modifiers.contains(.control), !k.modifiers.contains(.option) else { return false }
        toggle(); return true
    }
}

// MARK: Web preview

/// Serves one folder on this device's loopback address.
final class StaticServer: @unchecked Sendable {
    private var listener: NWListener?
    private let root: URL, queue = DispatchQueue(label: "static-server")
    init(root: URL) { self.root = root }
    nonisolated func start(_ ready: @escaping @Sendable (Result<UInt16, Error>) -> Void) {
        do {
            let p = NWParameters.tcp; p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any); p.allowLocalEndpointReuse = true
            let l = try NWListener(using: p)
            l.stateUpdateHandler = { [weak l] s in switch s { case .ready: ready(.success(l?.port?.rawValue ?? 0)); case .failed(let e): ready(.failure(e)); default: break } }
            l.newConnectionHandler = { [weak self] c in guard let self else { return }; c.start(queue: self.queue); self.read(c, Data()) }
            queue.sync { listener = l }; l.start(queue: queue)
        } catch { ready(.failure(error)) }
    }
    nonisolated func stop() { queue.async { self.listener?.cancel(); self.listener = nil } }
    nonisolated private func read(_ c: NWConnection, _ got: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] d, _, end, err in
            guard let self, err == nil, let d else { c.cancel(); return }
            let all = got + d
            guard let r = all.range(of: Data("\r\n\r\n".utf8)) else { if end || all.count > 65536 { c.cancel() } else { self.read(c, all) }; return }
            self.reply(c, String(decoding: all[..<r.lowerBound], as: UTF8.self))
        }
    }
    nonisolated private func reply(_ c: NWConnection, _ head: String) {
        let lines = head.components(separatedBy: "\r\n"), first = lines[0].split(separator: " ")
        var range: String?, host = ""
        for l in lines.dropFirst() { let k = l.lowercased(); if k.hasPrefix("range:") { range = l.dropFirst(6).trimmingCharacters(in: .whitespaces) }; if k.hasPrefix("host:") { host = l.dropFirst(5).trimmingCharacters(in: .whitespaces) } }
        func send(_ status: String, _ type: String, _ body: Data, _ extra: String = "") {
            let h = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nAccept-Ranges: bytes\r\n\(extra)Connection: close\r\n\r\n"
            c.send(content: Data(h.utf8) + (first.first == "HEAD" ? Data() : body), completion: .contentProcessed { _ in c.cancel() })
        }
        // Checking Host stops a website from reaching this server by pointing its own domain at 127.0.0.1.
        guard host.hasPrefix("127.0.0.1:") || host.hasPrefix("localhost:") else { send("403 Forbidden", "text/plain", Data("Forbidden".utf8)); return }
        guard first.count >= 2, first[0] == "GET" || first[0] == "HEAD" else { send("405 Method Not Allowed", "text/plain", Data()); return }
        guard let f = StaticFiles.resolve(String(first[1]), root: root), let d = try? Data(contentsOf: f, options: .mappedIfSafe) else { send("404 Not Found", "text/plain; charset=utf-8", Data("Not found: \(first[1])".utf8)); return }
        if let r = StaticFiles.range(range, size: d.count) { send("206 Partial Content", StaticFiles.mime(f.pathExtension), d.subdata(in: r), "Content-Range: bytes \(r.lowerBound)-\(r.upperBound - 1)/\(d.count)\r\n") } else { send("200 OK", StaticFiles.mime(f.pathExtension), d) }
    }
}

final class ServerApp: DeskApp {
    private let surface: WebSurface, address = label("", size: 13, color: Theme.dim), widths = UISegmentedControl(items: ["Desktop", "Tablet", "Phone"])
    private var server: StaticServer?, folder: URL?, port: UInt16 = 0, narrow: NSLayoutConstraint!, timer: Timer?, stamp = ""
    override init(frame: CGRect) {
        let c = WKWebViewConfiguration(); c.websiteDataStore = .nonPersistent(); surface = WebSurface(configuration: c)
        super.init(frame: frame)
        if #available(iOS 16.4, *) { surface.web.isInspectable = true }
        widths.selectedSegmentIndex = 0
        widths.addAction(UIAction { [weak self] _ in guard let self else { return }; self.narrow.isActive = self.widths.selectedSegmentIndex > 0; self.narrow.constant = self.widths.selectedSegmentIndex == 1 ? 768 : 390 }, for: .valueChanged)
        let bar = toolbar([DeskButton("Choose folder", symbol: "folder") { [weak self] in self?.choose() }, DeskButton(symbol: "arrow.clockwise", help: "Reload") { [weak self] in self?.surface.web.reload() }, address, spacer(), widths,
                           DeskButton(symbol: "globe", help: "Open in Browser") { [weak self] in if let s = self, s.port > 0 { s.desktop.launch("browser", argument: "http://127.0.0.1:\(s.port)/") } }])
        let hold = UIView(); hold.backgroundColor = Theme.panel; surface.translatesAutoresizingMaskIntoConstraints = false; hold.addSubview(surface)
        narrow = surface.widthAnchor.constraint(equalToConstant: 390)
        let full = surface.widthAnchor.constraint(equalTo: hold.widthAnchor); full.priority = .defaultHigh
        NSLayoutConstraint.activate([surface.topAnchor.constraint(equalTo: hold.topAnchor), surface.bottomAnchor.constraint(equalTo: hold.bottomAnchor), surface.centerXAnchor.constraint(equalTo: hold.centerXAnchor), full])
        pin(stack(.vertical, [bar, hold], spacing: 0)); keyTarget = surface
    }
    required init?(coder: NSCoder) { fatalError() }
    override func opened(_ a: String?) { if let a { serve(Files.url(a)) } else { choose() } }
    override func closed() { timer?.invalidate(); server?.stop() }
    private func choose() { FileChooser.show("Choose a website folder", folders: true, start: Files.projects) { [weak self] u in self?.serve(u) } }
    private func serve(_ u: URL) {
        server?.stop(); folder = u; setArgument(Files.relative(u)); setTitle(u.lastPathComponent)
        let s = StaticServer(root: u); server = s
        s.start { r in Task { @MainActor [weak self] in
            guard let self else { return }
            switch r {
            case .success(let p): self.port = p; self.address.text = "http://127.0.0.1:\(p)"; self.surface.web.load(URLRequest(url: URL(string: "http://127.0.0.1:\(p)/")!))
            case .failure(let e): self.desktop.alert("Couldn't start the server", e.localizedDescription)
            }
        } }
        stamp = snapshot()
        timer?.invalidate()
        // Reload when any file changes.
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { guard let self, !self.isHidden else { return }; let n = self.snapshot(); if n != self.stamp { self.stamp = n; self.surface.web.reload() } } }
    }
    private func snapshot() -> String {
        guard let folder, let e = Files.fm.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else { return "" }
        var newest = 0.0, n = 0
        for case let u as URL in e { if u.lastPathComponent == "node_modules" { e.skipDescendants(); continue }; n += 1; if n > 2000 { break }; newest = max(newest, (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970) ?? 0) }
        return "\(n)-\(newest)"
    }
}

// MARK: API client

final class APIApp: DeskApp {
    private let method = DeskField("GET", text: "GET"), url = DeskField("https://api.example.com/items"), headers = textArea(), body = textArea(), output = textArea(editable: false), status = label("", size: 13, weight: .medium), show = UISegmentedControl(items: ["Body", "Headers"])
    private var task: Task<Void, Never>?, last = ("", "")
    override init(frame: CGRect) {
        super.init(frame: frame)
        method.width(84); show.selectedSegmentIndex = 0; headers.text = "Accept: application/json"
        let send = DeskButton("Send", symbol: "paperplane.fill", kind: .filled) { [weak self] in self?.send() }
        url.onSubmit = { [weak self] _ in self?.send() }; url.onChange = { [weak self] s in self?.setArgument(s) }
        show.addAction(UIAction { [weak self] _ in self?.render() }, for: .valueChanged)
        let left = stack(.vertical, [label("Headers", size: 12, color: Theme.dim), headers, label("Request body", size: 12, color: Theme.dim), body], spacing: 6); headers.height(120)
        let right = stack(.vertical, [stack(.horizontal, [status, spacer(), show, DeskButton("Copy") { [weak self] in UIPasteboard.general.string = self?.output.text }], align: .center), output], spacing: 6)
        let split = stack(.horizontal, [left, right], spacing: 12); right.widthAnchor.constraint(equalTo: left.widthAnchor, multiplier: 1.5).isActive = true
        pin(stack(.vertical, [stack(.horizontal, [method, url, send], align: .center), split], spacing: 12, insets: .init(top: 12, left: 12, bottom: 12, right: 12))); keyTarget = url
    }
    required init?(coder: NSCoder) { fatalError() }
    override func opened(_ a: String?) { if let a { url.text = a } }
    override func closed() { task?.cancel() }
    private func send() {
        guard let u = AddressBar.resolve(url.text), ["http", "https"].contains(u.scheme), url.text.contains(".") || url.text.contains("localhost") else { status.text = "Enter a web address"; status.textColor = Theme.danger; return }
        var r = URLRequest(url: u, timeoutInterval: 60); r.httpMethod = method.text.isEmpty ? "GET" : method.text.uppercased(); r.cachePolicy = .reloadIgnoringLocalCacheData
        for (k, v) in HeaderText.parse(headers.text) { r.setValue(v, forHTTPHeaderField: k) }
        if !body.text.isEmpty, r.httpMethod != "GET", r.httpMethod != "HEAD" { r.httpBody = Data(body.text.utf8); if r.value(forHTTPHeaderField: "Content-Type") == nil { r.setValue("application/json", forHTTPHeaderField: "Content-Type") } }
        status.text = "Sending"; status.textColor = Theme.dim; task?.cancel(); let start = Date()
        task = Task { [weak self] in
            do {
                let (d, resp) = try await URLSession.shared.data(for: r); guard let self, let h = resp as? HTTPURLResponse else { return }
                self.status.text = "\(h.statusCode) \(HTTPURLResponse.localizedString(forStatusCode: h.statusCode)), \(Int(Date().timeIntervalSince(start) * 1000)) ms, \(ByteCountFormatter.string(fromByteCount: Int64(d.count), countStyle: .file))"
                self.status.textColor = h.statusCode < 400 ? Theme.text : Theme.danger
                var t = String(data: d.prefix(500_000), encoding: .utf8) ?? "\(d.count) bytes of binary data"
                if let j = try? JSONSerialization.jsonObject(with: d), let p = try? JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) { t = String(decoding: p.prefix(500_000), as: UTF8.self) }
                self.last = (t, h.allHeaderFields.map { "\($0.key): \($0.value)" }.sorted().joined(separator: "\n")); self.render()
            } catch { if !Task.isCancelled { self?.status.text = error.localizedDescription; self?.status.textColor = Theme.danger } }
        }
    }
    private func render() { output.text = show.selectedSegmentIndex == 0 ? last.0 : last.1; output.contentOffset = .zero }
}

// MARK: Git

final class GitApp: DeskApp {
    private var repo: URL?, engine: GitEngine?, changes: [GitEngine.Change] = []
    private let files = ListView(empty: "No changes"), history = ListView(empty: "No commits yet", rowHeight: 46), diff = textArea(editable: false), message = DeskField("Commit message"), branch = label("", size: 13, weight: .medium), status = label("", size: 12, color: Theme.dim)
    private var buttons: [DeskButton] = []
    private static var identity: [String: String] { ["name": UserDefaults.standard.string(forKey: "gitName") ?? "", "email": UserDefaults.standard.string(forKey: "gitEmail") ?? ""] }

    override init(frame: CGRect) {
        super.init(frame: frame)
        buttons = [DeskButton("Pull", symbol: "arrow.down") { [weak self] in self?.sync("pull") }, DeskButton("Push", symbol: "arrow.up") { [weak self] in self?.sync("push") }, DeskButton("Branch", symbol: "arrow.triangle.branch") { [weak self] in self?.branchMenu() }]
        let bar = toolbar([DeskButton("Clone", symbol: "square.and.arrow.down") { [weak self] in self?.clone() }, DeskButton("Open", symbol: "folder") { [weak self] in self?.choose() }, branch, spacer(), status] + buttons + [DeskButton(symbol: "gearshape", help: "Git settings") { [weak self] in self?.settings() }])
        let commit = DeskButton("Commit", kind: .filled) { [weak self] in self?.commit() }
        message.onSubmit = { [weak self] _ in self?.commit() }
        let left = stack(.vertical, [stack(.horizontal, [label("Changes", size: 13, weight: .semibold), spacer(), DeskButton("Stage all") { [weak self] in self?.stage(self?.changes ?? [], true) }], align: .center, insets: .init(top: 6, left: 12, bottom: 0, right: 8)), files,
                                    stack(.horizontal, [message, commit], align: .center, insets: .init(top: 0, left: 10, bottom: 6, right: 10)), stack(.horizontal, [label("History", size: 13, weight: .semibold)], insets: .init(top: 2, left: 12, bottom: 0, right: 8)), history], spacing: 6)
        left.width(360); history.heightAnchor.constraint(equalTo: files.heightAnchor).isActive = true
        pin(stack(.vertical, [bar, stack(.horizontal, [left, diff], spacing: 1)], spacing: 0))
        files.onSelect = { [weak self] r in self?.showDiff(r.id) }
        files.onOpen = { [weak self] r in guard let s = self, let c = s.changes.first(where: { $0.path == r.id }) else { return }; s.stage([c], !c.staged) }
        files.onMenu = { [weak self] _ in self?.fileMenu() ?? [] }
        history.onSelect = { [weak self] r in self?.diff.text = r.title }
        keyTarget = message
    }
    required init?(coder: NSCoder) { fatalError() }
    override func opened(_ a: String?) { if let a { open(Files.url(a)) } else { status.text = "Clone a repository or open a folder" } }

    private func args(_ x: [String: Any] = [:]) -> [String: Any] {
        var a: [String: Any] = Self.identity; if let t = Secrets.string("git-token") { a["token"] = t }
        return a.merging(x) { $1 }
    }
    private func make(_ u: URL) -> GitEngine {
        let e = GitEngine(script: DeskScheme.bundle.appendingPathComponent("git.js"), repository: u)
        e.onProgress = { phase, n, total in Task { @MainActor [weak self] in self?.status.text = total > 0 ? "\(phase) \(Int(n / total * 100))%" : "\(phase) \(Int(n))" } }
        return e
    }
    private func work(_ title: String, _ f: @escaping () async throws -> Void) {
        status.text = title; buttons.forEach { $0.isEnabled = false }
        Task {
            do { try await f(); status.text = "" } catch { status.text = ""; desktop.alert("\(title) failed", error.localizedDescription) }
            buttons.forEach { $0.isEnabled = true }
        }
    }
    private func choose() { FileChooser.show("Open a repository", folders: true, start: Files.projects) { [weak self] u in self?.open(u) } }
    private func open(_ u: URL) {
        let go = { self.repo = u; self.engine = self.make(u); self.setTitle(u.lastPathComponent); self.setArgument(Files.relative(u)); self.refresh() }
        if Files.fm.fileExists(atPath: u.appendingPathComponent(".git").path) { go(); return }
        desktop.confirm("Create a repository here?", "“\(u.lastPathComponent)” isn't a Git repository yet.", action: "Create repository") { let e = self.make(u); self.work("Create repository") { try await e.perform("init"); go() } }
    }
    private func clone() {
        desktop.prompt("Clone a repository", "Enter its https:// address. Private repositories need an access token in Git settings.", action: "Clone") { [weak self] s in
            guard let self, let u = URL(string: s.trimmingCharacters(in: .whitespaces)), u.scheme == "https", u.host != nil else { self?.desktop.alert("That address won't work", "Use an https:// address, such as https://github.com/owner/project."); return }
            let name = u.lastPathComponent.replacingOccurrences(of: ".git", with: ""), dir = Files.free(FileNames.isValid(name) ? name : "Repository", in: Files.projects)
            self.work("Clone") {
                try Files.fm.createDirectory(at: dir, withIntermediateDirectories: true)
                do { try await self.make(dir).perform("clone", self.args(["url": u.absoluteString])) } catch { try? Files.fm.removeItem(at: dir); throw error }
                Files.touch(); self.open(dir); self.desktop.toast("Cloned \(name)")
            }
        }
    }
    private func refresh() {
        guard let e = engine else { return }
        work("Checking for changes") {
            self.changes = try await e.run("status"); let log: [GitEngine.Commit] = try await e.run("log"), b: String = try await e.run("branch")
            self.branch.text = "\(self.repo?.lastPathComponent ?? "")  \(b)"
            self.files.rows = self.changes.map { ListRow(id: $0.path, title: $0.path, symbol: $0.staged ? "checkmark.circle.fill" : "circle", trailing: $0.state.capitalized, tint: $0.state == "deleted" ? Theme.danger : Theme.accent) }
            let f = RelativeDateTimeFormatter()
            self.history.rows = log.map { ListRow(id: $0.oid, title: $0.message.split(whereSeparator: \.isNewline).first.map(String.init) ?? "", symbol: "smallcircle.filled.circle", detail: "\($0.author), \(f.localizedString(for: Date(timeIntervalSince1970: $0.time), relativeTo: Date()))", trailing: String($0.oid.prefix(7))) }
        }
    }
    private func paths(_ c: [GitEngine.Change]) -> [String: Any] { ["paths": c.map { ["path": $0.path, "deleted": $0.state == "deleted"] as [String: Any] }] }
    private func stage(_ c: [GitEngine.Change], _ on: Bool) { guard let e = engine, !c.isEmpty else { return }; work(on ? "Stage" : "Unstage") { try await e.perform(on ? "stage" : "unstage", self.paths(c)); self.refresh() } }
    private func fileMenu() -> [MenuItem] {
        let ids = Set(files.selected.map(\.id)), c = changes.filter { ids.contains($0.path) }; guard !c.isEmpty, let repo, let e = engine else { return [] }
        return [MenuItem("Stage", "checkmark.circle") { [weak self] in self?.stage(c, true) }, MenuItem("Unstage", "circle") { [weak self] in self?.stage(c, false) }, MenuItem("Open in Code", "chevron.left.forwardslash.chevron.right") { Desktop.shared.open(repo.appendingPathComponent(c[0].path), with: "editor") }, .divider,
                MenuItem("Discard changes", "arrow.uturn.backward", destructive: true) { [weak self] in
                    self?.desktop.confirm("Discard changes?", "\(c.count == 1 ? "“\(c[0].path)”" : "\(c.count) files") will return to the last commit. New files go to the Trash. Edits can't be recovered.", action: "Discard", destructive: true) {
                        self?.work("Discard") {
                            for x in c where x.state == "added" { try Files.moveToTrash(repo.appendingPathComponent(x.path)) }
                            let old = c.filter { $0.state != "added" }; if !old.isEmpty { try await e.perform("discard", self?.paths(old) ?? [:]) }
                            Files.touch(); self?.refresh()
                        }
                    }
                }]
    }
    private func showDiff(_ path: String) {
        guard let e = engine, let repo else { return }
        Task {
            let old = (try? await e.run("original", ["path": path], as: String.self)) ?? "", new = (try? String(contentsOf: repo.appendingPathComponent(path), encoding: .utf8)) ?? ""
            let a = old.isEmpty ? [] : old.components(separatedBy: "\n"), b = new.isEmpty ? [] : new.components(separatedBy: "\n"), out = NSMutableAttributedString()
            @MainActor func add(_ s: String, _ c: UIColor) { out.append(NSAttributedString(string: s + "\n", attributes: [.font: Theme.mono, .foregroundColor: c])) }
            guard a.count + b.count < 6000 else { diff.text = "This file is too large to compare here."; return }
            var removed: Set<Int> = [], inserted: Set<Int> = []
            for c in b.difference(from: a) { switch c { case .remove(let o, _, _): removed.insert(o); case .insert(let o, _, _): inserted.insert(o) } }
            var i = 0, j = 0
            while i < a.count || j < b.count {
                if i < a.count, removed.contains(i) { add("- " + a[i], Theme.danger); i += 1 } else if j < b.count, inserted.contains(j) { add("+ " + b[j], UIColor.systemGreen); j += 1 } else if j < b.count { add("  " + b[j], Theme.dim); i += 1; j += 1 } else { i += 1 }
            }
            diff.attributedText = out; diff.contentOffset = .zero
        }
    }
    private func commit() {
        guard let e = engine else { return }
        let m = message.text.trimmingCharacters(in: .whitespaces)
        guard !m.isEmpty else { desktop.alert("Add a commit message", "Describe what changed."); return }
        guard changes.contains(where: \.staged) else { desktop.alert("Nothing is staged", "Double-click a file to stage it, or choose Stage all."); return }
        guard Self.identity.values.allSatisfy({ !$0.isEmpty }) else { settings(); return }
        work("Commit") { try await e.perform("commit", self.args(["message": m])); self.message.text = ""; self.refresh() }
    }
    private func sync(_ op: String) {
        guard let e = engine else { return }
        if op == "pull", !Self.identity.values.allSatisfy({ !$0.isEmpty }) { settings(); return }
        work(op.capitalized) { try await e.perform(op, self.args()); Files.touch(); self.refresh(); self.desktop.toast(op == "pull" ? "Up to date" : "Pushed") }
    }
    private func branchMenu() {
        guard let e = engine else { return }
        let p = desktop.router.position
        Task {
            let all = (try? await e.run("branches", as: [String].self)) ?? [], now = (try? await e.run("branch", as: String.self)) ?? ""
            desktop.view.showMenu(all.map { b in MenuItem(b, checked: b == now) { [weak self] in self?.work("Switch branch") { try await e.perform("checkout", ["ref": b]); Files.touch(); self?.refresh() } } } + [.divider,
                MenuItem("New branch", "plus") { [weak self] in self?.desktop.prompt("New branch", action: "Create") { n in self?.work("Create branch") { try await e.perform("createBranch", ["ref": n]); self?.refresh() } } },
                MenuItem("Set remote address", "link") { [weak self] in self?.desktop.prompt("Remote address", "The https:// address to push to.", action: "Save") { u in self?.work("Set remote") { try await e.perform("addRemote", ["url": u]) } } }], at: p)
        }
    }
    private func settings() {
        let n = DeskField("Name", text: Self.identity["name"]!), m = DeskField("Email", text: Self.identity["email"]!), t = DeskField("Access token", text: Secrets.string("git-token") ?? "", secure: true)
        let d = DialogView(title: "Git settings", message: "Your name and email are written into each commit. The token is kept in the iOS Keychain.", content: stack(.vertical, [labeled("Name", n), labeled("Email", m), labeled("Access token", t)], spacing: 10), focus: n, buttons: [("Cancel", .plain, {}), ("Save", .filled, {
            UserDefaults.standard.set(n.text, forKey: "gitName"); UserDefaults.standard.set(m.text, forKey: "gitEmail"); Secrets.set("git-token", t.text)
        })]); d.preferredWidth = 460
        desktop.view.showDialog(d)
    }
}
