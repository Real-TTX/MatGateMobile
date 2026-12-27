import Foundation
import MatFiles
import NIOCore

/// SFTP version 3 on the wire (draft-ietf-secsh-filexfer-02, and OpenSSH's PROTOCOL for its extensions): the packets, coded and read. Everything a
/// server says is untrusted: lengths are checked against what is there, never allocated ahead.
enum SFTP {
    static let version: UInt32 = 3
    /// The longest packet taken from a server, as OpenSSH's own client (`SFTP_MAX_MSG_LENGTH`).
    static let maxPacket = 256 * 1024

    enum Request: UInt8 {
        case initialize = 1, open = 3, close = 4, read = 5, write = 6, lstat = 7, fstat = 8, setstat = 9, fsetstat = 10, opendir = 11, readdir = 12
        case remove = 13, mkdir = 14, rmdir = 15, realpath = 16, stat = 17, rename = 18, readlink = 19, symlink = 20
        case extended = 200
    }

    enum Answer: UInt8 {
        case version = 2
        case status = 101, handle = 102, data = 103, name = 104, attributes = 105
        case extendedReply = 201
    }

    /// `pflags` of OPEN.
    struct OpenFlags: OptionSet, Sendable {
        let rawValue: UInt32
        static let read = OpenFlags(rawValue: 0x01), write = OpenFlags(rawValue: 0x02), create = OpenFlags(rawValue: 0x08)
        static let truncate = OpenFlags(rawValue: 0x10), exclusive = OpenFlags(rawValue: 0x20)
    }

    static let posixRename = "posix-rename@openssh.com"
    static let statvfs = "statvfs@openssh.com"
}

/// ATTRS: what the server says of a file; each part may be missing.
struct SFTPAttributes: Sendable, Equatable {
    var size: UInt64?
    var uid: UInt32?
    var gid: UInt32?
    /// st_mode: the type and the rights.
    var mode: UInt32?
    var accessed: UInt32?
    var modified: UInt32?

    enum Kind: Sendable { case file, folder, link, special }
    /// nil: the server does not say.
    var kind: Kind? {
        guard let mode, mode & 0o170000 != 0 else { return nil }
        switch mode & 0o170000 {
        case 0o100000: return .file
        case 0o040000: return .folder
        case 0o120000: return .link
        default: return .special
        }
    }

    var modifiedDate: Date? { modified.flatMap { $0 == 0 ? nil : Date(timeIntervalSince1970: TimeInterval($0)) } }
    /// Sizes over Int64 are nonsense.
    var fileSize: Int64? { size.flatMap { Int64(exactly: $0) } }
}

struct SFTPName: Sendable, Equatable {
    /// The name as the server has it: any bytes, not always UTF-8.
    var name: [UInt8]
    /// `ls -l` of it; only its first letter is of use, where the attributes have no type.
    var longName: [UInt8]
    var attributes: SFTPAttributes

    var kind: SFTPAttributes.Kind? {
        if let kind = attributes.kind { return kind }
        switch longName.first {
        case UInt8(ascii: "d")?: return .folder
        case UInt8(ascii: "l")?: return .link
        case UInt8(ascii: "-")?: return .file
        default: return nil
        }
    }
}

struct SFTPStatus: Error, Sendable, Equatable {
    var code: UInt32
    var message: String

    static let ok: UInt32 = 0, eof: UInt32 = 1, noSuchFile: UInt32 = 2, permissionDenied: UInt32 = 3, failure: UInt32 = 4, badMessage: UInt32 = 5
    static let unsupported: UInt32 = 8

    /// Version 3 has the codes up to 8; those after it are of later versions, sent by some servers all the same.
    var kind: FileError.Kind {
        switch code {
        case 2, 10: return .notFound
        case 3: return .denied
        case 6, 7: return .network
        case 8: return .unsupported
        case 11: return .exists
        case 12: return .readOnly
        case 14, 15: return .full
        // OpenSSH: EINVAL and ENAMETOOLONG
        case 5, 20: return .invalidName
        default: return .other
        }
    }

    private var words: String {
        if !message.isEmpty { return message }
        switch code {
        case 1: return "End of file"
        case 2: return "No such file"
        case 3: return "Permission denied"
        case 4: return "Failure"
        case 5: return "Bad message"
        case 8: return "Operation unsupported"
        default: return "Status \(code)"
        }
    }

    /// "<what>: <the server's words>".
    func error(_ what: String) -> FileError { FileError(kind, "\(what): \(words)") }
}

/// statvfs@openssh.com, the parts of use.
struct SFTPSpace: Sendable, Equatable {
    var available: UInt64
    var readOnly: Bool
}

enum SFTPReply: Sendable, Equatable {
    case status(SFTPStatus)
    case handle([UInt8])
    case data(Data)
    case names([SFTPName])
    case attributes(SFTPAttributes)
    case extended([UInt8])
}

/// A packet that says something else than it should.
struct SFTPMalformed: Error, Equatable {
    var message: String
}

extension ByteBuffer {
    mutating func writeSFTPString<Bytes: Collection>(_ bytes: Bytes) where Bytes.Element == UInt8 {
        writeInteger(UInt32(bytes.count))
        writeBytes(bytes)
    }

    mutating func writeSFTPString(_ string: String) { writeSFTPString(Array(string.utf8)) }

    mutating func writeSFTPAttributes(_ attributes: SFTPAttributes) {
        var flags: UInt32 = 0
        if attributes.size != nil { flags |= 0x1 }
        if attributes.uid != nil, attributes.gid != nil { flags |= 0x2 }
        if attributes.mode != nil { flags |= 0x4 }
        if attributes.accessed != nil, attributes.modified != nil { flags |= 0x8 }
        writeInteger(flags)
        if let size = attributes.size { writeInteger(size) }
        if let uid = attributes.uid, let gid = attributes.gid { writeInteger(uid); writeInteger(gid) }
        if let mode = attributes.mode { writeInteger(mode) }
        if let accessed = attributes.accessed, let modified = attributes.modified { writeInteger(accessed); writeInteger(modified) }
    }

    mutating func readSFTPInteger<T: FixedWidthInteger>(_ type: T.Type = T.self) throws -> T {
        guard let value = readInteger(as: type) else { throw SFTPMalformed(message: "The packet is too short.") }
        return value
    }

    mutating func readSFTPString() throws -> [UInt8] {
        let count = try readSFTPInteger(UInt32.self)
        guard Int(count) <= readableBytes, let bytes = readBytes(length: Int(count)) else {
            throw SFTPMalformed(message: "A text is longer than its packet.")
        }
        return bytes
    }

    mutating func readSFTPAttributes() throws -> SFTPAttributes {
        var attributes = SFTPAttributes()
        let flags = try readSFTPInteger(UInt32.self)
        if flags & 0x1 != 0 { attributes.size = try readSFTPInteger() }
        if flags & 0x2 != 0 { attributes.uid = try readSFTPInteger(); attributes.gid = try readSFTPInteger() }
        if flags & 0x4 != 0 { attributes.mode = try readSFTPInteger() }
        if flags & 0x8 != 0 { attributes.accessed = try readSFTPInteger(); attributes.modified = try readSFTPInteger() }
        if flags & 0x8000_0000 != 0 {
            // each pair takes at least 8 bytes, so a wrong count ends at the packet's end
            for _ in 0..<(try readSFTPInteger(UInt32.self)) { _ = try readSFTPString(); _ = try readSFTPString() }
        }
        return attributes
    }

    /// The body of an answer after its type and id.
    mutating func readSFTPReply(_ type: SFTP.Answer) throws -> SFTPReply {
        switch type {
        case .status:
            let code = try readSFTPInteger(UInt32.self)
            // the words came with version 3; older servers leave them out
            let message = readableBytes >= 4 ? String(decoding: try readSFTPString(), as: UTF8.self) : ""
            return .status(SFTPStatus(code: code, message: String(message.prefix(1000))))
        case .handle:
            return .handle(try readSFTPString())
        case .data:
            let count = try readSFTPInteger(UInt32.self)
            // a copy: a slice would hold on to the whole receive buffer
            guard Int(count) <= readableBytes, let slice = readSlice(length: Int(count)) else {
                throw SFTPMalformed(message: "The data are longer than their packet.")
            }
            return .data(Data(slice.readableBytesView))
        case .name:
            var names: [SFTPName] = []
            for _ in 0..<(try readSFTPInteger(UInt32.self)) {
                names.append(SFTPName(name: try readSFTPString(), longName: try readSFTPString(), attributes: try readSFTPAttributes()))
            }
            return .names(names)
        case .attributes:
            return .attributes(try readSFTPAttributes())
        case .extendedReply:
            return .extended(readBytes(length: readableBytes) ?? [])
        case .version:
            throw SFTPMalformed(message: "A second version.")
        }
    }

    /// VERSION: the number and the extensions (name → its version).
    mutating func readSFTPVersion() throws -> (version: UInt32, extensions: [String: String]) {
        let version = try readSFTPInteger(UInt32.self)
        var extensions: [String: String] = [:]
        while readableBytes > 0 {
            let name = String(decoding: try readSFTPString(), as: UTF8.self)
            extensions[name] = String(decoding: try readSFTPString(), as: UTF8.self)
        }
        return (version, extensions)
    }
}

/// Cuts what comes into packets (UInt32 length, then type and body), whatever pieces it comes in.
struct SFTPFramer {
    private var buffer = ByteBuffer()

    mutating func append(_ more: inout ByteBuffer) {
        if buffer.readableBytes == 0 {
            buffer.clear()
        } else if buffer.readerIndex > SFTP.maxPacket {
            buffer.discardReadBytes()
        }
        buffer.writeBuffer(&more)
    }

    /// The next whole packet; nil: more is needed. Throws at a length no SFTP server sends – so nothing is kept for a packet that never ends.
    mutating func next() throws -> ByteBuffer? {
        guard let length = buffer.getInteger(at: buffer.readerIndex, as: UInt32.self) else { return nil }
        guard length >= 1, length <= UInt32(SFTP.maxPacket) else {
            throw SFTPMalformed(message: "A packet of \(length) bytes (a login script that prints something?)")
        }
        guard buffer.readableBytes >= 4 + Int(length) else { return nil }
        buffer.moveReaderIndex(forwardBy: 4)
        return buffer.readSlice(length: Int(length))
    }
}
