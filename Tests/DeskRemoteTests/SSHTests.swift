import Foundation
import Testing
@testable import DeskRemote

/// A throwaway OpenSSH server on loopback, running as the current user with its own keys and config.
private final class LocalServer {
    let dir: URL, port: Int, key: Data, process = Process()
    init() throws {
        dir = URL(fileURLWithPath: "/tmp/deskphone-sshd-\(UUID().uuidString.prefix(8))")
        port = Int.random(in: 20000...40000)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for name in ["host", "user"] { try Self.sh("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", dir.appendingPathComponent(name).path]) }
        try FileManager.default.copyItem(at: dir.appendingPathComponent("user.pub"), to: dir.appendingPathComponent("authorized"))
        key = try SSHKeys.importOpenSSH(String(contentsOf: dir.appendingPathComponent("user"), encoding: .utf8))
        try """
        Port \(port)
        ListenAddress 127.0.0.1
        HostKey \(dir.path)/host
        AuthorizedKeysFile \(dir.path)/authorized
        PidFile none
        StrictModes no
        PasswordAuthentication no
        KbdInteractiveAuthentication no
        UsePAM no
        Subsystem sftp internal-sftp
        """.write(to: dir.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/sshd")
        process.arguments = ["-D", "-e", "-f", dir.appendingPathComponent("config").path]
        process.standardError = FileHandle(forWritingAtPath: "/dev/null")
        try process.run()
        Thread.sleep(forTimeInterval: 0.4)
    }
    static func sh(_ path: String, _ args: [String]) throws {
        let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args; try p.run(); p.waitUntilExit()
    }
    func connect(key k: Data? = nil, accept: Bool = true) async throws -> SSHSession {
        let want = try String(contentsOf: dir.appendingPathComponent("host.pub"), encoding: .utf8).split(separator: " ").prefix(2).joined(separator: " ")
        return try await SSHSession.connect(host: "127.0.0.1", port: port, username: NSUserName(), credential: .ed25519(k ?? key)) { h in
            accept && h.openSSH == want && h.fingerprint.hasPrefix("SHA256:")
        }
    }
    deinit { process.terminate(); try? FileManager.default.removeItem(at: dir) }
}

private final class Box: @unchecked Sendable {
    private let lock = NSLock(); private var s = ""
    func add(_ b: [UInt8]) { lock.withLock { s += String(decoding: b, as: UTF8.self) } }
    var text: String { lock.withLock { s } }
    func wait(for needle: String) async -> Bool {
        for _ in 0..<60 { if text.contains(needle) { return true }; try? await Task.sleep(for: .milliseconds(50)) }
        return false
    }
}

@Test func commandShellAndForward() async throws {
    let server = try LocalServer(); let s = try await server.connect(); defer { s.close() }
    let r = try await s.run("printf hi; exit 3")
    #expect(r.output == "hi" && r.status == 3)

    let box = Box()
    let shell = try await s.shell(columns: 91, rows: 30, onData: { box.add($0) }, onClose: {})
    shell.write(Array("stty size; echo A$((20+22))B\n".utf8))
    #expect(await box.wait(for: "A42B"))
    #expect(box.text.contains("30 91"))
    shell.resize(columns: 100, rows: 40)
    shell.write(Array("stty size\n".utf8))
    #expect(await box.wait(for: "40 100"))
    shell.close()

    // Tunnel back to the SSH server itself and read its banner through the forward.
    let f = try await s.forward(localPort: 0, to: "127.0.0.1", port: server.port)
    let banner = Box()
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", "sleep 1 | nc 127.0.0.1 \(f.port)"]; p.standardOutput = pipe
    try p.run()
    pipe.fileHandleForReading.readabilityHandler = { banner.add(Array($0.availableData)) }
    #expect(await banner.wait(for: "SSH-2.0"))
    pipe.fileHandleForReading.readabilityHandler = nil
    f.close()
}

@Test func rejectsBadHostAndBadKey() async throws {
    let server = try LocalServer()
    await #expect(throws: SSHFailure.hostKeyRejected) { try await server.connect(accept: false) }
    await #expect(throws: SSHFailure.authentication) { try await server.connect(key: SSHKeys.generate()) }
    await #expect(throws: SSHFailure.self) {
        try await SSHSession.connect(host: "127.0.0.1", port: 1, username: "x", credential: .password("x")) { _ in true }
    }
}

@Test func sftpRoundTrip() async throws {
    let server = try LocalServer(); let s = try await server.connect(); defer { s.close() }
    let ftp = try await s.sftp()
    let remote = server.dir.appendingPathComponent("files").path
    try await ftp.makeDirectory(remote)
    let src = server.dir.appendingPathComponent("src"), back = server.dir.appendingPathComponent("back")
    let payload = Data((0..<300_001).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    try payload.write(to: src)
    try await ftp.upload(src, to: remote + "/ü file.bin")
    try await ftp.makeDirectory(remote + "/sub")
    let list = try await ftp.list(remote).sorted { $0.name < $1.name }
    #expect(list.map(\.isDirectory).filter { $0 }.count == 1)
    #expect(list.first { !$0.isDirectory }?.size == 300_001)
    try await ftp.download(remote + "/ü file.bin", to: back)
    #expect(try Data(contentsOf: back) == payload)
    try await ftp.rename(remote + "/ü file.bin", to: remote + "/b")
    try await ftp.removeFile(remote + "/b"); try await ftp.removeDirectory(remote + "/sub")
    #expect(try await ftp.list(remote).isEmpty)
    await #expect(throws: SFTPFailure.self) { try await ftp.list(remote + "/nope") }
    #expect(try await ftp.realPath("/usr/..") == "/")
}

@Test func keyFormats() throws {
    let raw = SSHKeys.generate()
    #expect(try SSHKeys.publicKey(raw).hasPrefix("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5"))
    #expect(throws: SSHFailure.badKey) { try SSHKeys.importOpenSSH("junk") }
}
