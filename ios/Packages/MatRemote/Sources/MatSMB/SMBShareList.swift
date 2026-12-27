import Foundation
import MatFiles

/// The shares of a server: NetrShareEnum of its service "srvsvc" ([MS-SRVS] 3.1.4.8) by DCE/RPC over the pipe of that name. Our own beside the library's
/// `listShares`, which reads the first piece of an answer only: a server sends pieces of about 4 KB, and with some dozens of shares the library read
/// behind the end and took the app with it.
enum SMBShareList {
    struct Share: Equatable {
        var name: String
        /// STYPE_…: the kind in the lower bits, 0x80000000 = special (IPC$, ADMIN$, C$).
        var type: UInt32

        /// Folders lie behind it: no printer, no device, no IPC$. (A share of a cluster has bits of its own above.)
        var isDisk: Bool { type & 0xFFFF == 0 }
        /// Windows' own shares of the drives, and every share somebody hid with "$".
        var isHidden: Bool { type & 0x8000_0000 != 0 || name.hasSuffix("$") }
    }

    /// The largest piece either side sends, as Windows and Samba have it.
    static let piece = 4280

    /// Asks over an open pipe: `write` sends a message, `read` gets what the pipe has next.
    static func ask(server: String, write: (Data) async throws -> Void, read: () async throws -> Data) async throws -> [Share] {
        var pipe = Data()
        /// The next piece of an answer: its kind, its flags, its bytes.
        func next() async throws -> (kind: UInt8, flags: UInt8, bytes: [UInt8]) {
            while true {
                if pipe.count >= 10 {
                    let head = [UInt8](pipe.prefix(10))
                    let length = Int(head[8]) | Int(head[9]) << 8
                    guard head[0] == 5, length >= 16 else { throw garbled }
                    if pipe.count >= length {
                        let bytes = [UInt8](pipe.prefix(length))
                        pipe = Data(pipe.dropFirst(length))
                        return (bytes[2], bytes[3], bytes)
                    }
                }
                let more = try await read()
                guard !more.isEmpty else { throw garbled }
                pipe.append(more)
            }
        }

        try await write(bind())
        guard try await next().kind == 12 else { throw FileError(.denied, "The server does not let the account list its shares.", reason: .shareListDenied) }
        try await write(request(server: server))
        var stub: [UInt8] = []
        while true {
            let (kind, flags, bytes) = try await next()
            switch kind {
            case 2:
                guard bytes.count >= 24 else { throw garbled }
                stub += bytes[24...]
                guard stub.count <= 16 << 20 else { throw garbled }
                if flags & 2 != 0 { return try shares(stub) }
            case 3:
                var reader = Reader(bytes: bytes, offset: 24)
                let code = (try? reader.number()) ?? 0
                throw code == 5 ? notAllowed : FileError(.other, "The server does not list its shares (\(SMBStatus.hex(code))).")
            default:
                throw garbled
            }
        }
    }

    private static let garbled = FileError(.other, "The server's list of its shares could not be read.")
    private static let notAllowed = FileError(.denied, "The server does not let the account list its shares. Name the share in the connection's folder.",
                                              reason: .shareListDenied)

    // MARK: - the messages

    private static func message(kind: UInt8, _ body: [UInt8]) -> Data {
        let length = 16 + body.count
        return Data([5, 0, kind, 3, 0x10, 0, 0, 0, UInt8(length & 0xFF), UInt8(length >> 8), 0, 0, 1, 0, 0, 0] + body)
    }

    static func bind() -> Data {
        var body: [UInt8] = le16(UInt16(piece)) + le16(UInt16(piece)) + le32(0) + [1, 0, 0, 0] + le16(0) + [1, 0]
        // srvsvc 4b324fc8-1670-01d3-1278-5a47bf6ee188, version 3.0
        body += [0xC8, 0x4F, 0x32, 0x4B, 0x70, 0x16, 0xD3, 0x01, 0x12, 0x78, 0x5A, 0x47, 0xBF, 0x6E, 0xE1, 0x88] + le32(3)
        // NDR 8a885d04-1ceb-11c9-9fe8-08002b104860, version 2.0
        body += [0x04, 0x5D, 0x88, 0x8A, 0xEB, 0x1C, 0xC9, 0x11, 0x9F, 0xE8, 0x08, 0x00, 0x2B, 0x10, 0x48, 0x60] + le32(2)
        return message(kind: 11, body)
    }

    static func request(server: String) -> Data {
        let name = Array("\\\\\(server)".utf16) + [0]
        var stub = le32(0x0002_0000) + le32(UInt32(name.count)) + le32(0) + le32(UInt32(name.count))
        for unit in name { stub += le16(unit) }
        while stub.count % 4 != 0 { stub.append(0) }
        // level 1, an empty list to fill, as much as there is, from the start
        stub += le32(1) + le32(1) + le32(0x0002_0004) + le32(0) + le32(0) + le32(0xFFFF_FFFF) + le32(0x0002_0008) + le32(0)
        return message(kind: 0, le32(UInt32(stub.count)) + le16(0) + le16(15) + stub)
    }

    static func shares(_ stub: [UInt8]) throws -> [Share] {
        var reader = Reader(bytes: stub, offset: 0)
        guard try reader.number() == 1, try reader.number() == 1 else { throw garbled }
        var found: [Share] = []
        if try reader.number() != 0 {
            let count = Int(try reader.number())
            if try reader.number() != 0 {
                guard try reader.number() == count, count <= stub.count / 12 else { throw garbled }
                var heads: [(name: UInt32, type: UInt32, comment: UInt32)] = []
                for _ in 0..<count { heads.append((try reader.number(), try reader.number(), try reader.number())) }
                for head in heads {
                    let name = head.name == 0 ? "" : try reader.text()
                    if head.comment != 0 { _ = try reader.text() }
                    if !name.isEmpty { found.append(Share(name: name, type: head.type)) }
                }
            }
        }
        _ = try reader.number() // how many there are in all
        if try reader.number() != 0 { _ = try reader.number() } // where to go on
        let status = try reader.number()
        guard status == 0 else {
            throw status == 5 ? notAllowed : FileError(.other, "The server does not list its shares (error \(status)).")
        }
        return found
    }

    private static func le16(_ value: UInt16) -> [UInt8] { [UInt8(value & 0xFF), UInt8(value >> 8)] }
    private static func le32(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * UInt32($0))) } }

    /// NDR: numbers and texts on four bytes, never behind the end.
    private struct Reader {
        let bytes: [UInt8]
        var offset: Int

        mutating func number() throws -> UInt32 {
            guard offset + 4 <= bytes.count else { throw SMBShareList.garbled }
            defer { offset += 4 }
            return (0..<4).reduce(0) { $0 | UInt32(bytes[offset + $1]) << (8 * UInt32($1)) }
        }

        mutating func text() throws -> String {
            _ = try number()
            let from = Int(try number()), count = Int(try number())
            guard from == 0, count <= (bytes.count - offset) / 2 else { throw SMBShareList.garbled }
            var units = (0..<count).map { UInt16(bytes[offset + 2 * $0]) | UInt16(bytes[offset + 2 * $0 + 1]) << 8 }
            offset = Swift.min(bytes.count, (offset + 2 * count + 3) & ~3)
            if units.last == 0 { units.removeLast() }
            return String(decoding: units, as: UTF16.self)
        }
    }
}
