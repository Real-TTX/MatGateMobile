import CryptoKit
import Foundation
import NIOSSH

/// The host key an SSH server showed (trust on first use, as the RDP certificate): its algorithm, the SHA-256 of its wire form – as hex for the
/// app's known hosts, and as OpenSSH writes it ("SHA256:…", what `ssh-keygen -lf` and the server's admin show) – and the public key line.
public struct SSHHostKey: Sendable, Equatable {
    public var host: String
    public var port: Int
    /// "ssh-ed25519", "ecdsa-sha2-nistp256", …
    public var algorithm: String
    /// SHA-256 of the key blob, lowercase hex.
    public var sha256: String
    /// "SHA256:" + base64 without padding.
    public var fingerprint: String
    /// The key as an authorized_keys line ("ssh-ed25519 AAAA…").
    public var publicKey: String

    public init(host: String, port: Int, algorithm: String, sha256: String, fingerprint: String, publicKey: String) {
        self.host = host
        self.port = port
        self.algorithm = algorithm
        self.sha256 = sha256
        self.fingerprint = fingerprint
        self.publicKey = publicKey
    }

    public init(host: String, port: Int, key: NIOSSHPublicKey) {
        self.init(host: host, port: port, openSSH: String(openSSHPublicKey: key))
    }

    /// From an OpenSSH public key line ("type base64 [comment]").
    public init(host: String, port: Int, openSSH line: String) {
        let parts = line.split(separator: " ")
        let blob = parts.count > 1 ? [UInt8](Data(base64Encoded: String(parts[1])) ?? Data()) : []
        let digest = [UInt8](SHA256.hash(data: blob))
        self.init(host: host, port: port, algorithm: parts.first.map(String.init) ?? "", sha256: digest.map { String(format: "%02x", $0) }.joined(),
                  fingerprint: Self.openSSHFingerprint(digest), publicKey: parts.prefix(2).joined(separator: " "))
    }

    /// OpenSSH's way of writing a SHA-256 fingerprint.
    public static func openSSHFingerprint(_ digest: [UInt8]) -> String {
        "SHA256:" + Data(digest).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    /// The fingerprint OpenSSH writes for a SHA-256 kept as hex (the known hosts keep hex).
    public static func openSSHFingerprint(hex: String) -> String? {
        let clean = hex.lowercased().filter(\.isHexDigit)
        guard clean.count == 64 else { return nil }
        var bytes: [UInt8] = []
        var index = clean.startIndex
        while index < clean.endIndex {
            let next = clean.index(index, offsetBy: 2)
            bytes.append(UInt8(clean[index..<next], radix: 16) ?? 0)
            index = next
        }
        return openSSHFingerprint(bytes)
    }

    private static let names = ["ssh-ed25519": "Ed25519", "ecdsa-sha2-nistp256": "ECDSA P-256", "ecdsa-sha2-nistp384": "ECDSA P-384",
                                "ecdsa-sha2-nistp521": "ECDSA P-521", "ssh-rsa": "RSA"]

    /// The algorithm in words ("Ed25519", "ECDSA P-256").
    public var algorithmName: String { Self.names[algorithm] ?? algorithm }

    /// The algorithm of such a name; an algorithm stays as it is (the known hosts have both: the terminal keeps the name, SFTP the algorithm).
    static func algorithm(named name: String) -> String { names.first { $0.value == name }?.key ?? name }
}
