import Crypto
import Foundation
import NIOCore

/// Ed25519 identities: generate, import from OpenSSH format, and print the public half.
public enum SSHKeys {
    public static func generate() -> Data { Curve25519.Signing.PrivateKey().rawRepresentation }

    public static func publicKey(_ raw: Data, comment: String = "deskphone") throws -> String {
        let pub = try Curve25519.Signing.PrivateKey(rawRepresentation: raw).publicKey.rawRepresentation
        var b = ByteBuffer(); b.sftp("ssh-ed25519"); b.sftp(Array(pub))
        return "ssh-ed25519 \(Data(b.readableBytesView).base64EncodedString()) \(comment)"
    }

    public static func importOpenSSH(_ pem: String) throws -> Data {
        let body = pem.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("-----") }.joined()
        guard pem.contains("BEGIN OPENSSH PRIVATE KEY"), let d = Data(base64Encoded: body), d.starts(with: Data("openssh-key-v1\0".utf8)) else { throw SSHFailure.badKey }
        var b = ByteBuffer(bytes: d.dropFirst(15))
        guard b.sftpString() == "none", b.sftpString() == "none", b.sftpBytes() != nil, b.readInteger(as: UInt32.self) == 1,
              b.sftpBytes() != nil, let inner = b.sftpBytes() else { throw SSHFailure.badKey }
        var k = ByteBuffer(bytes: inner)
        guard let c1 = k.readInteger(as: UInt32.self), c1 == k.readInteger(as: UInt32.self), k.sftpString() == "ssh-ed25519",
              let pub = k.sftpBytes(), let priv = k.sftpBytes(), priv.count == 64, Array(priv.suffix(32)) == pub else { throw SSHFailure.badKey }
        return Data(priv.prefix(32))
    }
}
