import Foundation
import NIOCore
import NIOSSH

public struct SFTPEntry: Sendable, Equatable {
    public var name: String
    public var isDirectory: Bool
    public var isLink: Bool
    public var size: UInt64
    public var modified: Date?
}

public struct SFTPFailure: Error, LocalizedError, Equatable {
    public let code: UInt32, message: String
    public var errorDescription: String? {
        switch code {
        case 2: return "The file does not exist on the server."
        case 3: return "The server denied permission."
        default: return message.isEmpty ? "The server reported an error (\(code))." : message
        }
    }
}

/// SFTP protocol version 3, the version OpenSSH speaks.
public final class SFTPClient: @unchecked Sendable {
    private let channel: Channel, handler: UncheckedBox<SFTPHandler>
    private let chunk = 32 * 1024
    init(channel: Channel, handler: UncheckedBox<SFTPHandler>) { self.channel = channel; self.handler = handler }

    func start() async throws {
        let version = channel.eventLoop.makePromise(of: SFTPHandler.Reply.self)
        try await channel.eventLoop.submit { [handler] in handler.value.version = version }.get()
        channel.closeFuture.whenComplete { _ in version.fail(SSHFailure.refused("The server does not offer SFTP.")) }
        try await channel.triggerUserOutboundEvent(SSHChannelRequestEvent.SubsystemRequest(subsystem: "sftp", wantReply: false)).get()
        var b = ByteBuffer(); b.writeInteger(UInt32(5)); b.writeInteger(UInt8(1)); b.writeInteger(UInt32(3))
        try await channel.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(b))).get()
        _ = try await version.futureResult.get()
    }

    public func close() { channel.close(promise: nil) }

    private func request(_ type: UInt8, _ body: @escaping @Sendable (inout ByteBuffer) -> Void) async throws -> SFTPHandler.Reply {
        try await channel.eventLoop.flatSubmit { [channel, handler] in
            let p = channel.eventLoop.makePromise(of: SFTPHandler.Reply.self)
            guard channel.isActive else { p.fail(SSHFailure.closed); return p.futureResult }
            let id = handler.value.register(p)
            var payload = ByteBuffer(); payload.writeInteger(type); payload.writeInteger(id); body(&payload)
            var b = ByteBuffer(); b.writeInteger(UInt32(payload.readableBytes)); b.writeBuffer(&payload)
            channel.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(b)), promise: nil)
            return p.futureResult
        }.get()
    }

    private func ok(_ r: SFTPHandler.Reply) throws {
        guard case .status(let code, let msg) = r else { throw SFTPFailure(code: 5, message: "Unexpected reply") }
        if code != 0 { throw SFTPFailure(code: code, message: msg) }
    }
    private func open(_ type: UInt8, _ body: @escaping @Sendable (inout ByteBuffer) -> Void) async throws -> [UInt8] {
        switch try await request(type, body) {
        case .handle(let h): return h
        case .status(let c, let m): throw SFTPFailure(code: c, message: m)
        default: throw SFTPFailure(code: 5, message: "Unexpected reply")
        }
    }
    private func closeHandle(_ h: [UInt8]) async { _ = try? await request(4) { $0.sftp(h) } }

    public func realPath(_ path: String) async throws -> String {
        switch try await request(16, { $0.sftp(path) }) {
        case .names(let n): return n.first?.name ?? path
        case .status(let c, let m): throw SFTPFailure(code: c, message: m)
        default: throw SFTPFailure(code: 5, message: "Unexpected reply")
        }
    }

    public func list(_ path: String) async throws -> [SFTPEntry] {
        let h = try await open(11) { $0.sftp(path) }
        var all: [SFTPEntry] = []
        do {
            while true {
                switch try await request(12, { $0.sftp(h) }) {
                case .names(let n): all += n
                case .status(1, _):
                    await closeHandle(h)
                    return all.filter { $0.name != "." && $0.name != ".." }
                case .status(let c, let m): throw SFTPFailure(code: c, message: m)
                default: throw SFTPFailure(code: 5, message: "Unexpected reply")
                }
            }
        } catch { await closeHandle(h); throw error }
    }

    public func download(_ path: String, to url: URL, progress: (@Sendable (UInt64) -> Void)? = nil) async throws {
        let h = try await open(3) { $0.sftp(path); $0.writeInteger(UInt32(1)); $0.writeInteger(UInt32(0)) }
        let partial = url.appendingPathExtension("part")
        do {
            guard FileManager.default.createFile(atPath: partial.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            let f = try FileHandle(forWritingTo: partial)
            defer { try? f.close() }
            var offset: UInt64 = 0, finished = false
            while !finished {
                let at = offset, n = UInt32(chunk)
                switch try await request(5, { $0.sftp(h); $0.writeInteger(at); $0.writeInteger(n) }) {
                case .data(let d): try f.write(contentsOf: d); offset += UInt64(d.count); progress?(offset)
                case .status(1, _): finished = true
                case .status(let c, let m): throw SFTPFailure(code: c, message: m)
                default: throw SFTPFailure(code: 5, message: "Unexpected reply")
                }
            }
            await closeHandle(h)
            if FileManager.default.fileExists(atPath: url.path) { _ = try FileManager.default.replaceItemAt(url, withItemAt: partial) }
            else { try FileManager.default.moveItem(at: partial, to: url) }
        } catch { await closeHandle(h); try? FileManager.default.removeItem(at: partial); throw error }
    }

    public func upload(_ url: URL, to path: String, progress: (@Sendable (UInt64) -> Void)? = nil) async throws {
        let f = try FileHandle(forReadingFrom: url)
        defer { try? f.close() }
        // WRITE | CREAT | TRUNC
        let h = try await open(3) { $0.sftp(path); $0.writeInteger(UInt32(0x1A)); $0.writeInteger(UInt32(0)) }
        do {
            var offset: UInt64 = 0
            while let d = try f.read(upToCount: chunk), !d.isEmpty {
                let at = offset
                try ok(try await request(6) { $0.sftp(h); $0.writeInteger(at); $0.sftp(Array(d)) })
                offset += UInt64(d.count); progress?(offset)
            }
            try ok(try await request(4) { $0.sftp(h) })
        } catch { await closeHandle(h); throw error }
    }

    public func makeDirectory(_ p: String) async throws { try ok(try await request(14) { $0.sftp(p); $0.writeInteger(UInt32(0)) }) }
    public func removeFile(_ p: String) async throws { try ok(try await request(13) { $0.sftp(p) }) }
    public func removeDirectory(_ p: String) async throws { try ok(try await request(15) { $0.sftp(p) }) }
    public func rename(_ a: String, to b: String) async throws { try ok(try await request(18) { $0.sftp(a); $0.sftp(b) }) }
}

extension ByteBuffer {
    mutating func sftp(_ s: String) { sftp(Array(s.utf8)) }
    mutating func sftp(_ b: [UInt8]) { writeInteger(UInt32(b.count)); writeBytes(b) }
    mutating func sftpBytes() -> [UInt8]? {
        guard let n = readInteger(as: UInt32.self), n <= readableBytes else { return nil }
        return readBytes(length: Int(n))
    }
    mutating func sftpString() -> String? { sftpBytes().map { String(decoding: $0, as: UTF8.self) } }
}

final class SFTPHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    enum Reply: Sendable { case status(UInt32, String), handle([UInt8]), data([UInt8]), names([SFTPEntry]), version }
    var version: EventLoopPromise<Reply>?
    private var pending: [UInt32: EventLoopPromise<Reply>] = [:], next: UInt32 = 1, buffer = ByteBuffer()

    func register(_ p: EventLoopPromise<Reply>) -> UInt32 { next &+= 1; pending[next] = p; return next }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard case .byteBuffer(var b) = unwrapInboundIn(data).data else { return }
        buffer.writeBuffer(&b)
        while let n = buffer.getInteger(at: buffer.readerIndex, as: UInt32.self) {
            guard n > 0, n < 4 << 20 else { context.close(promise: nil); return }
            guard buffer.readableBytes >= Int(n) + 4 else { break }
            buffer.moveReaderIndex(forwardBy: 4)
            var packet = buffer.readSlice(length: Int(n))!
            handle(&packet)
        }
        buffer.discardReadBytes()
    }

    private func handle(_ p: inout ByteBuffer) {
        guard let type = p.readInteger(as: UInt8.self) else { return }
        if type == 2 { version?.succeed(.version); version = nil; return }
        guard let id = p.readInteger(as: UInt32.self), let promise = pending.removeValue(forKey: id) else { return }
        if let r = Self.parse(type, &p) { promise.succeed(r) } else { promise.fail(SFTPFailure(code: 5, message: "Malformed reply")) }
    }

    static func parse(_ type: UInt8, _ p: inout ByteBuffer) -> Reply? {
        switch type {
        case 101:
            guard let code = p.readInteger(as: UInt32.self) else { return nil }
            return .status(code, p.sftpString() ?? "")
        case 102: return p.sftpBytes().map { .handle($0) }
        case 103: return p.sftpBytes().map { .data($0) }
        case 104:
            guard let count = p.readInteger(as: UInt32.self) else { return nil }
            var out: [SFTPEntry] = []
            for _ in 0..<count {
                guard let name = p.sftpString(), p.sftpBytes() != nil, let flags = p.readInteger(as: UInt32.self) else { return nil }
                var e = SFTPEntry(name: name, isDirectory: false, isLink: false, size: 0, modified: nil)
                if flags & 1 != 0 { guard let s = p.readInteger(as: UInt64.self) else { return nil }; e.size = s }
                if flags & 2 != 0 { p.moveReaderIndex(forwardBy: min(8, p.readableBytes)) }
                if flags & 4 != 0 {
                    guard let mode = p.readInteger(as: UInt32.self) else { return nil }
                    e.isDirectory = mode & 0o170000 == 0o040000; e.isLink = mode & 0o170000 == 0o120000
                }
                if flags & 8 != 0 {
                    guard p.readInteger(as: UInt32.self) != nil, let m = p.readInteger(as: UInt32.self) else { return nil }
                    e.modified = Date(timeIntervalSince1970: TimeInterval(m))
                }
                if flags & 0x8000_0000 != 0 {
                    guard let n = p.readInteger(as: UInt32.self) else { return nil }
                    for _ in 0..<n { guard p.sftpBytes() != nil, p.sftpBytes() != nil else { return nil } }
                }
                out.append(e)
            }
            return .names(out)
        default: return nil
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        for p in pending.values { p.fail(SSHFailure.closed) }
        pending = [:]
        context.fireChannelInactive()
    }
    func errorCaught(context: ChannelHandlerContext, error: Error) { context.close(promise: nil) }
}
