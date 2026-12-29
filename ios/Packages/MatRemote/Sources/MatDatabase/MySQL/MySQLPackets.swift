import Foundation
import MatRemoteCore

/// The packets of MySQL's protocol: three bytes of length, a sequence number, the payload; a payload of 16 MB − 1 goes on in the next packet. Reads one
/// payload piece by piece, so that a long value is never kept whole. One reader at a time.
final class MySQLPackets: @unchecked Sendable {
    private static let full = 0xFF_FFFF

    private let stream: ByteStream
    private let reader: DatabaseReader
    private var sequence: UInt8 = 0
    private var left = 0
    private var goesOn = false
    /// The length of the payload's first packet: what tells an end from a row.
    private(set) var count = 0

    init(_ stream: ByteStream, ahead: Bool = true) { self.stream = stream; reader = DatabaseReader(stream, ahead: ahead) }

    /// The same conversation inside TLS: the numbers go on.
    init(_ stream: ByteStream, after before: MySQLPackets) {
        self.stream = stream
        reader = DatabaseReader(stream)
        sequence = before.sequence
    }

    /// To the next payload; what is left of this one is read past.
    func next() async throws {
        try await skipRest()
        try await header()
        count = left
    }

    private func header() async throws {
        let head = try await reader.take(4)
        left = Int(head[0]) | Int(head[1]) << 8 | Int(head[2]) << 16
        sequence = head[3] &+ 1
        goesOn = left == Self.full
    }

    /// Whether the payload has another byte.
    private func hasMore() async throws -> Bool {
        while left == 0, goesOn { try await header() }
        return left > 0
    }

    func byte() async throws -> UInt8 {
        guard try await hasMore() else { throw Self.endedEarly }
        left -= 1
        return try await reader.byte()
    }

    /// `length` bytes of the payload, of which the first `keep` are given back.
    func take(_ length: UInt64, keep: Int) async throws -> [UInt8] {
        var out: [UInt8] = []
        var wanted = length
        while wanted > 0 {
            guard try await hasMore() else { throw Self.endedEarly }
            let piece = Int(min(wanted, UInt64(left)))
            out += try await reader.take(piece, keep: keep - out.count)
            left -= piece
            wanted -= UInt64(piece)
        }
        return out
    }

    /// Everything left of the payload, at most `limit` bytes.
    func rest(limit: Int) async throws -> [UInt8] {
        var out: [UInt8] = []
        while try await hasMore() {
            guard out.count + left <= limit else { throw DatabaseError.tooLarge(.mysql, "a message longer than allowed.") }
            out += try await reader.take(left)
            left = 0
        }
        return out
    }

    func skipRest() async throws {
        while try await hasMore() {
            try await reader.skip(left)
            left = 0
        }
    }

    /// A length-encoded number whose first byte is `first`; nil: NULL.
    func number(_ first: UInt8) async throws -> UInt64? {
        let bytes: Int
        switch first {
        case 0xFB: return nil
        case 0xFC: bytes = 2
        case 0xFD: bytes = 3
        case 0xFE: bytes = 8
        case 0xFF: throw DatabaseError.broken(.mysql, "a length that is none.")
        default: return UInt64(first)
        }
        return try await take(UInt64(bytes), keep: bytes).reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }

    func send(_ payload: [UInt8], anew: Bool = false) async throws {
        if anew { sequence = 0 }
        var out: [UInt8] = []
        out.reserveCapacity(payload.count + 4)
        var at = 0
        while true {
            let piece = min(payload.count - at, Self.full)
            out += [UInt8(piece & 0xFF), UInt8(piece >> 8 & 0xFF), UInt8(piece >> 16), sequence]
            out += payload[at..<at + piece]
            sequence &+= 1
            at += piece
            if piece < Self.full { break }
        }
        try await stream.write(out)
    }

    private static let endedEarly = DatabaseError.broken(.mysql, "a message that ends early.")
}

extension WireReader {
    /// A length-encoded number; nil: NULL.
    mutating func mysqlNumber() throws -> UInt64? {
        let first = try u8()
        switch first {
        case 0xFB: return nil
        case 0xFC: return UInt64(try u16())
        case 0xFD: return UInt64(try u16()) | UInt64(try u8()) << 16
        case 0xFE: return try u64()
        case 0xFF: throw ProtocolError("a length that is none.")
        default: return UInt64(first)
        }
    }

    mutating func mysqlText() throws -> String {
        guard let length = try mysqlNumber() else { return "" }
        guard length <= UInt64(remaining) else { throw ProtocolError(endedEarly) }
        return String(decoding: try bytes(Int(length)), as: UTF8.self)
    }
}

extension WireWriter {
    @discardableResult func mysqlBytes(_ bytes: [UInt8]) -> WireWriter {
        switch bytes.count {
        case ..<251: u8(bytes.count)
        case ..<0x1_0000: u8(0xFC).u16(bytes.count)
        case ..<0x100_0000: u8(0xFD).u16(bytes.count & 0xFFFF).u8(bytes.count >> 16)
        default: u8(0xFE).u64(UInt64(bytes.count))
        }
        return self.bytes(bytes)
    }
}
