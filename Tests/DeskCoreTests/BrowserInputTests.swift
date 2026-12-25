import Foundation
import Testing
@testable import DeskCore

/// The test macros can't call mutating methods directly.
private final class Mouse {
    var b = MouseBridge()
    var reportsButtons: Bool { b.reportsButtons }
    func button(_ i: Int, down: Bool) -> Bool { b.button(i, down: down) }
    func tapBegan(_ i: Int) -> Bool { b.tapBegan(i) }
    func tapEnded() -> Int? { b.tapEnded() }
    func mouseMoved() { b.mouseMoved() }
    func tapMoved(dx: Double, dy: Double) -> (dx: Double, dy: Double)? { b.tapMoved(dx: dx, dy: dy) }
    func disconnect() -> [Int] { b.disconnect() }
}
@Test func mouseClicksArriveOnce() {
    let m = Mouse()
    // Taps only: every tap is a click.
    #expect(m.tapBegan(0)); #expect(m.tapEnded() == 0); #expect(m.tapBegan(0)); #expect(m.tapEnded() == 0)
    // Both, the tap first: one press and one release.
    #expect(m.tapBegan(0)); #expect(!m.button(0, down: true)); #expect(m.button(0, down: false)); #expect(m.tapEnded() == nil)
    // Once the mouse reports buttons itself, late echoes are ignored.
    #expect(m.button(0, down: true)); #expect(m.button(0, down: false)); #expect(!m.tapBegan(0)); #expect(m.tapEnded() == nil)
    #expect(m.button(2, down: true)); #expect(m.disconnect() == [2]); #expect(!m.reportsButtons)
}
@Test func mouseDragsMoveOnce() {
    let m = Mouse()
    _ = m.tapBegan(0); m.mouseMoved(); #expect(m.tapMoved(dx: 50, dy: 0) == nil); _ = m.tapEnded()
    _ = m.tapBegan(0); #expect(m.tapMoved(dx: 8, dy: 0) == nil)
    let d = m.tapMoved(dx: 8, dy: 0); #expect(d?.dx == 16); #expect(m.tapMoved(dx: 3, dy: 1)?.dx == 3)
    m.mouseMoved(); #expect(m.tapMoved(dx: 3, dy: 1) == nil)
}
@Test func adRulesConvert() throws {
    let o = AdRules.convert("""
    [Adblock Plus 2.0]
    ! comment
    ||ads.example^
    ||cdn.example/ad*.js$script,domain=news.example|~safe.news.example
    @@||ads.example/player.js$script,domain=video.example
    @@||shop.example^$generichide
    /banner[0-9]+/$image
    ||x.example^$csp=script-src
    ##.ad-box
    ##.shared
    good.example#@#.shared
    news.example##.promo
    news.example#?#.x:-abp-has(.y)
    """)
    let b = try #require(try JSONSerialization.jsonObject(with: Data(o.block.utf8)) as? [[String: [String: Any]]]), h = try #require(try JSONSerialization.jsonObject(with: Data(o.hide.utf8)) as? [[String: [String: Any]]])
    #expect(b.count == 3 && h.count == 4)
    let first = try #require(b[0]["trigger"]); let f = try #require(first["url-filter"] as? String), re = try NSRegularExpression(pattern: f)
    func hit(_ s: String) -> Bool { re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
    #expect(hit("https://ads.example/a.js") && hit("https://eu.ads.example:8080/") && !hit("https://notads.example/") && !hit("https://a.com/?u=https://ads.example/"))
    #expect(first["load-type"] as? [String] == ["third-party"])
    #expect(b[1]["trigger"]?["if-domain"] as? [String] == ["*news.example"])
    #expect(b[2]["action"]?["type"] as? String == "ignore-previous-rules")
    #expect(h[0]["trigger"]?["unless-domain"] as? [String] == ["*good.example"])
    #expect(h[1]["action"]?["selector"] as? String == ".ad-box")
    #expect(h[3]["action"]?["selector"] as? String == ".promo")
}
@Test func popUps() {
    #expect(!PopUps.allowed(from: "video.example.com", to: "win-a-prize.biz", followedLink: false))
    #expect(PopUps.allowed(from: "video.example.com", to: "help.example.com", followedLink: false))
    #expect(PopUps.allowed(from: "a.co.uk", to: "accounts.google.com", followedLink: false))
    #expect(!PopUps.allowed(from: "a.co.uk", to: "b.co.uk", followedLink: false))
    #expect(PopUps.allowed(from: "a.com", to: "b.com", followedLink: true))
}
