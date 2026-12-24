import Crypto
import Foundation
import NIOCore
import NIOPosix
import NIOSSH

public enum SSHFailure: Error, LocalizedError, Equatable {
    case authentication, hostKeyRejected, closed, refused(String), badKey
    public var errorDescription: String? {
        switch self {
        case .authentication: return "The server rejected the user name, password or key."
        case .hostKeyRejected: return "The server's identity was not accepted."
        case .closed: return "The connection was closed."
        case .refused(let s): return s
        case .badKey: return "Only unencrypted Ed25519 OpenSSH keys can be imported."
        }
    }
}

public enum SSHCredential: Sendable {
    case password(String)
    case ed25519(Data)
}

/// The key a server presented, for the app to check against what it saw before.
public struct SSHHostKey: Sendable, Equatable {
    /// `ssh-ed25519 AAAA…`
    public let openSSH: String
    /// `SHA256:…`, as printed by `ssh-keygen -l`.
    public let fingerprint: String
    init(_ key: NIOSSHPublicKey) {
        openSSH = String(openSSHPublicKey: key)
        let blob = openSSH.split(separator: " ").dropFirst().first.flatMap { Data(base64Encoded: String($0)) } ?? Data()
        fingerprint = "SHA256:" + Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }
}

public final class SSHSession: @unchecked Sendable {
    static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    let channel: Channel
    private let handler: NIOLoopBound<NIOSSHHandler>
    private init(channel: Channel, handler: NIOLoopBound<NIOSSHHandler>) { self.channel = channel; self.handler = handler }

    public static func connect(host: String, port: Int, username: String, credential: SSHCredential,
                               verifyHost: @escaping @Sendable (SSHHostKey) async -> Bool) async throws -> SSHSession {
        let key: NIOSSHPrivateKey?
        if case .ed25519(let raw) = credential {
            guard let k = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { throw SSHFailure.badKey }
            key = NIOSSHPrivateKey(ed25519Key: k)
        } else { key = nil }
        let loop = group.next()
        let ready = loop.makePromise(of: Void.self)
        let auth = AuthDelegate(username: username, credential: credential, key: key)
        let hostDelegate = HostDelegate(verify: verifyHost)
        let channel: Channel
        do {
            channel = try await ClientBootstrap(group: loop)
                .connectTimeout(.seconds(15))
                .channelOption(ChannelOptions.socket(IPPROTO_TCP, TCP_NODELAY), value: 1)
                .channelInitializer { ch in
                    ch.eventLoop.makeCompletedFuture {
                        let ssh = NIOSSHHandler(role: .client(.init(userAuthDelegate: auth, serverAuthDelegate: hostDelegate)),
                                                allocator: ch.allocator, inboundChildChannelInitializer: nil)
                        try ch.pipeline.syncOperations.addHandler(ssh)
                        try ch.pipeline.syncOperations.addHandler(ReadyHandler(ready: ready, auth: auth, host: hostDelegate))
                    }
                }
                .connect(host: host, port: port).get()
        } catch {
            ready.fail(error)
            throw SSHFailure.refused("Could not connect to \(host):\(port). Check the address and that the server is running.")
        }
        do { try await ready.futureResult.get() } catch { channel.close(promise: nil); throw error }
        let bound = try await loop.submit { NIOLoopBound(try channel.pipeline.syncOperations.handler(type: NIOSSHHandler.self), eventLoop: loop) }.get()
        return SSHSession(channel: channel, handler: bound)
    }

    public func close() { channel.close(promise: nil) }
    public var isOpen: Bool { channel.isActive }

    func child(_ type: SSHChannelType, _ configure: @escaping @Sendable (Channel) throws -> Void) -> EventLoopFuture<Channel> {
        channel.eventLoop.flatSubmit { [channel, handler] in
            let p = channel.eventLoop.makePromise(of: Channel.self)
            guard channel.isActive else { p.fail(SSHFailure.closed); return p.futureResult }
            handler.value.createChannel(p, channelType: type) { ch, _ in
                ch.eventLoop.makeCompletedFuture {
                    try ch.syncOptions?.setOption(ChannelOptions.allowRemoteHalfClosure, value: true)
                    try configure(ch)
                }
            }
            return p.futureResult
        }
    }

    // MARK: Shell and commands

    public func shell(columns: Int, rows: Int, term: String = "xterm-256color",
                      onData: @escaping @Sendable ([UInt8]) -> Void, onClose: @escaping @Sendable () -> Void) async throws -> SSHShell {
        let ch = try await child(.session) { try $0.pipeline.syncOperations.addHandler(DataHandler(onData: onData, onClose: onClose)) }.get()
        let pty = SSHChannelRequestEvent.PseudoTerminalRequest(wantReply: false, term: term, terminalCharacterWidth: columns,
            terminalRowHeight: rows, terminalPixelWidth: 0, terminalPixelHeight: 0, terminalModes: SSHTerminalModes([:]))
        try await ch.triggerUserOutboundEvent(pty).get()
        try await ch.triggerUserOutboundEvent(SSHChannelRequestEvent.ShellRequest(wantReply: false)).get()
        return SSHShell(channel: ch)
    }

    /// Runs one command and returns combined output with its exit status.
    public func run(_ command: String) async throws -> (output: String, status: Int) {
        let collector = Collector()
        let done = channel.eventLoop.makePromise(of: Void.self)
        let ch = try await child(.session) {
            try $0.pipeline.syncOperations.addHandler(DataHandler(onData: { collector.append($0) }, onClose: { done.succeed(()) }, onExit: { collector.status = $0 }))
        }.get()
        try await ch.triggerUserOutboundEvent(SSHChannelRequestEvent.ExecRequest(command: command, wantReply: false)).get()
        try await done.futureResult.get()
        return (String(decoding: collector.bytes, as: UTF8.self), collector.status)
    }

    /// Listens on this phone's loopback only and tunnels each connection to `host:port` as seen by the server.
    public func forward(localPort: Int, to host: String, port: Int) async throws -> SSHForward {
        let server = try await ServerBootstrap(group: channel.eventLoop)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(ChannelOptions.autoRead, value: false)
            .childChannelInitializer { [self] local in
                let origin = local.remoteAddress ?? (try! SocketAddress(ipAddress: "127.0.0.1", port: 0))
                return child(.directTCPIP(.init(targetHost: host, targetPort: port, originatorAddress: origin))) { remote in
                    try remote.pipeline.syncOperations.addHandler(PipeToLocal(local: local))
                }.flatMapThrowing { remote in
                    try local.pipeline.syncOperations.addHandler(PipeToRemote(remote: remote))
                }.flatMap { local.setOption(ChannelOptions.autoRead, value: true) }
            }
            .bind(host: "127.0.0.1", port: localPort).get()
        return SSHForward(server: server)
    }

    public func sftp() async throws -> SFTPClient {
        let h = SFTPHandler()
        let bound = NIOLoopBound.makeBoxSendable(h, loop: channel.eventLoop)
        let ch = try await child(.session) { try $0.pipeline.syncOperations.addHandler(bound.value) }.get()
        let client = SFTPClient(channel: ch, handler: bound)
        try await client.start()
        return client
    }
}

public final class SSHForward: Sendable {
    private let server: Channel
    init(server: Channel) { self.server = server }
    public var port: Int { server.localAddress?.port ?? 0 }
    public func close() { server.close(promise: nil) }
}

public final class SSHShell: Sendable {
    private let channel: Channel
    init(channel: Channel) { self.channel = channel }
    public func write(_ b: [UInt8]) {
        channel.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(ByteBuffer(bytes: b))), promise: nil)
    }
    public func resize(columns: Int, rows: Int) {
        channel.triggerUserOutboundEvent(SSHChannelRequestEvent.WindowChangeRequest(
            terminalCharacterWidth: columns, terminalRowHeight: rows, terminalPixelWidth: 0, terminalPixelHeight: 0), promise: nil)
    }
    public func close() { channel.close(promise: nil) }
}

extension NIOLoopBound {
    /// Wraps a value that is created off-loop but only ever touched on `loop`.
    static func makeBoxSendable(_ v: Value, loop: EventLoop) -> UncheckedBox<Value> { UncheckedBox(v) }
}
struct UncheckedBox<T>: @unchecked Sendable { let value: T; init(_ v: T) { value = v } }

private final class Collector: @unchecked Sendable {
    var bytes: [UInt8] = [], status = -1
    func append(_ b: [UInt8]) { bytes += b }
}

private final class AuthDelegate: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    let username: String, credential: SSHCredential, key: NIOSSHPrivateKey?
    var offered = false, rejected = false
    init(username: String, credential: SSHCredential, key: NIOSSHPrivateKey?) {
        self.username = username; self.credential = credential; self.key = key
    }
    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        guard !offered else { rejected = true; nextChallengePromise.fail(SSHFailure.authentication); return }
        offered = true
        let offer: NIOSSHUserAuthenticationOffer.Offer
        if let key { offer = .privateKey(.init(privateKey: key)) } else if case .password(let p) = credential {
            offer = .password(.init(password: p))
        } else { offer = .none }
        nextChallengePromise.succeed(.init(username: username, serviceName: "", offer: offer))
    }
}

private final class HostDelegate: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    let verify: @Sendable (SSHHostKey) async -> Bool
    var rejected = false
    init(verify: @escaping @Sendable (SSHHostKey) async -> Bool) { self.verify = verify }
    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let key = SSHHostKey(hostKey)
        Task {
            if await verify(key) { validationCompletePromise.succeed(()) } else {
                validationCompletePromise.futureResult.eventLoop.execute {
                    self.rejected = true
                    validationCompletePromise.fail(SSHFailure.hostKeyRejected)
                }
            }
        }
    }
}

private final class ReadyHandler: ChannelInboundHandler {
    typealias InboundIn = Any
    let ready: EventLoopPromise<Void>, auth: AuthDelegate, host: HostDelegate
    var finished = false
    init(ready: EventLoopPromise<Void>, auth: AuthDelegate, host: HostDelegate) { self.ready = ready; self.auth = auth; self.host = host }
    private func finish(_ e: Error?) {
        guard !finished else { return }
        finished = true
        if let e { ready.fail(host.rejected ? SSHFailure.hostKeyRejected : auth.rejected ? SSHFailure.authentication : e) } else { ready.succeed(()) }
    }
    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is UserAuthSuccessEvent { finish(nil) }
        context.fireUserInboundEventTriggered(event)
    }
    func errorCaught(context: ChannelHandlerContext, error: Error) {
        finish(error is SSHFailure ? error : SSHFailure.refused("SSH error: \(error)"))
        context.close(promise: nil)
    }
    func channelInactive(context: ChannelHandlerContext) { finish(SSHFailure.closed); context.fireChannelInactive() }
}

private final class DataHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    let onData: @Sendable ([UInt8]) -> Void, onClose: @Sendable () -> Void, onExit: (@Sendable (Int) -> Void)?
    init(onData: @escaping @Sendable ([UInt8]) -> Void, onClose: @escaping @Sendable () -> Void, onExit: (@Sendable (Int) -> Void)? = nil) {
        self.onData = onData; self.onClose = onClose; self.onExit = onExit
    }
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        if case .byteBuffer(let b) = unwrapInboundIn(data).data { onData(Array(b.readableBytesView)) }
    }
    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let s = event as? SSHChannelRequestEvent.ExitStatus { onExit?(s.exitStatus) }
        context.fireUserInboundEventTriggered(event)
    }
    func channelInactive(context: ChannelHandlerContext) { onClose(); context.fireChannelInactive() }
    func errorCaught(context: ChannelHandlerContext, error: Error) { context.close(promise: nil) }
}

private final class PipeToLocal: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    let local: Channel
    init(local: Channel) { self.local = local }
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        if case .byteBuffer(let b) = unwrapInboundIn(data).data { local.writeAndFlush(b, promise: nil) }
    }
    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let e = event as? ChannelEvent, e == .inputClosed { local.close(mode: .output, promise: nil) }
        context.fireUserInboundEventTriggered(event)
    }
    func channelInactive(context: ChannelHandlerContext) { local.close(promise: nil) }
    func errorCaught(context: ChannelHandlerContext, error: Error) { context.close(promise: nil) }
}

private final class PipeToRemote: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    let remote: Channel
    init(remote: Channel) { self.remote = remote }
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        remote.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(unwrapInboundIn(data))), promise: nil)
    }
    func channelInactive(context: ChannelHandlerContext) { remote.close(promise: nil) }
    func errorCaught(context: ChannelHandlerContext, error: Error) { context.close(promise: nil) }
}
