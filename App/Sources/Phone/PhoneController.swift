import DeskCore
import GameController
import UIKit

/// The phone's screen while docked: trackpad, on-screen keyboard and quick keys.
final class PhoneController: UIViewController {
    private let pad = TrackpadView(), keys = KeyCaptureView()
    private let status = label("", size: 15, weight: .semibold, color: .white), hint = label("", size: 13, color: Theme.hex(0x9AA1AD), lines: 0)
    private var modifierButtons: [(KeyModifiers, UIButton)] = [], sticky: KeyModifiers = []
    private var previewButton: UIButton!, reconnectButton: UIButton!, mouseButton: UIButton!
    let mouse = MouseView()
    private var wantsControls = false
    private let display = DisplayRegistration()
    private var retries: [Timer] = [], sleepTimer: Timer?, wasOn = false
    private var router: InputRouter { Desktop.shared.router }

    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        Desktop.shared.phone = self
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = Theme.hex(0x0C0D10)
        keys.router = router; keys.onTyped = { [weak self] in self?.releaseSticky() }
        view.addSubview(keys)

        previewButton = key("On phone", "iphone") { [weak self] in self?.showOnPhone() }
        reconnectButton = key(nil, "arrow.clockwise") { [weak self] in guard let self else { return }; DisplayLog.add("reconnect tapped"); self.display.register(on: self) }
        reconnectButton.accessibilityLabel = "Reconnect display"
        mouseButton = key("Mouse", "computermouse") { [weak self] in self?.wantsControls = false; self?.refresh() }
        let settings = key(nil, "gearshape") { Desktop.shared.launch("settings") }
        settings.accessibilityLabel = "Settings"
        let top = stack(.vertical, [stack(.horizontal, [status, spacer(), previewButton, reconnectButton, mouseButton, settings], align: .center), hint], spacing: 4)
        func press(_ c: KeyCode) -> () -> Void { { [weak self] in guard let self else { return }; let k = KeyPress(c, c == .enter ? "\n" : c == .tab ? "\t" : "", self.sticky); self.router.key(k); self.router.keyUp(k); self.releaseSticky() } }
        let row1 = [key("esc", nil, press(.escape)), key("tab", nil, press(.tab))] + [("ctrl", KeyModifiers.control), ("opt", .option), ("cmd", .command), ("shift", .shift)].map { t, m in
            let b = key(t, nil) { [weak self] in self?.toggle(m) }; modifierButtons.append((m, b)); return b
        }
        let arrows = [("arrow.left", KeyCode.left, "Left"), ("arrow.down", .down, "Down"), ("arrow.up", .up, "Up"), ("arrow.right", .right, "Right")].map { s, c, n in let b = key(nil, s, press(c)); b.accessibilityLabel = n; return b }
        let row2 = [labeledKey("square.grid.2x2.fill", "All apps") { Desktop.shared.perform(.launcher) }, labeledKey("rectangle.on.rectangle", "Next window") { Desktop.shared.perform(.switcherNext) }] + arrows
            + [labeledKey("keyboard", "Keyboard") { [weak self] in self?.toggleKeyboard() }]
        let rows = [row1, row2].map { r -> UIStackView in let s = stack(.horizontal, r, spacing: 6); s.distribution = .fillEqually; s.height(46); return s }
        let left = click("Click", .left), right = click("Right click", .right)
        let clicks = stack(.horizontal, [left, right], spacing: 6); clicks.distribution = .fillEqually; clicks.height(56)
        pad.router = router
        let all = stack(.vertical, [top, pad, clicks] + rows, spacing: 8)
        all.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(all)
        let g = view.safeAreaLayoutGuide
        let bottom = all.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -8); bottom.priority = .defaultHigh
        NSLayoutConstraint.activate([all.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 10), all.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -10),
                                     all.topAnchor.constraint(equalTo: g.topAnchor, constant: 8), bottom, all.bottomAnchor.constraint(lessThanOrEqualTo: g.bottomAnchor, constant: -8)])
        mouse.router = router; mouse.isHidden = true; view.pin(mouse)
        mouse.onControls = { [weak self] in self?.wantsControls = true; self?.refresh() }
        for n in [DisplayScene.changed, .GCMouseDidConnect, .GCMouseDidDisconnect, .GCKeyboardDidConnect, .GCKeyboardDidDisconnect] {
            NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: n, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(becameActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        display.register(on: self)
        refresh()
    }
    override func viewDidAppear(_ a: Bool) { super.viewDidAppear(a); keys.becomeFirstResponder() }

    /// iOS doesn't always offer the display again after a drop, so ask again a few times.
    private func recover(after delays: [Double]) {
        retries.forEach { $0.invalidate() }
        retries = delays.map { s in Timer.scheduledTimer(withTimeInterval: s, repeats: false) { [weak self] _ in MainActor.assumeIsolated {
            guard let self, DisplayScene.connected == 0, UIApplication.shared.applicationState == .active, self.presentedViewController == nil else { return }
            self.display.register(on: self)
        } } }
    }
    @objc private func becameActive() { if DisplayScene.connected == 0 { recover(after: [0.5, 3]) } }

    @objc private func refresh() {
        let on = DisplayScene.connected > 0
        // Locking the phone ends the display session, so stay awake while connected and for a while after a drop.
        sleepTimer?.invalidate()
        if on || wasOn { UIApplication.shared.isIdleTimerDisabled = true }
        if on { retries.forEach { $0.invalidate() }; retries = [] } else if wasOn {
            recover(after: [1, 3, 7, 15, 30])
            sleepTimer = Timer.scheduledTimer(withTimeInterval: 180, repeats: false) { _ in MainActor.assumeIsolated { UIApplication.shared.isIdleTimerDisabled = false } }
        }
        wasOn = on
        status.text = on ? "Desktop connected" : "No display"
        var h = on ? "Drag to move, tap to click, two fingers to scroll" : "Connect a monitor by USB-C or AirPlay. If it was connected, tap the reload button."
        if on, GCMouse.current != nil { h = "Mouse connected" }
        if on, GCKeyboard.coalesced != nil { h += GCMouse.current != nil ? ", keyboard connected" : ". Keyboard connected" }
        hint.text = h
        previewButton.isHidden = on; reconnectButton.isHidden = on
        let hasMouse = !GCMouse.mice().isEmpty
        if !hasMouse { wantsControls = false; mouse.disconnected() }
        mouseButton.isHidden = !(on && hasMouse); mouse.isHidden = !(on && hasMouse) || wantsControls
        if on, presentedViewController is OnPhoneController { dismiss(animated: true) }
        GCMouse.mice().forEach(attach)
    }

    private func attach(_ m: GCMouse) {
        guard let i = m.mouseInput else { return }
        m.handlerQueue = .main
        let r = router, v = mouse
        i.mouseMovedHandler = { _, dx, dy in MainActor.assumeIsolated {
            // On the phone's own screen, iOS's pointer is the one to follow.
            guard DisplayScene.connected > 0 else { return }
            v.bridge.mouseMoved(); let s = CGFloat(Settings.shared.pointerSpeed); r.move(by: CGSize(width: CGFloat(dx) * s, height: -CGFloat(dy) * s))
        } }
        let bind: (GCControllerButtonInput?, PointerButton) -> Void = { b, which in b?.pressedChangedHandler = { _, _, down in MainActor.assumeIsolated { if DisplayScene.connected > 0 { v.hardware(which, down: down) } } } }
        bind(i.leftButton, .left); bind(i.rightButton, .right); bind(i.middleButton, .middle)
        i.scroll.valueChangedHandler = { _, x, y in MainActor.assumeIsolated { guard DisplayScene.connected > 0 else { return }; v.reportsScroll = true; let s: CGFloat = Settings.shared.naturalScroll ? 1 : -1; r.scroll(dx: -CGFloat(x) * 12 * s, dy: -CGFloat(y) * 12 * s) } }
    }

    private func showOnPhone() {
        let c = OnPhoneController(); c.modalPresentationStyle = .fullScreen; present(c, animated: true)
    }
    private func toggleKeyboard() { keys.showsKeyboard.toggle(); keys.becomeFirstResponder(); keys.reloadInputViews() }

    private func toggle(_ m: KeyModifiers) { sticky.formSymmetricDifference(m); applySticky() }
    private func applySticky() {
        router.setModifiers(sticky); keys.sticky = sticky
        for (m, b) in modifierButtons { b.configuration?.background.backgroundColor = sticky.contains(m) ? Theme.accent : Theme.hex(0x22252B); b.accessibilityTraits = sticky.contains(m) ? [.button, .selected] : .button }
    }
    private func releaseSticky() { if !sticky.isEmpty { sticky = []; applySticky() } }

    private func key(_ t: String?, _ symbol: String?, _ action: @escaping () -> Void) -> UIButton {
        var c = UIButton.Configuration.plain()
        c.title = t; c.image = symbol.flatMap { UIImage(systemName: $0) }; c.imagePadding = 6; c.baseForegroundColor = .white
        c.background.backgroundColor = Theme.hex(0x22252B); c.background.cornerRadius = 9; c.contentInsets = .init(top: 8, leading: 8, bottom: 8, trailing: 8)
        c.titleTextAttributesTransformer = .init { var a = $0; a.font = .systemFont(ofSize: 14, weight: .medium); return a }
        c.titleLineBreakMode = .byTruncatingTail
        return UIButton(configuration: c, primaryAction: UIAction { _ in UIImpactFeedbackGenerator(style: .light).impactOccurred(); action() })
    }
    private func labeledKey(_ s: String, _ name: String, _ a: @escaping () -> Void) -> UIButton { let b = key(nil, s, a); b.accessibilityLabel = name; return b }
    private func click(_ t: String, _ which: PointerButton) -> UIButton {
        let b = key(t, nil) {}
        b.addAction(UIAction { [router] _ in router.button(which, down: true) }, for: .touchDown)
        for e in [UIControl.Event.touchUpInside, .touchUpOutside, .touchCancel] { b.addAction(UIAction { [router] _ in router.button(which, down: false) }, for: e) }
        return b
    }
}

/// Covers the phone while a mouse is in use. iOS turns mouse clicks into taps wherever its own pointer happens to be on the
/// phone, so every point of the screen has to count as the mouse button.
final class MouseView: UIView {
    weak var router: InputRouter?
    var bridge = MouseBridge(), reportsScroll = false, onControls: (() -> Void)?
    private var touches: Set<UITouch> = [], last = CGPoint.zero, logged = false
    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true; backgroundColor = .black
        let icon = UIImageView(image: UIImage(systemName: "computermouse", withConfiguration: UIImage.SymbolConfiguration(pointSize: 34))); icon.tintColor = Theme.hex(0x9AA1AD); icon.contentMode = .center
        let t = label("Mouse connected", size: 17, weight: .semibold, color: .white), h = label("Click anywhere. For a right click, you can also hold Control.\nTap with two fingers for the phone's controls.", size: 14, color: Theme.hex(0x9AA1AD), lines: 0)
        t.textAlignment = .center; h.textAlignment = .center
        let s = stack(.vertical, [icon, t, h], spacing: 10); s.isUserInteractionEnabled = false; s.translatesAutoresizingMaskIntoConstraints = false; addSubview(s)
        NSLayoutConstraint.activate([s.centerXAnchor.constraint(equalTo: centerXAnchor), s.centerYAnchor.constraint(equalTo: centerYAnchor), s.widthAnchor.constraint(equalTo: widthAnchor, constant: -56)])
        let wheel = UIPanGestureRecognizer(target: self, action: #selector(wheel)); wheel.allowedScrollTypesMask = .all; wheel.allowedTouchTypes = []; addGestureRecognizer(wheel)
        isAccessibilityElement = true; accessibilityLabel = "Mouse connected"; accessibilityHint = "Shows the phone's controls"
    }
    required init?(coder: NSCoder) { fatalError() }
    override func accessibilityActivate() -> Bool { onControls?(); return true }

    func hardware(_ b: PointerButton, down: Bool) { if bridge.button(b.rawValue, down: down) { router?.button(b, down: down) } }
    func disconnected() { for b in bridge.disconnect() { PointerButton(rawValue: b).map { router?.button($0, down: false) } }; reportsScroll = false; logged = false; touches = [] }
    func tapBegan(secondary: Bool) {
        let b: PointerButton = secondary || router?.modifiers.contains(.control) == true ? .right : .left
        if bridge.tapBegan(b.rawValue) { router?.button(b, down: true) }
    }
    func tapEnded() { if let b = bridge.tapEnded().flatMap(PointerButton.init) { router?.button(b, down: false) } }
    func showControls() { if bridge.tapEnded() != nil { router?.cancel() }; onControls?() }

    @objc private func wheel(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self); g.setTranslation(.zero, in: self)
        if !reportsScroll { router?.scroll(dx: -t.x, dy: -t.y) }
    }
    override func touchesBegan(_ t: Set<UITouch>, with e: UIEvent?) {
        touches.formUnion(t)
        if touches.count > 1 { touches = []; showControls(); return }
        guard let x = t.first else { return }
        last = x.location(in: self)
        if !logged { logged = true; DisplayLog.add("mouse click came as touch type \(x.type.rawValue), buttons \(e?.buttonMask.rawValue ?? 0), reports buttons \(bridge.reportsButtons)") }
        tapBegan(secondary: e?.buttonMask.contains(.secondary) == true)
    }
    override func touchesMoved(_ t: Set<UITouch>, with e: UIEvent?) {
        guard let x = t.first else { return }
        let p = x.location(in: self), s = CGFloat(Settings.shared.pointerSpeed)
        if let d = bridge.tapMoved(dx: p.x - last.x, dy: p.y - last.y) { router?.move(by: CGSize(width: d.dx * s, height: d.dy * s)) }
        last = p
    }
    override func touchesEnded(_ t: Set<UITouch>, with e: UIEvent?) { touches.subtract(t); tapEnded() }
    override func touchesCancelled(_ t: Set<UITouch>, with e: UIEvent?) { touchesEnded(t, with: e) }
}

/// iOS 27 shows the desktop only while a visible screen holds one of these registrations.
final class DisplayRegistration {
    private var handle: AnyObject?
    private weak var owner: UIViewController?
    func register(on c: UIViewController) {
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 27.0, *) {
            if let h = handle as? UISceneAccessoryRegistration, let owner { DisplayLog.add("asking iOS for the display again, available \(h.isAvailable)"); owner.unregisterSceneAccessory(h) }
            let h = c.registerSceneAccessory(.externalNonInteractive(sceneConfiguration: AppDelegate.displayConfiguration(.windowExternalDisplayNonInteractive)))
            h.isEnabled = true; handle = h; owner = c
        }
        #endif
    }
}

/// Runs the desktop on the phone's own screen, for use without a monitor.
final class OnPhoneController: UIViewController {
    private let host = DesktopHost(), touch = DirectTouchView(), keys = KeyCaptureView(), display = DisplayRegistration()
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var prefersStatusBarHidden: Bool { true }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black; host.fixedSize = CGSize(width: 1100, height: 510)
        // This screen covers the trackpad, which would otherwise end its registration.
        display.register(on: self)
        addChild(host); view.pin(host.view); host.didMove(toParent: self); view.pin(touch)
        keys.router = Desktop.shared.router; view.addSubview(keys)
        let kb = DeskButton(symbol: "keyboard", kind: .filled, help: "Keyboard") { [weak self] in self?.keys.showsKeyboard.toggle(); self?.keys.becomeFirstResponder(); self?.keys.reloadInputViews() }
        let x = DeskButton(symbol: "xmark", kind: .filled, help: "Close desktop") { [weak self] in self?.dismiss(animated: true) }
        let s = stack(.vertical, [x, kb], spacing: 8); s.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(s)
        NSLayoutConstraint.activate([s.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -6), s.topAnchor.constraint(equalTo: view.topAnchor, constant: 10)])
    }
    override func viewDidAppear(_ a: Bool) { super.viewDidAppear(a); keys.becomeFirstResponder() }
}

/// Relative trackpad: tap, two-finger tap, tap-and-drag, two-finger scroll, three-finger swipes.
final class TrackpadView: UIView {
    weak var router: InputRouter?
    private var active: [UITouch: CGPoint] = [:], start = 0.0, travel: CGFloat = 0, most = 0, lastTap = 0.0, dragging = false, swiped = false, swipe = CGPoint.zero
    private var momentum: CADisplayLink?, velocity = CGSize.zero, lastMove = 0.0
    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true; backgroundColor = Theme.hex(0x15171B); layer.cornerRadius = 16; layer.borderWidth = 1; layer.borderColor = Theme.hex(0x2A2E35).cgColor
        isAccessibilityElement = true; accessibilityLabel = "Trackpad"; accessibilityTraits = .allowsDirectInteraction
        setContentHuggingPriority(.init(1), for: .vertical); setContentCompressionResistancePriority(.init(1), for: .vertical)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func touchesBegan(_ t: Set<UITouch>, with e: UIEvent?) {
        momentum?.invalidate(); momentum = nil
        if active.isEmpty {
            start = CACurrentMediaTime(); travel = 0; most = 0; swiped = false; swipe = .zero; velocity = .zero
            // A touch right after a tap starts a drag.
            if start - lastTap < 0.28 { dragging = true; router?.button(.left, down: true) }
        }
        for x in t { active[x] = x.location(in: self) }
        most = max(most, active.count)
    }
    override func touchesMoved(_ t: Set<UITouch>, with e: UIEvent?) {
        guard !active.isEmpty else { return }
        var d = CGSize.zero
        for x in t { guard let o = active[x] else { continue }; let p = x.location(in: self); d.width += p.x - o.x; d.height += p.y - o.y; active[x] = p }
        let n = CGFloat(active.count); d.width /= n; d.height /= n
        travel += hypot(d.width, d.height)
        let now = CACurrentMediaTime()
        switch active.count {
        case 1 where most == 1 || dragging:
            // Slow movement is precise, fast movement covers the screen.
            let v = hypot(d.width, d.height) / CGFloat(max(now - lastMove, 1 / 120)), gain = CGFloat(Settings.shared.pointerSpeed) * (0.7 + min(v / 700, 2.2))
            router?.move(by: CGSize(width: d.width * gain, height: d.height * gain))
        case 2:
            let s: CGFloat = Settings.shared.naturalScroll ? -1.6 : 1.6
            velocity = CGSize(width: d.width * s, height: d.height * s)
            if travel > 6 { router?.scroll(dx: velocity.width, dy: velocity.height) }
        case 3 where !swiped:
            swipe.x += d.width; swipe.y += d.height
            if abs(swipe.x) > 60 { swiped = true; Desktop.shared.perform(swipe.x < 0 ? .nextSpace : .previousSpace) } else if swipe.y < -60 { swiped = true; Desktop.shared.perform(.launcher) } else if swipe.y > 60 { swiped = true; Desktop.shared.perform(.showDesktop) }
        default: break
        }
        lastMove = now
    }
    override func touchesEnded(_ t: Set<UITouch>, with e: UIEvent?) {
        let was = active.count
        for x in t { active[x] = nil }
        let now = CACurrentMediaTime()
        if was == 2, active.count < 2, now - lastMove < 0.05, hypot(velocity.width, velocity.height) > 3 { coast() }
        guard active.isEmpty else { return }
        if dragging {
            dragging = false; router?.button(.left, down: false)
            lastTap = travel < 8 && now - start < 0.2 ? now : 0
        } else if travel < 10, now - start < 0.25 {
            if most == 1 { router?.click(); lastTap = now } else if most == 2 { router?.click(.right) }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }
    override func touchesCancelled(_ t: Set<UITouch>, with e: UIEvent?) {
        active = [:]; if dragging { dragging = false; router?.button(.left, down: false) }
    }
    private func coast() { momentum = CADisplayLink(target: self, selector: #selector(glide)); momentum?.add(to: .main, forMode: .common) }
    @objc private func glide() {
        velocity.width *= 0.94; velocity.height *= 0.94
        if hypot(velocity.width, velocity.height) < 0.4 { momentum?.invalidate(); momentum = nil; return }
        router?.scroll(dx: velocity.width, dy: velocity.height)
    }
}

/// Maps touches straight onto the desktop beneath, for previewing without an external display.
final class DirectTouchView: UIView {
    private var scrolling = false, last = CGPoint.zero, hold: Timer?
    override init(frame: CGRect) {
        super.init(frame: frame); isMultipleTouchEnabled = true
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(wheel)); pan.allowedScrollTypesMask = .all; pan.allowedTouchTypes = []; addGestureRecognizer(pan)
    }
    required init?(coder: NSCoder) { fatalError() }
    private func at(_ p: CGPoint) -> CGPoint { convert(p, to: Desktop.shared.view) }
    @objc private func hover(_ g: UIHoverGestureRecognizer) { Desktop.shared.router.move(to: at(g.location(in: self))) }
    @objc private func wheel(_ g: UIPanGestureRecognizer) { let t = g.translation(in: self); g.setTranslation(.zero, in: self); Desktop.shared.router.scroll(dx: -t.x, dy: -t.y) }
    override func touchesBegan(_ t: Set<UITouch>, with e: UIEvent?) {
        let all = e?.allTouches?.count ?? 1, p = t.first!.location(in: self), r = Desktop.shared.router!
        if all == 2 { hold?.invalidate(); scrolling = true; last = p; r.button(.left, down: false); return }
        r.move(to: at(p))
        if e?.buttonMask.contains(.secondary) == true { r.click(.right); return }
        r.button(.left, down: true)
        if t.first!.type == .direct { hold = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { _ in MainActor.assumeIsolated { r.button(.left, down: false); r.click(.right) } } }
    }
    override func touchesMoved(_ t: Set<UITouch>, with e: UIEvent?) {
        let p = t.first!.location(in: self), r = Desktop.shared.router!
        if scrolling { r.scroll(dx: (last.x - p.x) / 2, dy: (last.y - p.y) / 2); last = p; return }
        let q = at(p); if hypot(q.x - r.position.x, q.y - r.position.y) > 6 { hold?.invalidate() }
        r.move(to: q)
    }
    override func touchesEnded(_ t: Set<UITouch>, with e: UIEvent?) {
        hold?.invalidate()
        if scrolling { if (e?.allTouches?.count ?? 0) <= t.count { scrolling = false }; return }
        Desktop.shared.router.button(.left, down: false)
    }
    override func touchesCancelled(_ t: Set<UITouch>, with e: UIEvent?) { touchesEnded(t, with: e) }
}

/// Collects hardware key presses and on-screen typing on the phone's window, which is the only one iOS sends them to.
final class KeyCaptureView: UIView, UIKeyInput {
    weak var router: InputRouter?
    var onTyped: (() -> Void)?, sticky: KeyModifiers = [], showsKeyboard = false
    private var held: (press: KeyPress, timer: Timer)?, handled: (text: String, time: Double) = ("", 0)
    override var canBecomeFirstResponder: Bool { true }
    override var inputView: UIView? { showsKeyboard ? nil : UIView() }
    var autocorrectionType: UITextAutocorrectionType = .no, autocapitalizationType: UITextAutocapitalizationType = .none
    var smartQuotesType: UITextSmartQuotesType = .no, smartDashesType: UITextSmartDashesType = .no, spellCheckingType: UITextSpellCheckingType = .no
    var keyboardAppearance: UIKeyboardAppearance = .dark
    var hasText: Bool { true }

    func insertText(_ t: String) {
        // A hardware press already went through pressesBegan.
        if t == handled.text, CACurrentMediaTime() - handled.time < 0.05 { return }
        router?.type(t); onTyped?()
    }
    func deleteBackward() {
        if handled.text == "\u{8}", CACurrentMediaTime() - handled.time < 0.05 { return }
        let k = KeyPress(.backspace, "", sticky); router?.key(k); router?.keyUp(k); onTyped?()
    }

    private func modifiers(_ f: UIKeyModifierFlags) -> KeyModifiers {
        var m: KeyModifiers = []
        if f.contains(.shift) { m.insert(.shift) }; if f.contains(.control) { m.insert(.control) }
        if f.contains(.alternate) { m.insert(.option) }; if f.contains(.command) { m.insert(.command) }
        return m
    }
    override func pressesBegan(_ p: Set<UIPress>, with e: UIPressesEvent?) {
        var rest = p
        for x in p {
            guard let k = x.key else { continue }
            rest.remove(x)
            router?.setModifiers(modifiers(k.modifierFlags).union(sticky))
            let code = KeyCode(rawValue: k.keyCode.rawValue)
            guard code.rawValue < 0xE0, code.rawValue != 0x39 else { router?.key(KeyPress(code)); continue }
            let special = code.domKey != nil || k.characters.hasPrefix("UIKeyInput")
            // With Control or Option held, shortcuts need the plain character.
            let press = KeyPress(code, special ? "" : k.characters, modifiers(k.modifierFlags).union(sticky))
            handled = (code == .backspace ? "\u{8}" : k.characters == "\r" ? "\n" : k.characters, CACurrentMediaTime())
            router?.key(press); onTyped?()
            held?.timer.invalidate()
            let fire = Date(timeIntervalSinceNow: 0.42), t = Timer(fire: fire, interval: 0.035, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.router?.key(press) } }
            RunLoop.main.add(t, forMode: .common); held = (press, t)
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: e) }
    }
    override func pressesEnded(_ p: Set<UIPress>, with e: UIPressesEvent?) {
        for x in p {
            guard let k = x.key else { continue }
            let code = KeyCode(rawValue: k.keyCode.rawValue)
            if held?.press.code == code { held?.timer.invalidate(); held = nil }
            router?.keyUp(KeyPress(code)); router?.setModifiers(modifiers(k.modifierFlags).union(sticky))
        }
    }
    override func pressesCancelled(_ p: Set<UIPress>, with e: UIPressesEvent?) { held?.timer.invalidate(); held = nil; pressesEnded(p, with: e) }
}
