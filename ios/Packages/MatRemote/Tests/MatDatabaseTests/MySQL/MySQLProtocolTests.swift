import CryptoKit
import MatRemoteCore
import Security
import XCTest
@testable import MatDatabase

/// The protocol with handmade bytes: what a broken or hostile server may send.
final class MySQLProtocolTests: XCTestCase {
    private static func packets(_ payloads: [[UInt8]], from first: UInt8 = 1) -> [UInt8] {
        payloads.enumerated().flatMap { index, payload in
            [UInt8(payload.count & 0xFF), UInt8(payload.count >> 8 & 0xFF), UInt8(payload.count >> 16), first &+ UInt8(index)] + payload
        }
    }

    private func column(_ name: String, type: UInt8, charset: Int = 45, length: Int = 100, flags: Int = 0) -> [UInt8] {
        WireWriter().mysqlBytes(Array("def".utf8)).mysqlBytes([]).mysqlBytes([]).mysqlBytes([]).mysqlBytes(Array(name.utf8)).mysqlBytes([])
            .u8(12).u16(charset).u32(length).u8(type).u16(flags).zero(3).bytes
    }

    private func text(_ value: String) -> [UInt8] { WireWriter().mysqlBytes(Array(value.utf8)).bytes }
    private func eof(more: Bool = false) -> [UInt8] { [0xFE, 0, 0, more ? 8 : 2, 0] }

    private func connection(_ stream: ByteStream) -> MySQLConnection {
        MySQLConnection(DatabaseSession(DatabaseTarget(kind: .mysql, host: "db.test")), stream: stream, packets: MySQLPackets(stream),
                        greeting: .init(thread: 1, capabilities: 0, salt: [], plugin: ""), login: Credentials(userName: "", password: ""), readable: PasswordAllowed())
    }

    private func run(_ bytes: [UInt8], piece: Int = .max) async throws -> DbBatch {
        try await connection(RecordedStream(bytes, piece: piece)).run("SELECT 1", rowLimit: 1000, isOwn: false)
    }

    private var answer: [UInt8] {
        Self.packets([[2], column("id", type: 3), column("ü", type: 253), eof(), text("1") + text("x"), text("2") + [0xFB], eof(more: true),
                      [0, 3, 0, 2, 0, 0, 0]])
    }

    func testAnAnswerInAnyPieces() async throws {
        for piece in [1, 3, 7, .max] {
            let batch = try await run(answer, piece: piece)
            XCTAssertEqual(batch.results.map(\.columns), [["id", "ü"]])
            XCTAssertEqual(batch.results.map(\.rows), [[["1", "x"], ["2", nil]]])
            XCTAssertEqual(batch.affected, 3)
        }
    }

    /// A value of more than 16 MB lies in several packets; one whose last packet is exactly full is followed by an empty one.
    func testAValueInSeveralPackets() async throws {
        for size in [0xFF_FFFF + 100, 0xFF_FFFF - 9] {
            let row = [UInt8(0xFE)] + WireWriter().u64(UInt64(size)).bytes + [UInt8](repeating: 0x61, count: size)
            var parts: [[UInt8]] = stride(from: 0, to: row.count, by: 0xFF_FFFF).map { Array(row[$0..<min($0 + 0xFF_FFFF, row.count)]) }
            if row.count % 0xFF_FFFF == 0 { parts.append([]) }
            let batch = try await run(Self.packets([[1], column("a", type: 252), eof()] + parts + [text("b"), eof()]))
            XCTAssertEqual(batch.results[0].rows, [[String(repeating: "a", count: 4000) + "…"], ["b"]])
        }
    }

    func testBrokenAnswersAreErrors() async {
        let head = [[1], column("a", type: 253), eof()]
        let broken: [(String, [UInt8])] = [
            ("nothing", []), ("half a header", [1, 0]), ("an empty packet", Self.packets([[]])), ("an end in a packet", [9, 0, 0, 1, 0]),
            ("more columns than allowed", Self.packets([[0xFC, 0xFF, 0xFF]])), ("a count that is none", Self.packets([[0xFE] + [UInt8](repeating: 0xFF, count: 8)])),
            ("a column that ends early", Self.packets([[1], [3, 0x64]])), ("a column's length beyond everything", Self.packets([[1], [0xFE] + [UInt8](repeating: 0xFF, count: 8)])),
            ("columns without an end", Self.packets([[1], column("a", type: 253), text("x")])), ("a value longer than its row", Self.packets(head + [[9, 0x61]])),
            ("a value of 2^64 - 1 bytes", Self.packets(head + [[0xFE] + [UInt8](repeating: 0xFF, count: 8) + [0x61]])), ("a short OK", Self.packets([[0, 1]])),
            ("a file of this device", Self.packets([[0xFB] + Array("/etc/passwd".utf8)])),
        ]
        for (name, bytes) in broken {
            do {
                _ = try await run(bytes)
                XCTFail(name)
            } catch { XCTAssertTrue(DatabaseSession.error(error) is DatabaseError, name) }
        }
    }

    func testTheDefinitionsOfAllColumnsHaveOneLimit() async {
        let name = String(repeating: "c", count: 1_000_000)
        let error = await databaseError { _ = try await run(Self.packets([[20]] + (0..<20).map { _ in column(name, type: 3) } + [eof(), eof()])) }
        XCTAssertEqual(error?.reason, .tooLarge)
    }

    func testAnErrorsLineMayBeAnything() async {
        for (number, line) in [("3", 4), ("0", nil), ("9223372036854775807", nil), ("99999999999999999999", nil)] as [(String, Int?)] {
            let stream = RecordedStream(Self.packets([[0xFF, 0x28, 0x04] + Array("#42000no at line \(number)".utf8)]))
            let error = await databaseError { _ = try await connection(stream).run("\nSELECT 1", rowLimit: 10, isOwn: false) }
            XCTAssertEqual(error?.code, "1064")
            XCTAssertEqual(error?.line, line, number)
        }
    }

    func testAServerThatAsksForAFileGetsNothing() async {
        let stream = RecordedStream(Self.packets([[0xFB] + Array("/etc/passwd".utf8)]))
        let error = await databaseError { _ = try await connection(stream).run("SELECT 1", rowLimit: 10, isOwn: false) }
        XCTAssertEqual(error?.kind, .unsupported)
        XCTAssertEqual(stream.written.count, 4 + 1 + 8, "only the statement")
    }

    func testChangedBytesNeverCrash() async {
        var random = Seeded(state: 2)
        let answers = [answer, Self.packets([[0xFF, 0x28, 0x04] + Array("#42000no at line 9223372036854775807".utf8)])]
        for index in 0..<20_000 {
            var bytes = answers[index % answers.count]
            for _ in 0..<Int.random(in: 1...3, using: &random) { bytes[Int.random(in: bytes.indices, using: &random)] = UInt8.random(in: 0...255, using: &random) }
            _ = try? await run(bytes)
        }
    }

    func testALongStatementGoesInSeveralPackets() async throws {
        let stream = RecordedStream([])
        try await MySQLPackets(stream).send([UInt8](repeating: 1, count: 0xFF_FFFF), anew: true)
        XCTAssertEqual(Array(stream.written.prefix(4)), [0xFF, 0xFF, 0xFF, 0])
        XCTAssertEqual(Array(stream.written.suffix(4)), [0, 0, 0, 1])
    }

    // MARK: signing in

    private static func greeting(tls: Bool = false, plugin: String, version: String = "8.4.0-fake") -> [UInt8] {
        let capabilities: UInt32 = 0x20_0000 | 0x8_0000 | 0x3_0000 | 0x8000 | 0x2000 | 0x200 | 0xF | (tls ? 0x800 : 0)
        return packets([WireWriter().u8(10).text(version).u32(7).bytes(1...8).u8(0).u16(capabilities & 0xFFFF).u8(45).u16(2).u16(capabilities >> 16).u8(21).zero(10)
            .bytes(9...20).u8(0).text(plugin).bytes], from: 0)
    }

    /// Reads a packet of the client.
    private static func packet(_ peer: FakeServer.Peer) async throws -> [UInt8] {
        let head = try await peer.read(4)
        return try await peer.read(Int(head[0]) | Int(head[1]) << 8)
    }

    func testTheRSAKeyOfAServerWithoutTLS() async throws {
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary
        let key = try XCTUnwrap(SecKeyCreateRandomKey(attributes, nil)), publicKey = try XCTUnwrap(SecKeyCopyPublicKey(key))
        let pkcs1 = Array(try XCTUnwrap(SecKeyCopyExternalRepresentation(publicKey, nil)) as Data)
        let bits = [UInt8(0)] + pkcs1
        let body = [0x30, 0x0D, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01, 0x05, 0x00, 0x03, 0x82, UInt8(bits.count >> 8), UInt8(bits.count & 0xFF)] + bits
        let der = [0x30, 0x82, UInt8(body.count >> 8), UInt8(body.count & 0xFF)] + body
        let pem = "-----BEGIN PUBLIC KEY-----\n" + Data(der).base64EncodedString(options: .lineLength64Characters) + "\n-----END PUBLIC KEY-----\n"
        nonisolated(unsafe) let privateKey = key
        final class Seen: @unchecked Sendable { var password: [UInt8] = []; var asked: [UInt8] = [] }
        let seen = Seen()
        let server = try await FakeServer { peer, index in
            try await peer.write(Self.greeting(plugin: "caching_sha2_password"))
            guard index > 0 else { _ = try? await peer.read(1); return } // hung up on: asked again without the framer
            _ = try await Self.packet(peer)
            try await peer.write(Self.packets([[1, 4]], from: 2))
            seen.asked = try await Self.packet(peer)
            try await peer.write(Self.packets([[1] + Array(pem.utf8)], from: 4))
            let sealed = try await Self.packet(peer)
            let mixed = SecKeyCreateDecryptedData(privateKey, .rsaEncryptionOAEPSHA1, Data(sealed) as CFData, nil).map { Array($0 as Data) } ?? []
            seen.password = mixed.enumerated().map { $1 ^ UInt8($0 % 20 + 1) }
            try await peer.write(Self.packets([[0, 0, 0, 2, 0, 0, 0]], from: 6))
            _ = try await Self.packet(peer) // SET NAMES
            try await peer.write(Self.packets([[0, 0, 0, 2, 0, 0, 0]]))
            _ = try? await peer.read(5)
        }
        let host = FakeDatabaseHost(unencrypted: true)
        try await server.engine(.mysql).connect(host: host)
        XCTAssertEqual(seen.asked, [2])
        XCTAssertEqual(seen.password, Array("secret-test-pw".utf8) + [0])
        XCTAssertEqual(host.unencryptedRequests.map(\.exposure), [.data, .password])
        XCTAssertFalse(String(decoding: server.received, as: UTF8.self).contains("secret"))
    }

    func testAReadablePasswordIsNotSentUnasked() async throws {
        final class OnlyData: DatabaseHost, @unchecked Sendable {
            func credentials(_ request: CredentialRequest) async -> Credentials? { nil }
            func trust(_ certificate: CertificateInfo) async -> TrustDecision { .reject }
            func allowUnencrypted(_ request: UnencryptedRequest) async -> Bool { request.exposure == .data }
        }
        // At the start, by a switch, and by the "full" sign-in.
        let clear = [0xFE] + Array("mysql_clear_password\0".utf8)
        for (plugin, then) in [("mysql_clear_password", []), ("mysql_native_password", clear), ("sha256_password", []), ("caching_sha2_password", [1, 4])] as [(String, [UInt8])] {
            let server = try await FakeServer { peer, _ in
                try await peer.write(Self.greeting(plugin: plugin))
                _ = try await Self.packet(peer)
                try await peer.write(Self.packets([then], from: 2))
                _ = try? await Self.packet(peer)
            }
            let error = await databaseError { try await server.engine(.mysql).connect(host: OnlyData()) }
            XCTAssertEqual(error?.kind, .unencrypted, plugin)
            XCTAssertFalse(String(decoding: server.received, as: UTF8.self).contains("secret"), plugin)
        }
    }

    /// A server that does not say who it is gets no KILL: the number could be somebody else's there.
    func testNobodyIsKilledOnAServerThatIsNotKnown() async throws {
        let server = try await FakeServer { peer, _ in
            try await peer.write(Self.greeting(plugin: "mysql_native_password"))
            _ = try await Self.packet(peer)
            try await peer.write(Self.packets([[0, 0, 0, 2, 0, 0, 0]], from: 2))
            while true {
                let statement = String(decoding: try await Self.packet(peer), as: UTF8.self)
                if !statement.contains("SLEEP") { try await peer.write(Self.packets([[0, 0, 0, 2, 0, 0, 0]])) }
            }
        }
        let engine = server.engine(.mysql)
        try await engine.connect(host: FakeDatabaseHost(unencrypted: true))
        let running = Task { try await engine.query("SELECT SLEEP(60)", database: "", id: "a") }
        try await Task.sleep(nanoseconds: 500_000_000)
        engine.cancel(id: "a")
        let error = await databaseError { _ = try await running.value }
        XCTAssertEqual(error?.kind, .cancelled)
        XCTAssertEqual(error?.reason, .stopUnconfirmed)
        XCTAssertFalse(String(decoding: server.received, as: UTF8.self).contains("KILL"))
    }

    func testGreetingsThatAreNone() async throws {
        let cases: [([UInt8], DatabaseError.Reason?, DatabaseError.Kind)] = [
            (Array("SSH-2.0-OpenSSH_9.9\r\n".utf8), .notThisServer, .other), (Array("220 mail.test ESMTP\r\n".utf8), .notThisServer, .other),
            (Self.packets([[9] + Array("3.20\0".utf8)], from: 0), .serverTooOld("3.20"), .unsupported), (Self.packets([[10, 0x35]], from: 0), .notThisServer, .other),
            (Self.packets([[0xFF, 0x10, 0x04] + Array("Too many connections".utf8)], from: 0), .tooManyConnections, .other),
            (Self.packets([[0xFF, 0x6A, 0x04] + Array("Host is not allowed".utf8)], from: 0), nil, .denied),
        ]
        for (bytes, reason, kind) in cases {
            let server = try await FakeServer { peer, _ in try await peer.write(bytes); _ = try? await peer.read(1) }
            let error = await databaseError { try await server.engine(.mysql).connect(host: FakeDatabaseHost(unencrypted: true)) }
            XCTAssertEqual(error?.reason, reason)
            XCTAssertEqual(error?.kind, kind)
        }
    }

    func testAWayToSignInThatIsMissing() async throws {
        let server = try await FakeServer { peer, _ in
            try await peer.write(Self.greeting(plugin: "client_ed25519"))
            _ = try await Self.packet(peer)
            try await peer.write(Self.packets([[0xFE] + Array("client_ed25519\0".utf8) + [UInt8](repeating: 1, count: 32)], from: 2))
            _ = try? await peer.read(1)
        }
        let error = await databaseError { try await server.engine(.mysql).connect(host: FakeDatabaseHost(unencrypted: true)) }
        XCTAssertEqual(error?.reason, .signInMethod("client_ed25519"))
    }

    func testKeysThatAreNone() {
        for pem in ["", "-----BEGIN PUBLIC KEY-----", "-----BEGIN PUBLIC KEY-----\n!!\n-----END PUBLIC KEY-----", "-----BEGIN PUBLIC KEY-----\nMAA=\n-----END PUBLIC KEY-----",
                    "-----BEGIN RSA PUBLIC KEY-----\nMAA=\n-----END RSA PUBLIC KEY-----", "-----END X-----\n-----BEGIN PUBLIC KEY-----"] {
            XCTAssertThrowsError(try MySQLAuth.encrypted("x", salt: [1], key: Array(pem.utf8)), pem)
        }
        XCTAssertThrowsError(try MySQLAuth.encrypted("x", salt: [], key: []))
    }

    // MARK: values

    func testValues() {
        func shown(_ type: UInt8, _ value: String, length: UInt32 = 10, charset: UInt16 = 45, isUnsigned: Bool = false) -> String {
            MySQLValues.text(.init(name: "", type: type, charset: charset, length: length, isUnsigned: isUnsigned), Array(value.utf8), count: value.utf8.count)
        }
        XCTAssertEqual(shown(1, "1", length: 1), "true")
        XCTAssertEqual(shown(1, "1", length: 1, isUnsigned: true), "1")
        XCTAssertEqual(shown(1, "1", length: 4), "1")
        XCTAssertEqual(shown(11, "10:30:00"), "10:30:00")
        XCTAssertEqual(shown(11, "-26:00:00.250000"), "-1.02:00:00.2500000")
        for odd in ["", ":", "::", "a:b:c", "10:61:00", "99999999999999999999:00:00", "1:2", "10:30:00.x", "10:30:-1"] { XCTAssertEqual(shown(11, odd), odd) }
        XCTAssertEqual(shown(12, "2026-12-27 00:00:00.000000"), "2026-12-27")
        XCTAssertEqual(shown(16, "", length: 1), "0")
        XCTAssertEqual(shown(16, "123456789"), "0x313233343536373839")
        XCTAssertEqual(shown(253, "a", charset: 63), "0x61")
        XCTAssertEqual(shown(8, "18446744073709551615", isUnsigned: true), "18446744073709551615")
        XCTAssertEqual(shown(245, "{}", charset: 63), "{}")
    }
}
