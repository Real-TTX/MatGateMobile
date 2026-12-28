import CommonCrypto
import CryptoKit
import Foundation

/// The client's side of SCRAM-SHA-256 (RFC 5802, 7677) as PostgreSQL has it: the password never leaves, and the server has to prove that it knows it too.
/// Over TLS with "-PLUS": bound to the server's certificate, so that nobody can stand in between with one of his own.
struct PostgresScram {
    static let plain = "SCRAM-SHA-256"
    static let plus = "SCRAM-SHA-256-PLUS"
    /// PostgreSQL's default is 4096; more than this is no setting but an attempt to keep the device busy.
    static let maxIterations = 10_000_000

    let mechanism: String
    private let header: String
    private let binding: [UInt8]
    private let firstBare: String
    private let nonce: String
    private let password: String
    private var serverSignature: [UInt8]?
    /// The server proved itself.
    private(set) var isFinished = false

    /// `offered`: the server's mechanisms; `binding`: `tls-server-end-point` of the connection's certificate, nil without TLS or when it has none.
    /// Nil: the server has no mechanism of ours. PostgreSQL takes the user of the start message, `userName` is for the RFC's example.
    init?(offered: [String], password: String, binding: [UInt8]?, encrypted: Bool, userName: String = "", nonce: String = Self.newNonce()) {
        if let binding, offered.contains(Self.plus) {
            mechanism = Self.plus
            header = "p=tls-server-end-point,,"
            self.binding = binding
        } else if offered.contains(Self.plain) {
            mechanism = Self.plain
            // "y": this side could, the server did not offer it – the server refuses when it did (somebody took it out of the list).
            header = encrypted && binding != nil ? "y,," : "n,,"
            self.binding = []
        } else {
            return nil
        }
        self.password = password
        self.nonce = nonce
        firstBare = "n=\(userName),r=\(nonce)"
    }

    static func newNonce() -> String {
        Data((0..<18).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
    }

    var first: [UInt8] { Array((header + firstBare).utf8) }

    /// The answer to the server's challenge; nil: it is none.
    mutating func final(_ challenge: [UInt8]) throws -> [UInt8] {
        let text = String(decoding: challenge, as: UTF8.self)
        let fields = Self.fields(text)
        guard fields["m"] == nil, let serverNonce = fields["r"], serverNonce.hasPrefix(nonce), serverNonce.utf8.count > nonce.utf8.count,
              let salt = fields["s"].flatMap({ Data(base64Encoded: $0) }), !salt.isEmpty,
              let iterations = fields["i"].flatMap(Int.init), iterations > 0
        else { throw DatabaseError.broken(.postgres, "the sign-in's challenge cannot be read.") }
        guard iterations <= Self.maxIterations else { throw DatabaseError.tooLarge(.postgres, "the sign-in asks for too many rounds.") }

        let salted = SymmetricKey(data: Self.pbkdf2(Array(Self.prepared(password).utf8), salt: Array(salt), iterations: iterations))
        let clientKey = Self.hmac(salted, "Client Key")
        let withoutProof = "c=" + Data(Array(header.utf8) + binding).base64EncodedString() + ",r=" + serverNonce
        let message = firstBare + "," + text + "," + withoutProof
        let signature = Self.hmac(SymmetricKey(data: Data(SHA256.hash(data: clientKey))), message)
        serverSignature = Self.hmac(SymmetricKey(data: Self.hmac(salted, "Server Key")), message)
        let proof = zip(clientKey, signature).map { $0 ^ $1 }
        return Array((withoutProof + ",p=" + Data(proof).base64EncodedString()).utf8)
    }

    /// The server's proof.
    mutating func finish(_ answer: [UInt8]) throws {
        guard let expected = serverSignature,
              let given = Self.fields(String(decoding: answer, as: UTF8.self))["v"].flatMap({ Data(base64Encoded: $0) }),
              given.count == expected.count, zip(given, expected).reduce(0, { $0 | ($1.0 ^ $1.1) }) == 0
        else { throw DatabaseError.broken(.postgres, "the server did not prove that it knows the password.") }
        isFinished = true
    }

    private static func fields(_ text: String) -> [Character: String] {
        var out: [Character: String] = [:]
        for part in text.split(separator: ",") where part.dropFirst().first == "=" {
            if let name = part.first, out[name] == nil { out[name] = String(part.dropFirst(2)) }
        }
        return out
    }

    private static func hmac(_ key: SymmetricKey, _ text: String) -> [UInt8] {
        Array(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: key))
    }

    static func pbkdf2(_ password: [UInt8], salt: [UInt8], iterations: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 32)
        let status = (password + [0]).withUnsafeBytes { bytes in // never empty: that has no address
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), bytes.bindMemory(to: CChar.self).baseAddress, password.count, salt, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations), &out, out.count)
        }
        precondition(status == kCCSuccess, "PBKDF2")
        return out
    }

    /// SASLprep (RFC 4013) as PostgreSQL does it: a password with characters that are not allowed is taken as it is.
    static func prepared(_ password: String) -> String {
        if password.utf8.allSatisfy({ $0 < 0x80 }) { return password }
        var mapped = String.UnicodeScalarView()
        for scalar in password.unicodeScalars {
            switch scalar.value {
            case 0xAD, 0x34F, 0x1806, 0x180B...0x180D, 0x200B...0x200D, 0x2060, 0xFE00...0xFE0F, 0xFEFF: continue
            case 0xA0, 0x1680, 0x2000...0x200A, 0x202F, 0x205F, 0x3000: mapped.append(" ")
            default: mapped.append(scalar)
            }
        }
        let normal = String(mapped).precomposedStringWithCompatibilityMapping
        let forbidden = normal.unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            case .control, .privateUse, .surrogate, .unassigned: return true
            default: return [0x340, 0x341, 0x200E, 0x200F].contains(scalar.value) || (0x202A...0x202E).contains(scalar.value)
                || (0x206A...0x206F).contains(scalar.value) || (0xFFF9...0xFFFD).contains(scalar.value) || (0x2FF0...0x2FFB).contains(scalar.value)
            }
        }
        return forbidden || normal.isEmpty ? password : normal
    }

    // MARK: - channel binding

    /// `tls-server-end-point` (RFC 5929): the certificate's hash with the hash of its own signature; nil when that is not plain (Ed25519, PSS).
    static func endPoint(_ certificate: [UInt8]) -> [UInt8]? {
        // Certificate ::= SEQUENCE { tbsCertificate, signatureAlgorithm SEQUENCE { OID, … }, signature }
        var reader = Der(certificate[...])
        guard var body = reader.enter(0x30), body.enter(0x30) != nil, var algorithm = body.enter(0x30), let oid = algorithm.enter(0x06)?.bytes else { return nil }
        let data = Data(certificate)
        let rsa: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01], ecdsa: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04]
        switch Array(oid) {
        case rsa + [0x04], rsa + [0x05], rsa + [0x0B], ecdsa + [0x01], ecdsa + [0x03, 0x02]: return Array(SHA256.hash(data: data)) // MD5 and SHA-1 count as SHA-256
        case rsa + [0x0C], ecdsa + [0x03, 0x03]: return Array(SHA384.hash(data: data))
        case rsa + [0x0D], ecdsa + [0x03, 0x04]: return Array(SHA512.hash(data: data))
        default: return nil
        }
    }
}

/// Just enough DER to walk through a certificate or a public key: every length is checked.
struct Der {
    private(set) var bytes: ArraySlice<UInt8>
    init(_ bytes: ArraySlice<UInt8>) { self.bytes = bytes }

    /// The content of the next element, which must have this tag; this one moves past it.
    mutating func enter(_ tag: UInt8) -> Der? {
        guard bytes.first == tag else { return nil }
        var rest = bytes.dropFirst()
        guard let first = rest.popFirst() else { return nil }
        var length = Int(first)
        if first & 0x80 != 0 {
            let count = Int(first & 0x7F)
            guard (1...4).contains(count), rest.count >= count else { return nil }
            length = rest.prefix(count).reduce(0) { $0 << 8 | Int($1) }
            rest = rest.dropFirst(count)
        }
        guard length <= rest.count else { return nil }
        bytes = rest.dropFirst(length)
        return Der(rest.prefix(length))
    }
}
