import Foundation
import MatRemoteCore

/// Reads ahead on a connection and hands out pieces of it. One reader at a time. Before TLS begins it must not read ahead (`ahead: false`): what came
/// too early would be missing inside TLS – or an attacker's bytes would count as if they had come encrypted.
final class DatabaseReader: @unchecked Sendable {
    private let stream: ByteStream
    private let ahead: Bool
    private var buffer: [UInt8] = []
    private var at = 0

    init(_ stream: ByteStream, ahead: Bool = true) { self.stream = stream; self.ahead = ahead }

    private func fill(_ wanted: Int) async throws {
        buffer = try await stream.read(max: ahead ? 65536 : min(wanted, 65536))
        at = 0
    }

    func byte() async throws -> UInt8 {
        if at >= buffer.count { try await fill(1) }
        defer { at += 1 }
        return buffer[at]
    }

    /// The next `count` bytes, of which the first `keep` are given back and the others read past. What the other side claims to send reserves no
    /// memory: only what arrived takes some.
    func take(_ count: Int, keep: Int = .max) async throws -> [UInt8] {
        let wanted = min(max(count, 0), max(keep, 0))
        var out: [UInt8] = []
        var left = max(count, 0)
        while left > 0 {
            if at >= buffer.count { try await fill(left) }
            let piece = min(left, buffer.count - at)
            let kept = min(piece, wanted - out.count)
            if kept > 0 { out.append(contentsOf: buffer[at..<at + kept]) }
            at += piece
            left -= piece
        }
        return out
    }

    func skip(_ count: Int) async throws { _ = try await take(count, keep: 0) }
}
