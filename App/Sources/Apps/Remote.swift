import DeskCore
import DeskRemote
import RoyalVNCKit
import SwiftTerm
import UIKit

/// This device's Ed25519 key, created on first use.
enum SSHIdentity {
    static var key: Data { if let d = Secrets.get("ssh-key") { return d }; let k = SSHKeys.generate(); Secrets.set("ssh-key", k); return k }
    static func copyPublic() { if let s = try? SSHKeys.publicKey(key) { UIPasteboard.general.string = s; Desktop.shared.toast("Public key copied. Add it to ~/.ssh/authorized_keys on the server.") } }
    #if targetEnvironment(macCatalyst)
    static func authorize(at path: String) throws { try (SSHKeys.publicKey(key) + "\n").write(toFile: path, atomically: true, encoding: .utf8) }
    #endif
    static func importKey() {
        FileChooser.show("Choose a private key") { u in attempt("Couldn't import the key") { Secrets.set("ssh-key", try SSHKeys.importOpenSSH(String(contentsOf: u, encoding: .utf8))); Desktop.shared.toast("Key imported") } }
    }
}

enum HostBook {
    static let store = Store<RemoteHost>(key: "hosts")
    static func all(_ k: RemoteHost.Kind) -> [RemoteHost] { store.load().filter { $0.kind == k } }
    static func save(_ h: RemoteHost) { var a = store.load(); if let i = a.firstIndex(where: { $0.id == h.id }) { a[i] = h } else { a.append(h) }; store.save(a) }
    static func remove(_ h: RemoteHost) { store.save(store.load().filter { $0.id != h.id }); Secrets.set("host-\(h.id)", nil as Data?) }

    static func edit(_ h: RemoteHost?, kind first: RemoteHost.Kind, done: @escaping (RemoteHost) -> Void) {
        let ssh = first == .ssh, how = UISegmentedControl(items: ["Windows (RDP)", "Mac or Linux (VNC)"]); how.selectedSegmentIndex = first == .rdp ? 0 : 1
        var kind: RemoteHost.Kind { ssh ? .ssh : how.selectedSegmentIndex == 0 ? .rdp : .vnc }
        let addr = DeskField("host or user@host:port", text: h.map { ($0.username.isEmpty ? "" : $0.username + "@") + ($0.host.contains(":") ? "[\($0.host)]" : $0.host) + ":\($0.port)" } ?? "")
        let pass = DeskField(ssh ? "Leave empty to use the SSH key" : "Password", text: h.flatMap { Secrets.string("host-\($0.id)") } ?? "", secure: true), name = DeskField("Optional", text: h?.name ?? "")
        let d = DialogView(title: ssh ? "SSH connection" : "Remote desktop", message: ssh ? "" : "On Windows, turn on Remote Desktop. On a Mac, turn on Screen Sharing. Sign in with your user name and password for that computer.",
                           content: stack(.vertical, (ssh ? [] : [labeled("Type", how)]) + [labeled("Address", addr), labeled("Password", pass), labeled("Name", name)], spacing: 10), focus: addr, buttons: [("Cancel", .plain, {}), ("Save and connect", .filled, {
            guard var n = RemoteHost.parse(addr.text, kind: kind) else { return }
            if let h { n.id = h.id }; if !name.text.isEmpty { n.name = name.text }; n.auth = ssh && pass.text.isEmpty ? .key : .password
            Secrets.set("host-\(n.id)", pass.text); save(n); done(n)
        })])
        d.validate = { guard let n = RemoteHost.parse(addr.text, kind: kind) else { return "Enter an address such as me@192.168.1.20." }; return kind != .vnc && n.username.isEmpty ? "Include your user name, such as me@\(n.host)." : nil }
        d.preferredWidth = 480; Desktop.shared.view.showDialog(d)
    }

    /// Connects over SSH, asking about unknown servers and refusing changed ones by default.
    static func connect(_ h: RemoteHost) async throws -> SSHSession {
        let cred: SSHCredential = h.auth == .key ? .ed25519(SSHIdentity.key) : .password(Secrets.string("host-\(h.id)") ?? "")
        let id = "\(h.host):\(h.port)"
        return try await SSHSession.connect(host: h.host, port: h.port, username: h.username, credential: cred) { key in await verify(id, value: key.openSSH, fingerprint: key.fingerprint) }
    }
    static func verify(_ id: String, value: String, fingerprint: String) async -> Bool {
        var known = UserDefaults.standard.dictionary(forKey: "knownHosts") as? [String: String] ?? [:]
        if known[id] == value { return true }
        let changed = known[id] != nil
        let ok = await withCheckedContinuation { c in
            Desktop.shared.view.showDialog(DialogView(title: changed ? "This server's identity has changed" : "Connect to \(id.hasPrefix("rdp:") ? String(id.dropFirst(4)) : id)?",
                message: (changed ? "Someone could be intercepting the connection, or the server was reinstalled. Only continue if you know why it changed.\n\n" : "This is the first connection to this server. Check that its fingerprint matches.\n\n") + fingerprint,
                buttons: [("Cancel", .plain, { c.resume(returning: false) }), (changed ? "Trust new identity" : "Connect", changed ? .danger : .filled, { c.resume(returning: true) })]))
        }
        if ok { known[id] = value; UserDefaults.standard.set(known, forKey: "knownHosts") }
        return ok
    }
}

/// Saved-connection list shown before connecting.
final class HostPicker: UIView {
    let list: ListView
    private let kind: RemoteHost.Kind, pick: (RemoteHost) -> Void
    init(_ kind: RemoteHost.Kind, _ pick: @escaping (RemoteHost) -> Void) {
        self.kind = kind; self.pick = pick
        list = ListView(empty: kind == .ssh ? "Add a computer to open a shell on it. Any machine running an SSH server works." : "Add a computer to see and control its screen.", rowHeight: 48)
        super.init(frame: .zero)
        backgroundColor = Theme.window
        let head = stack(.horizontal, [label("Computers", size: 17, weight: .semibold), spacer(), DeskButton("Add computer", symbol: "plus", kind: .filled) { [weak self] in self?.edit(nil) }], align: .center, insets: .init(top: 14, left: 18, bottom: 6, right: 14))
        pin(stack(.vertical, [head, list]))
        list.onOpen = { [weak self] r in if let h = self?.host(r.id) { pick(h) } }
        list.onMenu = { [weak self] r in
            guard let self, let h = r.flatMap({ self.host($0.id) }) else { return [] }
            return [MenuItem("Connect", "play") { pick(h) }, MenuItem("Edit", "pencil") { self.edit(h) }, MenuItem("Remove", "trash", destructive: true) { HostBook.remove(h); self.reload() }]
        }
        reload()
    }
    required init?(coder: NSCoder) { fatalError() }
    private var hosts: [RemoteHost] { kind == .ssh ? HostBook.all(.ssh) : HostBook.all(.rdp) + HostBook.all(.vnc) }
    private func host(_ id: String) -> RemoteHost? { hosts.first { $0.id.uuidString == id } }
    private func edit(_ h: RemoteHost?) { HostBook.edit(h, kind: h?.kind ?? kind) { [weak self] n in self?.reload(); self?.pick(n) } }
    func reload() { list.rows = hosts.map { ListRow(id: $0.id.uuidString, title: $0.name, symbol: kind == .ssh ? "terminal" : "display", detail: "\($0.kind == .rdp ? "RDP, " : $0.kind == .vnc ? "VNC, " : "")\($0.username.isEmpty ? "" : $0.username + "@")\($0.host):\($0.port)", tint: Theme.accent) } }
}

// MARK: Terminal

final class TermSurface: UIView, PointerTarget, ScrollTarget, KeyTarget, TerminalViewDelegate {
    let term: TerminalView
    var onSend: (([UInt8]) -> Void)?, onResize: ((Int, Int) -> Void)?, onTitle: ((String) -> Void)?
    override init(frame: CGRect) {
        term = TerminalView(frame: CGRect(x: 0, y: 0, width: 600, height: 400), font: Theme.mono)
        super.init(frame: frame)
        backgroundColor = Theme.hex(0x14161A); term.nativeBackgroundColor = Theme.hex(0x14161A); term.nativeForegroundColor = Theme.hex(0xE6E8EC)
        term.terminalDelegate = self; term.inputAccessoryView = nil; term.contentInsetAdjustmentBehavior = .never; term.caretViewTracksFocus = false
        pin(term, .init(top: 6, left: 8, bottom: 6, right: 4))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: CGPoint, with e: UIEvent?) -> UIView? { !isHidden && bounds.contains(p) ? self : nil }
    func cursor(at p: CGPoint) -> CursorStyle? { .text }

    private var from: (Int, Int)?
    private func cell(_ e: PointerEvent) -> (Int, Int) {
        let p = Desktop.shared.view.convert(e.location, to: term), d = term.terminalDimensions
        let w = max(term.bounds.width / CGFloat(max(d.cols, 1)), 1), h = max(term.bounds.height / CGFloat(max(d.rows, 1)), 1)
        return (min(max(Int((p.x - term.bounds.minX) / w), 0), d.cols - 1), min(max(Int((p.y - term.bounds.minY) / h), 0), d.rows - 1))
    }
    private(set) var selected = ""
    private let shade = CAShapeLayer()
    func pointer(_ e: PointerEvent) -> Bool {
        switch e.phase {
        case .down:
            clearSelection()
            if e.button == .right {
                let s = selected
                Desktop.shared.view.showMenu([MenuItem("Copy", "doc.on.doc", enabled: !s.isEmpty) { UIPasteboard.general.string = s }, MenuItem("Copy screen", "rectangle.on.rectangle") { [weak self] in UIPasteboard.general.string = self?.screenText }, MenuItem("Paste", "doc.on.clipboard") { [weak self] in self?.paste() }], at: e.location)
            } else { from = cell(e) }
        case .drag: if let f = from { select(f, cell(e)) }
        case .up: from = nil; if !selected.isEmpty { UIPasteboard.general.string = selected; Desktop.shared.toast("Copied", symbol: "doc.on.doc") }
        default: break
        }
        return true
    }
    private var rows: [String] { term.visibleRowsText(0..<term.terminalDimensions.rows) }
    var screenText: String { rows.map { $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }.joined(separator: "\n") }
    private func clearSelection() { shade.removeFromSuperlayer(); if from == nil { return }; selected = "" }
    private func select(_ a: (Int, Int), _ b: (Int, Int)) {
        let (s, t) = (a.1, a.0) <= (b.1, b.0) ? (a, b) : (b, a), text = rows, d = term.terminalDimensions
        let w = term.bounds.width / CGFloat(d.cols), h = term.bounds.height / CGFloat(d.rows), path = UIBezierPath(); var out: [String] = []
        for r in s.1...t.1 where r < text.count {
            let x0 = r == s.1 ? s.0 : 0, x1 = r == t.1 ? t.0 : d.cols - 1, c = Array(text[r])
            out.append(x0 < c.count ? String(c[x0...min(x1, c.count - 1)]).replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) : "")
            path.append(UIBezierPath(rect: CGRect(x: term.frame.minX + CGFloat(x0) * w, y: term.frame.minY + CGFloat(r) * h, width: CGFloat(x1 - x0 + 1) * w, height: h)))
        }
        selected = out.joined(separator: "\n"); shade.path = path.cgPath; shade.fillColor = Theme.accent.withAlphaComponent(0.35).cgColor
        if shade.superlayer == nil { layer.addSublayer(shade) }
    }
    private var carry: CGFloat = 0
    func scroll(dx: CGFloat, dy: CGFloat) -> Bool {
        carry += dy / 16; let n = Int(carry); carry -= CGFloat(n)
        if n > 0 { term.scrollDown(lines: n) } else if n < 0 { term.scrollUp(lines: -n) }
        return true
    }
    func key(_ k: KeyPress) -> Bool {
        if k.modifiers.contains(.command) {
            if k.code == .letter("c") { if !selected.isEmpty { UIPasteboard.general.string = selected }; return true }
            if k.code == .letter("v") { paste(); return true }
            return false
        }
        guard let b = TerminalKeys.encode(k, applicationCursor: term.terminalInputStateSnapshot()?.applicationCursor ?? false) else { return false }
        onSend?(b); return true
    }
    func insert(_ s: String) { onSend?(Array(s.utf8)) }
    func paste() {
        guard let s = UIPasteboard.general.string else { return }
        let t = s.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r").replacingOccurrences(of: "\u{1B}", with: "")
        onSend?(Array((term.terminalInputStateSnapshot()?.bracketedPasteMode == true ? "\u{1B}[200~\(t)\u{1B}[201~" : t).utf8))
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) { onResize?(newCols, newRows) }
    func setTerminalTitle(source: TerminalView, title: String) { onTitle?(title) }
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func send(source: TerminalView, data: ArraySlice<UInt8>) { onSend?(Array(data)) }
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) { if link.hasPrefix("http") { Desktop.shared.launch("browser", argument: link) } }
    func bell(source: TerminalView) {}
    func clipboardCopy(source: TerminalView, content: Data) { if let s = String(data: content, encoding: .utf8) { UIPasteboard.general.string = s } }
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

final class TerminalApp: DeskApp {
    private let surface = TermSurface(), status = label("", size: 13, color: Theme.dim)
    private var picker: HostPicker!, session: SSHSession?, shell: SSHShell?, host: RemoteHost?, forwards: [(String, SSHForward)] = [], screen: UIView!
    override init(frame: CGRect) {
        super.init(frame: frame)
        let bar = toolbar([status, spacer(), DeskButton("Port forwarding", symbol: "arrow.left.arrow.right") { [weak self] in self?.forwardMenu() }, DeskButton("Reconnect", symbol: "arrow.clockwise") { [weak self] in if let h = self?.host { self?.connect(h) } }, DeskButton("Computers", symbol: "list.bullet") { [weak self] in self?.showPicker() }])
        screen = stack(.vertical, [bar, surface], spacing: 0); pin(screen)
        picker = HostPicker(.ssh) { [weak self] h in self?.connect(h) }; pin(picker)
        surface.onSend = { [weak self] b in self?.shell?.write(b) }
        surface.onResize = { [weak self] c, r in self?.shell?.resize(columns: c, rows: r) }
        surface.onTitle = { [weak self] t in if !t.isEmpty { self?.setTitle(t) } }
        keyTarget = picker.list
    }
    required init?(coder: NSCoder) { fatalError() }
    override func opened(_ a: String?) { if let a, let h = HostBook.all(.ssh).first(where: { $0.id.uuidString == a }) { connect(h) } }
    override func closed() { forwards.forEach { $0.1.close() }; shell?.close(); session?.close() }
    override func willClose(_ p: @escaping () -> Void) { shell == nil ? p() : desktop.confirm("Close this terminal?", "Programs running in it may stop.", action: "Close", p) }
    private func showPicker() { picker.reload(); picker.isHidden = false; focus(picker.list) }
    private func connect(_ h: RemoteHost) {
        forwards.forEach { $0.1.close() }; forwards = []; shell?.close(); session?.close(); shell = nil; host = h
        picker.isHidden = true; focus(surface); setTitle(h.name); setArgument(h.id.uuidString); status.text = "Connecting to \(h.host)"
        Task {
            do {
                let s = try await HostBook.connect(h); layoutIfNeeded()
                let d = surface.term.terminalDimensions
                let sh = try await s.shell(columns: d.cols, rows: d.rows, onData: { b in Task { @MainActor [weak self] in self?.surface.term.feed(byteArray: b[...]) } },
                                           onClose: { Task { @MainActor [weak self] in guard let self, self.session === s else { return }; self.shell = nil; self.status.text = "Disconnected"; self.surface.term.feed(text: "\r\n[Connection closed]\r\n") } })
                guard host?.id == h.id else { s.close(); return }
                session = s; shell = sh; status.text = "Connected to \(h.host)"
            } catch { status.text = "Not connected"; showPicker(); if error as? SSHFailure != .hostKeyRejected { desktop.alert("Couldn't connect to \(h.name)", error.localizedDescription) } }
        }
    }
    private func forwardMenu() {
        desktop.view.showMenu(forwards.enumerated().map { i, f in MenuItem("Stop \(f.0)", "xmark") { [weak self] in f.1.close(); self?.forwards.remove(at: i) } } + [MenuItem("Forward a port", "plus", enabled: session != nil) { [weak self] in self?.addForward() }], at: desktop.router.position)
    }
    private func addForward() {
        desktop.prompt("Forward a port", "Opens a server running on the remote computer in your browser here. Enter its port.", value: "3000", action: "Forward") { [weak self] s in
            guard let self, let p = Int(s), (1...65535).contains(p), let ses = self.session else { return }
            attempt("Couldn't forward the port") {
                let f: SSHForward
                do { f = try await ses.forward(localPort: p > 1023 ? p : 0, to: "127.0.0.1", port: p) } catch { f = try await ses.forward(localPort: 0, to: "127.0.0.1", port: p) }
                self.forwards.append(("\(p) at localhost:\(f.port)", f)); self.desktop.launch("browser", argument: "http://localhost:\(f.port)")
            }
        }
    }
}

// MARK: Remote files

final class SFTPApp: DeskApp {
    private let list = ListView(empty: "This folder is empty"), path = DeskField("Path"), status = label("", size: 12, color: Theme.dim)
    private var picker: HostPicker!, session: SSHSession?, ftp: SFTPClient?, dir = "/", entries: [SFTPEntry] = []
    override init(frame: CGRect) {
        super.init(frame: frame)
        let bar = toolbar([DeskButton(symbol: "arrow.up", help: "Up one folder") { [weak self] in self?.up() }, path, DeskButton("Upload", symbol: "arrow.up.doc") { [weak self] in FileChooser.show("Upload a file") { self?.upload($0) } }, DeskButton(symbol: "folder.badge.plus", help: "New folder") { [weak self] in self?.newFolder() }, DeskButton("Computers", symbol: "list.bullet") { [weak self] in self?.showPicker() }])
        pin(stack(.vertical, [bar, list, stack(.horizontal, [status], insets: .init(top: 4, left: 12, bottom: 5, right: 12))], spacing: 0))
        picker = HostPicker(.ssh) { [weak self] h in self?.connect(h) }; pin(picker); keyTarget = picker.list
        path.onSubmit = { [weak self] p in self?.go(p) }
        list.onOpen = { [weak self] r in self?.open(r.id) }
        list.onMenu = { [weak self] _ in self?.menu() ?? [] }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func closed() { ftp?.close(); session?.close() }
    private func showPicker() { picker.reload(); picker.isHidden = false; focus(picker.list) }
    private func full(_ n: String) -> String { dir == "/" ? "/" + n : dir + "/" + n }
    private func connect(_ h: RemoteHost) {
        picker.isHidden = true; status.text = "Connecting to \(h.host)"; ftp?.close(); session?.close()
        Task {
            do { let s = try await HostBook.connect(h), f = try await s.sftp(); session = s; ftp = f; setTitle(h.name); go(try await f.realPath(".")) } catch { showPicker(); if error as? SSHFailure != .hostKeyRejected { desktop.alert("Couldn't connect to \(h.name)", error.localizedDescription) } }
        }
    }
    private func go(_ p: String) {
        guard let ftp else { return }
        attempt("Couldn't open the folder") {
            let real = try await ftp.realPath(p), e = try await ftp.list(real); self.dir = real; self.path.text = real
            self.entries = e.sorted { $0.isDirectory != $1.isDirectory ? $0.isDirectory : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            let f = DateFormatter(); f.dateStyle = .medium
            self.list.rows = self.entries.map { ListRow(id: $0.name, title: $0.name, symbol: $0.isDirectory ? "folder.fill" : $0.isLink ? "arrow.turn.up.right" : "doc", detail: $0.isDirectory ? "" : ByteCountFormatter.string(fromByteCount: Int64(clamping: $0.size), countStyle: .file), trailing: $0.modified.map(f.string) ?? "", tint: $0.isDirectory ? Theme.accent : Theme.dim) }
            self.status.text = "\(e.count) items"; self.focus(self.list)
        }
    }
    private func up() { go((dir as NSString).deletingLastPathComponent) }
    private func open(_ n: String) { guard let e = entries.first(where: { $0.name == n }) else { return }; e.isDirectory || e.isLink ? go(full(n)) : download([n], open: true) }
    private func progress(_ verb: String, _ name: String) -> @Sendable (UInt64) -> Void { { n in Task { @MainActor [weak self] in self?.status.text = "\(verb) \(name), \(ByteCountFormatter.string(fromByteCount: Int64(clamping: n), countStyle: .file))" } } }
    private func download(_ names: [String], open: Bool = false) {
        guard let ftp else { return }
        attempt("Download failed") {
            var last: URL?
            for n in names {
                // The server chooses these names, so never let one point outside Downloads.
                guard FileNames.isValid(n) else { continue }
                let to = Files.free(n, in: Files.downloads); try await ftp.download(self.full(n), to: to, progress: self.progress("Downloading", n)); last = to
            }
            Files.touch(); self.status.text = "Saved to Downloads"; if open, let last { self.desktop.open(last) }
        }
    }
    private func upload(_ u: URL) {
        guard let ftp else { return }
        let go = { attempt("Upload failed") { try await ftp.upload(u, to: self.full(u.lastPathComponent), progress: self.progress("Uploading", u.lastPathComponent)); self.go(self.dir) } }
        entries.contains { $0.name == u.lastPathComponent } ? desktop.confirm("Replace “\(u.lastPathComponent)” on the server?", "The existing file will be overwritten.", action: "Replace", destructive: true, go) : go()
    }
    private func newFolder() { guard let ftp else { return }; desktop.prompt("New folder", action: "Create") { n in guard FileNames.isValid(n) else { return }; attempt("Couldn't create the folder") { try await ftp.makeDirectory(self.full(n)); self.go(self.dir) } } }
    private func menu() -> [MenuItem] {
        guard let ftp else { return [] }
        let e = entries.filter { x in list.selected.contains { $0.id == x.name } }; guard let f = e.first else { return [MenuItem("Reload", "arrow.clockwise") { [weak self] in self.map { $0.go($0.dir) } }] }
        return [MenuItem("Download", "arrow.down.doc", enabled: e.contains { !$0.isDirectory }) { [weak self] in self?.download(e.filter { !$0.isDirectory }.map(\.name)) },
                MenuItem("Rename", "character.cursor.ibeam") { [weak self] in self?.desktop.prompt("Rename", value: f.name, action: "Rename") { n in guard let self, FileNames.isValid(n) else { return }; attempt("Couldn't rename") { try await ftp.rename(self.full(f.name), to: self.full(n)); self.go(self.dir) } } },
                MenuItem("Delete", "trash", destructive: true) { [weak self] in self?.desktop.confirm("Delete \(e.count == 1 ? "“\(f.name)”" : "\(e.count) items") from the server?", "This can't be undone. Folders must be empty.", action: "Delete", destructive: true) { guard let self else { return }; attempt("Couldn't delete") { for x in e { x.isDirectory ? try await ftp.removeDirectory(self.full(x.name)) : try await ftp.removeFile(self.full(x.name)) }; self.go(self.dir) } } }]
    }
}

// MARK: Remote desktop

final class VNCSurface: UIView, PointerTarget, ScrollTarget, KeyTarget {
    weak var connection: VNCConnection?
    var remoteSize = CGSize.zero, isMac = false
    override init(frame: CGRect) { super.init(frame: frame); backgroundColor = .black; layer.contentsGravity = .resizeAspect }
    required init?(coder: NSCoder) { fatalError() }
    private func remote(_ p: CGPoint) -> (UInt16, UInt16)? {
        guard remoteSize.width > 0, bounds.width > 0 else { return nil }
        let q = Desktop.shared.view.convert(p, to: self), s = min(bounds.width / remoteSize.width, bounds.height / remoteSize.height)
        let x = (q.x - (bounds.width - remoteSize.width * s) / 2) / s, y = (q.y - (bounds.height - remoteSize.height * s) / 2) / s
        return (UInt16(min(max(x, 0), remoteSize.width - 1)), UInt16(min(max(y, 0), remoteSize.height - 1)))
    }
    func pointer(_ e: PointerEvent) -> Bool {
        guard let c = connection, let (x, y) = remote(e.location) else { return true }
        let b: VNCMouseButton = e.button == .left ? .left : e.button == .right ? .right : .middle
        switch e.phase {
        case .down: c.mouseButtonDown(b, x: x, y: y)
        case .up: c.mouseButtonUp(b, x: x, y: y)
        case .move, .drag: c.mouseMove(x: x, y: y)
        default: break
        }
        return true
    }
    private var carry = CGSize.zero
    func scroll(dx: CGFloat, dy: CGFloat) -> Bool {
        guard let c = connection, let (x, y) = remote(Desktop.shared.router.position) else { return true }
        carry.height += dy / 24; let n = Int(carry.height); carry.height -= CGFloat(n)
        if n != 0 { c.mouseWheel(n > 0 ? .down : .up, x: x, y: y, steps: UInt32(min(abs(n), 10))) }
        return true
    }
    private static let special: [KeyCode: VNCKeyCode] = {
        var m: [KeyCode: VNCKeyCode] = [.enter: .return, .escape: .escape, .backspace: .delete, .tab: .tab, .delete: .forwardDelete]
        // X11 key symbols for navigation and function keys.
        for (k, v) in [(KeyCode.home, 0xFF50), (.left, 0xFF51), (.up, 0xFF52), (.right, 0xFF53), (.down, 0xFF54), (.pageUp, 0xFF55), (.pageDown, 0xFF56), (.end, 0xFF57), (.insert, 0xFF63)] as [(KeyCode, UInt32)] { m[k] = VNCKeyCode(v) }
        for n in 1...12 { m[.function(n)] = VNCKeyCode(UInt32(0xFFBD + n)) }
        return m
    }()
    private func symbol(_ s: String) -> VNCKeyCode? { s.unicodeScalars.first.map { VNCKeyCode($0.value < 0x100 ? $0.value : 0x0100_0000 | $0.value) } }
    func key(_ k: KeyPress) -> Bool {
        guard let c = connection else { return false }
        guard let code = Self.special[k.code] ?? symbol(k.characters) else { return true }
        // Shift is already part of a printed character; send it only with keys that have none.
        let table: [(KeyModifiers, VNCKeyCode)] = [(.control, .control), (.option, isMac ? .optionForARD : .option), (.command, isMac ? .commandForARD : .command)] + (Self.special[k.code] != nil ? [(.shift, .shift)] : [])
        let mods = table.filter { k.modifiers.contains($0.0) && !($0.0 == .option && k.text != nil) }.map(\.1)
        mods.forEach(c.keyDown); c.keyDown(code); c.keyUp(code); mods.reversed().forEach(c.keyUp)
        return true
    }
    func insert(_ s: String) { for ch in s { if let k = symbol(ch == "\n" ? "\r" : String(ch)) { connection?.keyDown(ch == "\n" ? .return : k); connection?.keyUp(ch == "\n" ? .return : k) } } }
}

final class VNCApp: DeskApp {
    private let surface = VNCSurface(), status = label("", size: 13, color: Theme.dim)
    private var picker: HostPicker!, connection: VNCConnection?, bridge: Bridge?, rdp: RDPSurface?
    override init(frame: CGRect) {
        super.init(frame: frame)
        let bar = toolbar([status, spacer(), DeskButton("Paste text", symbol: "doc.on.clipboard") { [weak self] in if let s = UIPasteboard.general.string { let t = String(s.prefix(5000)); if let r = self?.rdp { r.insert(t) } else { self?.surface.insert(t) } } }, DeskButton("Computers", symbol: "list.bullet") { [weak self] in self?.disconnect(); self?.showPicker() }])
        pin(stack(.vertical, [bar, surface], spacing: 0))
        picker = HostPicker(.rdp) { [weak self] h in self?.connect(h) }; pin(picker); keyTarget = picker.list
    }
    required init?(coder: NSCoder) { fatalError() }
    override func closed() { disconnect() }
    private func disconnect() { bridge?.owner = nil; connection?.disconnect(); connection = nil; surface.connection = nil; rdp?.close(); rdp?.removeFromSuperview(); rdp = nil }
    private func showPicker() { picker.reload(); picker.isHidden = false; focus(picker.list) }
    private func connect(_ h: RemoteHost) {
        disconnect(); picker.isHidden = true; status.text = "Connecting to \(h.host)"; setTitle(h.name); focus(surface)
        if h.kind == .rdp {
            let r = RDPSurface(h, password: Secrets.string("host-\(h.id)") ?? ""); rdp = r; surface.pin(r); focus(r)
            r.onState = { [weak self] on, why in
                guard let self else { return }
                if on { self.status.text = "Connected"; return }
                self.disconnect(); self.status.text = "Disconnected"; self.showPicker()
                if let why, !why.isEmpty { self.desktop.alert("Remote desktop disconnected", why) }
            }
            return
        }
        let c = VNCConnection(settings: .init(isDebugLoggingEnabled: false, hostname: h.host, port: UInt16(h.port), isShared: true, isScalingEnabled: true, useDisplayLink: false, inputMode: .forwardKeyboardShortcutsIfNotInUseLocally, isClipboardRedirectionEnabled: false, colorDepth: .depth24Bit, frameEncodings: VNCFrameEncodingType.defaultFrameEncodings))
        let b = Bridge(user: h.username, password: Secrets.string("host-\(h.id)") ?? ""); b.owner = self; c.delegate = b; bridge = b; connection = c; surface.connection = c; surface.layer.contents = nil
        c.connect()
    }
    fileprivate func state(_ s: VNCConnection.Status, _ error: String?) {
        if s == .connected { status.text = "Connected" }
        if s == .disconnected { status.text = "Disconnected"; surface.connection = nil; connection = nil; showPicker(); if let error { desktop.alert("Remote desktop disconnected", error) } }
    }
    fileprivate func frame(_ i: CGImage?, _ size: CGSize) { surface.remoteSize = size; CATransaction.begin(); CATransaction.setDisableActions(true); surface.layer.contents = i; CATransaction.commit() }
    fileprivate func auth(mac: Bool) { surface.isMac = mac }

    /// Library callbacks arrive on background queues.
    nonisolated final class Bridge: NSObject, VNCConnectionDelegate, @unchecked Sendable {
        @MainActor weak var owner: VNCApp?
        private let user: String, password: String, lock = NSLock(); private var pending = false
        init(user: String, password: String) { self.user = user; self.password = password }
        func connection(_ c: VNCConnection, stateDidChange s: VNCConnection.ConnectionState) { let st = s.status, e = s.error?.localizedDescription; Task { @MainActor in self.owner?.state(st, e) } }
        func connection(_ c: VNCConnection, credentialFor t: VNCAuthenticationType, completion: @escaping (VNCCredential?) -> Void) {
            let mac = t == .appleRemoteDesktop
            Task { @MainActor in self.owner?.auth(mac: mac) }
            completion(t.requiresUsername ? VNCUsernamePasswordCredential(username: user, password: password) : VNCPasswordCredential(password: password))
        }
        func connection(_ c: VNCConnection, didCreateFramebuffer f: VNCFramebuffer) { push(f) }
        func connection(_ c: VNCConnection, didResizeFramebuffer f: VNCFramebuffer) { push(f) }
        func connection(_ c: VNCConnection, didUpdateFramebuffer f: VNCFramebuffer, x: UInt16, y: UInt16, width: UInt16, height: UInt16) { push(f) }
        func connection(_ c: VNCConnection, didUpdateCursor cursor: VNCCursor) {}
        /// Coalesces updates to about 30 per second.
        private func push(_ f: VNCFramebuffer) {
            if lock.withLock({ let p = pending; pending = true; return p }) { return }
            let box = Frame(f)
            DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.03) {
                self.lock.withLock { self.pending = false }
                let img = box.f.cgImage, size = box.f.cgSize
                Task { @MainActor in self.owner?.frame(img, size) }
            }
        }
        private struct Frame: @unchecked Sendable { let f: VNCFramebuffer; init(_ f: VNCFramebuffer) { self.f = f } }
    }
}
