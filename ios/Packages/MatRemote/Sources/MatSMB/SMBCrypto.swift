import CommonCrypto
import CryptoKit
import Foundation

/// What SMB 3 signs and encrypts with ([MS-SMB2] 3.1.4): GCM, GMAC, HMAC and SHA-512 are CryptoKit's; CMAC (RFC 4493) and CCM (RFC 3610), which it does
/// not have, are built here on the system's AES.
enum SMBCrypto {
    struct Failure: Error {}

    static let blockSize = 16

    /// The time depends on the length only, not on where the first difference is.
    static func isEqual(_ left: [UInt8], _ right: [UInt8]) -> Bool {
        guard left.count == right.count else { return false }
        var difference: UInt8 = 0
        for index in left.indices { difference |= left[index] ^ right[index] }
        return difference == 0
    }

    /// SP800-108 in counter mode with HMAC-SHA256, 32-bit counter and length ([MS-SMB2] 3.1.4.2). `label` and `context` with their closing zero.
    static func derive(key: [UInt8], label: [UInt8], context: [UInt8], bytes count: Int) -> [UInt8] {
        let bits = UInt32(count * 8)
        var out: [UInt8] = []
        var counter: UInt32 = 1
        while out.count < count {
            var hmac = HMAC<SHA256>(key: SymmetricKey(data: key))
            hmac.update(data: bigEndian(counter))
            hmac.update(data: label)
            hmac.update(data: [0] as [UInt8])
            hmac.update(data: context)
            hmac.update(data: bigEndian(bits))
            out += Array(hmac.finalize())
            counter += 1
        }
        return Array(out.prefix(count))
    }

    private static func bigEndian(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - 8 * UInt32($0))) } }

    static func sha512(_ parts: [UInt8]...) -> [UInt8] {
        var hash = SHA512()
        for part in parts { hash.update(data: part) }
        return Array(hash.finalize())
    }

    static func hmacSHA256(key: [UInt8], _ message: UnsafeRawBufferPointer) -> [UInt8] {
        var hmac = HMAC<SHA256>(key: SymmetricKey(data: key))
        hmac.update(data: message)
        return Array(hmac.finalize())
    }

    // MARK: - CMAC

    /// AES-CMAC (RFC 4493).
    static func cmac(key: [UInt8], _ message: UnsafeRawBufferPointer) throws -> [UInt8] {
        func doubled(_ block: [UInt8]) -> [UInt8] {
            var out = [UInt8](repeating: 0, count: 16)
            for index in 0..<16 { out[index] = block[index] << 1 | (index < 15 ? block[index + 1] >> 7 : 0) }
            // as constant in time as the rest: no branch on the key
            out[15] ^= 0x87 & (0 &- (block[0] >> 7))
            return out
        }
        let zero = [UInt8](repeating: 0, count: 16)
        let once = try doubled(Mac(key: key).ended(with: zero))
        let isWhole = !message.isEmpty && message.count % blockSize == 0
        let subkey = isWhole ? once : doubled(once)
        let head = message.isEmpty ? 0 : (message.count - 1) / blockSize * blockSize
        var last = Array(message[head...])
        if !isWhole {
            last.append(0x80)
            last += [UInt8](repeating: 0, count: blockSize - last.count)
        }
        for index in 0..<16 { last[index] ^= subkey[index] }
        let mac = try Mac(key: key)
        try mac.add(UnsafeRawBufferPointer(rebasing: message[..<head]))
        return try mac.ended(with: last)
    }

    /// CBC with an empty start value, of which only the last block counts.
    private final class Mac {
        private var cryptor: CCCryptorRef?
        private var last = [UInt8](repeating: 0, count: 16)
        private var scratch = [UInt8](repeating: 0, count: 64 << 10)

        init(key: [UInt8]) throws {
            guard CCCryptorCreate(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), 0, key, key.count, nil, &cryptor) == kCCSuccess else { throw Failure() }
        }

        deinit { CCCryptorRelease(cryptor) }

        /// Whole blocks only.
        func add(_ bytes: UnsafeRawBufferPointer) throws {
            var offset = 0
            while offset < bytes.count {
                let count = min(scratch.count, bytes.count - offset)
                var moved = 0
                guard count % 16 == 0, CCCryptorUpdate(cryptor, bytes.baseAddress! + offset, count, &scratch, scratch.count, &moved) == kCCSuccess, moved == count
                else { throw Failure() }
                offset += count
                last = Array(scratch[count - 16..<count])
            }
        }

        func add(_ bytes: [UInt8]) throws { try bytes.withUnsafeBytes { try add($0) } }

        func ended(with block: [UInt8]) throws -> [UInt8] {
            try add(block)
            return last
        }

        /// The rest filled up with zeros.
        func addPadded(_ bytes: UnsafeRawBufferPointer) throws {
            let whole = bytes.count / 16 * 16
            try add(UnsafeRawBufferPointer(rebasing: bytes[..<whole]))
            if whole < bytes.count { try add(Array(bytes[whole...]) + [UInt8](repeating: 0, count: 16 - (bytes.count - whole))) }
        }

        var value: [UInt8] { last }
    }

    // MARK: - GMAC

    /// AES-GMAC: GCM over nothing, the message as the data that is only authenticated.
    static func gmac(key: [UInt8], nonce: [UInt8], _ message: UnsafeRawBufferPointer) throws -> [UInt8] {
        let box = try AES.GCM.seal([UInt8](), using: SymmetricKey(data: key), nonce: AES.GCM.Nonce(data: nonce), authenticating: message)
        return Array(box.tag)
    }

    // MARK: - GCM and CCM

    /// Encrypts; the tag has 16 bytes. The nonce: 12 bytes for GCM, 7 to 13 for CCM (SMB: 11).
    static func sealGCM(key: [UInt8], nonce: [UInt8], authenticated: [UInt8], _ message: [UInt8]) throws -> (bytes: [UInt8], tag: [UInt8]) {
        let box = try AES.GCM.seal(message, using: SymmetricKey(data: key), nonce: AES.GCM.Nonce(data: nonce), authenticating: authenticated)
        return ([UInt8](box.ciphertext), [UInt8](box.tag))
    }

    /// Decrypts; throws, and gives nothing out, when the tag is wrong.
    static func openGCM(key: [UInt8], nonce: [UInt8], authenticated: [UInt8], _ bytes: ArraySlice<UInt8>, tag: [UInt8]) throws -> [UInt8] {
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce), ciphertext: bytes, tag: tag)
        return [UInt8](try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: authenticated))
    }

    static func sealCCM(key: [UInt8], nonce: [UInt8], authenticated: [UInt8], _ message: [UInt8], tagLength: Int = 16) throws -> (bytes: [UInt8], tag: [UInt8]) {
        let mac = try ccmTag(key: key, nonce: nonce, authenticated: authenticated, message, tagLength: tagLength)
        let (bytes, pad) = try ccmStream(key: key, nonce: nonce, message[...])
        return (bytes, zip(mac, pad).map { $0 ^ $1 })
    }

    static func openCCM(key: [UInt8], nonce: [UInt8], authenticated: [UInt8], _ bytes: ArraySlice<UInt8>, tag: [UInt8]) throws -> [UInt8] {
        let (message, pad) = try ccmStream(key: key, nonce: nonce, bytes)
        let mac = try ccmTag(key: key, nonce: nonce, authenticated: authenticated, message, tagLength: tag.count)
        guard isEqual(zip(mac, pad).map { $0 ^ $1 }, tag) else { throw Failure() }
        return message
    }

    /// The CBC-MAC of CCM, not yet encrypted.
    private static func ccmTag(key: [UInt8], nonce: [UInt8], authenticated: [UInt8], _ message: [UInt8], tagLength: Int) throws -> [UInt8] {
        let lengthSize = 15 - nonce.count
        guard (2...8).contains(lengthSize), (4...16).contains(tagLength), tagLength % 2 == 0, authenticated.count < 0xFF00,
              lengthSize == 8 || UInt64(message.count) < 1 << (8 * UInt64(lengthSize)) else { throw Failure() }
        var first = [UInt8((authenticated.isEmpty ? 0 : 64) | ((tagLength - 2) / 2) << 3 | (lengthSize - 1))] + nonce
        for index in (0..<lengthSize).reversed() { first.append(UInt8(truncatingIfNeeded: UInt64(message.count) >> (8 * UInt64(index)))) }
        let mac = try Mac(key: key)
        try mac.add(first)
        if !authenticated.isEmpty {
            try ([UInt8(authenticated.count >> 8), UInt8(authenticated.count & 0xFF)] + authenticated).withUnsafeBytes { try mac.addPadded($0) }
        }
        try message.withUnsafeBytes { try mac.addPadded($0) }
        return Array(mac.value.prefix(tagLength))
    }

    /// Counter mode from block 1 on, and block 0, which covers the tag.
    private static func ccmStream(key: [UInt8], nonce: [UInt8], _ bytes: ArraySlice<UInt8>) throws -> (bytes: [UInt8], pad: [UInt8]) {
        guard (7...13).contains(nonce.count) else { throw Failure() }
        let start = [UInt8(14 - nonce.count)] + nonce + [UInt8](repeating: 0, count: 15 - nonce.count)
        var cryptor: CCCryptorRef?
        guard CCCryptorCreateWithMode(CCOperation(kCCEncrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES), CCPadding(ccNoPadding), start, key, key.count,
                                      nil, 0, 0, CCModeOptions(kCCModeOptionCTR_BE), &cryptor) == kCCSuccess else { throw Failure() }
        defer { CCCryptorRelease(cryptor) }
        var pad = [UInt8](repeating: 0, count: 16)
        var moved = 0
        guard CCCryptorUpdate(cryptor, [UInt8](repeating: 0, count: 16), 16, &pad, 16, &moved) == kCCSuccess, moved == 16 else { throw Failure() }
        guard !bytes.isEmpty else { return ([], pad) }
        let count = bytes.count
        let out = try [UInt8](unsafeUninitializedCapacity: count) { buffer, used in
            let status = bytes.withUnsafeBytes { CCCryptorUpdate(cryptor, $0.baseAddress, count, buffer.baseAddress, count, &moved) }
            guard status == kCCSuccess, moved == count else { throw Failure() }
            used = count
        }
        return (out, pad)
    }
}
