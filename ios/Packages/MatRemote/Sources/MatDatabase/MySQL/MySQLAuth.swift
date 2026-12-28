import CryptoKit
import Foundation
import Security

/// How a password is proven to MySQL and MariaDB, by the server's name of the way.
enum MySQLAuth: String {
    case native = "mysql_native_password"
    case cachingSha2 = "caching_sha2_password"
    case sha256 = "sha256_password"
    /// The password itself (PAM, LDAP).
    case clear = "mysql_clear_password"

    /// The proof for the server's salt; nil for the ways that send the password itself.
    func proof(_ password: String, salt: [UInt8]) -> [UInt8]? {
        let password = Array(password.utf8)
        switch self {
        case .native:
            guard !password.isEmpty else { return [] }
            let once = Self.sha1(password)
            return Self.xor(once, Self.sha1(salt + Self.sha1(once)))
        case .cachingSha2:
            guard !password.isEmpty else { return [0] }
            let once = Self.sha256(password)
            return Self.xor(once, Self.sha256(Self.sha256(once) + salt))
        case .sha256: return password.isEmpty ? [0] : nil
        case .clear: return nil
        }
    }

    /// The password readable, as the server wants it inside TLS.
    static func readable(_ password: String) -> [UInt8] { Array(password.utf8) + [0] }

    /// The password for the server's RSA key (PEM), mixed with the salt: without TLS. Whoever holds the key can read it.
    static func encrypted(_ password: String, salt: [UInt8], key pem: [UInt8]) throws -> [UInt8] {
        guard !salt.isEmpty, let der = der(pem) else { throw DatabaseError.broken(.mysql, "the server's key cannot be read.") }
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary
        guard let key = SecKeyCreateWithData(Data(der) as CFData, attributes, nil) else {
            throw DatabaseError.broken(.mysql, "the server's key cannot be read.")
        }
        let mixed = readable(password).enumerated().map { $1 ^ salt[$0 % salt.count] }
        guard let sealed = SecKeyCreateEncryptedData(key, .rsaEncryptionOAEPSHA1, Data(mixed) as CFData, nil) else {
            throw DatabaseError.broken(.mysql, "the password cannot be encrypted with the server's key.")
        }
        return Array(sealed as Data)
    }

    /// The PKCS#1 key out of "BEGIN PUBLIC KEY" (its algorithm and a bit string around it) or "BEGIN RSA PUBLIC KEY".
    static func der(_ pem: [UInt8]) -> [UInt8]? {
        let lines = String(decoding: pem, as: UTF8.self).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let begin = lines.firstIndex(where: { $0.hasPrefix("-----BEGIN ") }),
              let end = lines[begin...].firstIndex(where: { $0.hasPrefix("-----END ") }),
              let data = Data(base64Encoded: lines[lines.index(after: begin)..<end].joined()) else { return nil }
        if lines[begin].contains("RSA PUBLIC KEY") { return Array(data) }
        guard lines[begin].contains("PUBLIC KEY") else { return nil }
        var outer = Der(Array(data)[...])
        guard var body = outer.enter(0x30), body.enter(0x30) != nil, let bits = body.enter(0x03)?.bytes, bits.first == 0 else { return nil }
        return Array(bits.dropFirst())
    }

    private static func sha1(_ bytes: [UInt8]) -> [UInt8] { Array(Insecure.SHA1.hash(data: Data(bytes))) }
    private static func sha256(_ bytes: [UInt8]) -> [UInt8] { Array(SHA256.hash(data: Data(bytes))) }
    private static func xor(_ a: [UInt8], _ b: [UInt8]) -> [UInt8] { zip(a, b).map { $0 ^ $1 } }
}
