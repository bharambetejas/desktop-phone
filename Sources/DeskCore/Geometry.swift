import CoreGraphics
import Foundation

public enum SnapZone: String, Codable, Sendable, CaseIterable {
    case left, right, topLeft, topRight, bottomLeft, bottomRight, maximized

    public func frame(in area: CGRect) -> CGRect {
        let w = (area.width / 2).rounded(), h = (area.height / 2).rounded()
        let right = area.minX + w, bottom = area.minY + h
        switch self {
        case .left: return CGRect(x: area.minX, y: area.minY, width: w, height: area.height)
        case .right: return CGRect(x: right, y: area.minY, width: area.width - w, height: area.height)
        case .topLeft: return CGRect(x: area.minX, y: area.minY, width: w, height: h)
        case .topRight: return CGRect(x: right, y: area.minY, width: area.width - w, height: h)
        case .bottomLeft: return CGRect(x: area.minX, y: bottom, width: w, height: area.height - h)
        case .bottomRight: return CGRect(x: right, y: bottom, width: area.width - w, height: area.height - h)
        case .maximized: return area
        }
    }

    /// The zone suggested while dragging a title bar with the pointer at `p`.
    public static func hit(_ p: CGPoint, in area: CGRect, edge: CGFloat = 12, corner: CGFloat = 90) -> SnapZone? {
        let nearLeft = p.x <= area.minX + edge, nearRight = p.x >= area.maxX - edge
        if nearLeft || nearRight {
            if p.y <= area.minY + corner { return nearLeft ? .topLeft : .topRight }
            if p.y >= area.maxY - corner { return nearLeft ? .bottomLeft : .bottomRight }
            return nearLeft ? .left : .right
        }
        return p.y <= area.minY + edge / 2 ? .maximized : nil
    }
}

public struct ResizeEdge: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let left = ResizeEdge(rawValue: 1), right = ResizeEdge(rawValue: 2)
    public static let top = ResizeEdge(rawValue: 4), bottom = ResizeEdge(rawValue: 8)

    /// Which edges of `frame` the point grabs, if any. The grab band straddles the border.
    public static func hit(_ p: CGPoint, frame: CGRect, inside: CGFloat = 4, outside: CGFloat = 5) -> ResizeEdge {
        guard frame.insetBy(dx: -outside, dy: -outside).contains(p) else { return [] }
        var e: ResizeEdge = []
        if p.x < frame.minX + inside { e.insert(.left) } else if p.x > frame.maxX - inside { e.insert(.right) }
        if p.y < frame.minY + inside { e.insert(.top) } else if p.y > frame.maxY - inside { e.insert(.bottom) }
        return e
    }
}
