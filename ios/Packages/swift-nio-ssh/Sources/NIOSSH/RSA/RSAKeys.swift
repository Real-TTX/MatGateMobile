// MatGate: this file is not part of swift-nio-ssh (see MATGATE.md).
//
// RSA keys with the signatures of RFC 8332 (rsa-sha2-512, rsa-sha2-256). The blob of a key stays "ssh-rsa" (RFC 4253 § 6.6); a signature with SHA-1
// ("ssh-rsa" as the name of an algorithm) is neither offered nor made nor accepted. The mathematics is the system's (Security.framework).

@preconcurrency import Crypto
import Foundation
import NIOCore
import NIOFoundationCompat
import Security

/// Why an RSA key is not taken.
public enum NIOSSHRSAKeyError: Error, Equatable, Sendable {
    /// The modulus has this many bits: not 2048 to 8192.
    case size(Int)
    /// Not an RSA key, or one whose numbers are wrong.
    case invalid
}

/// The names RFC 8332 gives to signatures with an RSA key, the preferred one first.
internal enum RSASignatureAlgorithm: String, CaseIterable, Sendable {
    case sha512 = "rsa-sha2-512"
    case sha256 = "rsa-sha2-256"

    var secKeyAlgorithm: SecKeyAlgorithm {
        switch self {
        case .sha512: return .rsaSignatureMessagePKCS1v15SHA512
        case .sha256: return .rsaSignatureMessagePKCS1v15SHA256
        }
    }

    init?<Bytes: Collection>(name: Bytes) where Bytes.Element == UInt8 {
        guard let match = Self.allCases.first(where: { name.elementsEqual($0.rawValue.utf8) }) else { return nil }
        self = match
    }

    /// What to sign in with, in order. A server that names one of ours in its server-sig-algs gets the best it names, and only that. One that names
    /// none (or sends no list) may still take them (RFC 8332 § 3.3): both are tried.
    static func candidates(serverAlgorithms: [Substring]?) -> [RSASignatureAlgorithm] {
        if let list = serverAlgorithms, let best = allCases.first(where: { list.contains(Substring($0.rawValue)) }) { return [best] }
        return allCases
    }
}

/// An RSA public key: its two numbers (big-endian, no leading zero), and the system's key made of them.
internal struct RSAPublicKey: @unchecked Sendable {
    static let bits = 2048...8192

    let modulus: Data
    let exponent: Data
    private let key: SecKey

    init(modulus: Data, exponent: Data) throws {
        guard let top = modulus.first, top != 0, let low = modulus.last else { throw NIOSSHRSAKeyError.invalid }
        let size = modulus.count * 8 - top.leadingZeroBitCount
        guard Self.bits.contains(size) else { throw NIOSSHRSAKeyError.size(size) }
        // odd, at least 3, at most 32 bits: what the system computes with and every tool makes
        guard low & 1 == 1, let first = exponent.first, first != 0, exponent.count <= 4, exponent.last! & 1 == 1, exponent.count > 1 || first >= 3
        else { throw NIOSSHRSAKeyError.invalid }
        let der = RSADER.sequence([RSADER.integer(modulus), RSADER.integer(exponent)])
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary
        guard let key = SecKeyCreateWithData(der as CFData, attributes, nil) else { throw NIOSSHRSAKeyError.invalid }
        self.modulus = Data(modulus)
        self.exponent = Data(exponent)
        self.key = key
    }

    func isValidSignature<Message: DataProtocol>(_ signature: RSASignature, for message: Message) -> Bool {
        // the number as bytes: one that lost leading zeros is filled up (as OpenSSH does), one longer than the modulus is none
        guard !signature.bytes.isEmpty, signature.bytes.count <= modulus.count else { return false }
        let full = Data(count: modulus.count - signature.bytes.count) + signature.bytes
        return SecKeyVerifySignature(key, signature.algorithm.secKeyAlgorithm, Data(message) as CFData, full as CFData, nil)
    }
}

extension RSAPublicKey: Hashable {
    static func == (lhs: RSAPublicKey, rhs: RSAPublicKey) -> Bool { lhs.modulus == rhs.modulus && lhs.exponent == rhs.exponent }

    func hash(into hasher: inout Hasher) {
        hasher.combine(modulus)
        hasher.combine(exponent)
    }
}

internal struct RSASignature: Hashable, Sendable {
    let algorithm: RSASignatureAlgorithm
    let bytes: Data
}

/// An RSA private key of the system and the algorithm it signs with next.
internal struct RSAPrivateKey: @unchecked Sendable {
    let publicKey: RSAPublicKey
    var algorithm: RSASignatureAlgorithm = .sha512
    private let key: SecKey

    init(_ key: SecKey) throws {
        guard let half = SecKeyCopyPublicKey(key), let attributes = SecKeyCopyAttributes(half) as? [CFString: Any],
            attributes[kSecAttrKeyType] as? String == kSecAttrKeyTypeRSA as String,
            let der = SecKeyCopyExternalRepresentation(half, nil) as Data?, let (modulus, exponent) = RSADER.publicKey(der)
        else { throw NIOSSHRSAKeyError.invalid }
        self.key = key
        publicKey = try RSAPublicKey(modulus: modulus, exponent: exponent)
    }

    func signature<Message: DataProtocol>(for message: Message) throws -> RSASignature {
        // what the system says about a failure is not handed on: nothing about the key leaves here
        guard let bytes = SecKeyCreateSignature(key, algorithm.secKeyAlgorithm, Data(message) as CFData, nil) as Data? else { throw NIOSSHRSAKeyError.invalid }
        return RSASignature(algorithm: algorithm, bytes: bytes)
    }
}

extension NIOSSHPrivateKey {
    /// An RSA key of 2048 to 8192 bits; throws ``NIOSSHRSAKeyError``.
    public init(rsaKey key: SecKey) throws {
        self.init(backingKey: .rsa(try RSAPrivateKey(key)))
    }

    /// The algorithm an RSA key signs with; nil for the other kinds, whose key and signature have one name.
    internal var rsaAlgorithm: RSASignatureAlgorithm? {
        guard case .rsa(let key) = self.backingKey else { return nil }
        return key.algorithm
    }

    /// The same key, signing with `algorithm` (nothing changes for the other kinds).
    internal func signing(with algorithm: RSASignatureAlgorithm?) -> NIOSSHPrivateKey {
        guard case .rsa(var key) = self.backingKey, let algorithm else { return self }
        key.algorithm = algorithm
        return NIOSSHPrivateKey(backingKey: .rsa(key))
    }
}

extension NIOSSHSignature {
    /// The algorithm of an RSA signature; nil for the other kinds.
    internal var rsaAlgorithm: RSASignatureAlgorithm? {
        guard case .rsa(let signature) = self.backingSignature else { return nil }
        return signature.algorithm
    }
}

extension NIOSSHPublicKey {
    /// The prefix of an RSA public key.
    internal static let rsaPublicKeyPrefix = "ssh-rsa".utf8

    internal var isRSA: Bool {
        if case .rsa = self.backingKey { return true }
        return false
    }

    /// Whether a host key and its signature are what the key exchange agreed on: an RSA key is "ssh-rsa" itself, its signature names the algorithm.
    internal func matches(negotiated algorithm: Substring, signature: NIOSSHSignature) -> Bool {
        guard self.isRSA else { return self.keyPrefix.elementsEqual(algorithm.utf8) }
        return signature.rsaAlgorithm.map { algorithm == $0.rawValue } ?? false
    }
}

extension ByteBuffer {
    /// `mpint e, mpint n` (RFC 4253 § 6.6).
    internal mutating func writeRSAPublicKey(_ key: RSAPublicKey) -> Int {
        self.writePositiveMPInt(key.exponent) + self.writePositiveMPInt(key.modulus)
    }

    internal mutating func readRSAPublicKey() throws -> NIOSSHPublicKey? {
        guard let exponent = self.readSSHString(), let modulus = self.readSSHString() else { return nil }
        return NIOSSHPublicKey(backingKey: .rsa(try RSAPublicKey(modulus: Self.positive(modulus), exponent: Self.positive(exponent))))
    }

    internal mutating func writeRSASignature(_ signature: RSASignature) -> Int {
        self.writeSSHString(signature.algorithm.rawValue.utf8) + self.writeSSHString(signature.bytes)
    }

    internal mutating func readRSASignature(_ algorithm: RSASignatureAlgorithm) -> NIOSSHSignature? {
        guard let bytes = self.readSSHString() else { return nil }
        return NIOSSHSignature(backingSignature: .rsa(.init(algorithm: algorithm, bytes: Data(bytes.readableBytesView))))
    }

    /// The bytes of an mpint that is positive and written as RFC 4251 § 5 has it (a zero in front only where the sign needs it).
    private static func positive(_ mpint: ByteBuffer) throws -> Data {
        let bytes = Data(mpint.readableBytesView)
        guard let first = bytes.first, first & 0x80 == 0 else { throw NIOSSHRSAKeyError.invalid }
        guard first == 0 else { return bytes }
        guard bytes.count > 1, bytes[1] & 0x80 != 0 else { throw NIOSSHRSAKeyError.invalid }
        return Data(bytes.dropFirst())
    }
}

/// The little DER an `RSAPublicKey` (PKCS#1) needs.
internal enum RSADER {
    static func integer(_ number: Data) -> Data {
        element(0x02, (number.first ?? 0) & 0x80 == 0 ? number : Data([0]) + number)
    }

    static func sequence(_ parts: [Data]) -> Data { element(0x30, parts.reduce(Data(), +)) }

    private static func element(_ tag: UInt8, _ body: Data) -> Data {
        var length = Data()
        if body.count < 0x80 {
            length.append(UInt8(body.count))
        } else {
            var rest = body.count
            while rest > 0 {
                length.insert(UInt8(rest & 0xFF), at: 0)
                rest >>= 8
            }
            length.insert(0x80 | UInt8(length.count), at: 0)
        }
        return Data([tag]) + length + body
    }

    /// Modulus and exponent without leading zeros.
    static func publicKey(_ der: Data) -> (Data, Data)? {
        var outer = [UInt8](der)[...]
        guard var body = read(0x30, &outer), let modulus = read(0x02, &body), let exponent = read(0x02, &body) else { return nil }
        return (Data(modulus.drop { $0 == 0 }), Data(exponent.drop { $0 == 0 }))
    }

    private static func read(_ tag: UInt8, _ bytes: inout ArraySlice<UInt8>) -> ArraySlice<UInt8>? {
        guard bytes.popFirst() == tag, let first = bytes.popFirst() else { return nil }
        var length = Int(first)
        if first >= 0x80 {
            length = 0
            guard first & 0x7F <= 4 else { return nil }
            for _ in 0..<(first & 0x7F) {
                guard let next = bytes.popFirst() else { return nil }
                length = length << 8 | Int(next)
            }
        }
        guard length <= bytes.count else { return nil }
        defer { bytes = bytes.dropFirst(length) }
        return bytes.prefix(length)
    }
}
