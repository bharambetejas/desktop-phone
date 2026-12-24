import Foundation

public enum AddressBar {
    /// Turns typed text into a URL, or a search when it does not look like one.
    public static func resolve(_ raw: String, search: String = "https://duckduckgo.com/?q=") -> URL? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let lower = t.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("about:") { return URL(string: t) }
        let host = t.split(whereSeparator: { "/?#".contains($0) }).first.map(String.init) ?? t
        let name = host.split(separator: ":").first.map(String.init) ?? host
        let isIP = name.split(separator: ".").count == 4 && name.allSatisfy { $0.isNumber || $0 == "." }
        let local = name == "localhost" || name.hasSuffix(".local") || isIP
        if !t.contains(" "), local || (name.contains(".") && !name.hasSuffix(".") && !name.hasPrefix(".")) {
            return URL(string: (local ? "http://" : "https://") + t)
        }
        var ok = CharacterSet.alphanumerics; ok.insert(charactersIn: "-._~")
        return URL(string: search + (t.addingPercentEncoding(withAllowedCharacters: ok) ?? ""))
    }
}

public enum StaticFiles {
    /// Maps a request path to a file inside `root`, refusing anything that escapes it (including via symlinks).
    public static func resolve(_ requestPath: String, root: URL) -> URL? {
        let path = requestPath.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0]
        guard let decoded = String(path).removingPercentEncoding, !decoded.contains("\0") else { return nil }
        let base = root.standardizedFileURL.resolvingSymlinksInPath()
        var file = base
        for part in decoded.split(separator: "/") {
            if part == ".." { return nil }
            if part != "." { file.appendPathComponent(String(part)) }
        }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: file.path, isDirectory: &isDir), isDir.boolValue {
            file.appendPathComponent("index.html")
        }
        file = file.resolvingSymlinksInPath()
        guard file.path == base.path || file.path.hasPrefix(base.path + "/"),
              FileManager.default.fileExists(atPath: file.path) else { return nil }
        return file
    }

    public static func mime(_ ext: String) -> String {
        switch ext.lowercased() {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json", "map": return "application/json"
        case "wasm": return "application/wasm"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "txt", "md": return "text/plain; charset=utf-8"
        case "pdf": return "application/pdf"
        case "mp4": return "video/mp4"
        case "woff2": return "font/woff2"
        default: return "application/octet-stream"
        }
    }

    /// Parses a single `Range: bytes=…` header against a file size.
    public static func range(_ header: String?, size: Int) -> Range<Int>? {
        guard size > 0, let h = header, h.hasPrefix("bytes="), !h.contains(",") else { return nil }
        let parts = h.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        if parts[0].isEmpty { return Int(parts[1]).flatMap { $0 > 0 ? max(0, size - $0)..<size : nil } }
        guard let a = Int(parts[0]), a >= 0, a < size else { return nil }
        if parts[1].isEmpty { return a..<size }
        guard let b = Int(parts[1]), b >= a else { return nil }
        return a..<(min(b, size - 1) + 1)
    }
}

public enum HeaderText {
    /// Parses "Name: value" lines from the API client.
    public static func parse(_ s: String) -> [(String, String)] {
        s.split(whereSeparator: \.isNewline).compactMap { line in
            guard let i = line.firstIndex(of: ":") else { return nil }
            let k = line[..<i].trimmingCharacters(in: .whitespaces)
            return k.isEmpty ? nil : (k, line[line.index(after: i)...].trimmingCharacters(in: .whitespaces))
        }
    }
}
