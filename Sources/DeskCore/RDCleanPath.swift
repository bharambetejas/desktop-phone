import Foundation

/// The small DER message with which the bundled RDP client asks for a server connection and gets back the
/// server's handshake reply and certificates. Format: IronRDP's `ironrdp-rdcleanpath` crate.
public enum RDCleanPath {
    public struct Request: Equatable, Sendable { public var destination: String, x224: Data }
    static let version = 3390

    public static func request(_ d: Data) -> Request? {
        var r = Reader(Array(d))
        guard let (tag, body) = r.next(), tag == 0x30, r.atEnd else { return nil }
        var f = Reader(body), ok = false, dest: String?, x224: Data?
        while !f.atEnd {
            guard let (t, v) = f.next() else { return nil }
            var inner = Reader(v); guard let (it, iv) = inner.next(), inner.atEnd else { return nil }
            switch t {
            case 0xA0: ok = it == 0x02 && iv.reduce(0) { $0 &* 256 &+ Int($1) } == version
            case 0xA2: guard it == 0x0C else { return nil }; dest = String(decoding: iv, as: UTF8.self)
            case 0xA6: guard it == 0x04 else { return nil }; x224 = Data(iv)
            default: break
            }
        }
        guard ok, let dest, let x224 else { return nil }
        return Request(destination: dest, x224: x224)
    }
    public static func response(address: String, x224: Data, certificates: [Data]) -> Data {
        message([field(6, tlv(0x04, Array(x224))), field(7, tlv(0x30, certificates.flatMap { tlv(0x04, Array($0)) })), field(9, tlv(0x0C, Array(address.utf8)))])
    }
    /// 103 unreachable, 105 TLS failure, 1 anything else.
    public static func failure(code: Int) -> Data { message([field(1, tlv(0x30, field(0, integer(code))))]) }

    private static func message(_ fields: [[UInt8]]) -> Data { Data(tlv(0x30, field(0, integer(version)) + fields.flatMap { $0 })) }
    private static func field(_ n: UInt8, _ body: [UInt8]) -> [UInt8] { tlv(0xA0 | n, body) }
    private static func integer(_ v: Int) -> [UInt8] {
        var b = withUnsafeBytes(of: v.bigEndian) { Array($0.drop { $0 == 0 }) }
        if b.isEmpty || b[0] & 0x80 != 0 { b.insert(0, at: 0) }
        return tlv(0x02, b)
    }
    static func tlv(_ tag: UInt8, _ body: [UInt8]) -> [UInt8] {
        let n = body.count
        if n < 128 { return [tag, UInt8(n)] + body }
        let len = withUnsafeBytes(of: n.bigEndian) { Array($0.drop { $0 == 0 }) }
        return [tag, 0x80 | UInt8(len.count)] + len + body
    }
    private struct Reader {
        let b: [UInt8]; var i = 0
        init(_ b: [UInt8]) { self.b = b }
        var atEnd: Bool { i == b.count }
        mutating func next() -> (UInt8, [UInt8])? {
            guard i + 2 <= b.count else { return nil }
            let tag = b[i]; var n = Int(b[i + 1]); i += 2
            if n >= 128 {
                let k = n & 127; guard (1...4).contains(k), i + k <= b.count else { return nil }
                n = b[i..<i + k].reduce(0) { $0 << 8 | Int($1) }; i += k
            }
            guard n <= b.count - i else { return nil }
            defer { i += n }; return (tag, Array(b[i..<i + n]))
        }
    }
}

/// The unencrypted first exchange of an RDP connection.
public enum X224 {
    public enum Reply: Equatable, Sendable { case tls, plain, refused(Int) }
    /// Length of the TPKT packet starting here, or nil when this is not one.
    public static func length(_ h: [UInt8]) -> Int? {
        guard h.count >= 4, h[0] == 3 else { return nil }
        let n = Int(h[2]) << 8 | Int(h[3]); return n >= 7 ? n : nil
    }
    public static func reply(_ p: [UInt8]) -> Reply {
        guard p.count >= 19 else { return .plain }
        let v = Int(p[15]) | Int(p[16]) << 8 | Int(p[17]) << 16 | Int(p[18]) << 24
        switch p[11] {
        case 2: return v == 0 ? .plain : .tls
        case 3: return .refused(v)
        default: return .plain
        }
    }
}
