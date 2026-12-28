import Foundation
import MatRemoteCore
import Security
import XCTest
@testable import MatDatabase

/// Two ends of a connection in memory.
final class SqlServerPipe: ByteStream, @unchecked Sendable {
    private final class Side {
        var bytes: [UInt8] = []
        var ended = false
        var reader: CheckedContinuation<Void, Never>?
    }
    private let lock: NSLock, mine: Side, theirs: Side

    private init(_ lock: NSLock, _ mine: Side, _ theirs: Side) { self.lock = lock; self.mine = mine; self.theirs = theirs }

    static func pair() -> (SqlServerPipe, SqlServerPipe) {
        let (lock, a, b) = (NSLock(), Side(), Side())
        return (SqlServerPipe(lock, a, b), SqlServerPipe(lock, b, a))
    }

    func read(max: Int) async throws -> [UInt8] {
        while true {
            let ready: [UInt8]? = try lock.withLock {
                if !mine.bytes.isEmpty {
                    defer { mine.bytes.removeFirst(min(max, mine.bytes.count)) }
                    return Array(mine.bytes.prefix(max))
                }
                if mine.ended { throw StreamClosed() }
                return nil
            }
            if let ready { return ready }
            await withCheckedContinuation { continuation in
                let now = lock.withLock { () -> Bool in
                    if !mine.bytes.isEmpty || mine.ended { return true }
                    mine.reader = continuation
                    return false
                }
                if now { continuation.resume() }
            }
        }
    }

    func write(_ bytes: [UInt8]) async throws {
        let waiting = try lock.withLock { () -> CheckedContinuation<Void, Never>? in
            if theirs.ended { throw StreamClosed() }
            theirs.bytes += bytes
            defer { theirs.reader = nil }
            return theirs.reader
        }
        waiting?.resume()
    }

    func close() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>?] in
            mine.ended = true; theirs.ended = true
            defer { mine.reader = nil; theirs.reader = nil }
            return [mine.reader, theirs.reader]
        }
        for one in waiting { one?.resume() }
    }
}

/// A slow way out: every write takes its time.
final class SqlServerSlowStream: ByteStream {
    private let base: ByteStream, milliseconds: UInt64
    init(base: ByteStream, milliseconds: UInt64) { self.base = base; self.milliseconds = milliseconds }
    func read(max: Int) async throws -> [UInt8] { try await base.read(max: max) }
    func write(_ bytes: [UInt8]) async throws {
        await Task.detached { [milliseconds] in try? await Task.sleep(nanoseconds: milliseconds * 1_000_000) }.value // also for a cancelled task
        try await base.write(bytes)
    }
    func close() { base.close() }
}

/// From the moment `cut` has a word in it, nothing more goes out – and nobody says so.
final class SqlServerCutStream: ByteStream {
    private let base: ByteStream, cut: SqlServerSeen<Bool>
    init(base: ByteStream, cut: SqlServerSeen<Bool>) { self.base = base; self.cut = cut }
    func read(max: Int) async throws -> [UInt8] { try await base.read(max: max) }
    func write(_ bytes: [UInt8]) async throws { if cut.all.isEmpty { try await base.write(bytes) } }
    func close() { base.close() }
}

/// The server's side of one connection, for a script.
final class FakeSqlServer: @unchecked Sendable {
    var stream: ByteStream
    init(_ stream: ByteStream) { self.stream = stream }

    /// An engine's way to a script; it gets the number of the connection, from 0.
    static func dial(_ script: @escaping @Sendable (FakeSqlServer, Int) async throws -> Void) -> SqlServerConnection.Dial {
        let counter = Counter()
        return { host, port in
            let (ours, theirs) = SqlServerPipe.pair()
            let number = counter.next("\(host):\(port)")
            Task {
                do { try await script(FakeSqlServer(theirs), number) } catch {}
                theirs.close()
            }
            return ours
        }
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var places: [String] = []
        func next(_ place: String) -> Int { lock.withLock { places.append(place); return places.count - 1 } }
    }

    func receive() async throws -> (type: UInt8, payload: [UInt8]) {
        var out: [UInt8] = []
        while true {
            let header = try await stream.readExactly(8)
            out += try await stream.readExactly(Int(header[2]) << 8 + Int(header[3]) - 8)
            if header[1] & 1 != 0 { return (header[0], out) }
        }
    }

    func send(_ payload: [UInt8], size: Int = 4096) async throws {
        try await SqlServerPacket.send(SqlServerPacket.response, payload, size: size, to: stream)
    }

    static func prelogin(_ encryption: UInt8) -> [UInt8] { [0, 0, 11, 0, 6, 1, 0, 17, 0, 1, 0xFF, 16, 0, 16, 0, 0, 0, encryption] }

    /// Through PRELOGIN (and TLS, unless `encryption` is 2) to the login's bytes.
    func welcome(_ encryption: UInt8 = 2) async throws -> [UInt8] {
        _ = try await receive()
        try await send(Self.prelogin(encryption))
        if encryption != 2 {
            let secure = try SqlServerTLSStream(base: stream, options: SqlServerTLSOptions(serverName: "", identity: Self.identity()))
            try await secure.handshake(wrapped: true, seconds: 5) { _ in }
            stream = secure
        }
        return try await receive().payload
    }

    /// Signs anyone in.
    func signedIn(_ encryption: UInt8 = 2) async throws {
        _ = try await welcome(encryption)
        try await send(Self.acknowledged + Self.done())
    }

    // MARK: tokens

    static func text(_ text: String, wide: Bool = false) -> [UInt8] {
        var out: [UInt8] = []
        if wide { out.put16(text.utf16.count) } else { out.append(UInt8(text.utf16.count)) }
        out.putText(text)
        return out
    }

    static func token(_ token: UInt8, _ body: [UInt8]) -> [UInt8] {
        var out = [token]
        out.put16(body.count)
        return out + body
    }

    static let acknowledged = token(0xAD, [1, 0x74, 0, 0, 4] + text("Fake SQL Server") + [16, 0, 0x10, 0x68])

    static func done(_ status: Int = 0, command: Int = 0, rows: UInt64 = 0, token: UInt8 = 0xFD) -> [UInt8] {
        var out = [token]
        out.put16(status)
        out.put16(command)
        out.put32(UInt32(truncatingIfNeeded: rows)); out.put32(UInt32(rows >> 32))
        return out
    }

    static func message(_ number: UInt32, _ words: String, severity: UInt8 = 16, procedure: String = "", line: UInt32 = 1, error: Bool = true) -> [UInt8] {
        var body: [UInt8] = []
        body.put32(number)
        body += [1, severity] + text(words, wide: true) + text("fake") + text(procedure)
        body.put32(line)
        return token(error ? 0xAA : 0xAB, body)
    }

    /// COLMETADATA; a column is its name and the bytes of its type.
    static func columns(_ columns: [(String, [UInt8])]) -> [UInt8] {
        var out: [UInt8] = [0x81]
        out.put16(columns.count)
        for (name, type) in columns { out += [0, 0, 0, 0, 0, 0] + type + text(name) }
        return out
    }

    /// A key and certificate made for these tests only ("sql.test", EC).
    static func identity() throws -> SecIdentity {
        guard #available(macOS 15.0, iOS 18.0, *) else { throw XCTSkip("kSecImportToMemoryOnly needs macOS 15") }
        let data = try XCTUnwrap(Data(base64Encoded: p12, options: .ignoreUnknownCharacters))
        var items: CFArray?
        let options: [String: Any] = [kSecImportExportPassphrase as String: "matdatabase", kSecImportToMemoryOnly as String: true]
        XCTAssertEqual(SecPKCS12Import(data as CFData, options as CFDictionary, &items), errSecSuccess)
        let first = try XCTUnwrap((items as? [[String: Any]])?.first)
        return try XCTUnwrap(first[kSecImportItemIdentity as String]) as! SecIdentity
    }

    private static let p12 = """
        MIIDGgIBAzCCAuAGCSqGSIb3DQEHAaCCAtEEggLNMIICyTCCAb8GCSqGSIb3DQEHBqCCAbAwggGsAgEAMIIBpQYJKoZIhvcNAQcBMBwGCiqGSIb3DQEMAQYwDgQIdDQqw+7sve8CAggA
        gIIBeAizMe4j12o2+hZAFwxF1y8Qo06ralpnRSiMtNAEF+52Qe4yiMoJiFhIcZq3Z7fmyDsVl2LCqJR8XPMFnoWG/xOjIBZDu2Rea6z/O9mMBmn+sgchIeoG2owikMR+syd12w12I3QM
        KDasN9KN5J9syVIAjHhV23t1IHpZVkSv3omxWPyKQMQsnNN2JS0vtmUKQiINUWmV4zjaBdTs5pj8SB6ItlhjweOdrKBMs0/NGmrzLvxIwvSoAigI0ptIEKDpcd6YvhyzizM168Kebb60
        Zsxg962HakhpDyS+t7igUVl2RAvUVoEOpAqHM3HnwQxxPCBKi79qPdd0FN8h4w67e4obS5OI2OMOlImpp0XbgfvVa0zgr5Rp7dEY/muFPub71tH4RXvnQCI8wXzGqrnJZLWFQOEwDdEm
        BLbpE3rOG0yrm/mAvPRk6mT/d0cR8zvKisns1EaL+E+S7BpRQSWlky7inMOVwmsLJtg4l3TySDkDifeR+ctHUFYwggECBgkqhkiG9w0BBwGggfQEgfEwge4wgesGCyqGSIb3DQEMCgEC
        oIG0MIGxMBwGCiqGSIb3DQEMAQMwDgQITbXW+TtWHXcCAggABIGQPoEdYlpvZDzG9pQkB1CwRvkpUwo26jCNgZXh5bX0LDhz4d/r/feSwZxkrvluOXaOPrhQj3ByJ3z4ojqlHC/LGr0/
        3c90YNzwDjHzCtbyuPLkgwxsKE4tRLwIOGJZYvD4RQdJehXg+K22aXT9HnzmbbKddPkF/Z2QQcZ2Sx5jYD2sDt44e298BjH5pzsZ9wC4MSUwIwYJKoZIhvcNAQkVMRYEFHlvojH/KqOI
        8Ie+jUntxj40vRo8MDEwITAJBgUrDgMCGgUABBTddfxMWUO1P4iiVYySRkuqLa8fNQQIoXuSNGs/mTwCAggA
        """
}

/// What a script saw, for the test.
final class SqlServerSeen<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [T] = []
    func add(_ value: T) { lock.withLock { values.append(value) } }
    var all: [T] { lock.withLock { values } }
}
