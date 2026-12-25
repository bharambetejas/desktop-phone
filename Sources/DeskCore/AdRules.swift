import Foundation

/// Converts an Adblock Plus filter list such as EasyList into WebKit content rules.
public enum AdRules {
    public struct Output: Sendable { public var hide: String, block: String, hideCount: Int, blockCount: Int }

    private static let types = ["script": "script", "image": "image", "stylesheet": "style-sheet", "font": "font", "media": "media", "xmlhttprequest": "fetch", "websocket": "websocket", "ping": "ping", "other": "other", "subdocument": "document", "popup": "popup"]
    private static let assets = ["script", "image", "style-sheet", "font", "media", "svg-document", "fetch", "websocket", "ping", "other"]

    public static func convert(_ list: String) -> Output {
        var generic: [String] = [], limited: [String: [String]] = [:], specific: [[String: Any]] = [], unhideGeneric: [[String: Any]] = [], unhideAll: [[String: Any]] = [], block: [[String: Any]] = [], allow: [[String: Any]] = []
        for raw in list.split(whereSeparator: \.isNewline) {
            let l = raw.trimmingCharacters(in: .whitespaces)
            guard let c = l.first, c != "!", c != "[", l.utf8.allSatisfy({ $0 < 128 }) else { continue }
            if l.contains("#?#") || l.contains("#$#") || l.contains("#%#") || l.contains("##+") || l.contains("##^") { continue }
            if let r = l.range(of: "#@#") {
                // An exception for the whole web would need its own rule kind; EasyList names sites.
                let (on, _) = domains(l[..<r.lowerBound], ","); if !on.isEmpty { limited[String(l[r.upperBound...]), default: []] += on }
            } else if let r = l.range(of: "##") {
                let s = String(l[r.upperBound...]); guard usable(s) else { continue }
                let (on, off) = domains(l[..<r.lowerBound], ",")
                if !on.isEmpty { specific.append(rule(["url-filter": ".*", "if-domain": on], hide: s)) } else if !off.isEmpty { limited[s, default: []] += off; generic.append(s) } else { generic.append(s) }
            } else {
                let except = l.hasPrefix("@@")
                guard let n = network(except ? String(l.dropFirst(2)) : l, except: except) else { continue }
                switch n.kind {
                case .request: if except { allow.append(["trigger": n.trigger, "action": ["type": "ignore-previous-rules"]]) } else { block.append(["trigger": n.trigger, "action": ["type": "block"]]) }
                case .generichide: unhideGeneric.append(["trigger": n.trigger, "action": ["type": "ignore-previous-rules"]])
                case .page: unhideAll.append(["trigger": n.trigger, "action": ["type": "ignore-previous-rules"]]); allow.append(["trigger": n.trigger, "action": ["type": "ignore-previous-rules"]])
                }
            }
        }
        // Grouped, because one rule per selector would be slow to compile and to match.
        var hide: [[String: Any]] = [], plain: [String] = []
        for s in generic { if let off = limited[s] { hide.append(rule(["url-filter": ".*", "unless-domain": Array(Set(off)).sorted()], hide: s)) } else { plain.append(s) } }
        for i in stride(from: 0, to: plain.count, by: 40) { hide.append(rule(["url-filter": ".*"], hide: plain[i..<min(i + 40, plain.count)].joined(separator: ", "))) }
        // An exception cancels only the rules before it.
        hide += unhideGeneric + specific + unhideAll; block += allow
        return Output(hide: json(hide), block: json(block), hideCount: hide.count, blockCount: block.count)
    }

    private static func rule(_ t: [String: Any], hide s: String) -> [String: Any] { ["trigger": t, "action": ["type": "css-display-none", "selector": s]] }
    private static func json(_ r: [[String: Any]]) -> String { (try? JSONSerialization.data(withJSONObject: r, options: .withoutEscapingSlashes)).map { String(decoding: $0, as: UTF8.self) } ?? "[]" }
    /// Filter lists allow a few selectors that browsers don't.
    private static func usable(_ s: String) -> Bool { !s.isEmpty && ![":-abp", ":has-text", ":upward", ":matches-", ":xpath", ":remove", ":style(", ":contains(", ":min-text", ":watch-attr", ":others", "{"].contains { s.contains($0) } }

    private static func domains(_ s: Substring, _ separator: Character) -> (on: [String], off: [String]) {
        var on: [String] = [], off: [String] = []
        for d in s.split(separator: separator) {
            let x = d.trimmingCharacters(in: .whitespaces).lowercased(), n = x.hasPrefix("~") ? String(x.dropFirst()) : x
            guard !n.isEmpty, !n.contains("*"), !n.contains("/") else { continue }
            if x.hasPrefix("~") { off.append("*" + n) } else { on.append("*" + n) }
        }
        return (on, off)
    }

    private enum Kind { case request, generichide, page }
    private static func network(_ l: String, except: Bool) -> (trigger: [String: Any], kind: Kind)? {
        var pattern = Substring(l), options: [Substring] = []
        if let i = l.lastIndex(of: "$"), l.index(after: i) < l.endIndex, l[l.index(after: i)...].first.map({ $0.isLetter || $0 == "~" }) == true { pattern = l[..<i]; options = l[l.index(after: i)...].split(separator: ",") }
        var t: [String: Any] = [:], on: [String] = [], off: Set<String> = [], third: Bool?, kind = Kind.request
        for o in options {
            let neg = o.hasPrefix("~"), n = String(neg ? o.dropFirst() : o)
            if let x = types[n] { if neg { off.insert(x) } else { on.append(x) } } else if n == "third-party" { third = !neg } else if n == "match-case" { t["url-filter-is-case-sensitive"] = true } else if n.hasPrefix("domain=") {
                let named = n.dropFirst(7), d = domains(named, "|")
                if !d.on.isEmpty { t["if-domain"] = d.on } else if !d.off.isEmpty { t["unless-domain"] = d.off } else if !named.isEmpty { return nil }
            } else if except, n == "generichide" { kind = .generichide } else if except, n == "elemhide" || n == "document" { kind = .page } else if except, n == "genericblock" { return nil } else { return nil }
        }
        guard let r = regex(pattern) else { return nil }
        t["url-filter"] = r
        if kind != .request { t["resource-type"] = ["document"]; return (t, kind) }
        var kinds = on.isEmpty ? assets.filter { !off.contains($0) } : on
        // Frames are blocked only as third-party content, so that opening a page directly always works.
        if on.isEmpty, third != false, !off.contains("document"), third == true || (pattern.hasPrefix("||") && pattern.hasSuffix("^") && !pattern.contains("/")) { kinds.append("document"); third = true }
        if !except, kinds.contains("document"), third != true { if t["if-domain"] == nil { third = true } else { kinds.removeAll { $0 == "document" } } }
        if kinds.isEmpty { return nil }
        t["resource-type"] = kinds
        if let third { t["load-type"] = [third ? "third-party" : "first-party"] }
        return (t, kind)
    }

    static func regex(_ p: Substring) -> String? {
        var s = p, out = ""
        if s.count > 1, s.hasPrefix("/"), s.hasSuffix("/") { return nil }
        if s.hasPrefix("||") { out = "^[^:]+://([^/]+\\.)?"; s = s.dropFirst(2) } else if s.hasPrefix("|") { out = "^"; s = s.dropFirst() }
        let end = s.hasSuffix("|"); if end { s = s.dropLast() }
        while s.hasPrefix("*") { s = s.dropFirst(); if out == "^" { out = "" } }
        while s.hasSuffix("*") { s = s.dropLast() }
        guard !s.isEmpty else { return nil }
        let host = p.hasPrefix("||")
        for c in s {
            switch c {
            case "*": out += ".*"
            case "^": out += host && !out.dropFirst(20).contains("/") ? "[/:?]" : "[^a-zA-Z0-9_.%-]"
            case ".", "+", "?", "(", ")", "[", "]", "{", "}", "$", "\\", "|": out += "\\" + String(c)
            default: out.append(c)
            }
        }
        return out + (end ? "$" : "")
    }
}

/// Decides whether a page may open a new tab by script.
public enum PopUps {
    private static let signIn = ["accounts.google.com", "appleid.apple.com", "login.microsoftonline.com", "login.live.com", "facebook.com", "github.com", "gitlab.com", "x.com", "twitter.com", "discord.com", "slack.com", "claude.ai", "paypal.com", "okta.com", "auth0.com"]
    public static func allowed(from page: String?, to host: String?, followedLink: Bool) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        if followedLink || site(host) == page.map({ site($0.lowercased()) }) { return true }
        return signIn.contains { host == $0 || host.hasSuffix("." + $0) }
    }
    /// The registrable part of a host, close enough without the full public suffix list.
    static func site(_ h: String) -> String {
        let p = h.split(separator: "."); guard p.count > 2, !p.allSatisfy({ $0.allSatisfy(\.isNumber) }) else { return h }
        let two = p.last!.count == 2 && ["co", "com", "net", "org", "gov", "ac", "edu"].contains(String(p[p.count - 2]))
        return p.suffix(two ? 3 : 2).joined(separator: ".")
    }
}
