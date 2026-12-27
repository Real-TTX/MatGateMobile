import MatRemoteCore
import XCTest
@testable import MatDatabase

/// The protocol with handmade bytes: what a broken or hostile server may send.
final class PostgresProtocolTests: XCTestCase {
    private func message(_ type: String, _ body: [UInt8]) -> [UInt8] {
        Array(type.utf8) + WireWriter().u32be(body.count + 4).bytes(body).bytes
    }

    private func columns(_ columns: [(String, Int)]) -> [UInt8] {
        let body = WireWriter().u16be(columns.count)
        for column in columns { body.text(column.0).zero(6).u32be(column.1).zero(6).u16be(0) }
        return message("T", body.bytes)
    }

    private func row(_ values: [String?]) -> [UInt8] {
        let body = WireWriter().u16be(values.count)
        for value in values {
            if let value { body.u32be(value.utf8.count).bytes(value.utf8) } else { body.u32be(-1) }
        }
        return message("D", body.bytes)
    }

    private func run(_ bytes: [UInt8], piece: Int = .max) async throws -> DbBatch {
        let session = DatabaseSession(DatabaseTarget(kind: .postgres, host: "db.test"))
        return try await PostgresConnection(session, stream: RecordedStream(bytes, piece: piece), encrypted: false).run("SELECT 1", rowLimit: 1000, isOwn: false)
    }

    private var ready: [UInt8] { message("Z", [0x49]) }

    /// A whole answer to one statement with two columns.
    private var answer: [UInt8] {
        message("1", []) + message("t", [0, 0]) + columns([("id", 23), ("ok", 16)]) + message("2", [])
            + row(["1", "t"]) + message("N", Array("SNOTICE\0VNOTICE\0C00000\0Mhello\0\0".utf8)) + row(["2", nil])
            + message("C", Array("SELECT 2\0".utf8)) + ready
    }

    func testAnAnswerInAnyPieces() async throws {
        for piece in [1, 3, 7, .max] {
            let batch = try await run(answer, piece: piece)
            XCTAssertEqual(batch.results.map(\.columns), [["id", "ok"]])
            XCTAssertEqual(batch.results.map(\.rows), [[["1", "true"], ["2", nil]]])
            XCTAssertEqual(batch.messages, [DbMessage("hello")])
        }
    }

    func testBrokenAnswersAreErrors() async {
        let start = message("1", []) + message("t", [0, 0])
        let table = start + columns([("a", 25)])
        let broken: [(String, [UInt8])] = [
            ("nothing", []), ("half a message", [0x31, 0, 0]), ("length 3", [0x31, 0, 0, 0, 3]), ("a negative length", [0x31, 0xFF, 0xFF, 0xFF, 0xFF]),
            ("an unknown message", message("?", [])), ("a huge column list", start + [0x54, 0x7F, 0xFF, 0xFF, 0xFF]),
            ("more columns than allowed", start + message("T", [0xFF, 0xFF])), ("a column that ends early", start + message("T", [0, 1, 0x61])),
            ("a row of other columns", table + row(["1", "2"])), ("a row before its columns", start + row(["1"])),
            ("a value longer than its row", table + message("D", [0, 1, 0, 0, 0, 9, 0x61])), ("a value of length -2", table + message("D", [0, 1, 0xFF, 0xFF, 0xFF, 0xFE])),
            ("a row without values", table + message("D", [0, 1])), ("a row of one byte", table + message("D", [0])),
            ("a row with more than its values", table + message("D", [0, 1, 0xFF, 0xFF, 0xFF, 0xFF, 1])), ("an end in a row", table + [0x44, 0, 0, 0, 99, 0, 1]),
            ("COPY", start + message("n", []) + message("G", [0, 0, 0])),
        ]
        for (name, bytes) in broken {
            do {
                _ = try await run(bytes)
                XCTFail(name)
            } catch { XCTAssertTrue(DatabaseSession.error(error) is DatabaseError, name) }
        }
    }

    private func refusal(position: String) -> [UInt8] {
        message("1", []) + message("t", [0, 0]) + message("E", Array("SERROR\0VERROR\0C42703\0Mno\0P\(position)\0\0".utf8)) + ready
    }

    func testAnErrorsPositionMayBeAnything() async {
        for (position, line) in [("1", 1), ("99", 1), ("0", nil), ("-1", nil), ("-9223372036854775808", nil), ("9223372036854775807", 1), ("99999999999999999999", nil),
                                 ("x", nil)] as [(String, Int?)] {
            let error = await databaseError { _ = try await run(refusal(position: position)) }
            XCTAssertEqual(error?.code, "42703")
            XCTAssertEqual(error?.line, line, position)
        }
    }

    /// "SELECT FROM generate_series(1, 3)"
    func testRowsWithoutColumns() async throws {
        let batch = try await run(message("1", []) + message("t", [0, 0]) + columns([]) + message("2", []) + row([]) + row([]) + message("C", Array("SELECT 2\0".utf8)) + ready)
        XCTAssertEqual(batch.results, [])
        XCTAssertNil(batch.affected)
    }

    /// Any byte may be anything: it ends in a result or an error, never in a crash.
    func testChangedBytesNeverCrash() async {
        var random = Seeded(state: 1)
        let answers = [answer, refusal(position: "-9223372036854775807")]
        for index in 0..<20_000 {
            var bytes = answers[index % answers.count]
            for _ in 0..<Int.random(in: 1...3, using: &random) { bytes[Int.random(in: bytes.indices, using: &random)] = UInt8.random(in: 0...255, using: &random) }
            _ = try? await run(bytes)
        }
    }

    // MARK: signing in

    func testTheExampleOfTheRFC() throws {
        var scram = try XCTUnwrap(PostgresScram(offered: ["SCRAM-SHA-256"], password: "pencil", binding: nil, encrypted: false,
                                                userName: "user", nonce: "rOprNGfwEbeRWgbNEkqO"))
        XCTAssertEqual(String(decoding: scram.first, as: UTF8.self), "n,,n=user,r=rOprNGfwEbeRWgbNEkqO")
        let final = try scram.final(Array("r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096".utf8))
        XCTAssertEqual(String(decoding: final, as: UTF8.self),
                       "c=biws,r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,p=dHzbZapWIk4jUhN+Ute9ytag9zjfMHgsqmmiz7AndVQ=")
        XCTAssertThrowsError(try { var other = scram; try other.finish(Array("v=AAAA".utf8)) }())
        XCTAssertThrowsError(try { var other = scram; try other.finish(Array("e=other-error".utf8)) }())
        try scram.finish(Array("v=6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4=".utf8))
        XCTAssertTrue(scram.isFinished)
    }

    func testChallengesThatAreNone() throws {
        for text in ["", "r=abc", "r=other,s=AAAA,i=4096", "r=nonce,s=AAAA,i=4096", "r=nonceX,s=,i=4096", "r=nonceX,s=AAAA,i=0", "r=nonceX,s=AAAA,i=99999999999999999999",
                     "r=nonceX,s=AAAA,i=2000000000", "m=x,r=nonceX,s=AAAA,i=1", "r=nonceX,s=%%%,i=1"] {
            var scram = try XCTUnwrap(PostgresScram(offered: ["SCRAM-SHA-256"], password: "", binding: nil, encrypted: true, nonce: "nonce"))
            XCTAssertThrowsError(try scram.final(Array(text.utf8)), text)
        }
        XCTAssertNil(PostgresScram(offered: ["OTHER"], password: "", binding: [1], encrypted: true))
        // The binding's name only where there is one; "y" says that this side could have.
        XCTAssertEqual(PostgresScram(offered: ["SCRAM-SHA-256-PLUS", "SCRAM-SHA-256"], password: "", binding: [1], encrypted: true)?.mechanism, "SCRAM-SHA-256-PLUS")
        XCTAssertEqual(PostgresScram(offered: ["SCRAM-SHA-256"], password: "", binding: [1], encrypted: true)?.first.first, UInt8(ascii: "y"))
        XCTAssertEqual(PostgresScram(offered: ["SCRAM-SHA-256"], password: "", binding: nil, encrypted: false)?.first.first, UInt8(ascii: "n"))
    }

    func testCertificatesThatAreNone() {
        for bytes: [UInt8] in [[], [0x30], [0x30, 0x84, 0xFF, 0xFF, 0xFF, 0xFF], [0x30, 0x80], [0x30, 0x02, 0x30, 0x05], [0x30, 0x04, 0x30, 0x00, 0x30, 0x00]] {
            XCTAssertNil(PostgresScram.endPoint(bytes))
        }
    }

    /// A server without TLS that goes on with `script` once the start message is there.
    private func server(_ script: @escaping @Sendable (FakeServer.Peer) async throws -> Void) async throws -> FakeServer {
        try await FakeServer { peer, _ in
            let length = try await peer.read(4)
            if try await peer.read(Int(length[3]) - 4).starts(with: [4, 210, 22, 47]) { // SSLRequest
                try await peer.write([UInt8(ascii: "N")])
                _ = try? await peer.read(1)
            } else {
                try await script(peer)
                _ = try? await peer.read(100)
            }
        }
    }

    private func refusal(of server: FakeServer, _ host: DatabaseHost = FakeDatabaseHost(unencrypted: true)) async -> DatabaseError? {
        let engine = server.engine(.postgres)
        return await databaseError { try await engine.connect(host: host) }
    }

    func testAReadablePasswordIsNotSentUnasked() async throws {
        let cleartext = message("R", [0, 0, 0, 3])
        let server = try await server { try await $0.write(cleartext) }
        final class OnlyData: DatabaseHost, @unchecked Sendable {
            func credentials(_ request: CredentialRequest) async -> Credentials? { nil }
            func trust(_ certificate: CertificateInfo) async -> TrustDecision { .reject }
            func allowUnencrypted(_ request: UnencryptedRequest) async -> Bool { request.exposure == .data }
        }
        let error = await refusal(of: server, OnlyData())
        XCTAssertEqual(error?.kind, .unencrypted)
        XCTAssertFalse(String(decoding: server.received, as: UTF8.self).contains("secret"))
        // Not even the user's name goes out before the first question.
        let silent = try await self.server { _ in }
        let first = await refusal(of: silent, FakeDatabaseHost(unencrypted: false))
        XCTAssertEqual(first?.kind, .unencrypted)
        XCTAssertFalse(String(decoding: silent.received, as: UTF8.self).contains("demo"))
    }

    func testAServerThatSkipsItsProofIsRefused() async throws {
        let sasl = message("R", [0, 0, 0, 10] + Array("SCRAM-SHA-256\0\0".utf8)), ok = message("R", [0, 0, 0, 0]), ready = ready
        let server = try await server { try await $0.write(sasl); _ = try await $0.read(20); try await $0.write(ok + ready) }
        let error = await refusal(of: server)
        XCTAssertEqual(error?.kind, .other)
    }

    /// No key to stop with (a pooler may give none): the statement goes on, and nobody says that it was stopped.
    func testAStopWithoutAKeyIsNotConfirmed() async throws {
        let welcome = message("R", [0, 0, 0, 0]) + ready, set = message("C", Array("SET\0".utf8)) + ready
        let server = try await FakeServer { peer, _ in
            let length = try await peer.read(4)
            guard try await !peer.read(Int(length[3]) - 4).starts(with: [4, 210, 22, 47]) else { return try await peer.write([UInt8(ascii: "N")]) }
            try await peer.write(welcome)
            while true { // SETs and the goodbye; a statement is never answered
                let head = try await peer.read(5)
                _ = try await peer.read(Int(head[4]) - 4 + Int(head[3]) << 8)
                if head[0] == UInt8(ascii: "Q") { try await peer.write(set) }
                if head[0] == UInt8(ascii: "X") { return }
            }
        }
        let engine = server.engine(.postgres)
        try await engine.connect(host: FakeDatabaseHost(unencrypted: true))
        let running = Task { try await engine.query("SELECT 1", database: "", id: "a") }
        try await Task.sleep(nanoseconds: 500_000_000)
        engine.cancel(id: "a")
        let error = await databaseError { _ = try await running.value }
        XCTAssertEqual(error?.kind, .cancelled)
        XCTAssertEqual(error?.reason, .stopUnconfirmed)
    }

    func testWaysToSignInThatAreMissing() async throws {
        for (code, name) in [(UInt8(7), "gss"), (9, "sspi"), (2, "kerberos")] {
            let request = message("R", [0, 0, 0, code])
            let server = try await server { try await $0.write(request) }
            let error = await refusal(of: server)
            XCTAssertEqual(error?.kind, .unsupported)
            XCTAssertEqual(error?.reason, .signInMethod(name))
        }
    }

    func testSomethingElseAnswers() async throws {
        let http = try await FakeServer { peer, _ in _ = try await peer.read(8); try await peer.write(Array("HTTP/1.1 400 Bad Request\r\n\r\n".utf8)) }
        let error = await refusal(of: http)
        XCTAssertEqual(error?.reason, .notThisServer)
        // Bytes smuggled in behind the answer, before TLS: an SSH server, or somebody in between.
        let ssh = try await FakeServer { peer, _ in _ = try await peer.read(8); try await peer.write(Array("SSH-2.0-OpenSSH_9.9\r\n".utf8)); _ = try? await peer.read(1) }
        let early = await refusal(of: ssh)
        XCTAssertNotNil(early)
        XCTAssertFalse(String(decoding: ssh.received, as: UTF8.self).contains("demo"))
    }

    // MARK: values

    func testValues() {
        func text(_ type: UInt32, _ value: String) -> String { PostgresValues.text(type: type, binary: false, Array(value.utf8), count: value.utf8.count) }
        XCTAssertEqual(text(1184, "2026-12-27 10:00:00.5-03"), "2026-12-27 10:00:00.5-03:00")
        XCTAssertEqual(text(1184, "2026-12-27 10:00:00+05:30"), "2026-12-27 10:00:00+05:30")
        XCTAssertEqual(text(1184, "infinity"), "infinity")
        XCTAssertEqual(text(1184, "2026-12-27"), "2026-12-27")
        XCTAssertEqual(text(17, "\\x0"), "0x")
        XCTAssertEqual(text(17, "\\"), "0x")
        XCTAssertEqual(text(17, "a\\000\\\\"), "0x61005C")
        XCTAssertEqual(text(17, "\\777"), "0xFF")
        XCTAssertEqual(text(16, "?"), "?")
        XCTAssertEqual(text(701, "no number"), "no number")
        XCTAssertEqual(PostgresValues.text(type: 23, binary: true, [0, 1], count: 2), "0x0001")
        XCTAssertEqual(PostgresValues.text(type: 25, binary: false, [0x61, 0xFF], count: 2), "a\u{FFFD}")
    }
}
