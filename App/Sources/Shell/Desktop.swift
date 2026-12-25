import DeskCore
import UIKit

struct AppInfo {
    enum Group: String, CaseIterable { case everyday = "Everyday", development = "Development", machines = "Machines" }
    let id: String, name: String, symbol: String, color: UInt32, group: Group
    var size = CGSize(width: 820, height: 560)
    var single = false, restorable = true
    let make: () -> DeskApp
}

/// Base class for everything that runs in a window.
class DeskApp: UIView {
    var windowID = UUID()
    var desktop: Desktop { .shared }
    /// Receives typing whenever this window is focused.
    var keyTarget: KeyTarget?
    var isDark: Bool { Settings.shared.dark }

    override init(frame: CGRect) { super.init(frame: frame); backgroundColor = Theme.window; clipsToBounds = true }
    required init?(coder: NSCoder) { fatalError() }

    func opened(_ argument: String?) {}
    /// Called before the window goes away. Call `proceed` to allow it.
    func willClose(_ proceed: @escaping () -> Void) { proceed() }
    func closed() {}
    /// Keys nothing else wanted.
    func shortcut(_ k: KeyPress) -> Bool { false }
    /// App shortcuts that must win over the focused view, such as a browser's ⌘T.
    func preempt(_ k: KeyPress) -> Bool { false }
    func appearanceChanged() {}
    func setTitle(_ t: String) { desktop.setTitle(windowID, t) }
    func setArgument(_ a: String?) { desktop.wm.setArgument(windowID, a) }
    func focus(_ k: KeyTarget) { keyTarget = k; if desktop.activeApp === self { desktop.setKeyTarget(k) } }
}

final class Settings {
    static let shared = Settings()
    private let d = UserDefaults.standard
    static let changed = Notification.Name("DeskSettingsChanged")
    private init() { d.register(defaults: ["dark": true, "accent": 0, "wallpaper": 0, "speed": 1.4, "scale": 1.0, "natural": true, "restore": true, "clock24": false, "search": 0, "editorSize": 14, "quality": 0, "adBlock": true]) }
    private func set(_ v: Any, _ k: String) { d.set(v, forKey: k); NotificationCenter.default.post(name: Self.changed, object: k) }
    var dark: Bool { get { d.bool(forKey: "dark") } set { set(newValue, "dark") } }
    var accent: Int { get { d.integer(forKey: "accent") } set { set(newValue, "accent") } }
    var wallpaper: Int { get { d.integer(forKey: "wallpaper") } set { set(newValue, "wallpaper") } }
    var pointerSpeed: Double { get { d.double(forKey: "speed") } set { set(newValue, "speed") } }
    var scale: Double { get { d.double(forKey: "scale") } set { set(newValue, "scale") } }
    var naturalScroll: Bool { get { d.bool(forKey: "natural") } set { set(newValue, "natural") } }
    var restoreSession: Bool { get { d.bool(forKey: "restore") } set { set(newValue, "restore") } }
    var clock24: Bool { get { d.bool(forKey: "clock24") } set { set(newValue, "clock24") } }
    var search: Int { get { d.integer(forKey: "search") } set { set(newValue, "search") } }
    var editorSize: Int { get { d.integer(forKey: "editorSize") } set { set(newValue, "editorSize") } }
    var adBlock: Bool { get { d.bool(forKey: "adBlock") } set { set(newValue, "adBlock") } }
    /// 0 decides by connection, 1 is sharpest, 2 is smoothest.
    var quality: Int { get { d.integer(forKey: "quality") } set { set(newValue, "quality") } }
    var smooth: Bool { quality == 2 || (quality == 0 && DisplayLog.wireless) }
    static let engines = [("DuckDuckGo", "https://duckduckgo.com/?q="), ("Google", "https://www.google.com/search?q="), ("Bing", "https://www.bing.com/search?q="), ("Kagi", "https://kagi.com/search?q=")]
}

/// The running desktop. It outlives the external display, so unplugging loses nothing.
final class Desktop {
    static let shared = Desktop()
    var wm = WindowManager(area: CGRect(x: 0, y: 0, width: 1280, height: 672))
    private(set) var view: DesktopView!
    private(set) var router: InputRouter!
    private(set) var apps: [UUID: DeskApp] = [:]
    private(set) var keyTarget: KeyTarget?
    private var saveTimer: Timer?, peeked: [UUID] = []
    /// Set by the phone screen, used for file pickers and similar system UI that must appear there.
    weak var phone: UIViewController?
    var onChange: (() -> Void)?

    private init() {}

    func start() {
        guard view == nil else { return }
        view = DesktopView(desktop: self)
        router = InputRouter(desktop: self)
        NotificationCenter.default.addObserver(forName: Settings.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.view.applyAppearance(); self?.apps.values.forEach { $0.appearanceChanged() } }
        }
        Files.prepare()
        if Settings.shared.restoreSession, ProcessInfo.processInfo.environment["DESKPHONE_SELFTEST"] == nil { restore() }
        changed()
    }

    var activeApp: DeskApp? { wm.focused.flatMap { apps[$0.id] } }

    // MARK: Windows

    @discardableResult
    func launch(_ id: String, argument: String? = nil) -> DeskApp? {
        guard let info = AppCatalog.info(id) else { return nil }
        if info.single, let w = wm.windows.last(where: { $0.appID == id }) {
            focusWindow(w.id)
            if let argument { apps[w.id]?.opened(argument) }
            return apps[w.id]
        }
        let app = info.make()
        app.windowID = wm.open(appID: id, title: info.name, size: info.size, argument: argument)
        apps[app.windowID] = app
        view.addWindow(app, info)
        app.opened(argument)
        changed()
        return app
    }

    func close(_ id: UUID) {
        guard let app = apps[id] else { return }
        app.willClose { [weak self] in
            guard let self, self.apps[id] != nil else { return }
            if let k = app.keyTarget, k === self.keyTarget { self.setKeyTarget(nil, remember: false) }
            app.closed()
            self.apps[id] = nil; self.wm.close(id); self.view.removeWindow(id); self.changed()
        }
    }
    func focusWindow(_ id: UUID) { guard wm.focused?.id != id || wm[id]?.minimized == true else { return }; wm.focus(id); peeked = []; changed() }
    func setTitle(_ id: UUID, _ t: String) { guard wm[id]?.title != t else { return }; wm.setTitle(id, t); changed() }

    func toggleFromTaskbar(_ id: UUID) {
        if wm.focused?.id == id { wm.minimize(id); changed() } else { focusWindow(id) }
    }

    func perform(_ c: DesktopCommand) {
        let id = wm.focused?.id
        switch c {
        case .launcher: view.toggleLauncher()
        case .switcherNext: view.stepSwitcher(1)
        case .switcherPrevious: view.stepSwitcher(-1)
        case .closeWindow: if let id { close(id) }
        case .minimize: if let id { wm.minimize(id) }
        case .toggleMaximize: if let id { wm.toggleMaximize(id) }
        case .snap(let e): if let id { wm.snap(id, toward: e) }
        case .showDesktop:
            if peeked.isEmpty { peeked = wm.visible.map(\.id); peeked.forEach { wm.minimize($0) } } else { peeked.forEach { wm.focus($0) }; peeked = [] }
        case .nextSpace: wm.switchSpace((wm.currentSpace + 1) % wm.spaceCount)
        case .previousSpace: wm.switchSpace((wm.currentSpace + wm.spaceCount - 1) % wm.spaceCount)
        case .newSpace: wm.addSpace()
        case .openFiles: launch("files")
        case .openTerminal: launch("terminal")
        }
        changed()
    }

    /// Re-renders window chrome and routes typing to the focused window.
    func changed() {
        view.sync()
        let k = view.launcherOpen ? keyTarget : activeApp?.keyTarget
        if k !== keyTarget { setKeyTarget(k, remember: false) }
        onChange?()
        saveTimer?.invalidate()
        saveTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.save() } }
    }

    func setKeyTarget(_ k: KeyTarget?, remember: Bool = true) {
        if remember, let v = k as? UIView, let app = apps.values.first(where: { v.isDescendant(of: $0) }) { app.keyTarget = k } else if remember, k is TextViewDriver { activeApp?.keyTarget = k }
        guard k !== keyTarget else { return }
        keyTarget?.focusChanged(false); keyTarget = k; k?.focusChanged(true)
    }

    // MARK: Files

    func open(_ url: URL, with app: String? = nil) {
        launch(app ?? AppCatalog.app(for: url), argument: Files.relative(url))
    }

    // MARK: Session

    func save() {
        if let d = try? JSONEncoder().encode(wm) { UserDefaults.standard.set(d, forKey: "session") }
    }
    private func restore() {
        guard let d = UserDefaults.standard.data(forKey: "session"), let old = try? JSONDecoder().decode(WindowManager.self, from: d) else { return }
        while wm.spaceCount < old.spaceCount { wm.addSpace() }
        for w in old.windows {
            guard let info = AppCatalog.info(w.appID), info.restorable else { continue }
            wm.switchSpace(w.space)
            guard let app = launch(w.appID, argument: w.argument) else { continue }
            let id = app.windowID
            wm.setFrame(id, w.normalFrame, savedIn: old.area)
            if case .snapped(let z) = w.placement { wm.snap(id, z) }
            if w.minimized { wm.minimize(id) }
        }
        wm.switchSpace(old.currentSpace)
        changed()
    }

    // MARK: Dialogs

    func alert(_ title: String, _ message: String) { view.showDialog(DialogView(title: title, message: message, buttons: [("OK", .filled, {})])) }
    func confirm(_ title: String, _ message: String, action: String, destructive: Bool = false, _ then: @escaping () -> Void) {
        view.showDialog(DialogView(title: title, message: message, buttons: [("Cancel", .plain, {}), (action, destructive ? .danger : .filled, then)]))
    }
    func prompt(_ title: String, _ message: String = "", value: String = "", secure: Bool = false, action: String = "OK", _ then: @escaping (String) -> Void) {
        let f = DeskField("", text: value, secure: secure); f.selectAll()
        view.showDialog(DialogView(title: title, message: message, content: f, focus: f, buttons: [("Cancel", .plain, {}), (action, .filled, { then(f.text) })]))
    }
    func toast(_ s: String, symbol: String = "checkmark.circle") { view.showToast(s, symbol: symbol) }
}
