import DeskCore
import UIKit

enum PointerButton: Int { case left, middle, right }
enum PointerPhase { case enter, move, exit, down, drag, up }
enum CursorStyle: String { case arrow, hand, text, resizeH, resizeV, resizeD1, resizeD2, hidden }

struct PointerEvent {
    var phase: PointerPhase
    /// In desktop coordinates.
    var location: CGPoint
    var delta: CGSize = .zero
    var button: PointerButton = .left
    var clicks = 1
    var modifiers: KeyModifiers = []
}

/// A view that handles the desktop pointer itself. Returning true from `.down` captures drags until `.up`.
protocol PointerTarget: UIView {
    func pointer(_ e: PointerEvent) -> Bool
    func cursor(at p: CGPoint) -> CursorStyle?
}
extension PointerTarget { func cursor(at p: CGPoint) -> CursorStyle? { nil } }

protocol ScrollTarget: UIView { func scroll(dx: CGFloat, dy: CGFloat) -> Bool }

/// Something that receives typing. Shortcuts the target ignores bubble to the app, then the desktop.
protocol KeyTarget: AnyObject {
    func key(_ k: KeyPress) -> Bool
    func keyUp(_ k: KeyPress)
    func insert(_ text: String)
    func focusChanged(_ focused: Bool)
}
extension KeyTarget {
    func keyUp(_ k: KeyPress) {}
    func focusChanged(_ focused: Bool) {}
}

/// iOS sends no events to a non-interactive external scene, so this finds the view under
/// our own cursor and drives it directly.
final class InputRouter {
    unowned let desktop: Desktop
    private(set) var position = CGPoint(x: 200, y: 200)
    private(set) var modifiers: KeyModifiers = []
    private weak var hover: UIView?
    private var captured: (view: UIView, button: PointerButton)?
    private weak var pressedControl: UIControl?
    private var lastClick = (time: 0.0, point: CGPoint.zero, count: 0, button: PointerButton.left)

    init(desktop: Desktop) { self.desktop = desktop }
    private var root: DesktopView { desktop.view }

    // MARK: Pointer

    func move(by d: CGSize) { move(to: CGPoint(x: position.x + d.width, y: position.y + d.height)) }

    func move(to p: CGPoint) {
        let old = position
        position = CGPoint(x: min(max(p.x, 0), root.bounds.width - 1), y: min(max(p.y, 0), root.bounds.height - 1))
        root.placeCursor(position)
        var e = PointerEvent(phase: .move, location: position, delta: CGSize(width: p.x - old.x, height: p.y - old.y), modifiers: modifiers)
        if let c = captured {
            e.phase = .drag; e.button = c.button
            deliver(e, to: c.view)
            return
        }
        let hit = root.hitTest(position, with: nil)
        let target = hit.flatMap { chain($0).first { $0 is PointerTarget } }
        if target !== hover {
            if let h = hover as? PointerTarget { e.phase = .exit; _ = h.pointer(e) }
            hover = target
            if let t = target as? PointerTarget { e.phase = .enter; _ = t.pointer(e) }
            e.phase = .move
        }
        if let t = target as? PointerTarget { _ = t.pointer(e) }
        root.setCursor(cursorStyle(hit))
    }

    private func cursorStyle(_ hit: UIView?) -> CursorStyle {
        guard let hit else { return .arrow }
        for v in chain(hit) {
            if let t = v as? PointerTarget, let s = t.cursor(at: root.convert(position, to: v)) { return s }
            if v is UITextView { return .text }
            if let c = v as? UIControl { return c.isEnabled ? .hand : .arrow }
        }
        return .arrow
    }

    func button(_ b: PointerButton, down: Bool) {
        let now = CACurrentMediaTime()
        if down {
            let near = hypot(position.x - lastClick.point.x, position.y - lastClick.point.y) < 6
            let count = near && now - lastClick.time < 0.4 && lastClick.button == b ? lastClick.count + 1 : 1
            lastClick = (now, position, count, b)
        }
        let e = PointerEvent(phase: down ? .down : .up, location: position, button: b, clicks: lastClick.count, modifiers: modifiers)
        if !down {
            if let c = captured, c.button == b { captured = nil; deliver(e, to: c.view); move(to: position) }
            return
        }
        guard captured == nil else { return }
        if root.dismissPopups(outside: position) { return }
        guard let hit = root.hitTest(position, with: nil) else { return }
        root.activateWindow(containing: hit)
        for v in chain(hit) {
            if let t = v as? PointerTarget {
                if t.pointer(e) {
                    captured = (v, b)
                    if let k = v as? KeyTarget { desktop.setKeyTarget(k) }
                    return
                }
            } else if b == .left, let c = v as? UIControl {
                guard c.isEnabled else { return }
                captured = (c, b); press(c, e); return
            } else if let tv = v as? UITextView {
                captured = (tv, b)
                desktop.setKeyTarget(TextViewDriver.driver(for: tv))
                TextViewDriver.driver(for: tv).pointer(e, at: root.convert(position, to: tv))
                return
            }
        }
    }

    /// Lets go of whatever is pressed, without counting as a click on a button.
    func cancel() {
        guard let c = captured else { return }
        captured = nil
        if let u = c.view as? UIControl { u.isHighlighted = false; u.sendActions(for: .touchUpOutside) } else { deliver(PointerEvent(phase: .up, location: position, button: c.button, clicks: 0, modifiers: modifiers), to: c.view) }
        move(to: position)
    }

    func click(_ b: PointerButton = .left) { button(b, down: true); button(b, down: false) }

    func scroll(dx: CGFloat, dy: CGFloat) {
        guard let hit = root.hitTest(position, with: nil) else { return }
        for v in chain(hit) {
            if let s = v as? ScrollTarget { if s.scroll(dx: dx, dy: dy) { return } } else if let s = v as? UIScrollView, s.isScrollEnabled {
                let i = s.adjustedContentInset
                let maxX = max(-i.left, s.contentSize.width + i.right - s.bounds.width), maxY = max(-i.top, s.contentSize.height + i.bottom - s.bounds.height)
                let p = CGPoint(x: min(max(s.contentOffset.x + dx, -i.left), maxX), y: min(max(s.contentOffset.y + dy, -i.top), maxY))
                if p != s.contentOffset { s.contentOffset = p; s.flashScrollIndicators(); move(to: position); return }
            }
        }
    }

    private func deliver(_ e: PointerEvent, to v: UIView) {
        if let t = v as? PointerTarget { _ = t.pointer(e) } else if let c = v as? UIControl { press(c, e) } else if let tv = v as? UITextView {
            TextViewDriver.driver(for: tv).pointer(e, at: root.convert(e.location, to: tv))
        }
    }

    /// Emulates touch tracking for standard controls.
    private func press(_ c: UIControl, _ e: PointerEvent) {
        let p = root.convert(e.location, to: c), inside = c.bounds.contains(p)
        if let s = c as? UISlider, e.phase != .up {
            let track = s.trackRect(forBounds: s.bounds)
            s.value = s.minimumValue + Float(min(max((p.x - track.minX) / max(track.width, 1), 0), 1)) * (s.maximumValue - s.minimumValue)
            s.sendActions(for: .valueChanged)
            return
        }
        switch e.phase {
        case .down: c.isHighlighted = true; c.sendActions(for: .touchDown)
        case .drag: c.isHighlighted = inside
        case .up:
            c.isHighlighted = false
            guard inside else { c.sendActions(for: .touchUpOutside); return }
            if let s = c as? UISwitch { s.setOn(!s.isOn, animated: true); s.sendActions(for: .valueChanged) } else if let s = c as? UISegmentedControl, s.numberOfSegments > 0 {
                s.selectedSegmentIndex = min(Int(p.x / (s.bounds.width / CGFloat(s.numberOfSegments))), s.numberOfSegments - 1)
                s.sendActions(for: .valueChanged)
            } else { c.sendActions(for: .touchUpInside) }
        default: break
        }
    }

    private func chain(_ v: UIView) -> [UIView] {
        var out: [UIView] = [], n: UIView? = v
        while let x = n, x !== root { out.append(x); n = x.superview }
        return out
    }

    // MARK: Keyboard

    func setModifiers(_ m: KeyModifiers) {
        if modifiers.contains(.option), !m.contains(.option) { root.commitSwitcher() }
        modifiers = m
    }

    func key(_ k: KeyPress) {
        if root.handleOverlayKey(k) { return }
        if let c = Shortcuts.command(for: k) { desktop.perform(c); return }
        if let a = desktop.activeApp, !root.launcherOpen, a.preempt(k) { return }
        if let t = desktop.keyTarget {
            if t.key(k) { return }
            if let text = k.text { t.insert(text); return }
        }
        _ = desktop.activeApp?.shortcut(k)
    }

    func keyUp(_ k: KeyPress) { desktop.keyTarget?.keyUp(k) }

    /// Text without a physical key: dictation, emoji, or the phone's on-screen keyboard.
    func type(_ text: String) {
        for c in text {
            let known = KeyCode.forCharacter(c)
            var m = modifiers
            if known?.shift == true { m.insert(.shift) }
            let k = KeyPress(known?.code ?? .unknown, String(c), m)
            key(k); keyUp(k)
        }
    }
}
