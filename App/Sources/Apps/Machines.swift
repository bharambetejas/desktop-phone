import DeskCore
import UIKit
import WebKit

final class VMSurface: ToolSurface, KeyTarget {
    var running = false
    private var buttons = [false, false, false], down: Set<Int> = []
    func cursor(at p: CGPoint) -> CursorStyle? { running ? .hidden : .arrow }
    override func pointer(_ e: PointerEvent) -> Bool {
        switch e.phase {
        case .move, .drag: page.call("mouse", e.delta.width, e.delta.height)
        case .down, .up: buttons[e.button.rawValue] = e.phase == .down; page.call("buttons", buttons[0], buttons[1], buttons[2])
        default: break
        }
        return true
    }
    override func scroll(dx: CGFloat, dy: CGFloat) -> Bool { page.call("wheel", dy > 0 ? 1 : -1); return true }
    private static let mods: [(KeyModifiers, Int)] = [(.shift, 0xE1), (.control, 0xE0), (.option, 0xE2), (.command, 0xE3)]
    func key(_ k: KeyPress) -> Bool {
        guard let make = k.code.ps2Make else { return true }
        // Bare modifier presses are folded into the key that follows.
        if k.code.rawValue >= 0xE0 { return true }
        let mods = Self.mods.filter { k.modifiers.contains($0.0) }.map { KeyCode(rawValue: $0.1) }
        page.call("scancodes", (mods.flatMap { $0.ps2Make! } + make).map(Int.init))
        // Release straight away: the guest repeats on its own, and a lost key-up would stick.
        page.call("scancodes", (k.code.ps2Break! + mods.reversed().flatMap { $0.ps2Break! }).map(Int.init))
        return true
    }
    func insert(_ s: String) { for c in s { if let k = KeyCode.forCharacter(c) { _ = key(KeyPress(k.code, String(c), k.shift ? .shift : [])) } } }
}

final class VMApp: DeskApp, WKScriptMessageHandlerWithReply {
    private static let store = Store<VMConfig>(key: "machines")
    private let list = ListView(empty: "Create a machine from an ISO or disk image to get started.", rowHeight: 50), status = label("", size: 13, color: Theme.dim), holder = UIView()
    private var surface: VMSurface?, config: VMConfig?, home: UIView!, screen: UIView!, paused = false, stateFile: FileHandle?
    /// Free systems small enough for the emulator, from their official sites.
    private static let catalog: [(String, String, String, String)] = [
        ("Tiny Core Linux", "Linux desktop, about 25 MB", "https://distro.ibiblio.org/tinycorelinux/16.x/x86/release/TinyCore-current.iso", "TinyCore.iso"),
        ("Alpine Linux (32-bit)", "Command line with packages, about 60 MB", "https://dl-cdn.alpinelinux.org/alpine/v3.21/releases/x86/alpine-virt-3.21.3-x86.iso", "alpine-virt-x86.iso"),
    ]

    override init(frame: CGRect) {
        super.init(frame: frame)
        let head = stack(.horizontal, [label("Virtual machines", size: 17, weight: .semibold), spacer(), DeskButton("Get a system", symbol: "arrow.down.circle") { [weak self] in self?.showCatalog() }, DeskButton("New machine", symbol: "plus", kind: .filled) { [weak self] in self?.edit(nil) }], align: .center, insets: .init(top: 14, left: 18, bottom: 4, right: 14))
        let note = stack(.horizontal, [label("Emulates a 32-bit PC in software. Light Linux, DOS and Windows 9x-era systems work best. For anything heavier, use Remote Desktop or Terminal.", size: 13, color: Theme.dim, lines: 0)], insets: .init(top: 0, left: 18, bottom: 4, right: 18))
        home = stack(.vertical, [head, note, list]); pin(home)
        let bar = toolbar([status, spacer(), DeskButton("Pause", symbol: "pause") { [weak self] in self?.pause() }, DeskButton("Reset", symbol: "arrow.clockwise") { [weak self] in self?.surface?.page.call("reset") }, DeskButton("Keys", symbol: "keyboard") { [weak self] in self?.keysMenu() },
                           DeskButton("Save state", symbol: "square.and.arrow.down") { [weak self] in self?.saveState() }, DeskButton("Turn off", symbol: "power") { [weak self] in self?.confirmOff() }])
        holder.backgroundColor = .black; screen = stack(.vertical, [bar, holder], spacing: 0); screen.isHidden = true; pin(screen)
        list.onOpen = { [weak self] r in if let c = self?.machine(r.id) { self?.start(c, resume: true) } }
        list.onMenu = { [weak self] r in
            guard let self, let c = r.flatMap({ self.machine($0.id) }) else { return [] }
            let saved = Files.fm.fileExists(atPath: self.state(c).path)
            return [MenuItem(saved ? "Resume" : "Start", "play") { self.start(c, resume: true) }, MenuItem("Start fresh", "power", enabled: saved) { self.start(c, resume: false) }, MenuItem("Edit", "pencil") { self.edit(c) }, .divider,
                    MenuItem("Delete", "trash", destructive: true) { self.desktop.confirm("Delete “\(c.name)”?", "Its settings and saved state are removed. Disk images stay in Files.", action: "Delete", destructive: true) { try? Files.fm.removeItem(at: self.state(c)); Self.store.save(Self.store.load().filter { $0.id != c.id }); self.reload() } }]
        }
        keyTarget = list; reload()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func opened(_ a: String?) { if let a { edit(nil, image: Files.url(a)) } }
    override func closed() { surface?.page.call("shutdown"); surface = nil }
    override func willClose(_ p: @escaping () -> Void) { surface == nil ? p() : desktop.confirm("Turn off “\(config?.name ?? "")”?", "Anything not saved with Save state is lost, including changes to its hard disk.", action: "Turn off", destructive: true, p) }

    private func machine(_ id: String) -> VMConfig? { Self.store.load().first { $0.id.uuidString == id } }
    private func state(_ c: VMConfig) -> URL {
        let d = Files.library.appendingPathComponent("States"); try? Files.fm.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent(c.id.uuidString)
    }
    private func reload() { list.rows = Self.store.load().map { c in ListRow(id: c.id.uuidString, title: c.name, symbol: "desktopcomputer", detail: "\(c.memoryMB) MB memory, \([c.cdrom, c.hardDisk, c.floppy].compactMap { $0 }.joined(separator: ", "))", trailing: Files.fm.fileExists(atPath: state(c).path) ? "Saved" : "", tint: Theme.accent) } }

    private func edit(_ old: VMConfig?, image: URL? = nil) {
        var c = old ?? VMConfig(name: image?.deletingPathExtension().lastPathComponent ?? "New machine")
        if let image {
            let n = Files.relative(image)
            if image.pathExtension.lowercased() == "iso" { c.cdrom = n } else if Files.size(image) <= 2_949_120 { c.floppy = n } else { c.hardDisk = n }
        }
        let name = DeskField("Name", text: c.name), mem = UISegmentedControl(items: VMConfig.memoryChoices.map { "\($0) MB" }), relay = DeskField("wss://relay.example.com/", text: c.relayURL), net = UISegmentedControl(items: ["Off", "Web only", "Relay"])
        mem.selectedSegmentIndex = VMConfig.memoryChoices.firstIndex(of: c.memoryMB) ?? 2; net.selectedSegmentIndex = VMConfig.Network.allCases.firstIndex(of: c.network) ?? 0
        let boot = UISwitch(); boot.isOn = c.bootFromCD
        func disk(_ title: String, _ path: WritableKeyPath<VMConfig, String?>) -> UIView {
            let l = label(c[keyPath: path] ?? "None", size: 13); l.lineBreakMode = .byTruncatingMiddle
            // The chooser is itself a dialog and stacks on top of this one.
            return labeled(title, stack(.horizontal, [l, spacer(), DeskButton("Choose") { FileChooser.show(title, kinds: ["opticaldisc"], start: Files.home) { u in c[keyPath: path] = Files.relative(u); l.text = u.lastPathComponent } }, DeskButton(symbol: "xmark", help: "Remove \(title)") { c[keyPath: path] = nil; l.text = "None" }], align: .center))
        }
        func collect() -> VMConfig {
            c.name = name.text; c.memoryMB = VMConfig.memoryChoices[max(mem.selectedSegmentIndex, 0)]; c.network = VMConfig.Network.allCases[max(net.selectedSegmentIndex, 0)]; c.relayURL = relay.text; c.bootFromCD = boot.isOn; return c
        }
        let d = DialogView(title: old == nil ? "New machine" : "Edit machine", message: "", content: stack(.vertical, [labeled("Name", name), labeled("Memory", mem), disk("CD image", \.cdrom), disk("Hard disk", \.hardDisk), disk("Floppy", \.floppy), labeled("Start from CD", stack(.horizontal, [boot, spacer()])), labeled("Network", net), labeled("Relay address", relay)], spacing: 10), focus: name, buttons: [("Cancel", .plain, {}), ("Save", .filled, {
            var all = Self.store.load(); let n = collect(); if let i = all.firstIndex(where: { $0.id == n.id }) { all[i] = n } else { all.append(n) }; Self.store.save(all); self.reload()
        })])
        d.preferredWidth = 540; d.validate = { collect().problem }; desktop.view.showDialog(d)
    }

    private func showCatalog() {
        desktop.view.showMenu(Self.catalog.map { x in MenuItem("\(x.0): \(x.1)", "arrow.down.circle") { [weak self] in self?.download(x) } } + [MenuItem("Import from iPhone", "iphone") { Files.pick { u in attempt("Couldn't import") { for f in u { try Files.importFile(f, to: Files.machines) }; Desktop.shared.toast("Added to Virtual Machines") } } }], at: desktop.router.position)
    }
    private func download(_ x: (String, String, String, String)) {
        desktop.toast("Downloading \(x.0)", symbol: "arrow.down.circle")
        attempt("Couldn't download \(x.0)") {
            let (f, r) = try await URLSession.shared.download(from: URL(string: x.2)!)
            guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.fileDoesNotExist) }
            let to = Files.free(x.3, in: Files.machines); try Files.fm.moveItem(at: f, to: to); Files.touch(); self.edit(nil, image: to)
        }
    }

    // MARK: Running

    private func start(_ c: VMConfig, resume: Bool) {
        guard surface == nil else { desktop.alert("A machine is already running", "Turn it off first, or open another Virtual Machines window."); return }
        let p = ToolPage("vm.html") { [weak self] w in if let self { w.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "state") } }
        func image(_ n: String?) throws -> Any {
            guard let n else { return NSNull() }
            let u = Files.url(n); guard Files.fm.fileExists(atPath: u.path) else { throw MissingImage(errorDescription: "The disk image “\(n)” is missing. Edit the machine to choose it again.") }
            let k = "\(p.scheme.files.count)-disk"; p.scheme.files[k] = u; return ["url": "desk://app/user/\(k)", "size": Files.size(u)] as [String: Any]
        }
        do {
            var o: [String: Any] = ["memoryMB": c.memoryMB, "videoMB": c.videoMB, "bootOrder": c.bootOrder, "network": c.network.rawValue, "relayURL": c.relayURL, "cdrom": try image(c.cdrom), "hardDisk": try image(c.hardDisk), "floppy": try image(c.floppy)]
            if resume, Files.fm.fileExists(atPath: state(c).path) { p.scheme.files["state"] = state(c); o["state"] = "desk://app/user/state" }
            let s = VMSurface(p); surface = s; config = c; paused = false; holder.pin(s); home.isHidden = true; screen.isHidden = false; focus(s); setTitle(c.name); status.text = "Starting"
            p.onMessage = { [weak self] t, m in
                guard let self else { return }
                switch t {
                case "started": self.surface?.running = true; self.status.text = "Running"
                case "speed": if !self.paused { self.status.text = String(format: "Running, %.0f million instructions a second", m["mips"] as? Double ?? 0) }
                case "error": self.desktop.toast(m["message"] as? String ?? "The machine reported an error", symbol: "exclamationmark.triangle")
                case "crashed": self.off(); self.desktop.alert("The machine stopped", "It ran out of memory. Give it less memory and try again.")
                default: break
                }
            }
            p.call("start", o)
        } catch { desktop.alert("Couldn't start “\(c.name)”", error.localizedDescription) }
    }
    private func pause() { paused.toggle(); surface?.page.call("pause", paused); status.text = paused ? "Paused" : "Running" }
    private func confirmOff() { willClose { [weak self] in self?.off() } }
    private func off() { surface?.page.call("shutdown"); surface?.removeFromSuperview(); surface = nil; screen.isHidden = true; home.isHidden = false; setTitle("Virtual Machines"); focus(list); reload() }
    private func saveState() {
        guard let s = surface else { return }
        status.text = "Saving"; s.page.call("save") { [weak self] r in
            if r is NSNumber { self?.desktop.toast("State saved") } else { self?.desktop.alert("Couldn't save the state", "There may not be enough free space.") }
        }
    }
    func userContentController(_ u: WKUserContentController, didReceive m: WKScriptMessage, replyHandler: @escaping @MainActor (Any?, String?) -> Void) {
        guard let b = m.body as? [String: Any], let s = b["data"] as? String, let d = Data(base64Encoded: s), let c = config else { replyHandler(nil, "bad chunk"); return }
        let tmp = state(c).appendingPathExtension("part")
        do {
            if b["first"] as? Bool == true { guard Files.fm.createFile(atPath: tmp.path, contents: nil) else { throw CocoaError(.fileWriteOutOfSpace) }; stateFile = try FileHandle(forWritingTo: tmp) }
            try stateFile?.write(contentsOf: d)
            if b["last"] as? Bool == true { try stateFile?.close(); stateFile = nil; try? Files.fm.removeItem(at: state(c)); try Files.fm.moveItem(at: tmp, to: state(c)) }
            replyHandler(true, nil)
        } catch { try? Files.fm.removeItem(at: tmp); replyHandler(nil, error.localizedDescription) }
    }
    private func keysMenu() {
        let k = { (n: String, c: KeyCode, m: KeyModifiers) in MenuItem(n) { [weak self] in _ = self?.surface?.key(KeyPress(c, "", m)) } }
        desktop.view.showMenu([k("Ctrl Alt Delete", .delete, [.control, .option]), k("Ctrl C", .letter("c"), .control), k("Alt Tab", .tab, .option), k("Alt F4", .function(4), .option)] + (1...12).map { k("F\($0)", .function($0), []) } + [MenuItem("Type clipboard", "doc.on.clipboard") { [weak self] in if let s = UIPasteboard.general.string { self?.surface?.insert(String(s.prefix(2000))) } }], at: desktop.router.position)
    }
}

private struct MissingImage: LocalizedError { let errorDescription: String? }
