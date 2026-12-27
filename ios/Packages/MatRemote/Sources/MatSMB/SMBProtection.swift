import Foundation
import MatFiles

/// The versions of SMB, as the protocol numbers them.
enum SMBDialect: UInt16, CaseIterable, Comparable, Sendable {
    case smb202 = 0x0202, smb210 = 0x0210, smb300 = 0x0300, smb302 = 0x0302, smb311 = 0x0311
    static func < (left: SMBDialect, right: SMBDialect) -> Bool { left.rawValue < right.rawValue }
    var isThree: Bool { self >= .smb300 }
}

enum SMBCipher: UInt16, CaseIterable, Sendable {
    case aes128CCM = 1, aes128GCM = 2, aes256CCM = 3, aes256GCM = 4
    var keyLength: Int { self == .aes128CCM || self == .aes128GCM ? 16 : 32 }
    var isGCM: Bool { self == .aes128GCM || self == .aes256GCM }
    var nonceLength: Int { isGCM ? 12 : 11 }
}

enum SMBSigning: UInt16, CaseIterable, Sendable { case hmacSHA256 = 0, aesCMAC = 1, aesGMAC = 2 }

/// The keys of a session and what is done with them ([MS-SMB2] 3.1.4). One instance per session: the counter of its nonces must never start anew under
/// the same keys.
final class SMBProtection {
    enum Side { case client, server }

    /// Before the encrypted messages ([MS-SMB2] 2.2.41): the mark, the tag, the nonce, the length, two bytes, a flag, the session.
    static let headerSize = 52
    static let mark: [UInt8] = [0xFD, 0x53, 0x4D, 0x42]

    let dialect: SMBDialect
    let cipher: SMBCipher?
    let signing: SMBSigning
    let sessionID: UInt64
    private let side: Side
    private let signingKey: [UInt8]
    private let sealKey: [UInt8]
    private let openKey: [UInt8]
    private var nonces: UInt64 = 0

    /// `preauth`: the hash over the negotiation and the sign-in, 3.1.1 only.
    init(dialect: SMBDialect, cipher: SMBCipher?, signing: SMBSigning, sessionKey: [UInt8], preauth: [UInt8], sessionID: UInt64, side: Side = .client) {
        self.dialect = dialect
        self.cipher = dialect.isThree ? cipher : nil
        self.signing = dialect.isThree ? signing : .hmacSHA256
        self.sessionID = sessionID
        self.side = side
        let key = Self.sessionKey(sessionKey)
        guard dialect.isThree else {
            signingKey = key
            sealKey = []
            openKey = []
            return
        }
        let keys = Self.keys(dialect: dialect, sessionKey: key, preauth: preauth, cipherKeyLength: cipher?.keyLength ?? 16)
        signingKey = keys.signing
        sealKey = side == .client ? keys.toServer : keys.toClient
        openKey = side == .client ? keys.toClient : keys.toServer
    }

    /// 16 bytes whatever the sign-in gave.
    private static func sessionKey(_ key: [UInt8]) -> [UInt8] { Array(key.prefix(16)) + [UInt8](repeating: 0, count: max(0, 16 - key.count)) }

    static func keys(dialect: SMBDialect, sessionKey: [UInt8], preauth: [UInt8], cipherKeyLength: Int) -> (signing: [UInt8], toServer: [UInt8], toClient: [UInt8]) {
        func derive(_ label: String, _ context: String, _ count: Int) -> [UInt8] {
            SMBCrypto.derive(key: sessionKey, label: Array(label.utf8) + [0], context: dialect == .smb311 ? preauth : Array(context.utf8) + [0], bytes: count)
        }
        if dialect == .smb311 {
            return (derive("SMBSigningKey", "", 16), derive("SMBC2SCipherKey", "", cipherKeyLength), derive("SMBS2CCipherKey", "", cipherKeyLength))
        }
        return (derive("SMB2AESCMAC", "SmbSign", 16), derive("SMB2AESCCM", "ServerIn ", 16), derive("SMB2AESCCM", "ServerOut", 16))
    }

    // MARK: - signing

    /// Signs one message of `bytes`; its header is complete but for the flag and the signature.
    func sign(_ bytes: inout [UInt8], _ range: Range<Int>) throws {
        let flags = SMBHeader.Flags(rawValue: try bytes.u32(range.lowerBound + 16)).union(.signed)
        bytes.put(le(UInt64(flags.rawValue), 4), at: range.lowerBound + 16)
        bytes.put([UInt8](repeating: 0, count: 16), at: range.lowerBound + SMBHeader.signatureRange.lowerBound)
        bytes.put(try signature(bytes, range, by: side), at: range.lowerBound + SMBHeader.signatureRange.lowerBound)
    }

    /// Whether the other side signed the message.
    func isSigned(_ bytes: inout [UInt8], _ range: Range<Int>) -> Bool {
        guard range.count >= SMBHeader.size, let flags = try? bytes.u32(range.lowerBound + 16), SMBHeader.Flags(rawValue: flags).contains(.signed) else { return false }
        let place = range.lowerBound + SMBHeader.signatureRange.lowerBound
        let found = Array(bytes[place..<place + 16])
        bytes.put([UInt8](repeating: 0, count: 16), at: place)
        defer { bytes.put(found, at: place) }
        guard let expected = try? signature(bytes, range, by: side == .client ? .server : .client) else { return false }
        return SMBCrypto.isEqual(expected, found)
    }

    private func signature(_ bytes: [UInt8], _ range: Range<Int>, by signer: Side) throws -> [UInt8] {
        try bytes.withUnsafeBytes { all in
            let message = UnsafeRawBufferPointer(rebasing: all[range])
            switch signing {
            case .hmacSHA256: return Array(SMBCrypto.hmacSHA256(key: signingKey, message).prefix(16))
            case .aesCMAC: return try SMBCrypto.cmac(key: signingKey, message)
            case .aesGMAC:
                // the number of the message, who signs, and whether it is a CANCEL (never sent here)
                return try SMBCrypto.gmac(key: signingKey, nonce: Array(message[24..<32]) + [signer == .server ? 1 : 0, 0, 0, 0], message)
            }
        }
    }

    // MARK: - encrypting

    /// The messages of one packet, encrypted, with their header before them. A nonce is a counter: used once, whatever becomes of the packet.
    func seal(_ messages: [UInt8]) throws -> [UInt8] {
        guard let cipher, nonces < .max else { throw FileError.noCommonSMB }
        nonces += 1
        let nonce = le(nonces, 8) + [UInt8](repeating: 0, count: 8)
        let rest = nonce + le(UInt64(messages.count), 4) + le(0, 2) + le(1, 2) + le(sessionID, 8)
        let used = Array(nonce.prefix(cipher.nonceLength))
        let sealed = cipher.isGCM ? try SMBCrypto.sealGCM(key: sealKey, nonce: used, authenticated: rest, messages)
            : try SMBCrypto.sealCCM(key: sealKey, nonce: used, authenticated: rest, messages)
        return Self.mark + sealed.tag + rest + sealed.bytes
    }

    /// The messages of an encrypted packet; throws when it is not of this session, was changed, or is not one.
    func open(_ packet: [UInt8]) throws -> [UInt8] {
        guard let cipher else { throw FileError.tamperedSMB }
        guard packet.count >= Self.headerSize + SMBHeader.size, packet.starts(with: Self.mark) else { throw FileError.garbledSMB }
        guard Int(try packet.u32(36)) == packet.count - Self.headerSize, try packet.u16(42) == 1, try packet.u64(44) == sessionID else { throw FileError.tamperedSMB }
        let tag = Array(packet[4..<20]), rest = Array(packet[20..<Self.headerSize]), nonce = Array(packet[20..<20 + cipher.nonceLength])
        do {
            return cipher.isGCM ? try SMBCrypto.openGCM(key: openKey, nonce: nonce, authenticated: rest, packet[Self.headerSize...], tag: tag)
                : try SMBCrypto.openCCM(key: openKey, nonce: nonce, authenticated: rest, packet[Self.headerSize...], tag: tag)
        } catch {
            throw FileError.tamperedSMB
        }
    }
}
