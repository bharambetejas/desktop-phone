import Foundation

/// The small protocol the emulator uses to ask for internet connections (Wisp v1): one numbered stream per TCP connection.
public enum Wisp {
    public enum Request: Equatable {
        case connect(stream: UInt32, host: String, port: UInt16)
        case data(stream: UInt32, Data)
        case close(stream: UInt32)
    }
    public static func parse(_ d: Data) -> Request? {
        let b = [UInt8](d)
        guard b.count >= 5 else { return nil }
        let id = UInt32(b[1]) | UInt32(b[2]) << 8 | UInt32(b[3]) << 16 | UInt32(b[4]) << 24
        switch b[0] {
        // Stream type 1 is TCP, the only kind the emulator opens.
        case 1:
            guard b.count > 8, b[5] == 1, let h = String(bytes: b[8...], encoding: .utf8) else { return nil }
            return .connect(stream: id, host: h, port: UInt16(b[6]) | UInt16(b[7]) << 8)
        case 2: return .data(stream: id, Data(b[5...]))
        case 4: return .close(stream: id)
        default: return nil
        }
    }
    private static func little(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: v >> ($0 * 8)) } }
    public static func data(_ s: UInt32, _ d: Data) -> Data { Data([2] + little(s)) + d }
    /// Tells the emulator how many more packets it may send on a stream.
    public static func proceed(_ s: UInt32, packets: UInt32) -> Data { Data([3] + little(s) + little(packets)) }
    /// Reason 2 is an ordinary close, 0x44 a refused connection.
    public static func close(_ s: UInt32, reason: UInt8) -> Data { Data([4] + little(s) + [reason]) }

    /// Several frames travel in one message, each preceded by its length.
    public static func pack(_ f: [Data]) -> Data { f.reduce(into: Data()) { $0 += little(UInt32($1.count)); $0 += $1 } }
    public static func unpack(_ d: Data) -> [Data] {
        let b = [UInt8](d); var out: [Data] = [], i = 0
        while i + 4 <= b.count {
            let n = Int(b[i]) | Int(b[i + 1]) << 8 | Int(b[i + 2]) << 16 | Int(b[i + 3]) << 24
            guard i + 4 + n <= b.count else { break }
            out.append(Data(b[(i + 4)..<(i + 4 + n)])); i += 4 + n
        }
        return out
    }
}
