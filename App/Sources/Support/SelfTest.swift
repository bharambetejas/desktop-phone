#if targetEnvironment(macCatalyst)
import DeskCore
import UIKit
import WebKit

/// Drives the real desktop through the same input router the phone uses, checking results and saving screenshots.
/// Runs only in the Mac preview when DESKPHONE_SELFTEST names an output folder and DESKPHONE_PART a part to run.
enum SelfTest {
    private static var log: [String] = [], failures = 0, out = URL(fileURLWithPath: "/tmp")
    private static var d: Desktop { .shared }
    private static var r: InputRouter { Desktop.shared.router }

    private static func check(_ ok: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
        log.append((ok ? "PASS " : "FAIL ") + name + (ok ? "" : "  " + detail())); if !ok { failures += 1 }
        try? log.joined(separator: "\n").write(to: out.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
    }
    private static func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    private static func until(_ limit: Double, _ f: () async -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(limit)
        while Date() < end { if await f() { return true }; await wait(0.1) }
        return await f()
    }
    private static func shot(_ n: String) async {
        await wait(0.25)
        let v = d.view!, img = UIGraphicsImageRenderer(size: v.bounds.size).image { _ in v.drawHierarchy(in: v.bounds, afterScreenUpdates: true) }
        try? img.pngData()?.write(to: out.appendingPathComponent(n + ".png"))
    }
    private static func find(_ root: UIView, _ f: (UIView) -> Bool) -> UIView? {
        if root.isHidden { return nil }; if f(root) { return root }
        for s in root.subviews.reversed() { if let x = find(s, f) { return x } }; return nil
    }
    private static func center(_ v: UIView) -> CGPoint { v.convert(CGPoint(x: v.bounds.midX, y: v.bounds.midY), to: d.view) }
    @discardableResult private static func click(_ name: String, in root: UIView? = nil) async -> Bool {
        d.view.layoutIfNeeded()
        guard let v = find(root ?? d.view, { $0.accessibilityLabel == name && ($0 is DeskButton || $0 is TaskButton || $0.superview is UIScrollView) }) else { check(false, "find \(name)"); return false }
        r.move(to: center(v)); r.click(); await wait(0.15); return true
    }
    private static func press(_ c: KeyCode, _ m: KeyModifiers = [], _ s: String = "") { r.setModifiers(m); r.key(KeyPress(c, s, m)); r.keyUp(KeyPress(c)); r.setModifiers([]) }
    private static func js(_ w: WKWebView, _ s: String) async -> Any? { try? await w.evaluateJavaScript(s) }

    static func run(output: URL) async {
        out = output; try? Files.fm.createDirectory(at: out, withIntermediateDirectories: true)
        await wait(1)
        switch ProcessInfo.processInfo.environment["DESKPHONE_PART"] ?? "" {
        case "shell": await shell()
        case "apps": await apps()
        case "web": await web()
        case "dev": await dev()
        case "vm": await vm()
        case "ssh": await ssh()
        case "vnc": await vnc()
        case "rdp": await rdp()
        case "phone": await phone()
        case "linux": await linux()
        case "install": await install()
        case "ads": await ads()
        // The desktop as an enlarged 4K panel shows it: twice the size, four times the pixels.
        case "sharp": d.view.setRendering(scale: 4); await sharp(); await web()
        default: check(false, "unknown part")
        }
        log.append("DONE failures=\(failures)")
        try? log.joined(separator: "\n").write(to: out.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
        exit(failures == 0 ? 0 : 1)
    }

    private static func shell() async {
        await click("Files"); check(d.wm.focused?.appID == "files", "taskbar opens Files")
        press(.space, .option); await wait(0.2); check(d.view.launcherOpen, "launcher shortcut")
        await shot("launcher")
        r.type("calc"); await wait(0.2); press(.enter); await wait(0.3)
        check(d.wm.focused?.appID == "calculator" && !d.view.launcherOpen, "launcher search opens Calculator", "\(d.wm.focused?.appID ?? "none")")
        r.type("6*7"); press(.enter); await wait(0.1)
        check(find(d.activeApp!, { ($0 as? UILabel)?.text == "42" }) != nil, "typing reaches Calculator")
        guard let id = d.wm.focused?.id else { return }
        let f = d.wm[id]!.normalFrame, bar = CGPoint(x: f.midX, y: f.minY + 16)
        r.move(to: bar); r.button(.left, down: true); r.move(by: .init(width: 60, height: 40)); r.button(.left, down: false); await wait(0.25)
        check(d.wm[id]!.normalFrame.origin == CGPoint(x: f.minX + 60, y: f.minY + 40), "drag moves window", "\(d.wm[id]!.normalFrame) from \(f)")
        let g = d.wm[id]!.normalFrame
        r.move(to: CGPoint(x: g.maxX - 1, y: g.maxY - 1)); r.button(.left, down: true); r.move(by: .init(width: 50, height: 30)); r.button(.left, down: false); await wait(0.25)
        check(d.wm[id]!.normalFrame.size == CGSize(width: g.width + 50, height: g.height + 30), "drag resizes window", "\(d.wm[id]!.normalFrame) from \(g)")
        let h = d.wm[id]!.normalFrame
        r.move(to: CGPoint(x: h.midX, y: h.minY + 16)); r.button(.left, down: true); r.move(to: CGPoint(x: 400, y: 300)); r.move(to: CGPoint(x: 0, y: 300)); await shot("snap")
        r.button(.left, down: false); await wait(0.3)
        check(d.wm[id]!.placement == .snapped(.left), "drag to edge snaps")
        r.setModifiers(.option); r.key(KeyPress(.tab, "", .option)); await shot("switcher"); r.setModifiers([]); await wait(0.2)
        check(d.wm.focused?.appID == "files", "option-tab switches")
        press(.right, [.control, .option]); await wait(0.3); await shot("tiled")
        press(.letter("n"), [.control, .option]); check(d.wm.visible.isEmpty && d.wm.spaceCount == 2, "new desktop")
        press(.letter("["), []); press(KeyCode(rawValue: 0x2F), [.control, .option]); check(d.wm.visible.count == 2, "previous desktop")
        r.move(to: CGPoint(x: 640, y: 5)); press(.letter("d"), [.control, .option]); await wait(0.2)
        r.move(to: CGPoint(x: 900, y: 120)); r.click(.right); await wait(0.2); await shot("menu")
        press(.escape); d.launch("settings"); await wait(0.3); await shot("settings")
        if let sw = find(d.activeApp!, { v in v is UISwitch && find(v.superview!.superview!, { ($0 as? UILabel)?.text == "Dark mode" }) != nil }) as? UISwitch { let was = Settings.shared.dark; r.move(to: center(sw)); r.click(); await wait(0.4); check(Settings.shared.dark != was, "switch toggles dark mode"); await shot("light"); Settings.shared.dark = was } else { check(false, "find dark switch") }
        // Survives the display being replaced by one of a different size.
        d.view.bounds.size = CGSize(width: 900, height: 600); d.view.layoutIfNeeded()
        check(d.wm.windows.allSatisfy { d.wm.area.intersects(d.wm.frame(of: $0)) }, "windows stay reachable on a smaller display")
        d.save(); check(UserDefaults.standard.data(forKey: "session") != nil, "session saved")
    }

    private static func apps() async {
        try? Data("x".utf8).write(to: Files.home.appendingPathComponent("alpha.txt")); Files.touch()
        d.launch("files"); await wait(0.4)
        guard let list = find(d.activeApp!, { ($0 as? ListView)?.rows.contains { $0.title == "alpha.txt" } == true }) as? ListView, let i = list.rows.firstIndex(where: { $0.title == "alpha.txt" }) else { check(false, "file listed"); return }
        r.move(to: list.convert(CGPoint(x: 120, y: CGFloat(i) * 32 + 16), to: d.view)); r.click(); await wait(0.2); check(list.selected.first?.title == "alpha.txt", "click selects file")
        press(.function(2)); await wait(0.2); await shot("rename"); r.type("beta.txt"); press(.enter); await wait(0.4)
        check(Files.fm.fileExists(atPath: Files.home.appendingPathComponent("beta.txt").path), "rename through dialog", list.rows.map(\.title).joined(separator: ","))
        list.setSelection([Files.home.appendingPathComponent("beta.txt").path]); press(.delete); await wait(0.3)
        check(!Files.fm.fileExists(atPath: Files.home.appendingPathComponent("beta.txt").path) && !Files.list(Files.trash).isEmpty, "delete goes to Trash")
        await shot("files")
        d.launch("notes"); await wait(0.5)
        guard let tv = find(d.activeApp!, { $0 is UITextView }) as? UITextView else { check(false, "notes text view"); return }
        r.type("Shopping\nmilk and eggs"); await wait(0.2); check(tv.text == "Shopping\nmilk and eggs", "typing in Notes", tv.text)
        press(.left, .option); press(.backspace); check(tv.text == "Shopping\nmilk and egs", "arrow and backspace", tv.text)
        press(.letter("a"), .command); press(.letter("z"), .command); check(tv.text == "Shopping\nmilk and eggs", "undo", tv.text)
        r.move(to: tv.convert(CGPoint(x: 40, y: 28), to: d.view)); r.click(); r.click(); await wait(0.2); await shot("notes"); r.type("List"); check(tv.text.hasPrefix("List\n"), "double-click selects a word", tv.text)
        await wait(1.2); check(Files.list(Files.notes).contains { (try? String(contentsOf: $0, encoding: .utf8))?.hasPrefix("List") == true }, "note autosaves")
        let img = UIGraphicsImageRenderer(size: .init(width: 600, height: 400)).image { c in UIColor.systemTeal.setFill(); c.fill(.init(x: 0, y: 0, width: 600, height: 400)); UIColor.white.setFill(); UIBezierPath(ovalIn: .init(x: 200, y: 100, width: 200, height: 200)).fill() }
        let p = Files.home.appendingPathComponent("pic.png"); try? img.pngData()?.write(to: p); d.open(p); await wait(0.5); check(d.wm.focused?.title == "pic.png", "image opens in Viewer"); await shot("viewer")
        d.launch("api"); await wait(0.2); await shot("api"); d.launch("vm"); await wait(0.2); d.launch("terminal"); await wait(0.3); await shot("windows")
    }

    private static func web() async {
        let dir = Files.projects.appendingPathComponent("site"); try? Files.fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let html = """
        <!doctype html><title>Test site</title><style>body{font:16px sans-serif;margin:0;padding:20px}#far{margin-top:2500px}</style>
        <button id=b onclick="window.hits=(window.hits||0)+1">Press</button> <input id=i> <input id=c type=checkbox> <select id=s><option>One<option>Two</select>
        <form onsubmit="window.sent=this.q.value;return false"><input name=q id=q></form><textarea id=t></textarea><p id=w>hello world</p>
        <iframe id=f srcdoc="" src="frame.html" width=300 height=80></iframe><a id=a href="two.html">link</a><div id=far>end</div>
        """.replacingOccurrences(of: " srcdoc=\"\"", with: "")
        try? html.write(to: dir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        try? "<button id=b onclick='window.hits=1'>Inner</button>".write(to: dir.appendingPathComponent("frame.html"), atomically: true, encoding: .utf8)
        try? "<title>Two</title>second".write(to: dir.appendingPathComponent("two.html"), atomically: true, encoding: .utf8)
        d.launch("server", argument: Files.relative(dir))
        guard let s = find(d.activeApp!, { $0 is WebSurface }) as? WebSurface else { check(false, "web surface"); return }
        let loaded = await until(12) { await js(s.web, "document.readyState=='complete' && !!document.getElementById('far')") as? Bool == true }
        check(loaded, "local server page loads"); await wait(0.5)
        func at(_ sel: String) async { let v = await js(s.web, "(()=>{const r=document.querySelector('\(sel)').getBoundingClientRect();return [r.left+Math.min(r.width/2,30),r.top+r.height/2]})()") as? [Double] ?? [0, 0]; r.move(to: s.convert(CGPoint(x: v[0], y: v[1]), to: d.view)); await wait(0.15) }
        func tap(_ sel: String) async { await at(sel); r.click(); await wait(0.3) }
        await tap("#b"); let hits = await js(s.web, "window.hits") as? Int; check(hits == 1, "button click fires once", "\(hits ?? -1)")
        await tap("#i"); r.type("Hi there!"); await wait(0.4); press(.backspace); await wait(0.3); let v = await js(s.web, "i.value") as? String; check(v == "Hi there", "typing in input", v ?? "nil")
        await tap("#c"); let c = await js(s.web, "c.checked") as? Bool; check(c == true, "checkbox")
        await tap("#s"); await shot("select"); await click("Two"); await wait(0.2); let sv = await js(s.web, "s.value") as? String; check(sv == "Two", "select menu", sv ?? "nil")
        await tap("#q"); r.type("go"); await wait(0.3); press(.enter, [], "\n"); await wait(0.3); let sent = await js(s.web, "window.sent") as? String; check(sent == "go", "Return submits form", sent ?? "nil")
        await tap("#t"); r.type("a"); await wait(0.2); press(.enter, [], "\n"); r.type("b"); await wait(0.3); let ta = await js(s.web, "t.value") as? String; check(ta == "a\nb", "textarea newline", ta ?? "nil")
        await at("#w"); r.click(); r.click(); await wait(0.3); let sel = await js(s.web, "String(getSelection()).trim()") as? String; check(sel == "hello", "double-click selects word", sel ?? "nil")
        await at("#f"); r.move(by: .init(width: 0, height: -20)); await wait(0.3); r.click(); await wait(0.5); let inner = await js(s.web, "document.getElementById('f').contentWindow.hits") as? Int; check(inner == 1, "click inside iframe", "\(inner ?? -1)")
        r.scroll(dx: 0, dy: 400); await wait(0.3); let y = await js(s.web, "scrollY") as? Double ?? 0; check(y > 300, "scrolling", "\(y)")
        _ = await js(s.web, "scrollTo(0,0)"); await tap("#a"); let two = await until(5) { s.web.title == "Two" }; check(two, "link navigates")
        await shot("web")
        d.launch("browser", argument: "https://example.com"); await wait(0.3)
        guard let b = find(d.activeApp!, { $0 is WebSurface }) as? WebSurface else { check(false, "browser surface"); return }
        let ex = await until(12) { b.web.title == "Example Domain" }; check(ex, "browser loads example.com", b.web.title ?? "nil")
        press(.letter("t"), .command); await wait(0.4); r.type("example.org"); press(.enter); await wait(3); await shot("browser")
    }

    private static func dev() async {
        let f = Files.projects.appendingPathComponent("hello.py"); try? "print(1)\n".write(to: f, atomically: true, encoding: .utf8)
        d.open(f); await wait(0.5)
        guard let s = find(d.activeApp!, { $0 is CodeSurface }) as? CodeSurface else { check(false, "editor surface"); return }
        let text: () async -> String = { await js(s.page.web, "window.desk.text()") as? String ?? "nil" }
        let ok = await until(10) { await text() == "print(1)\n" }; check(ok, "editor loads file")
        press(.down, .command); await wait(0.2); r.type("for i in range(3):"); press(.enter, [], "\n"); r.type("print(i, sum(range(i)))"); await wait(0.5)
        let t = await text(); check(t == "print(1)\nfor i in range(3):\n  print(i, sum(range(i)))", "typing, indent and brackets", t.debugDescription)
        await shot("editor")
        press(.letter("s"), .command); let saved = await until(3) { (try? String(contentsOf: f, encoding: .utf8)) == t }; check(saved, "⌘S saves")
        press(.letter("r"), .command); let ran = await until(3) { d.wm.focused?.appID == "runner" }; check(ran, "⌘R opens Runner")
        func output() -> String { d.activeApp.flatMap { a in (find(a, { ($0 as? UITextView)?.isEditable == false }) as? UITextView)?.text } ?? "" }
        let py = await until(25) { output().contains("2 1") }; check(py, "Python runs", output()); await shot("python")
        d.launch("runner"); await wait(0.6)
        guard let src = find(d.activeApp!, { ($0 as? UITextView)?.isEditable == true }) as? UITextView else { return }
        src.text = "console.log([1,2,3].map(x=>x*x)); while(true){}"; press(.enter, .command); let jsok = await until(5) { output().contains("9") }; check(jsok, "JavaScript runs", output())
        press(.enter, .command); let stopped = await until(3) { find(d.activeApp!, { ($0 as? UILabel)?.text == "Stopped" }) != nil }; check(stopped, "endless loop can be stopped")
        d.launch("git", argument: nil); await wait(0.3); await shot("git")
    }

    private static func vm() async {
        guard let iso = ProcessInfo.processInfo.environment["DESKPHONE_ISO"] else { check(false, "DESKPHONE_ISO not set"); return }
        let to = Files.machines.appendingPathComponent("test.iso"); try? Files.fm.copyItem(atPath: iso, toPath: to.path)
        var c = VMConfig(name: "Test"); c.cdrom = Files.relative(to); c.memoryMB = 128; Store<VMConfig>(key: "machines").save([c])
        d.launch("vm"); await wait(0.4)
        guard let l = find(d.activeApp!, { $0 is ListView }) as? ListView, let row = l.rows.first else { check(false, "machine listed"); return }
        l.onOpen?(row); await wait(0.5)
        guard let s = find(d.activeApp!, { $0 is VMSurface }) as? VMSurface else { check(false, "vm surface"); return }
        func screen() async -> String { (try? await s.page.web.callAsyncJavaScript("return await desk.screenText()", contentWorld: .page)) as? String ?? "" }
        let up = await until(15) { s.running }; check(up, "emulator starts")
        let boot = await until(20) { let t = await screen().lowercased(); return t.contains("boot") || t.contains("isolinux") || t.contains("core") }
        check(boot, "boots from the CD image"); await shot("vm-boot")
        press(.enter); await wait(14); await shot("vm-later")
        log.append("SCREEN " + (await screen()).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.suffix(5).joined(separator: " | "))
        let ok = (try? await s.page.web.callAsyncJavaScript("return await desk.save()", contentWorld: .page)) as? Double ?? 0
        check(ok > 1e6, "state saved", "\(ok)"); check(Files.fm.fileExists(atPath: Files.library.appendingPathComponent("States/\(c.id.uuidString)").path), "state file written")
    }

    /// Shell against a throwaway local sshd started by scripts/preview.sh.
    private static func ssh() async {
        let e = ProcessInfo.processInfo.environment
        guard let port = e["DESKPHONE_SSH_PORT"].flatMap(Int.init), let user = e["DESKPHONE_SSH_USER"], let auth = e["DESKPHONE_SSH_AUTHORIZED"] else { check(false, "ssh environment"); return }
        do { try SSHIdentity.authorize(at: auth) } catch { check(false, "write key", "\(error)"); return }
        let h = RemoteHost(kind: .ssh, name: "Local", host: "127.0.0.1", port: port, username: user); var k = h; k.auth = .key; HostBook.save(k)
        UserDefaults.standard.removeObject(forKey: "knownHosts")
        d.launch("ssh", argument: h.id.uuidString); let asked = await until(6) { d.view.hasDialog }; check(asked, "asks about unknown server"); await shot("hostkey")
        press(.enter)
        guard let s = find(d.activeApp!, { $0 is TermSurface }) as? TermSurface else { check(false, "terminal surface"); return }
        await wait(1.5); r.type("echo $((6*7))-ok\n"); let ok = await until(6) { s.screenText.contains("42-ok") }; check(ok, "shell runs a command", s.screenText); await shot("terminal")
        r.type("sleep 60\n"); await wait(0.3); press(.letter("c"), .control, "c"); r.type("echo back\n"); let back = await until(5) { s.screenText.contains("\nback") }; check(back, "Ctrl-C interrupts", s.screenText)
    }

    private static func vnc() async {
        let e = ProcessInfo.processInfo.environment
        guard let port = e["DESKPHONE_VNC_PORT"].flatMap(Int.init), let log = e["DESKPHONE_VNC_LOG"] else { check(false, "vnc environment"); return }
        func got(_ s: String) -> Bool { ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").contains(s) }
        let h = RemoteHost(kind: .vnc, name: "Blocks", host: "127.0.0.1", port: port, username: ""); HostBook.save(h)
        d.launch("vnc"); await wait(0.4)
        guard let l = find(d.activeApp!, { $0 is ListView }) as? ListView, let row = l.rows.first(where: { $0.id == h.id.uuidString }) else { check(false, "computer listed"); return }
        l.onOpen?(row)
        guard let s = find(d.activeApp!, { $0 is VNCSurface }) as? VNCSurface else { check(false, "vnc surface"); return }
        let up = await until(10) { s.layer.contents != nil && s.remoteSize.width == 640 }; check(up, "remote screen appears"); await wait(0.5); await shot("vnc")
        r.move(to: center(s)); r.click(); let hit = await until(4) { got("pointer 1 320 ") || got("pointer 1 319 ") }; check(hit, "click lands at the matching point")
        r.type("a"); let k = await until(4) { got("key 1 0x61") && got("key 0 0x61") }; check(k, "typing reaches the server")
        press(.letter("c"), .control, "c"); let c = await until(4) { got("key 1 0xffe3") && got("key 1 0x63") }; check(c, "Control-C reaches the server")
        r.scroll(dx: 0, dy: 60); let w = await until(4) { got("pointer 16 ") }; check(w, "scrolling reaches the server")
    }

    private static func rdp() async {
        let e = ProcessInfo.processInfo.environment
        guard let port = e["DESKPHONE_RDP_PORT"].flatMap(Int.init), let out = e["DESKPHONE_RDP_OUT"] else { check(false, "rdp environment"); return }
        UserDefaults.standard.removeObject(forKey: "knownHosts")
        let h = RemoteHost(kind: .rdp, name: "xrdp", host: "127.0.0.1", port: port, username: "desk"); HostBook.save(h); Secrets.set("host-\(h.id)", "desk")
        d.launch("vnc"); await wait(0.4)
        guard let l = find(d.activeApp!, { $0 is ListView }) as? ListView, let row = l.rows.first(where: { $0.id == h.id.uuidString }) else { check(false, "computer listed"); return }
        l.onOpen?(row)
        let asked = await until(12) { d.view.hasDialog }; check(asked, "asks about unknown certificate"); await shot("rdp-certificate"); press(.enter)
        guard let s = find(d.activeApp!, { $0 is RDPSurface }) as? RDPSurface else { check(false, "rdp surface"); return }
        let up = await until(15) { s.connected }; check(up, "connects"); if !up { await shot("rdp-failed"); return }
        let drawn = await until(12) { await js(s.page.web, "desk.colors()") as? Int ?? 0 > 1 }; check(drawn, "remote screen appears"); await wait(1.5); await shot("rdp-login")
        // xrdp has no network-level sign-in, so it asks for the password on its own screen.
        r.type("desk\n"); await wait(5); r.move(to: center(s)); r.click(); await wait(0.4)
        r.type("echo \"Hi {there}\" > /out/typed\n"); let ok = await until(6) { (try? String(contentsOfFile: out + "/typed", encoding: .utf8)) == "Hi {there}\n" }; check(ok, "typing runs a command there")
        r.type("cat > /out/ctrl; echo done > /out/after\n"); await wait(0.5); r.type("x\n"); await wait(0.3); press(.letter("d"), .control, "d")
        let ctl = await until(5) { Files.fm.fileExists(atPath: out + "/after") }; check(ctl, "Control-D reaches the server"); await shot("rdp")
        d.wm.toggleMaximize(d.wm.focused!.id); d.view.setNeedsLayout(); d.view.layoutIfNeeded(); await wait(3); await shot("rdp-large"); check(s.connected, "survives a resize")
    }

    /// The real Install button, download included, then Claude Code's first screen.
    private static func install() async {
        d.launch("terminal"); await wait(0.5); let t = Date()
        guard let b = find(d.activeApp!, { ($0 as? DeskButton)?.configuration?.title == "Install Debian" }) else { check(false, "Install button"); return }
        r.move(to: center(b)); r.click(); await wait(3); await shot("downloading")
        let up = await until(150) { LinuxMachine.shared.status == .running }; check(up, String(format: "Install button downloads and opens Debian (%.0f s)", Date().timeIntervalSince(t)), "\(LinuxMachine.shared.status)")
        guard up, let a = d.activeApp as? LinuxApp else { return }
        func type(_ c: String, _ want: String, _ limit: Double, _ name: String) async { let t = Date(); r.type(c + "\n"); let ok = await until(limit) { a.surface.screenText.contains(want) }; check(ok, name + String(format: " (%.0f s)", Date().timeIntervalSince(t)), a.surface.screenText.suffix(900).description) }
        await type("install-claude", "Done. Run: claude", 150, "Claude Code installs"); await shot("claude-installed")
        await type("clear; claude", "text style", 90, "Claude Code shows its first screen"); await shot("claude")
        r.setModifiers(.control); press(.letter("c"), .control, "c"); press(.letter("c"), .control, "c")
    }
    /// Needs DESKPHONE_DEBIAN: a folder with the files the app downloads.
    private static func linux() async {
        guard let from = ProcessInfo.processInfo.environment["DESKPHONE_DEBIAN"].map({ URL(fileURLWithPath: $0) }) else { check(false, "DESKPHONE_DEBIAN is not set"); return }
        d.launch("terminal"); await wait(0.5); await shot("install"); check(LinuxMachine.shared.status == .missing, "offers to install"); d.apps.keys.forEach { d.close($0) }
        let to = LinuxMachine.dir, t0 = Date(); try? Files.fm.createDirectory(at: to, withIntermediateDirectories: true)
        do {
            for n in ["disk.img.xz", "state.bin.xz"] { let h = try FileHandle(forReadingFrom: from.appendingPathComponent(n)), out = to.appendingPathComponent(String(n.dropLast(3))); try await Task.detached { try LinuxImage.unpack(h, to: out) }.value }
            for n in ["vmlinuz", "initrd.img"] { try Files.fm.copyItem(at: from.appendingPathComponent(n), to: to.appendingPathComponent(n)) }
            try Data("1".utf8).write(to: to.appendingPathComponent("installed"))
        } catch { check(false, "unpacks", "\(error)"); return }
        log.append("INFO unpacked in \(Int(Date().timeIntervalSince(t0))) s"); LinuxMachine.shared.recheck()
        func open() async -> LinuxApp? {
            let t = Date(); d.launch("terminal")
            let up = await until(60) { LinuxMachine.shared.status == .running }; check(up, "Debian opens from its saved state", "\(LinuxMachine.shared.status)")
            log.append(String(format: "INFO opened in %.1f s", Date().timeIntervalSince(t))); return up ? d.activeApp as? LinuxApp : nil
        }
        guard let a = await open() else { return }
        func type(_ c: String, _ want: String, _ limit: Double, _ name: String) async { let t = Date(); r.type(c + "\n"); let ok = await until(limit) { a.surface.screenText.contains(want) }; check(ok, name + String(format: " (%.1f s)", Date().timeIntervalSince(t)), a.surface.screenText.suffix(700).description) }
        await type("echo $((6*7))-ok", "42-ok", 10, "the shell runs a command")
        await type("clear; echo " + String(repeating: "0123456789", count: 60) + " | wc -c", "601", 15, "a long paste arrives whole")
        await type("clear; python3 -c 'print(\"py\"*3)'", "pypypy", 40, "Python runs")
        await type("stty size", "\(a.surface.term.terminalDimensions.rows) \(a.surface.term.terminalDimensions.cols)", 10, "the terminal size reaches Debian"); await shot("terminal")
        await type("clear; date +%F", { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = .gmt; return f.string(from: Date()) }(), 10, "the clock is right")
        await type("clear; curl -sS https://example.com | grep -c '<title>Example Domain'", "1\nme@", 40, "HTTPS works"); await shot("network")
        await type("clear; echo kept-$((40+2)) > note; sync; sudo id -un; sleep 3000 & jobs", "Running", 20, "sudo and background jobs")
        await type("clear; sudo apt-get update 2>&1 | tail -1; echo done-$((1+1))", "done-2", 90, "apt reaches Debian's servers"); check(a.surface.screenText.contains("Reading package lists"), "apt updates its lists", a.surface.screenText); await shot("apt")
        let t = Date(); d.close(a.windowID); if d.view.hasDialog { await click("Close") }
        let saved = await until(60) { LinuxMachine.shared.status == .off }; check(saved && LinuxMachine.shared.hasState, "closing the window saves Debian", "\(LinuxMachine.shared.status)")
        log.append(String(format: "INFO saved in %.1f s", Date().timeIntervalSince(t)))
        guard let b = await open() else { return }
        r.type("clear; cat note; jobs\n"); let kept = await until(20) { b.surface.screenText.contains("kept-42") && b.surface.screenText.contains("sleep 3000") }; check(kept, "files and running programs survive", b.surface.screenText); await shot("resumed")
        LinuxMachine.shared.turnOff(); let off = await until(30) { LinuxMachine.shared.status == .off }; check(off, "turns off")
        LinuxMachine.shared.start(); let cold = await until(100) { LinuxMachine.shared.status == .running }; check(cold, "starts again after a full shutdown", "\(LinuxMachine.shared.status)")
        if cold { await wait(2); r.type("clear; cat note\n"); let ok = await until(20) { b.surface.screenText.contains("kept-42") }; check(ok, "files survive a shutdown", b.surface.screenText) }
    }

    private static func sharp() async {
        d.launch("notes"); await wait(0.4); r.type("Sharp text"); d.launch("editor"); d.launch("terminal"); d.launch("settings"); await wait(1.2)
        var worst: [String: CGFloat] = [:]
        func walk(_ v: UIView) {
            if v is WKWebView { return }
            if v is UILabel || String(describing: type(of: v)).contains("TextLayout") || v is CursorView || v is UIImageView { let k = String(describing: type(of: v)); worst[k] = min(worst[k] ?? 99, v is UILabel || v is CursorView ? v.layer.contentsScale : v.contentScaleFactor) }
            if v is UITextView { func layers(_ l: CALayer) { if l.contents != nil { let k = "text layer \(l.delegate.map { String(describing: type(of: $0)) } ?? "none")"; worst[k] = min(worst[k] ?? 99, l.contentsScale) }; l.sublayers?.forEach(layers) }; layers(v.layer) }
            if let i = (v as? UIImageView)?.image { worst["image"] = min(worst["image"] ?? 99, i.scale) }
            v.subviews.forEach(walk)
        }
        walk(d.view)
        check((worst["UILabel"] ?? 0) >= 4, "labels draw at panel resolution", "\(worst)")
        check((worst["CursorView"] ?? 0) >= 4, "the pointer draws at panel resolution", "\(worst)")
        log.append("INFO scales \(worst)")
let e = find(d.view, { $0 is CodeSurface }) as? CodeSurface, r = e == nil ? nil : await js(e!.page.web, "devicePixelRatio") as? Double
        check(r == 4, "web content draws at panel resolution", "\(r ?? -1)")
        d.apps.keys.forEach { d.close($0) }; await wait(0.3)
    }

    /// Downloads the real list, then checks blocking on a local page and on YouTube.
    private static func ads() async {
        Settings.shared.adBlock = true; AdBlock.shared.allowedSites = []
        let t = Date(), ok = await AdBlock.shared.update(); check(ok, String(format: "EasyList downloads and compiles (%.1f s)", Date().timeIntervalSince(t)))
        let dir = Files.projects.appendingPathComponent("ads"); try? Files.fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let html = """
        <!doctype html><title>Ads</title><div class="ad-banner-box" id=ad>ad</div><p id=text>text</p><button id=p style="width:200px;height:60px" onclick="window.open('https://example.net/win')">Play</button>
        <script>window.r={};for(const[n,u]of[["ad","https://securepubads.g.doubleclick.net/tag/js/gpt.js"],["ok","https://cdnjs.cloudflare.com/ajax/libs/jquery/3.7.1/jquery.min.js"]]){const s=document.createElement("script");s.onload=()=>r[n]="loaded";s.onerror=()=>r[n]="blocked";s.src=u;document.head.append(s)}</script>
        """
        try? html.write(to: dir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        d.launch("server", argument: Files.relative(dir))
        guard let s = find(d.activeApp!, { $0 is WebSurface }) as? WebSurface else { check(false, "server"); return }
        _ = await until(8) { s.web.url?.scheme == "http" }
        d.launch("browser", argument: s.web.url?.absoluteString); await wait(0.5)
        guard let app = d.activeApp, let b = find(app, { $0 is WebSurface }) as? WebSurface else { check(false, "browser"); return }
        _ = await until(15) { await js(b.web, "window.r&&r.ad&&r.ok?1:0") as? Int == 1 }
        let state = await js(b.web, "r.ad+' '+r.ok") as? String; check(state == "blocked loaded", "blocks the ad script, not the other one", state ?? "nil")
        let hid = await js(b.web, "getComputedStyle(document.getElementById('ad')).display+' '+getComputedStyle(document.getElementById('text')).display") as? String; check(hid == "none block", "hides the ad box, not the text", hid ?? "nil")
        let v = await js(b.web, "(()=>{const r=document.getElementById('p').getBoundingClientRect();return [r.left+20,r.top+20]})()") as? [Double] ?? [0, 0]
        r.move(to: b.convert(CGPoint(x: v[0], y: v[1]), to: d.view)); await wait(0.2); r.click(); await wait(0.8); await shot("popup")
        check(find(app, { $0 is WebSurface }) === b, "pop-up stays closed")
        await click("Ad blocker", in: app); await wait(0.3); await shot("shield"); press(.escape)
        d.launch("browser", argument: "https://www.youtube.com/watch?v=aqz-KE-bpKQ"); await wait(0.5)
        guard let y = find(d.activeApp!, { $0 is WebSurface }) as? WebSurface else { return }
        let data = await until(20) { await js(y.web, "window.ytInitialPlayerResponse?.videoDetails?1:0") as? Int == 1 }
        let left = await js(y.web, "['adPlacements','adSlots','playerAds'].filter(k=>k in (window.ytInitialPlayerResponse||{})).join()") as? String; check(data && left == "", "YouTube's ad schedule is removed", left ?? "nil")
        // The Mac preview's web view can't stream; scripts/simulator-video.sh checks playback on iPhone instead.
        if await js(y.web, "!!(window.MediaSource||window.ManagedMediaSource)") as? Bool != true { log.append("INFO this web view can't stream, playback not checked"); await shot("youtube"); return }
        let plays = await until(20) { (await js(y.web, "(()=>{const p=document.querySelector('.html5-video-player');return p&&!p.classList.contains('ad-showing')?(p.querySelector('video')?.currentTime||0):0})()") as? Double ?? 0) > 2 }
        let info = await js(y.web, "(()=>{const p=document.querySelector('.html5-video-player'),v=p?.querySelector('video');return [p?.className,v?.currentTime,v?.paused,document.querySelector('.ytp-error-content')?.innerText,'MSE '+!!window.MediaSource,'MMS '+!!window.ManagedMediaSource,'h264 '+document.createElement('video').canPlayType('video/mp4; codecs=avc1.42E01E'),navigator.userAgent].join(' | ')})()") as? String
        check(plays, "YouTube video plays without an ad", info ?? "nil"); await shot("youtube")
    }
    private static func phone() async {
        guard let p = d.phone else { check(false, "phone controls"); return }
        p.view.layoutIfNeeded()
        func tap(_ n: String) -> Bool { guard let b = find(p.view, { ($0 as? UIButton).map { $0.accessibilityLabel == n || $0.configuration?.title == n } ?? false }) as? UIButton else { return false }; b.sendActions(for: .touchDown); b.sendActions(for: .touchUpInside); return true }
        check(tap("All apps"), "All apps button"); await wait(0.3); check(d.view.launcherOpen, "launcher opens from the phone")
        _ = tap("esc"); await wait(0.3); check(!d.view.launcherOpen, "esc closes it")
        d.launch("notes"); await wait(0.4)
        let tv = find(d.activeApp!, { $0 is UITextView }) as? UITextView; r.type("one two")
        _ = tap("cmd"); _ = tap("Left"); r.type("x"); check(tv?.text == "xone two", "sticky ⌘ applies to one key", tv?.text ?? "nil")
        d.launch("files"); r.move(to: CGPoint(x: 30, y: d.view.bounds.height - 20)); _ = tap("Click"); await wait(0.3); check(d.view.launcherOpen, "Click button clicks")
        // A mouse whose clicks arrive as taps on the phone.
        _ = tap("esc"); await wait(0.3)
        guard let c = p as? PhoneController else { check(false, "phone controller"); return }
        let m = c.mouse; m.disconnected(); m.isHidden = false; p.view.layoutIfNeeded()
        let everywhere = [CGPoint(x: 2, y: 2), CGPoint(x: p.view.bounds.midX, y: p.view.bounds.midY), CGPoint(x: p.view.bounds.maxX - 2, y: p.view.bounds.maxY - 2)].allSatisfy { p.view.hitTest($0, with: nil) === m }
        check(everywhere, "a click anywhere on the phone reaches the mouse layer")
        r.move(to: CGPoint(x: 30, y: d.view.bounds.height - 20)); m.tapBegan(secondary: false); m.tapEnded(); await wait(0.3); check(d.view.launcherOpen, "mouse click clicks on the desktop")
        _ = tap("esc"); await wait(0.3); m.tapBegan(secondary: false); m.showControls(); await wait(0.3); check(!d.view.launcherOpen, "two-finger tap doesn't click")
        m.hardware(.left, down: true); m.tapBegan(secondary: false); m.hardware(.left, down: false); m.tapEnded(); await wait(0.3); check(d.view.launcherOpen, "a click reported twice counts once")
        _ = tap("esc"); m.isHidden = false
        let mi = UIGraphicsImageRenderer(size: p.view.bounds.size).image { _ in p.view.drawHierarchy(in: p.view.bounds, afterScreenUpdates: true) }
        try? mi.pngData()?.write(to: out.appendingPathComponent("mouse.png")); m.isHidden = true
        let img = UIGraphicsImageRenderer(size: p.view.bounds.size).image { _ in p.view.drawHierarchy(in: p.view.bounds, afterScreenUpdates: true) }
        try? img.pngData()?.write(to: out.appendingPathComponent("phone.png"))
    }
}
#endif
