import DeskCore
import UIKit

/// Chrome around one app: title bar, buttons, resize edges.
final class WindowView: UIView, PointerTarget {
    static let titleHeight: CGFloat = 34, edge: CGFloat = 5
    let app: DeskApp, info: AppInfo
    private let title = label("", size: 13, weight: .medium), bar = UIView(), body = UIView()
    private var maxButton: DeskButton!
    private enum Drag { case move(CGPoint), resize(ResizeEdge, CGRect, CGPoint) }
    private var drag: Drag?
    private var desktop: Desktop { .shared }
    private var id: UUID { app.windowID }

    init(app: DeskApp, info: AppInfo) {
        self.app = app; self.info = info
        super.init(frame: .zero)
        layer.shadowColor = UIColor.black.cgColor; layer.shadowOpacity = 0.35; layer.shadowRadius = 16; layer.shadowOffset = .init(width: 0, height: 6)
        body.layer.cornerRadius = 10; body.layer.cornerCurve = .continuous; body.clipsToBounds = true
        body.layer.borderWidth = 1; body.backgroundColor = Theme.window
        addSubview(body)
        let icon = UIImageView(image: UIImage(systemName: info.symbol)); icon.tintColor = Theme.icon(info.color); icon.contentMode = .scaleAspectFit; icon.width(16)
        let id = app.windowID
        maxButton = DeskButton(symbol: "square", help: "Maximize") { Desktop.shared.focusWindow(id); Desktop.shared.perform(.toggleMaximize) }
        let buttons = [DeskButton(symbol: "minus", help: "Minimize") { Desktop.shared.wm.minimize(id); Desktop.shared.changed() }, maxButton!,
                       DeskButton(symbol: "xmark", help: "Close") { Desktop.shared.close(id) }]
        title.lineBreakMode = .byTruncatingMiddle
        let s = stack(.horizontal, [icon, title, spacer()] + buttons, spacing: 7, align: .center, insets: .init(top: 0, left: 12, bottom: 0, right: 5))
        s.setCustomSpacing(1, after: buttons[0]); s.setCustomSpacing(1, after: buttons[1])
        bar.pin(s); body.addSubview(bar); body.addSubview(app)
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(_ w: WindowState, focused: Bool) {
        title.text = w.title; title.textColor = focused ? Theme.text : Theme.faint
        bar.backgroundColor = focused ? Theme.panel : Theme.window
        body.layer.borderColor = (focused ? Theme.accent.withAlphaComponent(0.55) : Theme.line).resolvedColor(with: traitCollection).cgColor
        let maxed = w.placement == .snapped(.maximized)
        body.layer.cornerRadius = w.placement == .normal ? 10 : 0
        maxButton.configuration?.image = UIImage(systemName: maxed ? "square.on.square" : "square")
        accessibilityLabel = w.title
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        body.frame = bounds
        bar.frame = CGRect(x: 0, y: 0, width: bounds.width, height: Self.titleHeight)
        app.frame = CGRect(x: 0, y: Self.titleHeight, width: bounds.width, height: bounds.height - Self.titleHeight)
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 10).cgPath
    }
    override func point(inside p: CGPoint, with e: UIEvent?) -> Bool { bounds.insetBy(dx: -Self.edge, dy: -Self.edge).contains(p) }
    override func hitTest(_ p: CGPoint, with e: UIEvent?) -> UIView? {
        guard !isHidden, point(inside: p, with: e) else { return nil }
        return edges(p).isEmpty ? super.hitTest(p, with: e) ?? self : self
    }
    private func edges(_ p: CGPoint) -> ResizeEdge {
        guard desktop.wm[id]?.placement == .normal else { return [] }
        return ResizeEdge.hit(p, frame: bounds)
    }
    func cursor(at p: CGPoint) -> CursorStyle? {
        var e = edges(p)
        if case .resize(let x, _, _) = drag { e = x }
        switch e {
        case [.left], [.right]: return .resizeH
        case [.top], [.bottom]: return .resizeV
        case [.left, .top], [.right, .bottom]: return .resizeD1
        case [.right, .top], [.left, .bottom]: return .resizeD2
        default: return nil
        }
    }

    func pointer(_ e: PointerEvent) -> Bool {
        let p = desktop.view.convert(e.location, to: self)
        switch e.phase {
        case .down:
            let r = edges(p)
            if !r.isEmpty, e.button == .left { drag = .resize(r, desktop.wm[id]!.normalFrame, e.location); return true }
            guard p.y < Self.titleHeight else { return true }
            if e.button == .right { desktop.view.showMenu(windowMenu(), at: e.location); return true }
            if e.clicks == 2 { desktop.wm.toggleMaximize(id); desktop.changed(); return true }
            drag = .move(p)
        case .drag:
            switch drag {
            case .move(var grab):
                if desktop.wm[id]?.placement != .normal {
                    // Un-snap so the window hangs from the same relative spot on its title bar.
                    guard abs(e.location.x - desktop.view.convert(grab, from: self).x) + abs(e.location.y - desktop.view.convert(grab, from: self).y) > 6 else { return true }
                    grab.x = (desktop.wm[id]?.normalFrame.width ?? 0) * grab.x / max(bounds.width, 1)
                    drag = .move(grab)
                }
                desktop.wm.move(id, to: CGPoint(x: e.location.x - grab.x, y: e.location.y - grab.y))
                desktop.view.showSnapPreview(SnapZone.hit(e.location, in: desktop.wm.area))
            case .resize(let edges, let start, let from):
                desktop.wm.resize(id, from: start, edges: edges, by: CGSize(width: e.location.x - from.x, height: e.location.y - from.y))
            case nil: break
            }
            if drag != nil { desktop.view.layoutWindows(animated: false) }
        case .up:
            if case .move = drag, desktop.view.snapPreviewVisible, let z = SnapZone.hit(e.location, in: desktop.wm.area) { desktop.wm.snap(id, z) }
            desktop.view.showSnapPreview(nil); drag = nil; desktop.changed()
        default: break
        }
        return true
    }

    func windowMenu() -> [MenuItem] {
        let d = desktop, id = id
        func snap(_ t: String, _ s: String, _ z: SnapZone) -> MenuItem { MenuItem(t, s) { d.wm.snap(id, z); d.focusWindow(id); d.changed() } }
        var m = [snap("Snap left", "rectangle.lefthalf.filled", .left), snap("Snap right", "rectangle.righthalf.filled", .right), snap("Maximize", "rectangle.fill", .maximized),
                 MenuItem("Restore size", "rectangle.center.inset.filled") { d.wm.snap(id, nil); d.changed() }, .divider]
        for n in 0..<d.wm.spaceCount where n != d.wm[id]?.space { m.append(MenuItem("Move to desktop \(n + 1)", "arrow.right.square") { d.wm.send(id, toSpace: n); d.changed() }) }
        return m + [MenuItem("Minimize", "minus") { d.wm.minimize(id); d.changed() }, MenuItem("Close", "xmark", destructive: true) { d.close(id) }]
    }
}
