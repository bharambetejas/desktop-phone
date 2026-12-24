import Foundation

public struct VMConfig: Codable, Identifiable, Equatable, Sendable {
    public enum Network: String, Codable, Sendable, CaseIterable { case none, fetch, relay }
    public var id = UUID()
    public var name: String
    public var memoryMB = 128
    public var videoMB = 8
    /// File names inside the VM image folder.
    public var cdrom: String?
    public var hardDisk: String?
    public var floppy: String?
    public var bootFromCD = true
    public var network: Network = .none
    public var relayURL = ""
    public init(name: String) { self.name = name }

    public static let memoryChoices = [32, 64, 128, 256, 512]
    public static let videoChoices = [2, 8, 16, 32]

    public var problem: String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "Give the machine a name." }
        if cdrom == nil && hardDisk == nil && floppy == nil { return "Add a disk image to boot from." }
        if network == .relay {
            guard let u = URL(string: relayURL), ["ws", "wss", "wisp", "wisps"].contains(u.scheme ?? ""), u.host != nil else {
                return "The network relay must be a ws:// or wss:// address."
            }
        }
        return nil
    }

    /// v86 packs the boot sequence into nibbles: 1 floppy, 2 hard disk, 3 CD.
    public var bootOrder: Int {
        if floppy != nil && cdrom == nil && hardDisk == nil { return 0x321 }
        return bootFromCD && cdrom != nil ? 0x213 : 0x132
    }
}

public struct RemoteHost: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case ssh, vnc, rdp }
    public enum Auth: String, Codable, Sendable { case password, key }
    public var id = UUID()
    public var kind: Kind
    public var name: String
    public var host: String
    public var port: Int
    public var username: String
    public var auth: Auth = .password
    public init(kind: Kind, name: String, host: String, port: Int, username: String) {
        self.kind = kind; self.name = name; self.host = host; self.port = port; self.username = username
    }

    /// Parses `user@host:port`, with `[v6]:port` support.
    public static func parse(_ s: String, kind: Kind) -> RemoteHost? {
        var t = s.trimmingCharacters(in: .whitespaces), user = "", port = kind == .ssh ? 22 : kind == .rdp ? 3389 : 5900
        if let at = t.lastIndex(of: "@") { user = String(t[..<at]); t = String(t[t.index(after: at)...]) }
        if t.hasPrefix("["), let close = t.firstIndex(of: "]") {
            let rest = t[t.index(after: close)...]
            t = String(t[t.index(after: t.startIndex)..<close])
            if rest.hasPrefix(":") { guard let p = Int(rest.dropFirst()) else { return nil }; port = p }
        } else if t.filter({ $0 == ":" }).count == 1, let c = t.firstIndex(of: ":") {
            guard let p = Int(t[t.index(after: c)...]) else { return nil }
            port = p; t = String(t[..<c])
        }
        guard !t.isEmpty, !t.contains(" "), (1...65535).contains(port) else { return nil }
        return RemoteHost(kind: kind, name: s.trimmingCharacters(in: .whitespaces), host: t, port: port, username: user)
    }
}

public enum FileNames {
    public static func isValid(_ n: String) -> Bool {
        !n.isEmpty && n != "." && n != ".." && !n.contains("/") && !n.contains("\0") && n.utf8.count <= 255
    }
    /// "a.txt" → "a 2.txt" when taken.
    public static func unique(_ name: String, taken: (String) -> Bool) -> String {
        guard taken(name) else { return name }
        let ext = (name as NSString).pathExtension, stem = (name as NSString).deletingPathExtension
        var n = 2
        while true {
            let c = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            if !taken(c) { return c }
            n += 1
        }
    }
}
