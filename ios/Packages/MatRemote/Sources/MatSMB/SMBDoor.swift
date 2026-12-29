import Foundation
import MatFiles
import MatRemoteCore

/// What the app offers a server ([MS-SMB2] 2.2.3); the server picks. (Tests offer less.)
struct SMBOffer: Sendable {
    var dialects = SMBDialect.allCases
    /// In the order they are liked: GCM is the fastest on Apple's processors, and 128 bits are Windows' first choice too.
    var ciphers: [SMBCipher] = [.aes128GCM, .aes256GCM, .aes128CCM, .aes256CCM]
    var signings: [SMBSigning] = [.aesGMAC, .aesCMAC, .hmacSHA256]
    var guid = withUnsafeBytes(of: UUID().uuid) { [UInt8]($0) }

    /// Large reads and writes, and encryption; asked for only by who speaks SMB 3.
    var capabilities: UInt32 { dialects.contains(where: \.isThree) ? 0x44 : 0 }
    /// Signing is there, and required where nobody can be sure of the other side otherwise.
    static let securityMode: UInt16 = 1

    /// The first message.
    func message(salt: [UInt8]) -> [UInt8] {
        var header = SMBHeader(command: .negotiate, messageID: 0)
        header.credits = 1
        var out = header.bytes + le(36, 2) + le(UInt64(dialects.count), 2) + le(UInt64(Self.securityMode), 2) + le(0, 2) + le(UInt64(capabilities), 4) + guid
        let place = out.count
        out += [UInt8](repeating: 0, count: 8)
        for dialect in dialects { out += le(UInt64(dialect.rawValue), 2) }
        guard dialects.contains(.smb311) else { return out }
        // the hash over the negotiation (SHA-512), the ciphers and the ways to sign, each on 8 bytes
        let contexts: [(UInt64, [UInt8])] = [
            (1, le(1, 2) + le(UInt64(salt.count), 2) + le(1, 2) + salt),
            (2, le(UInt64(ciphers.count), 2) + ciphers.flatMap { le(UInt64($0.rawValue), 2) }),
            (8, le(UInt64(signings.count), 2) + signings.flatMap { le(UInt64($0.rawValue), 2) }),
        ]
        var isFirst = true
        for (kind, data) in contexts {
            while out.count % 8 != 0 { out.append(0) }
            if isFirst { out.put(le(UInt64(out.count), 4) + le(UInt64(contexts.count), 2), at: place) }
            isFirst = false
            out += le(kind, 2) + le(UInt64(data.count), 2) + le(0, 4) + data
        }
        return out
    }
}

/// What the server chose of an offer ([MS-SMB2] 2.2.4).
struct SMBAgreed: Sendable, Equatable {
    var dialect: SMBDialect
    var cipher: SMBCipher?
    var signing: SMBSigning
    var requiresSigning: Bool
    var securityMode: UInt16
    var capabilities: UInt32
    var guid: [UInt8]
    /// How much goes at once.
    var maxTransact: Int
    var maxRead: Int
    var maxWrite: Int
    /// Messages of more than 64 KB, paid with several credits.
    var takesLarge: Bool
}

/// The answer to the first message: whether an SMB 2 or 3 server is there at all, and what it chose.
enum SMBDoor {
    static let noSMB = FileError(.other, "There is no file server (SMB) at this port.", reason: .noFileServer)
    static let oldSMB = FileError(.unsupported, "The server does not answer SMB 2. It has only SMB 1, which is unsafe and which MatGate does not speak.",
                                  reason: .onlySMB1)

    @discardableResult
    static func check(_ answer: [UInt8], offer: SMBOffer = SMBOffer()) throws -> SMBAgreed {
        guard answer.count >= 32, answer[1...3].elementsEqual(Array("SMB".utf8)) else { throw noSMB }
        guard answer[0] == 0xFE else { throw answer[0] == 0xFF ? oldSMB : noSMB }
        guard let header = try? SMBHeader(answer), header.command == SMBCommand.negotiate.rawValue, header.flags.contains(.answer), header.messageID == 0 else { throw noSMB }
        guard header.status == SMBStatus.success else { throw header.status == SMBStatus.notSupported ? FileError.noCommonSMB : SMBStatus.error(header.status) }
        guard answer.count >= 128, try answer.u16(64) == 65 else { throw noSMB }
        // 0x02FF, the wildcard, only answers SMB 1's first message
        guard let dialect = SMBDialect(rawValue: try answer.u16(68)), offer.dialects.contains(dialect) else { throw FileError.noCommonSMB }
        _ = try answer.part(Int(answer.u16(120)), Int(answer.u16(122)))
        let mode = try answer.u16(66), capabilities = try answer.u32(88)
        func size(_ offset: Int) throws -> Int {
            let value = Int(try answer.u32(offset))
            guard value >= 4096 else { throw FileError.garbledSMB }
            return min(value, 8 << 20)
        }
        var agreed = SMBAgreed(dialect: dialect, cipher: nil, signing: dialect.isThree ? .aesCMAC : .hmacSHA256, requiresSigning: mode & 2 != 0, securityMode: mode,
                               capabilities: capabilities, guid: Array(answer[72..<88]), maxTransact: try size(92), maxRead: try size(96),
                               maxWrite: try size(100), takesLarge: dialect > .smb202 && capabilities & 0x4 != 0)
        if dialect == .smb311 {
            try readContexts(answer, offer, &agreed)
        } else if dialect.isThree, capabilities & 0x40 != 0 {
            agreed.cipher = .aes128CCM
        }
        return agreed
    }

    private static func readContexts(_ answer: [UInt8], _ offer: SMBOffer, _ agreed: inout SMBAgreed) throws {
        var offset = Int(try answer.u32(124))
        let count = Int(try answer.u16(70))
        guard offset >= 128 else { throw FileError.garbledSMB }
        var seen: Set<UInt16> = []
        for index in 0..<count {
            if index > 0 { offset = (offset + 7) & ~7 }
            let kind = try answer.u16(offset), length = Int(try answer.u16(offset + 2))
            let data = Array(try answer.part(offset + 8, length))
            offset += 8 + length
            guard [1, 2, 8].contains(kind) else { continue }
            // each once, with one choice, and that one of ours
            guard seen.insert(kind).inserted, try data.u16(0) == 1 else { throw FileError.garbledSMB }
            switch kind {
            case 1: guard try data.u16(4) == 1 else { throw FileError.noCommonSMB }
            case 2:
                let number = try data.u16(2)
                if number == 0 { continue } // none in common
                guard let cipher = SMBCipher(rawValue: number), offer.ciphers.contains(cipher) else { throw FileError.garbledSMB }
                agreed.cipher = cipher
            default:
                guard let signing = SMBSigning(rawValue: try data.u16(2)), offer.signings.contains(signing) else { throw FileError.garbledSMB }
                agreed.signing = signing
            }
        }
        guard seen.contains(1) else { throw FileError.garbledSMB }
    }
}
