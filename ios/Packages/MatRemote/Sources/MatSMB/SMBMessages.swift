import Foundation
import MatFiles

/// The messages of SMB 2 and 3 ([MS-SMB2] 2.2), as far as the files of a server need them. Everything of the server is read with a look at its length.

/// A number of the protocol that is a set of flags.
struct SMBAccess: OptionSet, Sendable {
    let rawValue: UInt32
    static let readData = SMBAccess(rawValue: 0x1)
    static let writeData = SMBAccess(rawValue: 0x2)
    static let appendData = SMBAccess(rawValue: 0x4)
    static let readAttributes = SMBAccess(rawValue: 0x80)
    static let writeAttributes = SMBAccess(rawValue: 0x100)
    static let delete = SMBAccess(rawValue: 0x1_0000)
    static let synchronize = SMBAccess(rawValue: 0x10_0000)
}

struct SMBAttributes: OptionSet, Sendable {
    let rawValue: UInt32
    static let directory = SMBAttributes(rawValue: 0x10)
    static let normal = SMBAttributes(rawValue: 0x80)
}

struct SMBSharing: OptionSet, Sendable {
    let rawValue: UInt32
    static let read = SMBSharing(rawValue: 0x1)
    static let write = SMBSharing(rawValue: 0x2)
    static let delete = SMBSharing(rawValue: 0x4)
}

struct SMBCreateOptions: OptionSet, Sendable {
    let rawValue: UInt32
    static let directoryFile = SMBCreateOptions(rawValue: 0x1)
    static let sequentialOnly = SMBCreateOptions(rawValue: 0x4)
    static let nonDirectoryFile = SMBCreateOptions(rawValue: 0x40)
    static let deleteOnClose = SMBCreateOptions(rawValue: 0x1000)
    static let openReparsePoint = SMBCreateOptions(rawValue: 0x20_0000)
}

enum SMBDisposition: UInt32, Sendable { case open = 1, create = 2 }

enum SMBCommand: UInt16, Sendable {
    case negotiate = 0, sessionSetup = 1, treeConnect = 3, create = 5, close = 6, read = 8, write = 9, ioctl = 11, echo = 13, queryDirectory = 14, setInfo = 17
}

struct SMBSessionFlags: OptionSet, Sendable {
    let rawValue: UInt16
    static let guest = SMBSessionFlags(rawValue: 0x1)
    /// Nobody: an anonymous session.
    static let null = SMBSessionFlags(rawValue: 0x2)
    static let encryptData = SMBSessionFlags(rawValue: 0x4)
}

/// The server answered with a status that is no success.
struct SMBFailure: Error {
    var status: UInt32
}

/// A file as the server opened it.
struct SMBOpened: Sendable {
    var id: [UInt8]
    var attributes: UInt32
    var size: UInt64
    var written: UInt64
}

/// An entry of a folder as the server lists it.
struct SMBListed: Sendable {
    var name: String
    var attributes: UInt32
    var size: UInt64
    var written: UInt64
}

extension FileError {
    /// An answer that does not hold what the protocol says.
    static let garbledSMB = FileError(.other, "The answer of the file server could not be read.", reason: .unreadable)
    /// An answer that was to be signed or encrypted and was not, or was changed on its way. The connection ends with it.
    static let tamperedSMB = FileError(.network, "An answer of the server was not signed or encrypted as agreed. The connection was ended.", reason: .notGenuine)
    static let noCommonSMB = FileError(.unsupported, "The server and MatGate have no version of SMB or no encryption in common.", reason: .noCommonSMB)
}

/// The 64 bytes before every message ([MS-SMB2] 2.2.1).
struct SMBHeader: Sendable {
    static let size = 64
    static let mark: [UInt8] = [0xFE, 0x53, 0x4D, 0x42]
    static let signatureRange = 48..<64

    struct Flags: OptionSet, Sendable {
        let rawValue: UInt32
        static let answer = Flags(rawValue: 0x1)
        static let async = Flags(rawValue: 0x2)
        static let related = Flags(rawValue: 0x4)
        static let signed = Flags(rawValue: 0x8)
    }

    var charge: UInt16 = 0
    var status: UInt32 = 0
    var command: UInt16
    var credits: UInt16 = 0
    var flags: Flags = []
    var next: UInt32 = 0
    var messageID: UInt64
    var treeID: UInt32 = 0
    var sessionID: UInt64 = 0

    init(command: SMBCommand, messageID: UInt64) {
        self.command = command.rawValue
        self.messageID = messageID
    }

    init(_ bytes: [UInt8], at offset: Int = 0) throws {
        guard offset >= 0, bytes.count - offset >= Self.size, bytes[offset..<offset + 4].elementsEqual(Self.mark), try bytes.u16(offset + 4) == 64 else {
            throw FileError.garbledSMB
        }
        charge = try bytes.u16(offset + 6)
        status = try bytes.u32(offset + 8)
        command = try bytes.u16(offset + 12)
        credits = try bytes.u16(offset + 14)
        flags = Flags(rawValue: try bytes.u32(offset + 16))
        next = try bytes.u32(offset + 20)
        messageID = try bytes.u64(offset + 24)
        treeID = try bytes.u32(offset + 36)
        sessionID = try bytes.u64(offset + 40)
    }

    var bytes: [UInt8] {
        Self.mark + le(64, 2) + le(UInt64(charge), 2) + le(UInt64(status), 4) + le(UInt64(command), 2) + le(UInt64(credits), 2) + le(UInt64(flags.rawValue), 4)
            + le(UInt64(next), 4) + le(messageID, 8) + le(0, 4) + le(UInt64(treeID), 4) + le(sessionID, 8) + [UInt8](repeating: 0, count: 16)
    }
}

func le(_ value: UInt64, _ bytes: Int) -> [UInt8] { (0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * UInt64($0))) } }

extension Array where Element == UInt8 {
    private func number(_ offset: Int, _ bytes: Int) throws -> UInt64 {
        guard offset >= 0, offset <= count - bytes else { throw FileError.garbledSMB }
        return (0..<bytes).reduce(0) { $0 | UInt64(self[offset + $1]) << (8 * UInt64($1)) }
    }
    func u16(_ offset: Int) throws -> UInt16 { UInt16(try number(offset, 2)) }
    func u32(_ offset: Int) throws -> UInt32 { UInt32(try number(offset, 4)) }
    func u64(_ offset: Int) throws -> UInt64 { try number(offset, 8) }

    func part(_ offset: Int, _ length: Int) throws -> ArraySlice<UInt8> {
        guard offset >= 0, length >= 0, length <= count, offset <= count - length else { throw FileError.garbledSMB }
        return self[offset..<offset + length]
    }

    mutating func put(_ bytes: [UInt8], at offset: Int) { replaceSubrange(offset..<offset + bytes.count, with: bytes) }
}
