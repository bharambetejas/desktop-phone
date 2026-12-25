import Foundation

/// Turns what an iPhone reports about a mouse into single, clean button presses.
///
/// Movement comes from the mouse itself, but iOS may turn its clicks into taps on the phone's screen. Depending on the
/// mouse and settings, a click arrives as a tap, as a button press, or as both.
public struct MouseBridge {
    /// The mouse has reported a button itself, so taps are only echoes of it.
    public private(set) var reportsButtons = false
    private var down: Set<Int> = [], tapButton: Int?, moved = false, travel = (x: 0.0, y: 0.0), following = false
    public init() {}

    /// Returns whether to pass the change on.
    public mutating func button(_ b: Int, down isDown: Bool) -> Bool {
        reportsButtons = true
        return isDown ? down.insert(b).inserted : down.remove(b) != nil
    }
    public mutating func tapBegan(_ b: Int) -> Bool {
        moved = false; travel = (0, 0); following = false
        guard !reportsButtons, down.insert(b).inserted else { return false }
        tapButton = b; return true
    }
    /// Returns the button to release, if the tap still holds one.
    public mutating func tapEnded() -> Int? {
        guard let b = tapButton else { return nil }
        tapButton = nil; return down.remove(b) == nil ? nil : b
    }
    public mutating func mouseMoved() { moved = true; following = false }
    /// Movement of a held tap. Only used when the mouse itself stays silent while its button is held.
    public mutating func tapMoved(dx: Double, dy: Double) -> (dx: Double, dy: Double)? {
        guard tapButton != nil, !moved else { return nil }
        if following { return (dx, dy) }
        travel.x += dx; travel.y += dy
        guard (travel.x * travel.x + travel.y * travel.y).squareRoot() > 12 else { return nil }
        following = true; return (travel.x, travel.y)
    }
    /// Forgets the mouse and returns the buttons that were still held.
    public mutating func disconnect() -> [Int] { let d = down.sorted(); self = MouseBridge(); return d }
}
