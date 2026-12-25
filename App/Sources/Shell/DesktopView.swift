import DeskCore
import UIKit

final class DesktopView: UIView, PointerTarget {
    static let taskbarHeight: CGFloat = 48
    unowned let desktop: Desktop
    private let wallpaper = WallpaperView(), windowLayer = UIView(), overlay = PassthroughView(), cursorView = CursorView()
    private let taskbar = UIView(), taskButtons = UIStackView(), spaceButtons = UIStackView(), clock = UIButton(type: .custom), status = label("", size: 12, color: Theme.dim)
    private let snapPreview = UIView(), tooltip = PaddedLabel()
    private var windows: [UUID: WindowView] = [:]
    private var launcher: LauncherView?, menu: MenuView?, dialogs: [DialogView] = [], switcher: SwitcherView?, notices: NoticePanel?
    private var clockTimer: Timer?, tooltipTimer: Timer?
    private(set) var notifications: [(date: Date, text: String, symbol: String)] = []

    init(desktop: Desktop) {
        self.desktop = desktop
        super.init(frame: CGRect(x: 0, y: 0, width: 1280, height: 720))
        clipsToBounds = true
        for v in [wallpaper, windowLayer, snapPreview, taskbar, overlay, tooltip, cursorView] { addSubview(v) }
        snapPreview.isHidden = true; snapPreview.isUserInteractionEnabled = false; snapPreview.layer.cornerRadius = 12; snapPreview.layer.borderWidth = 2
        tooltip.isHidden = true
        buildTaskbar(); applyAppearance()
        clockTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.updateStatus() } }
        UIDevice.current.isBatteryMonitoringEnabled = true
        updateStatus()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func buildTaskbar() {
        let start = DeskButton(symbol: "square.grid.2x2.fill", help: "All apps (⌥ Space)") { [weak self] in self?.toggleLauncher() }
        taskButtons.spacing = 4; spaceButtons.spacing = 2
        let bell = DeskButton(symbol: "bell", help: "Notifications") { [weak self] in self?.toggleNotices() }
        clock.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        clock.addAction(UIAction { [weak self] _ in self?.toggleNotices() }, for: .touchUpInside)
        status.setContentCompressionResistancePriority(.required, for: .horizontal)
        let s = stack(.horizontal, [start, taskButtons, spacer(), spaceButtons, status, bell, clock], spacing: 8, align: .center, insets: .init(top: 0, left: 10, bottom: 0, right: 14))
        taskbar.pin(s)
    }

    /// Pixels drawn per desktop point. Every view below follows it, web pages included.
    func setRendering(scale: CGFloat) {
        let k = max((scale * 100).rounded() / 100, 0.5)
        if traitOverrides.contains(UITraitDisplayScale.self), traitOverrides.displayScale == k { return }
        traitOverrides.displayScale = k
    }

    func applyAppearance() {
        overrideUserInterfaceStyle = Settings.shared.dark ? .dark : .light
        taskbar.backgroundColor = Theme.panel
        wallpaper.index = Settings.shared.wallpaper
        snapPreview.layer.borderColor = Theme.accent.cgColor; snapPreview.backgroundColor = Theme.accent.withAlphaComponent(0.18)
        clock.setTitleColor(Theme.text, for: .normal)
        updateStatus(); sync()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = Self.taskbarHeight
        [wallpaper, windowLayer, overlay].forEach { $0.frame = bounds }
        taskbar.frame = CGRect(x: 0, y: bounds.height - h, width: bounds.width, height: h)
        desktop.wm.setArea(CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height - h))
        layoutWindows(animated: false); layoutOverlays()
    }
    private func layoutOverlays() {
        launcher?.frame = CGRect(x: 10, y: max(10, bounds.height - Self.taskbarHeight - 570), width: min(620, bounds.width - 20), height: min(560, bounds.height - Self.taskbarHeight - 20))
        notices?.frame = CGRect(x: bounds.width - 350, y: 10, width: 340, height: bounds.height - Self.taskbarHeight - 20)
        for d in dialogs { d.superview?.frame = bounds }
        switcher?.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    // MARK: Windows

    func addWindow(_ app: DeskApp, _ info: AppInfo) {
        let w = WindowView(app: app, info: info)
        windows[app.windowID] = w
        windowLayer.addSubview(w)
        if let s = desktop.wm[app.windowID] { w.frame = desktop.wm.frame(of: s) }
        w.layoutIfNeeded()
    }
    func removeWindow(_ id: UUID) { windows.removeValue(forKey: id)?.removeFromSuperview() }

    func layoutWindows(animated: Bool) {
        let wm = desktop.wm
        guard wm.windows.contains(where: { s in windows[s.id].map { $0.frame != wm.frame(of: s) } ?? false }) else { return }
        let apply = {
            for s in wm.windows { if let v = self.windows[s.id] { let f = wm.frame(of: s); if v.frame != f { v.frame = f; v.layoutIfNeeded() } } }
        }
        animated && !UIAccessibility.isReduceMotionEnabled && !Settings.shared.smooth ? UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseOut, .allowUserInteraction], animations: apply) : apply()
    }

    /// Makes the view hierarchy match the window manager.
    func sync() {
        guard desktop.view != nil else { return }
        let wm = desktop.wm, focus = wm.focused?.id
        for (i, s) in wm.windows.enumerated() {
            guard let v = windows[s.id] else { continue }
            v.isHidden = s.minimized || s.space != wm.currentSpace
            if windowLayer.subviews.firstIndex(of: v) != i { windowLayer.insertSubview(v, at: i) }
            v.update(s, focused: s.id == focus)
        }
        layoutWindows(animated: true)
        syncTaskbar()
        guard spaceItems != [wm.spaceCount, wm.currentSpace, Settings.shared.accent] else { return }
        spaceItems = [wm.spaceCount, wm.currentSpace, Settings.shared.accent]
        spaceButtons.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for n in 0..<wm.spaceCount {
            let b = DeskButton("\(n + 1)", help: "Desktop \(n + 1)") { [desktop] in desktop.wm.switchSpace(n); desktop.changed() }
            b.isActive = n == wm.currentSpace; spaceButtons.addArrangedSubview(b)
        }
        spaceButtons.addArrangedSubview(DeskButton(symbol: "plus", help: "New desktop") { [desktop] in desktop.perform(.newSpace) })
    }

    private var taskItems: [String] = [], spaceItems: [Int] = []
    private func syncTaskbar() {
        let wm = desktop.wm
        let pinned = ["files", "browser", "editor", "terminal"]
        let here = wm.windows.filter { $0.space == wm.currentSpace }
        var ids = pinned
        for w in here where !ids.contains(w.appID) { ids.append(w.appID) }
        let key = ids.map { id in id + here.filter { $0.appID == id }.map { "\($0.id)\($0.title)\($0.minimized)" }.sorted().joined() + "\(wm.focused?.appID == id)" }
        guard key != taskItems else { return }
        taskItems = key; hideTooltip()
        taskButtons.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for id in ids {
            guard let info = AppCatalog.info(id) else { continue }
            let open = here.filter { $0.appID == id }
            let b = TaskButton(info: info, count: open.count, focused: wm.focused?.appID == id)
            b.onClick = { [desktop, weak self, weak b] right in
                guard let self, let b else { return }
                let at = CGPoint(x: b.convert(b.bounds, to: self).minX, y: self.bounds.height - Self.taskbarHeight - 4)
                if right {
                    var m = [MenuItem("New window", "plus.rectangle") { desktop.launch(id) }]
                    if !open.isEmpty { m.append(MenuItem("Close all", "xmark", destructive: true) { open.forEach { desktop.close($0.id) } }) }
                    self.showMenu(m, at: at, above: true)
                } else if open.isEmpty { desktop.launch(id) } else if open.count == 1 { desktop.toggleFromTaskbar(open[0].id) } else {
                    self.showMenu(open.map { w in MenuItem(w.title, info.symbol, checked: wm.focused?.id == w.id) { desktop.focusWindow(w.id) } }, at: at, above: true)
                }
            }
            taskButtons.addArrangedSubview(b)
        }
    }

    func activateWindow(containing v: UIView) {
        var n: UIView? = v
        while let x = n { if let w = x as? WindowView { desktop.focusWindow(w.app.windowID); return }; n = x.superview }
    }

    private func updateStatus() {
        let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate(Settings.shared.clock24 ? "EEE d MMM HH:mm" : "EEE d MMM h:mm a")
        clock.setTitle(f.string(from: Date()), for: .normal)
        let l = UIDevice.current.batteryLevel
        status.text = l <= 0 ? "" : "\(Int(l * 100))%" + (UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full ? " charging" : "")
    }

    // Right-click on the empty desktop.
    func pointer(_ e: PointerEvent) -> Bool {
        guard e.phase == .down, e.button == .right else { return false }
        showMenu([MenuItem("New text file", "doc.badge.plus") { [desktop] in desktop.launch("editor") }, MenuItem("Open Files", "folder") { [desktop] in desktop.launch("files") },
                  MenuItem("Next wallpaper", "photo") { Settings.shared.wallpaper = (Settings.shared.wallpaper + 1) % WallpaperView.palettes.count },
                  .divider, MenuItem("Settings", "gearshape") { [desktop] in desktop.launch("settings") }], at: e.location)
        return true
    }
    override func hitTest(_ p: CGPoint, with e: UIEvent?) -> UIView? {
        guard let h = super.hitTest(p, with: e) else { return nil }
        return h === windowLayer || h === overlay ? wallpaper : h
    }

    // MARK: Cursor

    func placeCursor(_ p: CGPoint) { cursorView.center = p }
    func setCursor(_ s: CursorStyle) { cursorView.style = s }

    // MARK: Snap preview, tooltips, toasts

    var snapPreviewVisible: Bool { !snapPreview.isHidden }
    func showSnapPreview(_ z: SnapZone?) {
        guard let z else { snapPreview.isHidden = true; return }
        snapPreview.isHidden = false; snapPreview.frame = z.frame(in: desktop.wm.area).insetBy(dx: 8, dy: 8)
    }
    func showTooltip(_ t: String, for v: UIView) {
        tooltipTimer?.invalidate()
        tooltipTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self, weak v] _ in MainActor.assumeIsolated {
            guard let self, let v, v.window != nil else { return }
            self.tooltip.text = t; self.tooltip.isHidden = false; self.tooltip.sizeToFit()
            let r = v.convert(v.bounds, to: self), s = self.tooltip.bounds.size
            let y = r.maxY + 6 + s.height > self.bounds.height ? r.minY - s.height - 6 : r.maxY + 6
            self.tooltip.frame = CGRect(x: min(max(4, r.midX - s.width / 2), self.bounds.width - s.width - 4), y: y, width: s.width, height: s.height)
        } }
    }
    func hideTooltip() { tooltipTimer?.invalidate(); tooltip.isHidden = true }

    func showToast(_ s: String, symbol: String) {
        notifications.insert((Date(), s, symbol), at: 0); if notifications.count > 50 { notifications.removeLast() }
        let icon = UIImageView(image: UIImage(systemName: symbol)); icon.tintColor = Theme.accent; icon.width(18)
        let box = card(stack(.horizontal, [icon, label(s, lines: 3)], spacing: 10, align: .center, insets: .init(top: 11, left: 14, bottom: 11, right: 16)))
        box.isUserInteractionEnabled = false; overlay.addSubview(box)
        let size = box.systemLayoutSizeFitting(CGSize(width: 340, height: 0), withHorizontalFittingPriority: .defaultLow, verticalFittingPriority: .fittingSizeLevel)
        let w = min(max(size.width, 180), 360)
        box.frame = CGRect(x: bounds.width - w - 14, y: bounds.height - Self.taskbarHeight - size.height - 14, width: w, height: size.height)
        UIAccessibility.post(notification: .announcement, argument: s)
        UIView.animate(withDuration: 0.3, delay: 3.2, options: [], animations: { box.alpha = 0 }) { _ in box.removeFromSuperview() }
    }

    // MARK: Popups

    var launcherOpen: Bool { launcher != nil }

    /// Closes light-dismiss popups when the press lands outside them. Returns true when the press is consumed.
    func dismissPopups(outside p: CGPoint) -> Bool {
        if let m = menu, !m.frame.contains(p) { closeMenu(); return true }
        if menu != nil { return false }
        if !dialogs.isEmpty { return false }
        if let l = launcher, !l.frame.contains(p) { toggleLauncher(); return p.y < bounds.height - Self.taskbarHeight || p.x < 60 }
        if let n = notices, !n.frame.contains(p) { n.removeFromSuperview(); notices = nil; return true }
        return false
    }

    func showMenu(_ items: [MenuItem], at p: CGPoint, above: Bool = false) {
        closeMenu()
        hideTooltip()
        let m = MenuView(items: items) { [weak self] in self?.closeMenu() }
        let s = m.preferredSize(maxHeight: bounds.height - 16)
        var o = CGPoint(x: p.x, y: above ? p.y - s.height : p.y)
        if o.y + s.height > bounds.height - 8 { o.y = max(8, min(p.y, bounds.height) - s.height) }
        o.x = min(max(4, o.x), bounds.width - s.width - 4); o.y = max(8, o.y)
        m.frame = CGRect(origin: o, size: s)
        overlay.addSubview(m); menu = m
    }
    func closeMenu() { menu?.removeFromSuperview(); menu = nil }

    func showDialog(_ d: DialogView) {
        closeMenu()
        let shade = UIView(frame: bounds); shade.backgroundColor = UIColor.black.withAlphaComponent(0.4)
        d.translatesAutoresizingMaskIntoConstraints = false; shade.addSubview(d)
        NSLayoutConstraint.activate([d.centerXAnchor.constraint(equalTo: shade.centerXAnchor), d.centerYAnchor.constraint(equalTo: shade.centerYAnchor), d.widthAnchor.constraint(equalToConstant: d.preferredWidth),
                                     d.heightAnchor.constraint(lessThanOrEqualTo: shade.heightAnchor, constant: -60)])
        overlay.addSubview(shade); dialogs.append(d); shade.layoutIfNeeded()
        d.onClose = { [weak self, weak shade, weak d] in
            guard let self else { return }
            shade?.removeFromSuperview(); self.dialogs.removeAll { $0 === d }
            self.desktop.setKeyTarget(self.dialogs.last?.focus ?? self.desktop.activeApp?.keyTarget, remember: false)
        }
        desktop.setKeyTarget(d.focus, remember: false)
        UIAccessibility.post(notification: .screenChanged, argument: d)
    }

    func toggleLauncher() {
        closeMenu()
        if let l = launcher { l.removeFromSuperview(); launcher = nil; desktop.setKeyTarget(desktop.activeApp?.keyTarget, remember: false); return }
        let l = LauncherView { [weak self] in if self?.launcher != nil { self?.toggleLauncher() } }
        launcher = l; overlay.addSubview(l); layoutOverlays(); l.layoutIfNeeded()
        desktop.setKeyTarget(l.field, remember: false)
    }
    private func toggleNotices() {
        if let n = notices { n.removeFromSuperview(); notices = nil; return }
        let n = NoticePanel(items: notifications) { [weak self] in self?.notifications = []; self?.toggleNotices() }
        notices = n; overlay.addSubview(n); layoutOverlays()
    }

    // MARK: Switcher

    func stepSwitcher(_ d: Int) {
        if switcher == nil {
            let list = desktop.wm.switcherOrder
            guard !list.isEmpty else { return }
            let s = SwitcherView(windows: list); switcher = s; overlay.addSubview(s); layoutOverlays()
        }
        switcher?.step(d)
        if !desktop.router.modifiers.contains(.option) { commitSwitcher() }
    }
    func commitSwitcher() {
        guard let s = switcher else { return }
        switcher = nil; s.removeFromSuperview()
        if let id = s.current { desktop.wm.focus(id); desktop.changed() }
    }

    /// Popups get first refusal on keys. Returns true when consumed.
    func handleOverlayKey(_ k: KeyPress) -> Bool {
        if let m = menu { return m.key(k) || true }
        if let d = dialogs.last { return d.key(k) }
        if switcher != nil, k.code == .escape { switcher?.removeFromSuperview(); switcher = nil; return true }
        if let l = launcher, k.code == .escape { _ = l; toggleLauncher(); return true }
        return false
    }
    var hasDialog: Bool { !dialogs.isEmpty }
}

final class PassthroughView: UIView {
    override func hitTest(_ p: CGPoint, with e: UIEvent?) -> UIView? { let h = super.hitTest(p, with: e); return h === self ? nil : h }
}
final class PaddedLabel: UILabel {
    override init(frame: CGRect) {
        super.init(frame: frame); font = .systemFont(ofSize: 12); textColor = .white; backgroundColor = Theme.hex(0x111317); layer.cornerRadius = 5; clipsToBounds = true
        textAlignment = .center; isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError() }
    override func sizeThatFits(_ s: CGSize) -> CGSize { let z = super.sizeThatFits(s); return CGSize(width: z.width + 14, height: z.height + 8) }
}

func card(_ content: UIView) -> UIView {
    let v = UIView(); v.backgroundColor = Theme.panel; v.layer.cornerRadius = 12; v.layer.cornerCurve = .continuous
    v.layer.shadowColor = UIColor.black.cgColor; v.layer.shadowOpacity = 0.4; v.layer.shadowRadius = 20; v.layer.shadowOffset = .init(width: 0, height: 8)
    v.pin(content); return v
}

final class WallpaperView: UIView {
    static let palettes: [(String, [UInt32])] = [("Dusk", [0x1D2B4F, 0x54426B, 0xB5665F]), ("Fjord", [0x0D2B36, 0x1F5560, 0x7FA79A]), ("Moss", [0x18261C, 0x3B5A3A, 0xA3A867]),
                                                 ("Paper", [0xE6E1D6, 0xD3CDBF, 0xBDB9AE]), ("Slate", [0x23272F, 0x2E343F, 0x3D4654]), ("Black", [0, 0, 0])]
    var index = 0 { didSet { apply() } }
    override class var layerClass: AnyClass { CAGradientLayer.self }
    override init(frame: CGRect) { super.init(frame: frame); apply() }
    required init?(coder: NSCoder) { fatalError() }
    private func apply() {
        let g = layer as! CAGradientLayer
        g.colors = Self.palettes[min(max(index, 0), Self.palettes.count - 1)].1.map { Theme.hex($0).cgColor }
        g.startPoint = CGPoint(x: 0.2, y: 0); g.endPoint = CGPoint(x: 0.8, y: 1)
    }
}

final class CursorView: UIView {
    var style: CursorStyle = .arrow { didSet { if style != oldValue { setNeedsDisplay() } } }
    init() { super.init(frame: CGRect(x: 0, y: 0, width: 48, height: 48)); isOpaque = false; backgroundColor = .clear; isUserInteractionEnabled = false }
    required init?(coder: NSCoder) { fatalError() }
    // The hot spot is always the centre of the view.
    override func draw(_ rect: CGRect) {
        guard style != .hidden, let c = UIGraphicsGetCurrentContext() else { return }
        c.translateBy(x: 24, y: 24); c.setShadow(offset: .init(width: 0, height: 1), blur: 3, color: UIColor.black.withAlphaComponent(0.5).cgColor)
        let p = UIBezierPath()
        func poly(_ pts: [(CGFloat, CGFloat)]) { p.move(to: CGPoint(x: pts[0].0, y: pts[0].1)); pts.dropFirst().forEach { p.addLine(to: CGPoint(x: $0.0, y: $0.1)) }; p.close() }
        switch style {
        case .text: poly([(-4, -9), (4, -9), (4, -7), (1, -7), (1, 7), (4, 7), (4, 9), (-4, 9), (-4, 7), (-1, 7), (-1, -7), (-4, -7)])
        case .resizeH, .resizeV, .resizeD1, .resizeD2:
            c.rotate(by: style == .resizeV ? .pi / 2 : style == .resizeD1 ? .pi / 4 : style == .resizeD2 ? -.pi / 4 : 0)
            poly([(-10, 0), (-5, -5), (-5, -1.5), (5, -1.5), (5, -5), (10, 0), (5, 5), (5, 1.5), (-5, 1.5), (-5, 5)])
        case .hand, .arrow, .hidden: poly([(0, 0), (0, 17), (4, 13.4), (6.8, 19.6), (9.6, 18.4), (6.9, 12.4), (12.2, 12.2)])
        }
        (style == .hand ? Theme.accent : UIColor.black).setFill(); UIColor.white.setStroke(); p.lineWidth = 1.5; p.lineJoinStyle = .round
        p.fill(); p.stroke()
    }
}

final class TaskButton: UIView, PointerTarget {
    var onClick: ((Bool) -> Void)?
    private let info: AppInfo, base: UIColor
    init(info: AppInfo, count: Int, focused: Bool) {
        self.info = info; base = focused ? Theme.hover : .clear
        super.init(frame: .zero)
        layer.cornerRadius = 8; backgroundColor = base
        let i = UIImageView(image: UIImage(systemName: info.symbol)); i.contentMode = .center; i.tintColor = .white
        i.preferredSymbolConfiguration = .init(pointSize: 14, weight: .medium); i.backgroundColor = Theme.hex(info.color); i.layer.cornerRadius = 7; i.frame = CGRect(x: 7, y: 4, width: 28, height: 28); addSubview(i)
        for n in 0..<min(count, 3) {
            let total = CGFloat(min(count, 3)) * 7 - 3, d = UIView(frame: CGRect(x: 21 - total / 2 + CGFloat(n) * 7, y: 35, width: 4, height: 3))
            d.backgroundColor = focused ? Theme.accent : Theme.faint; d.layer.cornerRadius = 1.5; addSubview(d)
        }
        width(42).height(40)
        isAccessibilityElement = true; accessibilityLabel = info.name + (count > 0 ? ", \(count) open" : "")
    }
    required init?(coder: NSCoder) { fatalError() }
    func pointer(_ e: PointerEvent) -> Bool {
        switch e.phase {
        case .enter: backgroundColor = Theme.hover; Desktop.shared.view.showTooltip(info.name, for: self)
        case .exit: backgroundColor = base; Desktop.shared.view.hideTooltip()
        case .up: if bounds.contains(Desktop.shared.view.convert(e.location, to: self)) { onClick?(e.button == .right) }
        default: break
        }
        return true
    }
    func cursor(at p: CGPoint) -> CursorStyle? { .hand }
}

final class MenuView: UIView, PointerTarget, ScrollTarget {
    private let items: [MenuItem], done: () -> Void, scroll = UIScrollView()
    private var rowViews: [UIView] = [], lit: Int?, height: CGFloat = 0, width: CGFloat = 180
    init(items: [MenuItem], done: @escaping () -> Void) {
        self.items = items; self.done = done
        super.init(frame: .zero)
        backgroundColor = Theme.panel; layer.cornerRadius = 9; layer.borderWidth = 1; layer.borderColor = Theme.line.cgColor
        layer.shadowColor = UIColor.black.cgColor; layer.shadowOpacity = 0.35; layer.shadowRadius = 12; layer.shadowOffset = .init(width: 0, height: 4)
        width = min(420, max(180, (items.map { ($0.title as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 14)]).width }.max() ?? 0) + 72))
        scroll.showsVerticalScrollIndicator = false; addSubview(scroll)
        var y: CGFloat = 5
        for i in items {
            let v = UIView()
            if i.separator {
                v.frame = CGRect(x: 10, y: y + 4, width: width - 20, height: 1); v.backgroundColor = Theme.line; y += 9
            } else {
                v.frame = CGRect(x: 5, y: y, width: width - 10, height: 30); v.layer.cornerRadius = 6
                let color = i.destructive ? Theme.danger : Theme.text
                let icon = UIImageView(image: UIImage(systemName: i.checked ? "checkmark" : i.symbol ?? "")); icon.tintColor = i.destructive ? color : Theme.dim; icon.contentMode = .scaleAspectFit; icon.frame = CGRect(x: 9, y: 7, width: 16, height: 16)
                let l = label(i.title, color: color); l.frame = CGRect(x: 34, y: 0, width: width - 50, height: 30); l.lineBreakMode = .byTruncatingMiddle
                v.addSubview(icon); v.addSubview(l); v.alpha = i.enabled ? 1 : 0.4; y += 30
                v.isAccessibilityElement = true; v.accessibilityLabel = i.title; v.accessibilityTraits = .button
            }
            scroll.addSubview(v); rowViews.append(v)
        }
        height = y + 5
    }
    required init?(coder: NSCoder) { fatalError() }
    func preferredSize(maxHeight: CGFloat) -> CGSize { CGSize(width: width, height: min(height, maxHeight)) }
    override func layoutSubviews() { scroll.frame = bounds; scroll.contentSize = CGSize(width: width, height: height) }
    func scroll(dx: CGFloat, dy: CGFloat) -> Bool { scroll.contentOffset.y = min(max(0, scroll.contentOffset.y + dy), max(0, height - bounds.height)); return true }
    private func light(_ n: Int?) {
        if let l = lit { rowViews[l].backgroundColor = .clear }
        lit = n; if let n { rowViews[n].backgroundColor = Theme.hover; scroll.scrollRectToVisible(rowViews[n].frame, animated: false) }
    }
    private func fire(_ n: Int) { let i = items[n]; guard i.enabled, !i.separator else { return }; done(); i.action() }
    func pointer(_ e: PointerEvent) -> Bool {
        let p = Desktop.shared.view.convert(e.location, to: scroll), n = rowViews.indices.first { !items[$0].separator && rowViews[$0].frame.contains(p) }
        switch e.phase {
        case .exit: light(nil)
        case .up: if let n { fire(n) }
        default: if n != lit { light(n) }
        }
        return true
    }
    func key(_ k: KeyPress) -> Bool {
        let ok = items.indices.filter { !items[$0].separator && items[$0].enabled }
        switch k.code {
        case .escape: done()
        case .down: light(ok.first { $0 > (lit ?? -1) } ?? ok.first)
        case .up: light(ok.last { $0 < (lit ?? items.count) } ?? ok.last)
        case .enter, .space: if let l = lit { fire(l) }
        default: return false
        }
        return true
    }
}

final class DialogView: UIView {
    enum Kind { case plain, filled, danger }
    let focus: KeyTarget?; var preferredWidth: CGFloat = 400
    var onClose: (() -> Void)?
    private let primary: () -> Void, cancel: () -> Void
    /// Return a message to keep the dialog open and show why.
    var validate: (() -> String?)?
    private let problem = label("", size: 13, color: Theme.danger, lines: 0)

    init(title: String, message: String, content: UIView? = nil, focus: KeyTarget? = nil, buttons: [(String, Kind, () -> Void)]) {
        self.focus = focus; primary = buttons.last?.2 ?? {}; cancel = buttons.first?.2 ?? {}
        super.init(frame: .zero)
        var views: [UIView] = [label(title, size: 17, weight: .semibold, lines: 0)]
        if !message.isEmpty { views.append(label(message, color: Theme.dim, lines: 0)) }
        if let content { views.append(content) }
        problem.isHidden = true; views.append(problem)
        let row = buttons.enumerated().map { i, b in
            DeskButton(b.0, kind: b.1 == .filled ? .filled : b.1 == .danger ? .danger : .plain) { [weak self] in i == buttons.count - 1 ? self?.accept() : self?.finish(b.2) }
        }
        views.append(stack(.horizontal, [spacer()] + row, spacing: 8))
        pin(card(stack(.vertical, views, spacing: 14, insets: .init(top: 20, left: 22, bottom: 18, right: 22))))
        accessibilityViewIsModal = true
    }
    required init?(coder: NSCoder) { fatalError() }
    private func finish(_ f: () -> Void) { onClose?(); f() }
    func dismiss() { finish({}) }
    private func accept() {
        if let p = validate?() { problem.text = p; problem.isHidden = false; return }
        finish(primary)
    }
    func key(_ k: KeyPress) -> Bool {
        switch k.code {
        case .escape: finish(cancel); return true
        case .enter where !(focus is TextViewDriver): accept(); return true
        case .tab: nextField(k.modifiers.contains(.shift)); return true
        default:
            if let t = Desktop.shared.keyTarget { if !t.key(k), let s = k.text { t.insert(s) } }
            return true
        }
    }
    private func nextField(_ back: Bool) {
        var all: [DeskField] = []
        func walk(_ v: UIView) { if v.isHidden { return }; if let f = v as? DeskField { all.append(f) }; v.subviews.forEach(walk) }
        walk(self)
        guard !all.isEmpty else { return }
        let i = all.firstIndex { $0 === Desktop.shared.keyTarget } ?? -1
        let n = all[(i + (back ? -1 : 1) + all.count) % all.count]
        n.selectAll(); Desktop.shared.setKeyTarget(n, remember: false)
    }
}

final class LauncherView: UIView {
    let field = DeskField("Search apps, files, or the web")
    private let list = ListView(empty: "No matches", rowHeight: 46), done: () -> Void
    init(done: @escaping () -> Void) {
        self.done = done
        super.init(frame: .zero)
        list.singleClickOpens = true
        pin(card(stack(.vertical, [field, list], spacing: 10, insets: .init(top: 14, left: 14, bottom: 10, right: 14))))
        list.onOpen = { [weak self] r in self?.open(r.id) }
        field.onChange = { [weak self] _ in self?.refresh() }
        field.onSubmit = { [weak self] _ in if let r = self?.list.selected.first { self?.open(r.id) } }
        field.onKey = { [weak self] k in [.up, .down].contains(k.code) ? self?.list.key(k) ?? false : false }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func refresh() {
        let q = field.text.trimmingCharacters(in: .whitespaces).lowercased()
        var rows = AppCatalog.all.filter { q.isEmpty || $0.name.lowercased().contains(q) || $0.group.rawValue.lowercased().hasPrefix(q) }
            .sorted { a, b in q.isEmpty ? false : a.name.lowercased().hasPrefix(q) && !b.name.lowercased().hasPrefix(q) }
            .map { ListRow(id: "app:" + $0.id, title: $0.name, symbol: $0.symbol, detail: $0.group.rawValue, tint: Theme.icon($0.color)) }
        if !q.isEmpty {
            if let v = try? Calculator.evaluate(q), Double(q) == nil { rows.insert(ListRow(id: "calc:" + Calculator.format(v), title: Calculator.format(v), symbol: "equal", detail: "Press Return to copy"), at: 0) }
            rows += Files.search(q, limit: 12).map { ListRow(id: "file:" + Files.relative($0), title: $0.lastPathComponent, symbol: Files.symbol($0), detail: Files.relative($0.deletingLastPathComponent())) }
            rows.append(ListRow(id: "web:" + field.text, title: "Search the web for “\(field.text)”", symbol: "magnifyingglass", detail: "Opens in Browser"))
        }
        list.rows = rows; if let f = rows.first { list.setSelection([f.id]) }
    }
    private func open(_ id: String) {
        done()
        let p = id.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init), d = Desktop.shared
        switch p[0] {
        case "app": d.launch(p[1])
        case "file": d.open(Files.url(p[1]))
        case "calc": UIPasteboard.general.string = p[1]; d.toast("Copied \(p[1])")
        default: d.launch("browser", argument: p[1])
        }
    }
}

final class SwitcherView: UIView {
    private let ids: [UUID]; private var index = 0, tiles: [UIView] = []
    var current: UUID? { ids.indices.contains(index) ? ids[index] : nil }
    init(windows: [WindowState]) {
        let list = Array(windows.prefix(8)); ids = list.map(\.id)
        super.init(frame: CGRect(x: 0, y: 0, width: CGFloat(list.count) * 128 + 20, height: 118))
        backgroundColor = Theme.panel; layer.cornerRadius = 14; isUserInteractionEnabled = false
        for (i, w) in list.enumerated() {
            let t = UIView(frame: CGRect(x: 10 + CGFloat(i) * 128, y: 10, width: 124, height: 98)); t.layer.cornerRadius = 10; t.layer.borderWidth = 2
            let info = AppCatalog.info(w.appID), icon = UIImageView(image: UIImage(systemName: info?.symbol ?? "app")); icon.tintColor = Theme.icon(info?.color ?? 0x888888); icon.contentMode = .scaleAspectFit; icon.frame = CGRect(x: 44, y: 16, width: 36, height: 36)
            let l = label(w.title, size: 12); l.textAlignment = .center; l.frame = CGRect(x: 6, y: 64, width: 112, height: 20)
            t.addSubview(icon); t.addSubview(l); addSubview(t); tiles.append(t)
        }
        paint()
    }
    required init?(coder: NSCoder) { fatalError() }
    func step(_ d: Int) { index = (index + d + ids.count) % ids.count; paint() }
    private func paint() { for (i, t) in tiles.enumerated() { t.layer.borderColor = (i == index ? Theme.accent : .clear).cgColor; t.backgroundColor = i == index ? Theme.hover : .clear } }
}

final class NoticePanel: UIView {
    init(items: [(date: Date, text: String, symbol: String)], clear: @escaping () -> Void) {
        super.init(frame: .zero)
        let list = ListView(empty: "No notifications", rowHeight: 48), f = RelativeDateTimeFormatter()
        list.rows = items.enumerated().map { ListRow(id: "\($0.offset)", title: $0.element.text, symbol: $0.element.symbol, detail: f.localizedString(for: $0.element.date, relativeTo: Date())) }
        list.empty.isHidden = !items.isEmpty
        let head = stack(.horizontal, [label("Notifications", size: 16, weight: .semibold), spacer(), DeskButton("Clear", action: clear)], align: .center, insets: .init(top: 0, left: 8, bottom: 0, right: 0))
        pin(card(stack(.vertical, [head, list], insets: .init(top: 12, left: 8, bottom: 8, right: 8))))
    }
    required init?(coder: NSCoder) { fatalError() }
}
