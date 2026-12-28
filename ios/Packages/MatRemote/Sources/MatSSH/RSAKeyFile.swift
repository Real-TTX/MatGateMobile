import Foundation
import NIOSSH
import Security

/// The RSA keys of `SSHPrivateKey`: the numbers of a key file as a key of the system (Security.framework does the mathematics), 2048 to 8192 bits.
enum RSAKeyFile {
    /// PKCS#1 (`BEGIN RSA PRIVATE KEY`, RFC 8017 A.1.2): version 0 and eight numbers.
    static func pkcs1(_ der: [UInt8]) throws -> NIOSSHPrivateKey {
        var outer = DERReader(der)
        guard var fields = outer.element(0x30).map(DERReader.init) else { throw SSHPrivateKey.ParseError.damaged }
        guard let version = fields.integer(), version.isEmpty, let modulus = fields.integer() else { throw SSHPrivateKey.ParseError.damaged }
        for _ in 0..<7 { guard fields.integer() != nil else { throw SSHPrivateKey.ParseError.damaged } }
        return try key(der, modulus: modulus)
    }

    /// The PKCS#1 key in a PKCS#8 one (RFC 5208) whose algorithm is rsaEncryption; nil: another kind of key.
    static func pkcs1(inPKCS8 der: [UInt8]) -> [UInt8]? {
        var outer = DERReader(der)
        guard var info = outer.element(0x30).map(DERReader.init), info.integer() != nil, var algorithm = info.element(0x30).map(DERReader.init),
              algorithm.element(0x06) == [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01] else { return nil }
        return info.element(0x04)
    }

    /// The numbers as OpenSSH's file has them (`n, e, d, iqmp, p, q`). The two exponents of the primes, which PKCS#1 has besides, are only remainders.
    static func openSSH(modulus: [UInt8], exponent: [UInt8], secret: [UInt8], coefficient: [UInt8], p: [UInt8], q: [UInt8]) throws -> NIOSSHPrivateKey {
        let numbers = [modulus, exponent, secret, p, q, coefficient].map { Array($0.drop { $0 == 0 }) }
        let (n, d, p, q) = (numbers[0], numbers[2], numbers[3], numbers[4])
        // the primes are odd and larger than one: one less is the last bit cleared
        guard numbers.allSatisfy({ !$0.isEmpty && $0.count <= n.count }), let pLast = p.last, let qLast = q.last, pLast & 1 == 1, qLast & 1 == 1,
              p != [1], q != [1] else { throw SSHPrivateKey.ParseError.damaged }
        try check(modulus: n)
        let exponents = [p, q].map { remainder(d, $0.dropLast() + [$0.last! & 0xFE]) }
        let all = [[], n, numbers[1], d, p, q, exponents[0], exponents[1], numbers[5]]
        return try key(DERReader.write(0x30, all.flatMap(DERReader.integer)), modulus: n)
    }

    private static func check(modulus: [UInt8]) throws {
        let bits = modulus.count * 8 - (modulus.first?.leadingZeroBitCount ?? 0)
        guard (2048...8192).contains(bits) else { throw SSHPrivateKey.ParseError.rsaSize(bits) }
    }

    private static func key(_ pkcs1: [UInt8], modulus: [UInt8]) throws -> NIOSSHPrivateKey {
        try check(modulus: modulus)
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary
        // a signature tried once: numbers that do not belong together are found here, not at the server
        let probe = Data("MatGate".utf8) as CFData
        let algorithm = SecKeyAlgorithm.rsaSignatureMessagePKCS1v15SHA512
        guard let key = SecKeyCreateWithData(Data(pkcs1) as CFData, attributes, nil), let half = SecKeyCopyPublicKey(key),
              let signature = SecKeyCreateSignature(key, algorithm, probe, nil), SecKeyVerifySignature(half, algorithm, probe, signature, nil),
              let made = try? NIOSSHPrivateKey(rsaKey: key) else { throw SSHPrivateKey.ParseError.damaged }
        return made
    }

    /// a mod m of two big-endian numbers (m > 0), bit by bit.
    static func remainder(_ a: [UInt8], _ m: [UInt8]) -> [UInt8] {
        // 32-bit limbs, the lowest first; one more than m needs
        func limbs(_ bytes: [UInt8], _ count: Int) -> [UInt32] {
            var out = [UInt32](repeating: 0, count: count)
            for (index, byte) in bytes.reversed().enumerated() where index / 4 < count { out[index / 4] |= UInt32(byte) << UInt32(index % 4 * 8) }
            return out
        }
        let count = m.count / 4 + 2
        let modulus = limbs(m, count)
        var rest = [UInt32](repeating: 0, count: count)
        var less = rest
        for byte in a {
            for bit in stride(from: 7, through: 0, by: -1) {
                var carry = UInt32(byte >> UInt8(bit)) & 1
                var borrow: UInt32 = 0
                for index in 0..<count {
                    let shifted = rest[index] << 1 | carry
                    carry = rest[index] >> 31
                    rest[index] = shifted
                    let (first, one) = shifted.subtractingReportingOverflow(modulus[index])
                    let (second, two) = first.subtractingReportingOverflow(borrow)
                    less[index] = second
                    borrow = one || two ? 1 : 0
                }
                if borrow == 0 { swap(&rest, &less) }
            }
        }
        let bytes = rest.reversed().flatMap { [UInt8($0 >> 24), UInt8($0 >> 16 & 0xFF), UInt8($0 >> 8 & 0xFF), UInt8($0 & 0xFF)] }
        return Array(bytes.drop { $0 == 0 })
    }
}

/// The DER of a key file: elements one after the other.
struct DERReader {
    private var bytes: ArraySlice<UInt8>

    init(_ bytes: [UInt8]) { self.bytes = bytes[...] }

    /// The contents of the next element, when it has this tag.
    mutating func element(_ tag: UInt8) -> [UInt8]? {
        guard bytes.first == tag, let first = bytes.dropFirst().first else { return nil }
        var rest = bytes.dropFirst(2)
        var length = Int(first)
        if first >= 0x80 {
            let count = Int(first & 0x7F)
            guard (1...4).contains(count), rest.count >= count else { return nil }
            length = rest.prefix(count).reduce(0) { $0 << 8 | Int($1) }
            rest = rest.dropFirst(count)
        }
        guard length <= rest.count else { return nil }
        bytes = rest.dropFirst(length)
        return Array(rest.prefix(length))
    }

    /// The next INTEGER, positive, without leading zeros (zero is empty).
    mutating func integer() -> [UInt8]? {
        guard let value = element(0x02), let first = value.first, first & 0x80 == 0 else { return nil }
        return Array(value.drop { $0 == 0 })
    }

    static func integer(_ number: [UInt8]) -> [UInt8] {
        write(0x02, (number.first ?? 0x80) & 0x80 == 0 ? number : [0] + number)
    }

    static func write(_ tag: UInt8, _ body: [UInt8]) -> [UInt8] {
        guard body.count >= 0x80 else { return [tag, UInt8(body.count)] + body }
        var length: [UInt8] = []
        var rest = body.count
        while rest > 0 {
            length.insert(UInt8(rest & 0xFF), at: 0)
            rest >>= 8
        }
        return [tag, 0x80 | UInt8(length.count)] + length + body
    }
}
