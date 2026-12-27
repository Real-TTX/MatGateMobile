import Foundation
import MatRemoteCore

/// The packets of TDS (MS-TDS 2.2.3): eight bytes of header – type, status, length (big endian), process, number, window – and the payload. A message is
/// one packet or several, the last one marked.
enum SqlServerPacket {
    static let batch: UInt8 = 0x01, response: UInt8 = 0x04, attention: UInt8 = 0x06, login: UInt8 = 0x10, sspi: UInt8 = 0x11, prelogin: UInt8 = 0x12
    static let endOfMessage: UInt8 = 0x01
    /// The size of a packet before the login agreed on another.
    static let firstSize = 4096
    /// What the login asks for, as SqlClient.
    static let wantedSize = 8000
    static let sizes = 512...32767

    /// A whole message as the packets that carry it.
    static func packets(_ type: UInt8, _ payload: [UInt8], size: Int) -> [[UInt8]] {
        var out: [[UInt8]] = []
        var start = 0, number: UInt8 = 1
        repeat {
            let end = min(payload.count, start + size - 8), length = end - start + 8
            out.append([type, end == payload.count ? endOfMessage : 0, UInt8(length >> 8), UInt8(length & 255), 0, 0, number, 0] + payload[start..<end])
            start = end
            number &+= 1
        } while start < payload.count
        return out
    }

    /// One write per packet: inside TLS each is then a record of its own. SQL Server hangs up on two in one record (tried against 2022).
    /// `before` is asked before each packet, with whether it is the last, and may throw instead.
    static func send(_ type: UInt8, _ payload: [UInt8] = [], size: Int, to stream: ByteStream, before: (_ isLast: Bool) throws -> Void = { _ in }) async throws {
        for packet in packets(type, payload, size: size) {
            try before(packet[1] & endOfMessage != 0)
            try await stream.write(packet)
        }
    }

    /// The next packet. Another type: whatever answers there is no SQL Server.
    static func read(from stream: ByteStream, types: Set<UInt8>) async throws -> (payload: [UInt8], isLast: Bool) {
        let header = try await stream.readExactly(8)
        let length = Int(header[2]) << 8 | Int(header[3])
        guard types.contains(header[0]), length >= 8 else {
            throw DatabaseError(.other, "The answer is not one of SQL Server.", reason: .notThisServer)
        }
        return (length > 8 ? try await stream.readExactly(length - 8) : [], header[1] & endOfMessage != 0)
    }
}

/// Reads a message of the server piece by piece over the borders of its packets. Never more is kept than a packet and what `need` asks for.
final class SqlServerReader {
    var stream: ByteStream
    private var buffer: [UInt8] = []
    private var position = 0
    private var isLast = true

    init(_ stream: ByteStream) { self.stream = stream }

    static let broken = DatabaseError(.other, "The server's answer could not be read.")
    static let tooLarge = DatabaseError(.other, "The server sent something longer than allowed.", reason: .tooLarge)

    func beginMessage() {
        buffer = []; position = 0; isLast = false
    }

    /// Whether the message is read to its end.
    func atEnd() async throws -> Bool {
        while position == buffer.count && !isLast { try await more() }
        return position == buffer.count
    }

    private func more() async throws {
        guard !isLast else { throw Self.broken }
        let packet = try await SqlServerPacket.read(from: stream, types: [SqlServerPacket.response])
        if position == buffer.count {
            buffer = packet.payload
        } else {
            buffer.removeFirst(position)
            buffer += packet.payload
        }
        position = 0
        isLast = packet.isLast
    }

    /// So many bytes are there for the calls without `await`. For lengths of at most two bytes only.
    func need(_ count: Int) async throws {
        guard count <= 0x20000 else { throw Self.tooLarge }
        while buffer.count - position < count { try await more() }
    }

    // After `need`.
    func u8() -> UInt8 { position += 1; return buffer[position - 1] }
    func u16() -> Int { Int(u8()) | Int(u8()) << 8 }
    func u32() -> UInt32 { UInt32(u16()) | UInt32(u16()) << 16 }
    func u64() -> UInt64 { UInt64(u32()) | UInt64(u32()) << 32 }
    func bytes(_ count: Int) -> [UInt8] {
        position += count
        return Array(buffer[(position - count)..<position])
    }

    func nextU8() async throws -> UInt8 { try await need(1); return u8() }
    func nextU16() async throws -> Int { try await need(2); return u16() }
    func nextU32() async throws -> UInt32 { try await need(4); return u32() }
    func next(_ count: Int) async throws -> [UInt8] { try await need(count); return bytes(count) }

    func skip(_ count: Int) async throws {
        var left = count
        while left > 0 {
            if position == buffer.count { try await more() }
            let step = min(left, buffer.count - position)
            position += step
            left -= step
        }
    }

    /// The first `keep` bytes of `count`, the rest read past.
    func next(_ count: Int, keep: Int) async throws -> [UInt8] {
        let bytes = try await next(min(count, keep))
        try await skip(count - bytes.count)
        return bytes
    }

    /// A text with its length in characters before it (B_VARCHAR, US_VARCHAR).
    func shortText() async throws -> String { try await text(Int(nextU8())) }
    func longText() async throws -> String { try await text(nextU16()) }
    private func text(_ units: Int) async throws -> String { String(decoding: try await next(units * 2).utf16Units, as: UTF16.self) }
}

extension Array where Element == UInt8 {
    /// Little endian; an odd byte at the end is left out.
    var utf16Units: [UInt16] {
        withUnsafeBufferPointer { bytes in (0..<count / 2).map { UInt16(bytes[$0 * 2]) | UInt16(bytes[$0 * 2 + 1]) << 8 } }
    }

    /// A number of up to eight bytes, little endian.
    var littleEndian: UInt64 { reversed().reduce(0) { $0 << 8 | UInt64($1) } }

    mutating func put16(_ value: Int) { append(UInt8(truncatingIfNeeded: value)); append(UInt8(truncatingIfNeeded: value >> 8)) }
    mutating func put32(_ value: UInt32) { put16(Int(value & 0xFFFF)); put16(Int(value >> 16)) }
    mutating func putText(_ text: String) { for unit in text.utf16 { put16(Int(unit)) } }
}
