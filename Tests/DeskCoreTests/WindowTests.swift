import CoreGraphics
import Foundation
import Testing
@testable import DeskCore

private let area = CGRect(x: 0, y: 0, width: 1000, height: 800)

@Test func focusRaisesAndRestores() {
    var m = WindowManager(area: area)
    let a = m.open(appID: "a", title: "A", size: CGSize(width: 400, height: 300))
    let b = m.open(appID: "b", title: "B", size: CGSize(width: 400, height: 300))
    #expect(m.focused?.id == b)
    m.minimize(b)
    #expect(m.focused?.id == a)
    m.focus(b)
    #expect(m.focused?.id == b && m[b]?.minimized == false)
    #expect(m.switcherOrder.map(\.id) == [b, a])
}

@Test func openNeverExceedsScreen() {
    var m = WindowManager(area: area)
    for _ in 0..<20 {
        let id = m.open(appID: "a", title: "", size: CGSize(width: 5000, height: 700))
        #expect(area.contains(m.frame(of: m[id]!)))
    }
}

@Test func resizeRespectsMinimumAndAnchorsOppositeEdge() {
    var m = WindowManager(area: area)
    let id = m.open(appID: "a", title: "", size: CGSize(width: 400, height: 300))
    let start = m[id]!.normalFrame
    m.resize(id, from: start, edges: [.left, .top], by: CGSize(width: 9999, height: 9999))
    let f = m[id]!.normalFrame
    #expect(f.width == 260 && f.height == 180)
    #expect(f.maxX == start.maxX && f.maxY == start.maxY)
}

@Test func snapZonesTileExactly() {
    let odd = CGRect(x: 0, y: 0, width: 1001, height: 777)
    #expect(SnapZone.left.frame(in: odd).maxX == SnapZone.right.frame(in: odd).minX)
    #expect(SnapZone.right.frame(in: odd).maxX == odd.maxX)
    #expect(SnapZone.topLeft.frame(in: odd).maxY == SnapZone.bottomLeft.frame(in: odd).minY)
    #expect(SnapZone.hit(CGPoint(x: 0, y: 400), in: area) == .left)
    #expect(SnapZone.hit(CGPoint(x: 999, y: 5), in: area) == .topRight)
    #expect(SnapZone.hit(CGPoint(x: 500, y: 0), in: area) == .maximized)
    #expect(SnapZone.hit(CGPoint(x: 500, y: 400), in: area) == nil)
}

@Test func keyboardSnapping() {
    var m = WindowManager(area: area)
    let id = m.open(appID: "a", title: "", size: CGSize(width: 400, height: 300))
    let before = m[id]!.normalFrame
    m.snap(id, toward: .left); #expect(m[id]!.placement == .snapped(.left))
    m.snap(id, toward: .top); #expect(m[id]!.placement == .snapped(.topLeft))
    m.snap(id, toward: .bottom); #expect(m[id]!.placement == .snapped(.left))
    m.snap(id, toward: .right); #expect(m[id]!.placement == .normal && m[id]!.normalFrame == before)
    m.snap(id, toward: .bottom); #expect(m[id]!.minimized)
}

@Test func titleBarStaysReachable() {
    var m = WindowManager(area: area)
    let id = m.open(appID: "a", title: "", size: CGSize(width: 400, height: 300))
    m.move(id, to: CGPoint(x: -9000, y: -50)); #expect(m[id]!.normalFrame.maxX == 80 && m[id]!.normalFrame.minY == 0)
    m.move(id, to: CGPoint(x: 9000, y: 9000)); #expect(m[id]!.normalFrame.minX == 920 && m[id]!.normalFrame.minY == 766)
}

@Test func displayChangeKeepsWindowsOnScreen() {
    var m = WindowManager(area: CGRect(x: 0, y: 0, width: 2560, height: 1400))
    let id = m.open(appID: "a", title: "", size: CGSize(width: 1500, height: 1200))
    m.move(id, to: CGPoint(x: 1000, y: 200))
    m.setArea(area)
    #expect(area.contains(m[id]!.normalFrame))
}

@Test func spaces() {
    var m = WindowManager(area: area)
    let a = m.open(appID: "a", title: "", size: CGSize(width: 400, height: 300))
    m.addSpace()
    #expect(m.visible.isEmpty)
    let b = m.open(appID: "b", title: "", size: CGSize(width: 400, height: 300))
    m.focus(a); #expect(m.currentSpace == 0)
    m.removeSpace(1); #expect(m[b]!.space == 0 && m.visible.count == 2)
    m.removeSpace(0); #expect(m.spaceCount == 1)
}

@Test func sessionRoundTrips() throws {
    var m = WindowManager(area: area)
    let id = m.open(appID: "a", title: "T", size: CGSize(width: 400, height: 300), argument: "x")
    m.snap(id, .right)
    let r = try JSONDecoder().decode(WindowManager.self, from: JSONEncoder().encode(m))
    #expect(r.windows == m.windows && r.area == m.area)
}

@Test func resizeHitBand() {
    let f = CGRect(x: 100, y: 100, width: 200, height: 200)
    #expect(ResizeEdge.hit(CGPoint(x: 98, y: 98), frame: f) == [.left, .top])
    #expect(ResizeEdge.hit(CGPoint(x: 200, y: 200), frame: f) == [])
    #expect(ResizeEdge.hit(CGPoint(x: 302, y: 200), frame: f) == .right)
}
