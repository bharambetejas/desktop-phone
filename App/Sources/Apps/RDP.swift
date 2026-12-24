import CryptoKit
import DeskCore
import Network
import Security
import UIKit

/// Plays the gateway for the bundled RDP client: opens the server connection, upgrades it to TLS, and passes bytes both ways.
final class RDPLink {
    private var connection: NWConnection?, asked = false
    var onData: ((Data, @escaping () -> Void) -> Void)?, onEnd: ((String?) -> Void)?
    /// Decides whether to trust the server's certificate (DER).
    var verify: ((Data) async -> Bool)?

    func send(_ d: Data) {
        if connection == nil { open(d) } else { connection?.send(content: d, completion: .contentProcessed { _ in }) }
    }
    func close() { let c = connection; connection = nil; c?.stateUpdateHandler = nil; c?.cancel() }
    private func end(_ why: String?) { guard connection != nil || !asked else { return }; asked = true; close(); let f = onEnd; onEnd = nil; f?(why) }

    private func open(_ first: Data) {
        guard let r = RDCleanPath.request(first), let h = RemoteHost.parse(r.destination, kind: .rdp), let port = NWEndpoint.Port(rawValue: UInt16(h.port)) else { end("The connection request was not understood."); return }
        asked = true
        let tls = NWProtocolTLS.Options(), shake = RDPUpgrade.Handshake(request: r.x224, tls: tls)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { [weak self] _, trust, done in
            let chain = (SecTrustCopyCertificateChain(sec_trust_copy_ref(trust).takeRetainedValue()) as? [SecCertificate] ?? []).map { SecCertificateCopyData($0) as Data }
            shake.lock.withLock { shake.certificates = chain }
            let finish = Reply(done)
            Task { @MainActor in
                guard let leaf = chain.first, let ask = self?.verify else { finish.f(false); return }
                let ok = await ask(leaf); if !ok { shake.lock.withLock { shake.failure = "" } }; finish.f(ok)
            }
        }, .global(qos: .userInitiated))
        let p = NWParameters(tls: nil, tcp: { let t = NWProtocolTCP.Options(); t.connectionTimeout = 12; t.noDelay = true; return t }())
        let o = NWProtocolFramer.Options(definition: RDPUpgrade.definition); o["handshake"] = shake
        p.defaultProtocolStack.applicationProtocols.insert(o, at: 0)
        let c = NWConnection(host: .init(h.host), port: port, using: p); connection = c
        c.stateUpdateHandler = { [weak self] s in
            MainActor.assumeIsolated {
                guard let self, self.connection === c else { return }
                switch s {
                case .ready:
                    let (reply, certs) = shake.lock.withLock { (shake.response, shake.certificates) }
                    self.onData?(RDCleanPath.response(address: r.destination, x224: reply, certificates: certs)) { [weak self] in self?.read(c) }
                // Waiting means refused or unreachable; retrying silently would look like a hang.
                case .waiting(let e), .failed(let e): self.end(shake.lock.withLock { shake.failure } ?? "Couldn't connect to \(h.host): \(e.localizedDescription)")
                default: break
                }
            }
        }
        c.start(queue: .main)
    }
    /// Reads the next piece only once the page has taken the last one.
    private func read(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 256 << 10) { [weak self] d, _, over, e in
            MainActor.assumeIsolated {
                guard let self, self.connection === c else { return }
                if let d, !d.isEmpty { self.onData?(d) { [weak self] in over ? self?.end(nil) : self?.read(c) } } else if over || e != nil { self.end(e?.localizedDescription) } else { self.read(c) }
            }
        }
    }
    private nonisolated struct Reply: @unchecked Sendable { let f: (Bool) -> Void; init(_ f: @escaping (Bool) -> Void) { self.f = f } }
}

/// RDP negotiates in the clear, then starts TLS on the same connection.
nonisolated final class RDPUpgrade: NWProtocolFramerImplementation {
    final class Handshake: @unchecked Sendable {
        let request: Data, tls: NWProtocolTLS.Options, lock = NSLock()
        var response = Data(), certificates: [Data] = [], failure: String?
        init(request: Data, tls: NWProtocolTLS.Options) { self.request = request; self.tls = tls }
    }
    static let label = "RDP"
    static let definition = NWProtocolFramer.Definition(implementation: RDPUpgrade.self)
    private var shake: Handshake?
    init(framer: NWProtocolFramer.Instance) {}
    func start(framer f: NWProtocolFramer.Instance) -> NWProtocolFramer.StartResult {
        shake = f.options["handshake"] as? Handshake
        if let shake { f.writeOutput(data: shake.request) }
        return .willMarkReady
    }
    func handleInput(framer f: NWProtocolFramer.Instance) -> Int {
        guard let shake else { return 0 }
        var need = 4, packet: [UInt8]?, bad = false
        _ = f.parseInput(minimumIncompleteLength: 4, maximumLength: 4096) { b, _ in
            guard let b, b.count >= 4 else { return 0 }
            guard let n = X224.length(Array(b.prefix(4))), n <= 4096 else { bad = true; return 0 }
            guard b.count >= n else { need = n; return 0 }
            packet = Array(b.prefix(n)); return n
        }
        guard let packet else { if bad { fail(f, "This computer didn't answer like a Remote Desktop server.") }; return need }
        switch X224.reply(packet) {
        case .plain: fail(f, "This server only offers unencrypted RDP, which DeskPhone doesn't use.")
        case .refused(let n): fail(f, "The server refused the connection (code \(n)).")
        case .tls:
            shake.lock.withLock { shake.response = Data(packet) }
            do { try f.prependApplicationProtocol(options: shake.tls) } catch { fail(f, error.localizedDescription); return 0 }
            f.passThroughInput(); f.passThroughOutput(); f.markReady()
        }
        return 0
    }
    private func fail(_ f: NWProtocolFramer.Instance, _ why: String) { shake?.lock.withLock { shake?.failure = why }; f.markFailed(error: .posix(.ECONNREFUSED)) }
    func handleOutput(framer: NWProtocolFramer.Instance, message: NWProtocolFramer.Message, messageLength: Int, isComplete: Bool) {}
    func wakeup(framer: NWProtocolFramer.Instance) {}
    func stop(framer: NWProtocolFramer.Instance) -> Bool { true }
    func cleanup(framer: NWProtocolFramer.Instance) {}
}

final class RDPSurface: ToolSurface, KeyTarget {
    private let link = RDPLink()
    private(set) var connected = false
    private var ending: String?, resize: Timer?, asked = CGSize.zero
    var onState: ((Bool, String?) -> Void)?

    init(_ h: RemoteHost, password: String) {
        super.init(ToolPage("rdp.html"))
        let id = "rdp:\(h.host):\(h.port)"
        link.verify = { await HostBook.verify(id, value: Data(SHA256.hash(data: $0)).base64EncodedString(), fingerprint: "SHA256 " + SHA256.hash(data: $0).map { String(format: "%02X", $0) }.joined(separator: ":")) }
        link.onData = { [weak self] d, next in self?.page.call("receive", d.base64EncodedString()) { _ in next() } }
        link.onEnd = { [weak self] why in self?.ending = why; self?.page.call("hangup") }
        page.onMessage = { [weak self] t, m in
            guard let self else { return }
            switch t {
            case "out": if let s = m["data"] as? String, let d = Data(base64Encoded: s) { self.link.send(d) }
            case "hangup": self.link.close()
            case "connected": self.connected = true; self.onState?(true, nil); self.setNeedsLayout()
            case "clipboard": if let s = m["text"] as? String { UIPasteboard.general.string = s }
            case "closed": self.finish(self.ending ?? (m["failed"] as? Bool == true ? m["reason"] as? String : nil))
            case "crashed": self.finish("The remote screen ran out of memory.")
            default: break
            }
        }
        // "DOMAIN\user" carries a Windows domain.
        let parts = h.username.split(separator: "\\", maxSplits: 1).map(String.init)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.asked = self.bounds.size
            self.page.call("connect", ["username": parts.last ?? "", "domain": parts.count == 2 ? parts[0] : "", "password": password, "width": self.bounds.width, "height": self.bounds.height,
                                       "destination": (h.host.contains(":") ? "[\(h.host)]" : h.host) + ":\(h.port)"] as [String: Any])
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    private func finish(_ why: String?) { link.close(); connected = false; let f = onState; onState = nil; f?(false, why) }
    func close() { onState = nil; page.call("disconnect"); link.close() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard connected, bounds.size != asked, bounds.width > 0 else { return }
        resize?.invalidate()
        resize = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in MainActor.assumeIsolated { if let self { self.asked = self.bounds.size; self.page.call("resize", self.bounds.width, self.bounds.height) } } }
    }
    override func pointer(_ e: PointerEvent) -> Bool {
        guard connected else { return true }
        let p = Desktop.shared.view.convert(e.location, to: self)
        switch e.phase {
        case .move, .drag: page.call("move", p.x, p.y)
        // The page numbers buttons as browsers do: left 0, middle 1, right 2.
        case .down, .up: page.call("move", p.x, p.y); page.call("button", e.button == .left ? 0 : e.button == .right ? 2 : 1, e.phase == .down)
        default: break
        }
        return true
    }
    override func scroll(dx: CGFloat, dy: CGFloat) -> Bool { page.call("wheel", dx, dy); return true }
    private static let mods: [(KeyModifiers, Int)] = [(.shift, 0xE1), (.control, 0xE0), (.option, 0xE2), (.command, 0xE3)]
    private static func scan(_ c: KeyCode) -> Int? { c.ps2Make.map { $0.count == 2 ? 0xE000 | Int($0[1]) : Int($0[0]) } }
    func key(_ k: KeyPress) -> Bool {
        guard connected, k.code.rawValue < 0xE0 else { return true }
        // Printed text goes as characters so the server's keyboard layout doesn't matter; the rest goes as keys.
        if let t = k.text, k.modifiers.isDisjoint(with: [.control, .command]) { insert(t); return true }
        guard let c = Self.scan(k.code) else { return true }
        let m = Self.mods.filter { k.modifiers.contains($0.0) }.compactMap { Self.scan(KeyCode(rawValue: $0.1)) }
        page.call("keys", m + [c], [c] + m.reversed()); return true
    }
    func insert(_ s: String) {
        for (i, line) in s.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if i > 0, let c = Self.scan(.enter) { page.call("keys", [c], [c]) }
            if !line.isEmpty { page.call("text", String(line)) }
        }
    }
}
