import CoreGraphics
import Foundation

public struct WindowState: Codable, Identifiable, Equatable, Sendable {
    public enum Placement: Codable, Equatable, Sendable { case normal, snapped(SnapZone) }
    public let id: UUID
    public var appID: String
    public var title: String
    /// Free-floating frame; also where the window returns when un-snapped.
    public var normalFrame: CGRect
    public var placement: Placement = .normal
    public var minimized = false
    public var space = 0
    public var minSize: CGSize
    /// App-defined restore data, e.g. an open file or URL.
    public var argument: String?
}

/// Pure window-management state. The UI renders whatever this says.
public struct WindowManager: Codable, Sendable {
    /// Back-to-front order.
    public private(set) var windows: [WindowState] = []
    public private(set) var area: CGRect
    public private(set) var spaceCount = 1
    public private(set) var currentSpace = 0
    private var cascade = 0

    public init(area: CGRect) { self.area = area }

    public subscript(id: UUID) -> WindowState? { windows.first { $0.id == id } }
    public var visible: [WindowState] { windows.filter { $0.space == currentSpace && !$0.minimized } }
    public var focused: WindowState? { visible.last }

    public func frame(of w: WindowState) -> CGRect {
        switch w.placement {
        case .normal: return w.normalFrame
        case .snapped(let z): return z.frame(in: area)
        }
    }

    private mutating func edit(_ id: UUID, _ f: (inout WindowState) -> Void) {
        guard let i = windows.firstIndex(where: { $0.id == id }) else { return }
        f(&windows[i])
    }

    @discardableResult
    public mutating func open(appID: String, title: String, size: CGSize,
                              minSize: CGSize = CGSize(width: 260, height: 180), argument: String? = nil) -> UUID {
        let s = CGSize(width: min(size.width, area.width), height: min(size.height, area.height))
        let step = CGFloat(cascade % 8) * 28
        cascade += 1
        let origin = CGPoint(x: area.midX - s.width / 2 - 60 + step, y: area.midY - s.height / 2 - 60 + step)
        let w = WindowState(id: UUID(), appID: appID, title: title,
                            normalFrame: clamp(CGRect(origin: origin, size: s)),
                            space: currentSpace, minSize: minSize, argument: argument)
        windows.append(w)
        return w.id
    }

    public mutating func close(_ id: UUID) { windows.removeAll { $0.id == id } }

    /// Brings a window to the front, un-minimizing and switching spaces as needed.
    public mutating func focus(_ id: UUID) {
        guard let i = windows.firstIndex(where: { $0.id == id }) else { return }
        var w = windows.remove(at: i)
        w.minimized = false
        currentSpace = w.space
        windows.append(w)
    }

    public mutating func minimize(_ id: UUID) { edit(id) { $0.minimized = true } }
    public mutating func setTitle(_ id: UUID, _ t: String) { edit(id) { $0.title = t } }
    public mutating func setArgument(_ id: UUID, _ a: String?) { edit(id) { $0.argument = a } }

    public mutating func snap(_ id: UUID, _ zone: SnapZone?) {
        edit(id) { $0.placement = zone.map { .snapped($0) } ?? .normal }
    }

    public mutating func toggleMaximize(_ id: UUID) {
        edit(id) { $0.placement = $0.placement == .snapped(.maximized) ? .normal : .snapped(.maximized) }
    }

    /// Keyboard snapping: combines the current zone with an arrow direction.
    public mutating func snap(_ id: UUID, toward d: ResizeEdge) {
        guard let w = self[id] else { return }
        var zone: SnapZone?
        if case .snapped(let z) = w.placement { zone = z }
        if d == .bottom, zone == nil { minimize(id); return }
        let next: SnapZone?
        switch (zone, d) {
        case (.left, .top), (.bottomLeft, .top): next = zone == .left ? .topLeft : .left
        case (.left, .bottom), (.topLeft, .bottom): next = zone == .left ? .bottomLeft : .left
        case (.right, .top), (.bottomRight, .top): next = zone == .right ? .topRight : .right
        case (.right, .bottom), (.topRight, .bottom): next = zone == .right ? .bottomRight : .right
        case (.topLeft, .right): next = .topRight
        case (.topRight, .left): next = .topLeft
        case (.bottomLeft, .right): next = .bottomRight
        case (.bottomRight, .left): next = .bottomLeft
        case (.left, .right), (.right, .left): next = nil
        case (_, .left): next = .left
        case (_, .right): next = .right
        case (_, .top): next = .maximized
        default: next = nil
        }
        snap(id, next)
    }

    /// Moves a window. A snapped window pops back to its normal size under the pointer.
    public mutating func move(_ id: UUID, to origin: CGPoint) {
        let a = area
        edit(id) {
            $0.placement = .normal
            $0.normalFrame.origin = Self.keepReachable(CGRect(origin: origin, size: $0.normalFrame.size), a).origin
        }
    }

    public mutating func resize(_ id: UUID, from start: CGRect, edges: ResizeEdge, by d: CGSize) {
        let a = area
        edit(id) { w in
            var minX = start.minX, minY = start.minY, maxX = start.maxX, maxY = start.maxY
            if edges.contains(.left) { minX = min(minX + d.width, maxX - w.minSize.width) }
            if edges.contains(.right) { maxX = max(maxX + d.width, minX + w.minSize.width) }
            if edges.contains(.top) { minY = max(a.minY, min(minY + d.height, maxY - w.minSize.height)) }
            if edges.contains(.bottom) { maxY = max(maxY + d.height, minY + w.minSize.height) }
            w.placement = .normal
            w.normalFrame = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
    }

    /// Adapts everything to a new display size.
    public mutating func setArea(_ new: CGRect) {
        guard new != area, new.width > 0, new.height > 0 else { return }
        let old = area
        area = new
        for i in windows.indices {
            var f = windows[i].normalFrame
            if old.width > 0, old.height > 0 {
                f.origin.x = new.minX + (f.minX - old.minX) * new.width / old.width
                f.origin.y = new.minY + (f.minY - old.minY) * new.height / old.height
            }
            windows[i].normalFrame = clamp(f)
        }
    }

    /// Restores a saved frame, scaling its position when it came from a different display.
    public mutating func setFrame(_ id: UUID, _ frame: CGRect, savedIn old: CGRect) {
        guard let i = windows.firstIndex(where: { $0.id == id }) else { return }
        var f = frame
        if old.width > 0, old.height > 0 {
            f.origin.x = area.minX + (f.minX - old.minX) * area.width / old.width
            f.origin.y = area.minY + (f.minY - old.minY) * area.height / old.height
        }
        windows[i].normalFrame = clamp(f)
    }

    // MARK: Spaces

    public mutating func addSpace() { spaceCount += 1; currentSpace = spaceCount - 1 }

    public mutating func removeSpace(_ n: Int) {
        guard spaceCount > 1, (0..<spaceCount).contains(n) else { return }
        for i in windows.indices where windows[i].space >= n && windows[i].space > 0 { windows[i].space -= 1 }
        spaceCount -= 1
        if currentSpace >= n && currentSpace > 0 { currentSpace -= 1 }
    }

    public mutating func switchSpace(_ n: Int) { if (0..<spaceCount).contains(n) { currentSpace = n } }

    public mutating func send(_ id: UUID, toSpace n: Int) {
        guard (0..<spaceCount).contains(n) else { return }
        edit(id) { $0.space = n }
    }

    /// Most-recent-first list for the Alt-Tab switcher.
    public var switcherOrder: [WindowState] { windows.filter { $0.space == currentSpace }.reversed() }

    // MARK: Helpers

    private func clamp(_ f: CGRect) -> CGRect {
        var r = f
        r.size.width = min(r.width, area.width); r.size.height = min(r.height, area.height)
        r.origin.x = min(max(r.minX, area.minX), area.maxX - r.width)
        r.origin.y = min(max(r.minY, area.minY), area.maxY - r.height)
        return r
    }

    /// Windows may hang off the sides, but the title bar must stay grabbable.
    static func keepReachable(_ f: CGRect, _ area: CGRect) -> CGRect {
        var r = f
        r.origin.x = min(max(r.minX, area.minX - r.width + 80), area.maxX - 80)
        r.origin.y = min(max(r.minY, area.minY), area.maxY - 34)
        return r
    }
}
