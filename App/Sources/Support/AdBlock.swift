import DeskCore
import UIKit
import WebKit

/// Blocks ads in the browser with EasyList, plus a script for YouTube, whose ads come from the same servers as its videos.
final class AdBlock {
    static let shared = AdBlock()
    static let source = URL(string: "https://easylist.to/easylist/easylist.txt")!
    /// Works from the first page, before EasyList has been downloaded.
    private static let starter = ["doubleclick.net", "googlesyndication.com", "googleadservices.com", "adnxs.com", "amazon-adsystem.com", "taboola.com", "outbrain.com", "criteo.com", "criteo.net", "pubmatic.com", "rubiconproject.com", "openx.net", "casalemedia.com", "popads.net", "popcash.net", "propellerads.com", "adsterra.com", "exoclick.com", "juicyads.com", "trafficjunky.net", "mgid.com", "revcontent.com", "teads.tv", "spotxchange.com", "springserve.com", "adform.net", "smartadserver.com", "sharethrough.com", "onclickads.net", "hilltopads.net"]
    private var lists: [WKContentRuleList] = [], running = false
    private(set) var full = false
    private let d = UserDefaults.standard
    private var store: WKContentRuleListStore { .default() }

    var allowedSites: [String] { get { d.stringArray(forKey: "adsAllowed") ?? [] } set { d.set(newValue, forKey: "adsAllowed") } }
    private static func site(_ h: String) -> String { h.lowercased().hasPrefix("www.") ? String(h.lowercased().dropFirst(4)) : h.lowercased() }
    func active(on host: String?) -> Bool { Settings.shared.adBlock && !(host.map { allowedSites.contains(Self.site($0)) } ?? false) }
    func set(_ on: Bool, for host: String) { let s = Self.site(host); allowedSites.removeAll { $0 == s }; if !on { allowedSites.append(s) } }

    /// Loads the saved rules, then refreshes them when they are more than four days old, as EasyList asks.
    func prepare() async {
        guard Settings.shared.adBlock, !running else { return }
        running = true; defer { running = false }
        if !full {
            if let h = try? await store.contentRuleList(forIdentifier: "easylist-hide"), let b = try? await store.contentRuleList(forIdentifier: "easylist-block") { lists = [h, b]; full = true } else if lists.isEmpty,
                let l = try? await store.compileContentRuleList(forIdentifier: "starter", encodedContentRuleList: AdRules.convert(Self.starter.map { "||\($0)^" }.joined(separator: "\n")).block) { lists = [l] }
        }
        if full, Date().timeIntervalSince1970 - d.double(forKey: "adsUpdated") < 4 * 86400 { return }
        await update()
    }
    /// Returns whether fresh rules are in place. Failing keeps the ones already there.
    @discardableResult func update() async -> Bool {
        do {
            let (data, r) = try await URLSession.shared.data(from: Self.source)
            guard (r as? HTTPURLResponse)?.statusCode == 200, data.count > 200_000, data.starts(with: Data("[Adblock".utf8)) else { throw URLError(.badServerResponse) }
            let o = await Task.detached(priority: .utility) { AdRules.convert(String(decoding: data, as: UTF8.self)) }.value
            guard let h = try await store.compileContentRuleList(forIdentifier: "easylist-hide", encodedContentRuleList: o.hide), let b = try await store.compileContentRuleList(forIdentifier: "easylist-block", encodedContentRuleList: o.block) else { return false }
            lists = [h, b]; full = true; d.set(Date().timeIntervalSince1970, forKey: "adsUpdated")
            return true
        } catch { NSLog("Ad list: %@", "\(error)"); return false }
    }

    /// Sets up a tab for the page it is about to load.
    func apply(to web: WKWebView, host: String?) {
        let c = web.configuration.userContentController
        c.removeAllContentRuleLists(); c.removeAllUserScripts()
        c.addUserScript(WebSurface.inputScript)
        guard active(on: host) else { return }
        lists.forEach(c.add)
        c.addUserScript(WKUserScript(source: Self.video, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
    }

    /// Removes the ad schedule from YouTube's player data. If one plays anyway, skips to its end.
    static let video = #"""
    (() => {
      if (!/(^|\.)(youtube|youtube-nocookie)\.com$/.test(location.hostname)) return;
      const names = ["adPlacements", "adSlots", "playerAds", "adBreakHeartbeatParams"];
      const strip = o => { if (o && typeof o === "object") for (const n of names) if (n in o) delete o[n]; };
      const clean = o => { try { if (o && typeof o === "object") for (const x of Array.isArray(o) ? o : [o]) { strip(x); strip(x?.playerResponse); } } catch {} return o; };
      const parse = JSON.parse; JSON.parse = function (...a) { return clean(parse.apply(this, a)); };
      const json = Response.prototype.json; Response.prototype.json = function () { return json.call(this).then(clean); };
      let first; Object.defineProperty(window, "ytInitialPlayerResponse", { configurable: true, get: () => first, set: v => { first = clean(v); } });
      let muted = null;
      const skip = () => {
        const p = document.querySelector(".html5-video-player"), v = p?.querySelector("video"); if (!v) return;
        if (p.classList.contains("ad-showing")) {
          if (muted === null) { muted = v.muted; v.muted = true; }
          if (isFinite(v.duration) && v.duration > 0 && v.currentTime < v.duration - 0.2) v.currentTime = v.duration;
          p.querySelector(".ytp-skip-ad-button,.ytp-ad-skip-button-modern,.ytp-ad-skip-button")?.click();
        } else if (muted !== null) { v.muted = muted; muted = null; }
      };
      setInterval(skip, 250);
    })();
    """#
}
