import Foundation
import MatRemoteCore
import Network
import XCTest
@testable import MatDatabase

/// The engine against a scripted server in memory: what a real one cannot be made to do, or only with luck.
final class SqlServerEngineTests: XCTestCase {
    private typealias Fake = FakeSqlServer
    private static let int: [UInt8] = [0x26, 4]
    private static let nvarcharMax: [UInt8] = [0xE7, 0xFF, 0xFF, 9, 4, 0xD0, 0, 0x34]

    private func target(user: String = "demo", password: String = "test-pw", domain: String = "", rule: DatabaseTarget.CertificateRule = .ask) -> DatabaseTarget {
        DatabaseTarget(kind: .sqlServer, host: "sql.test", userName: user, password: password, domain: domain, certificateRule: rule)
    }

    private func engine(_ target: DatabaseTarget? = nil, _ script: @escaping @Sendable (FakeSqlServer, Int) async throws -> Void) -> SqlServerEngine {
        SqlServerEngine(target ?? self.target(), dial: Fake.dial(script))
    }

    private func error(_ body: () async throws -> Void) async -> DatabaseError? {
        do { try await body(); return nil } catch { return error as? DatabaseError }
    }

    /// A server that signs in and answers the first batch with these bytes.
    private func answering(_ bytes: [UInt8], thenClose: Bool = false) async throws -> SqlServerEngine {
        let engine = engine { server, _ in
            try await server.signedIn()
            _ = try await server.receive()
            try await server.send(bytes)
            if !thenClose { _ = try await server.receive() }
        }
        try await engine.connect(host: FakeDatabaseHost(unencrypted: true))
        return engine
    }

    // MARK: encryption

    func testTheLoginGoesOnlyThroughTLS() async throws {
        let seen = SqlServerSeen<[UInt8]>()
        let engine = engine { server, _ in
            seen.add(try await server.welcome(1))
            try await server.send(Fake.acknowledged + Fake.done())
        }
        let host = FakeDatabaseHost(trusts: .trustAndRemember)
        try await engine.connect(host: host)
        XCTAssertEqual(host.certificates.map(\.subject), ["sql.test"])
        XCTAssertEqual(host.certificates.map(\.host), ["sql.test"])
        XCTAssertEqual(host.unencryptedRequests, [])
        XCTAssertTrue(engine.security.isEncrypted)
        XCTAssertEqual(engine.security.certificateCheck, .person)
        XCTAssertEqual(seen.all.count, 1)
    }

    func testARefusedCertificateSendsNothing() async throws {
        let seen = SqlServerSeen<[UInt8]>()
        let engine = engine { server, _ in seen.add(try await server.welcome(3)) }
        let error = await error { try await engine.connect(host: FakeDatabaseHost(trusts: .reject)) }
        XCTAssertEqual(error?.kind, .certificate)
        XCTAssertEqual(seen.all.count, 0)
        XCTAssertFalse(engine.security.isEncrypted)
    }

    func testAnUncheckedCertificateSaysSo() async throws {
        let engine = engine(target(rule: .ignore)) { server, _ in try await server.signedIn(1) }
        let host = FakeDatabaseHost()
        try await engine.connect(host: host)
        XCTAssertEqual(host.certificates, [])
        XCTAssertEqual(engine.security.certificateCheck, .notChecked)
    }

    func testWithoutEncryptionThePersonIsAskedBeforeThePasswordGoes() async throws {
        let seen = SqlServerSeen<[UInt8]>()
        let engine = engine { server, _ in seen.add(try await server.welcome(2)) }
        let host = FakeDatabaseHost(unencrypted: false)
        let error = await error { try await engine.connect(host: host) }
        XCTAssertEqual(error?.kind, .unencrypted)
        XCTAssertEqual(host.unencryptedRequests.map(\.exposure), [.password])
        XCTAssertEqual(seen.all.count, 0)
    }

    func testAnEncryptedServerThatStopsEncryptingIsRefused() async throws {
        let seen = SqlServerSeen<Int>()
        let engine = engine { server, number in
            if number == 0 { return try await server.signedIn(1) }
            _ = try await server.welcome(2)
            seen.add(number)
        }
        let host = FakeDatabaseHost(trusts: .trustOnce, unencrypted: true)
        try await engine.connect(host: host)
        let error = await error { _ = try await engine.databases() }
        XCTAssertEqual(error?.reason, .encryptionGone)
        XCTAssertEqual(host.unencryptedRequests, [])
        XCTAssertEqual(seen.all, [])
    }

    func testAServerThatWouldEncryptOnlyTheLogin() async throws {
        let seen = SqlServerSeen<[UInt8]>()
        let engine = engine { server, _ in seen.add(try await server.welcome(0)) }
        let error = await error { try await engine.connect(host: FakeDatabaseHost(trusts: .trustOnce, unencrypted: true)) }
        XCTAssertEqual(error?.reason, .tlsFailed)
        XCTAssertEqual(seen.all.count, 0)
    }

    /// The first readable byte makes such a server hang up; then the whole connection begins with TLS.
    func testAServerThatHangsUpIsTriedWithTDS8() async throws {
        let seen = SqlServerSeen<UInt8>()
        let engine = engine { server, number in
            let first = try await server.stream.readExactly(8)
            seen.add(first[0])
        }
        let error = await error { try await engine.connect(host: FakeDatabaseHost(trusts: .trustOnce)) }
        XCTAssertEqual(seen.all, [0x12, 0x16], "PRELOGIN, then a TLS handshake record")
        XCTAssertEqual(error?.kind, .network)
        XCTAssertNil(error?.reason)
    }

    func testTDS8() async throws {
        let logins = SqlServerSeen<[UInt8]>()
        let engine = engine { server, number in
            if number == 0 { _ = try await server.stream.readExactly(8); return }
            let secure = try SqlServerTLSStream(base: server.stream, options: SqlServerTLSOptions(serverName: "", identity: Fake.identity()))
            try await secure.handshake(wrapped: false, seconds: 5) { _ in }
            server.stream = secure
            logins.add(try await server.welcome(2)) // the answer about encryption means nothing here
            try await server.send(Fake.acknowledged + Fake.done())
        }
        let host = FakeDatabaseHost(trusts: .trustOnce)
        try await engine.connect(host: host)
        XCTAssertEqual(host.unencryptedRequests, [])
        XCTAssertTrue(engine.security.isEncrypted)
        XCTAssertEqual(logins.all.first.map { Array($0[4..<8]) }, [0, 0, 0, 8])
    }

    // MARK: signing in

    func testLogin7() throws {
        XCTAssertEqual(SqlServerLogin.hidden("ab"), [0xB3, 0xA5, 0x83, 0xA5])
        let login = SqlServerLogin(userName: "sä", password: "pw", server: "host", database: "Größe")
        let message = try login.message()
        func number(_ at: Int, _ count: Int) -> Int { Int(Array(message[at..<(at + count)]).littleEndian) }
        func field(_ index: Int) -> [UInt8] {
            let at = 36 + index * 4
            return Array(message[number(at, 2)..<(number(at, 2) + number(at + 2, 2) * 2)])
        }
        XCTAssertEqual(number(0, 4), message.count)
        XCTAssertEqual(number(4, 4), 0x7400_0004)
        XCTAssertEqual(String(decoding: field(1).utf16Units, as: UTF16.self), "sä")
        XCTAssertEqual(field(2), SqlServerLogin.hidden("pw"))
        XCTAssertEqual(String(decoding: field(4).utf16Units, as: UTF16.self), "host")
        XCTAssertEqual(String(decoding: field(8).utf16Units, as: UTF16.self), "Größe")
        let features = number(number(36 + 5 * 4, 2), 4)
        XCTAssertEqual(Array(message[features...]), [0x0A, 1, 0, 0, 0, 1, 0xFF])
        XCTAssertThrowsError(try SqlServerLogin(password: String(repeating: "x", count: 129)).message())
        XCTAssertThrowsError(try SqlServerLogin(database: String(repeating: "x", count: 129)).message())
    }

    func testRefusedLoginsAndTheirReasons() async throws {
        let cases: [(UInt32, DatabaseError.Kind, DatabaseError.Reason?, Int)] = [
            (18456, .signIn, nil, 3), (18487, .signIn, .passwordExpired, 0), (18488, .signIn, .passwordExpired, 0), (18486, .signIn, .accountLocked, 0),
            (4060, .notFound, nil, 0), (40615, .denied, nil, 0), (17809, .network, .tooManyConnections, 0), (18401, .other, nil, 0),
        ]
        for (number, kind, reason, asked) in cases {
            let engine = engine { server, _ in
                _ = try await server.welcome()
                try await server.send(Fake.message(number, "words of the server", severity: 14) + Fake.done(2))
            }
            let host = FakeDatabaseHost(logins: Array(repeating: Credentials(userName: "demo", password: "wrong"), count: 5), unencrypted: true)
            let error = await error { try await engine.connect(host: host) }
            XCTAssertEqual(error?.kind, kind, "\(number)")
            XCTAssertEqual(error?.reason, reason, "\(number)")
            XCTAssertEqual(error?.serverMessage, "words of the server")
            XCTAssertEqual(error?.code, "\(number)")
            XCTAssertNil(error?.line)
            XCTAssertEqual(host.loginRequests.count, asked, "\(number)")
        }
    }

    func testAWindowsAccountSignsInWithNTLM() async throws {
        for target in [target(user: "alice", domain: "CORP"), target(user: "CORP\\alice")] {
            let logins = SqlServerSeen<[UInt8]>(), proofs = SqlServerSeen<(UInt8, [UInt8])>()
            let engine = engine(target) { server, _ in
                logins.add(try await server.welcome())
                try await server.send(Fake.token(0xED, Self.challenge))
                proofs.add(try await server.receive())
                try await server.send(Fake.acknowledged + Fake.done())
            }
            let host = FakeDatabaseHost(unencrypted: true)
            try await engine.connect(host: host)
            XCTAssertEqual(host.unencryptedRequests.map(\.exposure), [.data], "the password goes only as a proof")
            let login = try XCTUnwrap(logins.all.first), proof = try XCTUnwrap(proofs.all.first)
            XCTAssertEqual(login[25] & 0x80, 0x80, "integrated security")
            XCTAssertTrue(contains(login, Array("NTLMSSP\0".utf8) + [1, 0, 0, 0]))
            XCTAssertFalse(contains(login, SqlServerLogin.hidden("test-pw")))
            XCTAssertFalse(contains(login, utf16("alice")))
            XCTAssertEqual(proof.0, SqlServerPacket.sspi)
            XCTAssertEqual(Array(proof.1.prefix(12)), Array("NTLMSSP\0".utf8) + [3, 0, 0, 0])
            for text in ["CORP", "alice", "MSSQLSvc/sql.test:1433"] { XCTAssertTrue(contains(proof.1, utf16(text)), text) }
        }
    }

    func testAChallengeThatIsNone() async throws {
        let engine = engine(target(domain: "CORP")) { server, _ in
            _ = try await server.welcome()
            try await server.send(Fake.token(0xED, [1, 2, 3]))
            _ = try await server.receive()
        }
        let error = await error { try await engine.connect(host: FakeDatabaseHost(unencrypted: true)) }
        XCTAssertEqual(error?.reason, .signInMethod("NTLM"))
    }

    /// NTLM CHALLENGE: what the client needs, a server challenge, and the names of domain and computer.
    private static let challenge: [UInt8] = {
        var info: [UInt8] = []
        for (id, name) in [(2, "CORP"), (1, "SQL")] {
            info.put16(id)
            info.put16(name.utf16.count * 2)
            info.putText(name)
        }
        info += [0, 0, 0, 0]
        var out = Array("NTLMSSP\0".utf8) + [2, 0, 0, 0]
        out.put16(0); out.put16(0); out.put32(56)
        out.put32(0xE28A_8235)
        out += [1, 2, 3, 4, 5, 6, 7, 8] + [0, 0, 0, 0, 0, 0, 0, 0]
        out.put16(info.count); out.put16(info.count); out.put32(56)
        out += [10, 0, 0, 0, 0, 0, 0, 15]
        return out + info
    }()

    private func utf16(_ text: String) -> [UInt8] { var out: [UInt8] = []; out.putText(text); return out }
    private func contains(_ bytes: [UInt8], _ part: [UInt8]) -> Bool { Data(bytes).range(of: Data(part)) != nil }

    func testARouteLeadsToAnotherServer() async throws {
        let places = SqlServerSeen<String>()
        var body: [UInt8] = [20]
        body.put16(5 + 2 * 9)
        body.append(0)
        body.put16(11_000)
        body += Fake.text("other.srv", wide: true) + [0, 0]
        let route = Fake.token(0xE3, body)
        let fake = Fake.dial { server, number in
            _ = try await server.welcome()
            try await server.send(Fake.acknowledged + (number == 0 ? route : []) + Fake.done())
        }
        let engine = SqlServerEngine(target()) { host, port in places.add("\(host):\(port)"); return try await fake(host, port) }
        try await engine.connect(host: FakeDatabaseHost(unencrypted: true))
        XCTAssertEqual(places.all, ["sql.test:1433", "other.srv:11000"])

        let circle = self.engine { server, _ in
            _ = try await server.welcome()
            try await server.send(Fake.acknowledged + route + Fake.done())
        }
        let error = await error { try await circle.connect(host: FakeDatabaseHost(unencrypted: true)) }
        XCTAssertEqual(error?.kind, .network)
    }

    func testSomethingElseAnswers() async throws {
        for bytes in [Array("SSH-2.0-OpenSSH_9.9\r\n".utf8), Array("HTTP/1.1 400 Bad Request\r\n\r\n".utf8), [0x04, 1, 0, 7, 0, 0, 0, 0, 0], [4, 1, 0, 9, 0, 0, 1, 0, 0xFF],
                      [4, 1, 0, 13, 0, 0, 1, 0, 1, 0, 200, 0, 1]] as [[UInt8]] {
            let engine = engine { server, _ in
                try await server.stream.write(bytes)
                _ = try await server.stream.readExactly(100_000)
            }
            let error = await error { try await engine.connect(host: FakeDatabaseHost(unencrypted: true)) }
            XCTAssertEqual(error?.reason, .notThisServer, "\(bytes)")
        }
    }

    // MARK: named instances

    func testNamedInstances() async throws {
        XCTAssertTrue(SqlServerBrowser.split("pc\\SQLEXPRESS") == ("pc", "SQLEXPRESS"))
        XCTAssertTrue(SqlServerBrowser.split("pc\\mssqlserver") == ("pc", ""))
        XCTAssertTrue(SqlServerBrowser.split("10.0.0.1") == ("10.0.0.1", ""))
        func answer(_ text: String) -> [UInt8] { [5, UInt8(text.utf8.count & 255), UInt8(text.utf8.count >> 8)] + Array(text.utf8) }
        XCTAssertEqual(SqlServerBrowser.port(answer("ServerName;PC;InstanceName;SQLEXPRESS;IsClustered;No;Version;16.0.1000.6;tcp;49712;;")), 49712)
        for bad in [[], [5, 0, 0], answer("ServerName;PC;np;\\\\PC\\pipe;;"), answer("tcp;0;;"), answer("tcp;99999;;"), answer("tcp"), answer("a;b;tcp;;;")] {
            XCTAssertNil(SqlServerBrowser.port(bad))
        }

        let listener = try NWListener(using: .udp)
        let up = expectation(description: "listens")
        listener.stateUpdateHandler = { if case .ready = $0 { up.fulfill() } }
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receiveMessage { data, _, _, _ in
                guard data == Data([4] + Array("SQLEXPRESS".utf8) + [0]) else { return }
                connection.send(content: Data(answer("ServerName;PC;InstanceName;SQLEXPRESS;tcp;49712;;")), completion: .contentProcessed { _ in })
            }
        }
        listener.start(queue: .global())
        await fulfillment(of: [up], timeout: 5)
        defer { listener.cancel() }
        let udp = try XCTUnwrap(listener.port?.rawValue)
        let port = try await SqlServerBrowser.find(host: "127.0.0.1", instance: "SQLEXPRESS", udpPort: udp)
        XCTAssertEqual(port, 49712)
        let nobody = await error { _ = try await SqlServerBrowser.find(host: "127.0.0.1", instance: "OTHER", udpPort: udp) }
        XCTAssertEqual(nobody?.kind, .network)
    }

    // MARK: answers

    func testTokensAcrossPacketsAndNullBitmaps() async throws {
        var bytes = Fake.columns([("a", Self.int), ("b", Self.nvarcharMax)])
        bytes += [0xD1, 4, 7, 0, 0, 0] + [0xFE, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 2, 0, 0, 0, 0x48, 0, 2, 0, 0, 0, 0x69, 0, 0, 0, 0, 0]
        bytes += [0xD2, 0b10, 4, 0xFF, 0xFF, 0xFF, 0xFF]
        bytes += Fake.done(0x11, command: 0xC1, rows: 2)
        bytes += Fake.message(0, "printed", severity: 0, error: false) + Fake.message(5701, "Changed database context", severity: 10, error: false)
        bytes += Fake.done(0x10, command: 0xC5, rows: 3)
        let sent = bytes
        let engine = engine { server, _ in
            try await server.signedIn()
            _ = try await server.receive()
            try await server.send(sent, size: 9) // one byte a packet
        }
        try await engine.connect(host: FakeDatabaseHost(unencrypted: true))
        let batch = try await engine.query("x", database: "", id: "1")
        XCTAssertEqual(batch.results.map(\.columns), [["a", "b"]])
        XCTAssertEqual(batch.results.first?.rows, [["7", "Hi"], ["-1", nil]])
        XCTAssertEqual(batch.affected, 3)
        XCTAssertEqual(batch.messages, [DbMessage("printed")])
    }

    func testErrorsKeepCodeAndLine() async throws {
        let one = try await answering(Fake.message(3621, "The statement has been terminated.", severity: 0) + Fake.message(2627, "Violation", line: 4) + Fake.done(2))
        let error = await error { _ = try await one.query("x", database: "", id: "1") }
        XCTAssertEqual(error?.kind, .statement)
        XCTAssertEqual(error?.code, "2627")
        XCTAssertEqual(error?.line, 4)
        XCTAssertEqual(error?.serverMessage, "The statement has been terminated.\nViolation")
        XCTAssertFalse("\(error!)".contains("Violation"))
        let inside = try await answering(Fake.message(50000, "own", procedure: "p", line: 9) + Fake.done(2))
        let second = await self.error { _ = try await inside.query("x", database: "", id: "1") }
        XCTAssertNil(second?.line, "a line of the procedure, not of what was typed")
        // The server says why and hangs up in the middle of the message.
        let fatal = engine { server, _ in
            try await server.signedIn()
            _ = try await server.receive()
            let bytes = Fake.message(596, "killed", severity: 21)
            try await server.stream.write([4, 0, 0, UInt8(bytes.count + 8), 0, 0, 1, 0] + bytes)
        }
        try await fatal.connect(host: FakeDatabaseHost(unencrypted: true))
        let third = await self.error { _ = try await fatal.query("x", database: "", id: "1") }
        XCTAssertEqual(third?.kind, .network)
        XCTAssertEqual(third?.code, "596")
    }

    /// An error T-SQL goes on behind, then the network is gone: nobody knows whether the rest was done, and that has to be said.
    func testALostConnectionBehindAnErrorIsALostConnection() async throws {
        for fatal in [false, true] {
            let engine = engine { server, _ in
                try await server.signedIn()
                _ = try await server.receive()
                let bytes = Fake.message(2627, "Violation", severity: 14, line: 4) + (fatal ? Fake.message(596, "killed", severity: 21) : [])
                try await server.stream.write([4, 0, UInt8((bytes.count + 8) >> 8), UInt8((bytes.count + 8) & 255), 0, 0, 1, 0] + bytes)
            }
            try await engine.connect(host: FakeDatabaseHost(unencrypted: true))
            let error = await error { _ = try await engine.query("x", database: "", id: "1") }
            XCTAssertEqual(error?.kind, .network)
            XCTAssertEqual(error?.code, fatal ? "596" : "2627")
            XCTAssertEqual(error?.serverMessage, fatal ? "Violation\nkilled" : "Violation")
            if !fatal { XCTAssertNil(error?.line) }
            XCTAssertFalse("\(error!)".contains("Violation"))
        }
        // The fatal one is kept behind any number of others.
        var response = SqlServerResponse()
        let (ours, theirs) = SqlServerPipe.pair()
        let many = (0..<30).flatMap { Fake.message(UInt32(60_000 + $0), "e") }
        try await SqlServerPacket.send(SqlServerPacket.response, many + Fake.message(596, "killed", severity: 21), size: 4096, to: theirs)
        try await response.read(SqlServerReader(ours))
        XCTAssertEqual(response.errors.count, 10)
        XCTAssertEqual(response.error(login: false)?.code, "596")
    }

    func testBrokenAnswersThrowAndNeverCrash() async throws {
        let columns = Fake.columns([("a", Self.int)])
        var many: [UInt8] = [0x81]
        many.put16(5000)
        let broken: [[UInt8]] = [
            [0x00], [0xD1, 1], many, columns + [0xD1, 5, 0, 0, 0, 0, 0], [0x81, 1, 0, 0, 0, 0, 0, 0, 0, 0xEE], [0xE3, 0, 0], [0xE3, 3, 0, 4, 9, 0],
            [0xE3, 9, 0, 20, 7, 0, 0, 1, 0, 9, 0, 0], [0xAD, 2, 0, 1, 1], [0xAA, 4, 0, 1, 0, 0, 0], columns + [0xD1, 4, 1], [0xFD, 0],
            Fake.columns([("d", [0x28])]) + [0xD1, 3, 0xFF, 0xFF, 0xFF], Fake.columns([("d", [0x6A, 17, 38, 39])]),
            Fake.columns([("t", [0x29, 0])]) + [0xD1, 3, 0xFF, 0xFF, 0xFF], Fake.columns([("t", [0x29, 9])]),
            Fake.columns([("g", [0x24, 16])]) + [0xD1, 3, 1, 2, 3], Fake.columns([("v", [0x62, 0, 0, 0, 0])]) + [0xD1, 0xFF, 0xFF, 0xFF, 0x7F],
            Fake.columns([("v", [0x62, 0, 0, 0, 0])]) + [0xD1, 2, 0, 0, 0, 0x38, 9],
            Fake.columns([("i", [0x22, 0, 0, 0, 0, 0])]) + [0xD1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF],
        ]
        for bytes in broken {
            let engine = try await answering(bytes)
            let error = await error { _ = try await engine.query("x", database: "", id: "1") }
            XCTAssertNotNil(error, "\(bytes)")
            XCTAssertNil(error?.serverMessage)
        }
    }

    /// Every byte of a good answer changed once: an error or other values, but no crash and no hanging.
    func testChangedBytesDoNotCrash() async throws {
        var good = Fake.columns([("a", Self.int), ("b", Self.nvarcharMax), ("c", [0x6A, 17, 10, 2]), ("d", [0x2B, 7]), ("v", [0x62, 0, 0, 0, 0])])
        good += [0xD1, 4, 7, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0x48, 0, 0, 0, 0, 0, 5, 1, 1, 2, 3, 4]
        good += [10, 1, 2, 3, 4, 5, 6, 7, 8, 60, 0, 8, 0, 0, 0, 0x6A, 2, 5, 2, 1, 1, 1, 0]
        good += Fake.message(1, "w", error: false) + Fake.done()
        func parse(_ bytes: [UInt8]) async throws {
            let (ours, theirs) = SqlServerPipe.pair()
            try await SqlServerPacket.send(SqlServerPacket.response, bytes, size: 4096, to: theirs)
            theirs.close()
            var response = SqlServerResponse()
            try await response.read(SqlServerReader(ours))
        }
        try await parse(good)
        for index in good.indices {
            for value in [0, 1, 0x7F, 0x80, 0xFF, good[index] ^ 1] as [UInt8] {
                var bad = good
                bad[index] = value
                try? await parse(bad)
            }
            try? await parse(Array(good[..<index]))
        }
    }

    // MARK: stopping

    func testAStopWaitsForTheServersWord() async throws {
        let running = expectation(description: "the batch is there"), seen = SqlServerSeen<UInt8>()
        let engine = engine { server, _ in
            try await server.signedIn()
            seen.add(try await server.receive().type)
            running.fulfill()
            seen.add(try await server.receive().type)
            // The statement had ended in the same moment; the stop's answer is a message of its own.
            try await server.send(Fake.done())
            try await server.send(Fake.done(0x20))
        }
        try await engine.connect(host: FakeDatabaseHost(unencrypted: true))
        let query = Task { try await engine.query("WAITFOR", database: "", id: "7") }
        await fulfillment(of: [running], timeout: 5)
        engine.cancel(id: "7")
        let error = await error { _ = try await query.value }
        XCTAssertEqual(error?.kind, .cancelled)
        XCTAssertEqual(error?.reason, .stopUnconfirmed, "it had been carried out before the stop came")
        XCTAssertEqual(seen.all, [SqlServerPacket.batch, SqlServerPacket.attention])
    }

    /// The server had said an error when the connection went; the stop has to end all the same, not read on forever.
    func testAStopOnALostConnectionBehindAnErrorEnds() async throws {
        let running = expectation(description: "the batch is there"), ended = expectation(description: "the query ended")
        let engine = engine { server, _ in
            try await server.signedIn()
            _ = try await server.receive()
            let bytes = Fake.message(50000, "x", line: 1)
            try await server.stream.write([4, 0, 0, UInt8(bytes.count + 8), 0, 0, 1, 0] + bytes)
            running.fulfill()
            _ = try await server.receive() // the stop – and then the connection is gone
        }
        try await engine.connect(host: FakeDatabaseHost(unencrypted: true))
        let result = SqlServerSeen<DatabaseError?>()
        Task {
            result.add(await self.error { _ = try await engine.query("x", database: "", id: "7") })
            ended.fulfill()
        }
        await fulfillment(of: [running], timeout: 5)
        engine.cancel(id: "7")
        await fulfillment(of: [ended], timeout: 5)
        XCTAssertEqual(result.all.first??.kind, .cancelled)
        XCTAssertEqual(result.all.first??.reason, .stopUnconfirmed, "the server had the batch and never said that it stopped it")
    }

    /// Stopped while the batch still goes out: its last packet must not follow, or the server runs it.
    func testAStopWhileTheBatchGoesOutKeepsItFromRunning() async throws {
        let seen = SqlServerSeen<[UInt8]>(), over = expectation(description: "the connection is closed")
        let dial = Fake.dial { server, number in
            try await server.signedIn()
            if number == 0 { return }
            defer { over.fulfill() }
            while true {
                let header = try await server.stream.readExactly(8)
                _ = try await server.stream.readExactly(Int(header[2]) << 8 + Int(header[3]) - 8)
                seen.add(header)
            }
        }
        let engine = SqlServerEngine(target()) { SqlServerSlowStream(base: try await dial($0, $1), milliseconds: 20) }
        try await engine.connect(host: FakeDatabaseHost(unencrypted: true))
        let query = Task { try await engine.query("DELETE t --" + String(repeating: "x", count: 120_000), database: "", id: "7") }
        while seen.all.count < 3 { try await Task.sleep(nanoseconds: 1_000_000) }
        engine.cancel(id: "7")
        let error = await error { _ = try await query.value }
        XCTAssertEqual(error?.kind, .cancelled)
        XCTAssertNil(error?.reason, "half a batch never runs: that stop is certain")
        await fulfillment(of: [over], timeout: 5)
        XCTAssertFalse(seen.all.contains { $0[1] & SqlServerPacket.endOfMessage != 0 }, "the batch was completed")
        XCTAssertLessThan(seen.all.count, 10)
    }

    func testAStopBeforeTheBatchLeavesTheConnectionAlone() async throws {
        let stop = SqlServerSeen<SqlServerConnection>()
        let session = DatabaseSession(target())
        let dial = Fake.dial { server, _ in
            try await server.signedIn()
            while true {
                _ = try await server.receive()
                try await server.send(Fake.done())
            }
        }
        try await session.connect(host: FakeDatabaseHost(unencrypted: true)) {
            stop.add(try await SqlServerConnection.open(session, login: Credentials(userName: "a", password: "b"), host: "h", port: 1, database: "", dial: dial))
        }
        let connection = stop.all[0]
        defer { connection.close() }
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            _ = try await connection.run("x")
        }
        task.cancel()
        let result = await task.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
        _ = try await connection.run("y")
    }

    func testAnswerThatBreaksOff() async throws {
        let engine = try await answering(Fake.columns([("a", Self.int)]) + [0xD1, 4, 0], thenClose: true)
        let error = await error { _ = try await engine.query("x", database: "", id: "1") }
        XCTAssertNotNil(error)
        let gone = self.engine { server, _ in
            try await server.signedIn()
            _ = try await server.receive()
        }
        try await gone.connect(host: FakeDatabaseHost(unencrypted: true))
        let second = await self.error { _ = try await gone.query("x", database: "", id: "1") }
        XCTAssertEqual(second?.kind, .network)
        let nothing = await self.error { _ = try await gone.query(" \n", database: "", id: "1") }
        XCTAssertEqual(nothing?.reason, .noStatement)
    }
}
