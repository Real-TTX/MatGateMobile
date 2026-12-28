import MatRemoteCore
import XCTest
@testable import MatDatabase

/// Against MariaDB 11.8 itself: 14842 with TLS, 14843 without (docs/MATGATE.md › 17). Its `caching_sha2_password` is MySQL's way to sign in.
final class LiveMySQLTests: XCTestCase {
    private func engine(_ port: Int = LiveDatabase.mysqlTLS, user: String = "demo", password: String? = nil, database: String = "demo") async throws -> DatabaseEngine {
        try await LiveDatabase.engine(.mysql, port: port, user: user, password: password, database: database)
    }

    private func root() async throws -> DatabaseEngine { try await engine(user: "root", password: "my-root-test-pw") }

    // MARK: signing in

    func testTheCertificateIsAskedAboutOnce() async throws {
        let engine = DatabaseEngines.make(try LiveDatabase.target(.mysql, port: LiveDatabase.mysqlTLS, rule: .ask))
        let host = FakeDatabaseHost(trusts: .trustOnce)
        try await engine.connect(host: host)
        XCTAssertEqual(engine.security.isEncrypted, true)
        XCTAssertEqual(engine.security.certificateCheck, .person)
        let batch = try await engine.query("SHOW STATUS LIKE 'Ssl_cipher'", database: "", id: "a")
        XCTAssertNotEqual(batch.results[0].rows[0][1], "")
        XCTAssertEqual(host.certificates.count, 1)

        let no = FakeDatabaseHost(trusts: .reject)
        let refused = DatabaseEngines.make(try LiveDatabase.target(.mysql, port: LiveDatabase.mysqlTLS, rule: .ask))
        let error = await databaseError { try await refused.connect(host: no) }
        XCTAssertEqual(error?.kind, .certificate)
        XCTAssertEqual(no.loginRequests, [])
    }

    /// The server hangs up after ten seconds (`connect_timeout`); the person may look longer.
    func testALongLookAtTheCertificate() async throws {
        for (answer, kind) in [(TrustDecision.trustOnce, nil), (.reject, .certificate)] as [(TrustDecision, DatabaseError.Kind?)] {
            let engine = DatabaseEngines.make(try LiveDatabase.target(.mysql, port: LiveDatabase.mysqlTLS, rule: .ask))
            let host = SlowHost(seconds: 13, answer: answer)
            var failure: Error?
            do { try await engine.connect(host: host) } catch { failure = error }
            XCTAssertEqual((failure as? DatabaseError)?.kind, kind, "\(String(describing: failure))")
            XCTAssertEqual(host.questions, 1)
        }
    }

    func testAnUncheckedCertificateSaysSo() async throws {
        let engine = try await engine()
        XCTAssertEqual(engine.security.certificateCheck, .notChecked)
    }

    func testWithoutTLSThePersonDecides() async throws {
        let engine = DatabaseEngines.make(try LiveDatabase.target(.mysql, port: LiveDatabase.mysqlPlain))
        let no = FakeDatabaseHost(unencrypted: false)
        let error = await databaseError { try await engine.connect(host: no) }
        XCTAssertEqual(error?.kind, .unencrypted)
        let yes = FakeDatabaseHost(unencrypted: true)
        try await engine.connect(host: yes)
        _ = try await engine.databases()
        XCTAssertEqual(yes.unencryptedRequests.map(\.exposure), [.data], "the native way shows no password")
        XCTAssertEqual(engine.security, DatabaseSecurity())
    }

    /// One after the other, as the server remembers a password it saw once.
    func testCachingSha2() async throws {
        let admin = try await root()
        for port in [LiveDatabase.mysqlTLS, LiveDatabase.mysqlPlain] {
            let isPlain = port == LiveDatabase.mysqlPlain
            let other = isPlain ? try await engine(port, user: "root", password: "my-root-test-pw") : admin
            _ = try await other.query("FLUSH PRIVILEGES", database: "", id: "flush")
            let engine = DatabaseEngines.make(try LiveDatabase.target(.mysql, port: port, user: "sha2_user", password: "sha2-test-pw", rule: .ignore))
            let host = FakeDatabaseHost(unencrypted: true)
            try await engine.connect(host: host)
            let batch = try await engine.query("SELECT CURRENT_USER()", database: "", id: "a")
            XCTAssertEqual(batch.results[0].rows, [["sha2_user@%"]])
            XCTAssertEqual(host.unencryptedRequests.map(\.exposure), isPlain ? [.data, .password] : [])

            let wrong = DatabaseEngines.make(try LiveDatabase.target(.mysql, port: port, user: "sha2_user", password: "wrong", rule: .ignore))
            let again = FakeDatabaseHost(logins: [Credentials(userName: "sha2_user", password: "sha2-test-pw")], unencrypted: true)
            try await wrong.connect(host: again)
            XCTAssertEqual(again.loginRequests.map(\.failed), [true])
        }
    }

    func testTheReadablePasswordCanBeRefused() async throws {
        let other = try await engine(LiveDatabase.mysqlPlain, user: "root", password: "my-root-test-pw")
        _ = try await other.query("FLUSH PRIVILEGES", database: "", id: "flush")
        let engine = DatabaseEngines.make(try LiveDatabase.target(.mysql, port: LiveDatabase.mysqlPlain, user: "sha2_user", password: "sha2-test-pw"))
        let host = OnlyData()
        let error = await databaseError { try await engine.connect(host: host) }
        XCTAssertEqual(error?.kind, .unencrypted)
    }

    func testAWrongPasswordIsAskedForAgain() async throws {
        let engine = DatabaseEngines.make(try LiveDatabase.target(.mysql, port: LiveDatabase.mysqlTLS, password: "wrong"))
        let host = FakeDatabaseHost(logins: [Credentials(userName: "demo", password: "also wrong"), Credentials(userName: "demo", password: "my-test-pw")])
        try await engine.connect(host: host)
        XCTAssertEqual(host.loginRequests.count, 2)
    }

    func testWhatNoPasswordHelpsAgainst() async throws {
        func refused(user: String, password: String, database: String = "") async throws -> DatabaseError? {
            let engine = DatabaseEngines.make(try LiveDatabase.target(.mysql, port: LiveDatabase.mysqlTLS, user: user, password: password, database: database))
            let host = FakeDatabaseHost()
            let error = await databaseError { try await engine.connect(host: host) }
            XCTAssertEqual(host.loginRequests, [])
            return error
        }
        let locked = try await refused(user: "locked", password: "locked-test-pw")
        XCTAssertEqual(locked?.reason, .accountLocked)
        let expired = try await refused(user: "expired", password: "expired-test-pw")
        XCTAssertEqual(expired?.reason, .passwordExpired)
        let none = try await refused(user: "root", password: "my-root-test-pw", database: "none")
        XCTAssertEqual(none?.kind, .notFound)
        let denied = try await refused(user: "demo", password: "my-test-pw", database: "mysql")
        XCTAssertEqual(denied?.kind, .denied)
        let postgres = DatabaseEngines.make(try LiveDatabase.target(.mysql, port: LiveDatabase.postgresTLS))
        let silent = await databaseError { try await postgres.connect(host: FakeDatabaseHost()) }
        XCTAssertEqual(silent?.kind, .timeout, "PostgreSQL waits for the client to begin")
    }

    func testAnEmptyPasswordIsAnAnswer() async throws {
        let engine = DatabaseEngines.make(try LiveDatabase.target(.mysql, port: LiveDatabase.mysqlTLS, user: "plainless", password: "", database: ""))
        let host = FakeDatabaseHost(logins: [Credentials(userName: "plainless", password: "")])
        try await engine.connect(host: host)
        XCTAssertEqual(host.loginRequests.map(\.need), [[.password]])
    }

    // MARK: the catalogue and pages

    func testDatabasesObjectsAndPages() async throws {
        let engine = try await engine()
        _ = try await engine.query("""
            DROP TABLE IF EXISTS `Größen; --`; CREATE TABLE `Größen; --` (`Id` int PRIMARY KEY, `na``me` varchar(20));
            INSERT INTO `Größen; --` SELECT seq, CONCAT('n', seq) FROM seq_1_to_250; CREATE OR REPLACE VIEW a_view AS SELECT 1 AS one
            """, database: "", id: "setup")
        let databases = try await engine.databases()
        XCTAssertEqual(databases, DbDatabases(names: ["demo", "information_schema"], current: "demo"))
        let objects = try await engine.objects(database: "")
        let table = DbObject(schema: "demo", name: "Größen; --", kind: .table)
        XCTAssertTrue(objects.contains(table))
        XCTAssertTrue(objects.contains(DbObject(schema: "demo", name: "a_view", kind: .view)))
        let elsewhere = try await engine.objects(database: "information_schema")
        XCTAssertTrue(elsewhere.contains { $0.name == "TABLES" && $0.kind == .view })

        let first = try await engine.rows(of: table, database: "", order: DbOrder(column: "Id"), offset: 0, limit: 100)
        XCTAssertEqual(first.columns, ["Id", "na`me"])
        XCTAssertEqual(first.rows.count, 100)
        XCTAssertEqual(first.rows.first, ["1", "n1"])
        XCTAssertEqual(first.total, 250)
        let last = try await engine.rows(of: table, database: "", order: DbOrder(column: "Id", descending: true), offset: 200, limit: 100)
        XCTAssertEqual(last.rows.map { $0[0] }, (1...50).reversed().map { "\($0)" })
        let beyond = try await engine.rows(of: table, database: "", order: DbOrder(column: "x` DESC; --"), offset: 999, limit: 100)
        XCTAssertEqual(beyond.columns, ["Id", "na`me"])
        XCTAssertEqual(beyond.rows, [])
        let gone = await databaseError { _ = try await engine.rows(of: DbObject(schema: "demo", name: "gone", kind: .table), database: "", order: nil, offset: 0, limit: 10) }
        XCTAssertEqual(gone?.kind, .notFound)
        let denied = await databaseError { _ = try await engine.rows(of: DbObject(schema: "mysql", name: "global_priv", kind: .table), database: "", order: nil, offset: 0, limit: 10) }
        XCTAssertEqual(denied?.kind, .denied)
    }

    /// Equal values in the column chosen: every row comes once, also without a key and with columns nothing can be told apart by quickly.
    func testThePagesOfAColumnWithEqualValues() async throws {
        let engine = try await engine()
        var wide = "", names = ""
        for number in 1...20 { wide += ", w\(number) varchar(255) DEFAULT 'x'"; names += ", w\(number)" }
        _ = try await engine.query("""
            DROP TABLE IF EXISTS ties_keyed, ties_bare, ties_wide; DROP VIEW IF EXISTS ties_seen;
            CREATE TABLE ties_keyed (id int, ort varchar(20), part int, PRIMARY KEY (part, id));
            INSERT INTO ties_keyed SELECT seq, ELT(1 + seq % 3, 'Kiel', 'Ulm', 'Jena'), seq % 2 FROM seq_1_to_5000;
            CREATE TABLE ties_bare (id int, ort varchar(20), form geometry, data blob, more json) AS SELECT id, ort, POINT(id, 1) AS form, NULL AS data, '{}' AS more FROM ties_keyed;
            CREATE TABLE ties_wide (id int, ort varchar(20)\(wide)) CHARACTER SET utf8mb4 AS SELECT id, ort FROM ties_keyed;
            CREATE VIEW ties_seen AS SELECT * FROM ties_bare
            """, database: "", id: "setup")
        for name in ["ties_keyed", "ties_bare", "ties_wide", "ties_seen"] {
            for descending in [false, true] {
                let rows = try await engine.pages(of: name, schema: "demo", kind: name == "ties_seen" ? .view : .table, order: DbOrder(column: "ort", descending: descending), limit: 1000)
                let columns = try await engine.rows(of: DbObject(schema: "demo", name: name, kind: .table), database: "", order: nil, offset: 0, limit: 1).columns
                let id = try XCTUnwrap(columns.firstIndex(of: "id")), ort = try XCTUnwrap(columns.firstIndex(of: "ort"))
                XCTAssertEqual(rows.count, 5000, name)
                XCTAssertEqual(Set(rows.map { $0[id] }).count, 5000, name)
                XCTAssertEqual(rows.first?[ort], descending ? "Ulm" : "Jena", name)
            }
        }
        _ = try await engine.query("DROP VIEW ties_seen; DROP TABLE ties_keyed, ties_bare, ties_wide", database: "", id: "away")
    }

    // MARK: values

    func testEveryTypeReadsAsTheServerPrintsIt() async throws {
        let engine = try await engine()
        // column type, literal, what is shown when that is not the server's own text (nil: CAST(… AS CHAR) says it).
        let binary64 = "0x" + String(repeating: "AB", count: 64)
        let types: [(String, String, String?)] = [
            ("tinyint", "-128", nil), ("tinyint unsigned", "255", nil), ("smallint", "-32768", nil), ("mediumint unsigned", "16777215", nil), ("int", "-2147483648", nil),
            ("bigint", "-9223372036854775808", nil), ("bigint unsigned", "18446744073709551615", nil), ("int(5) zerofill", "42", nil),
            ("decimal(30,10)", "-12345678901234567890.1234567890", nil), ("decimal(5,2)", "1.5", nil), ("year", "2026", nil),
            ("char(5)", "'ab'", nil), ("varchar(100)", "'Grüße 🎉 \u{65e5}\u{672c}'", nil), ("text", "''", nil), ("longtext", "'x'", nil), ("enum('a','ü')", "'ü'", nil),
            ("set('a','b','c')", "'a,c'", nil), ("json", "'{\"a\": [1, null, \"ü\"]}'", nil), ("uuid", "'a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11'", nil),
            ("inet6", "'2001:db8::1'", nil), ("date", "'2026-12-27'", nil), ("time", "'10:30:00'", nil),
            ("varchar(50) character set latin1", "'Übergröße'", nil), ("datetime(6)", "'2026-12-27 10:30:00.123456'", nil),
            ("tinyint(1)", "1", "true"), ("boolean", "0", "false"), ("tinyint(1)", "7", "7"), ("bit(1)", "b'1'", "1"), ("bit(64)", "0xFFFFFFFFFFFFFFFE", "18446744073709551614"),
            ("float", "0.1", "0.1"), ("double", "1e300", "1E+300"), ("double", "-1.5e-7", "-1.5E-07"), ("double", "0.1", "0.1"),
            ("datetime", "'2026-12-27 00:00:00'", "2026-12-27"), ("datetime(3)", "'2026-12-27 10:30:00.500'", "2026-12-27 10:30:00.5"),
            ("timestamp", "'2026-12-27 10:30:00'", "2026-12-27 10:30:00"), ("time", "'-838:59:59'", "-34.22:59:59"), ("time(2)", "'10:30:00.5'", "10:30:00.5000000"),
            ("binary(4)", "0x00FF5C", "0x00FF5C00"), ("varbinary(100)", "''", "0x"), ("blob", "REPEAT(0xAB, 65)", binary64 + "…"), ("longblob", "REPEAT(0xAB, 64)", binary64),
            ("longblob", "REPEAT(0xAB, 20000000)", binary64 + "…"), ("longtext", "REPEAT('ü', 5000)", String(repeating: "ü", count: 4000) + "…"),
            ("point", "POINT(1, 2)", "0x000000000101000000000000000000F03F0000000000000040"), ("int", "NULL", nil), ("text", "NULL", nil),
        ]
        let admin = try await root()
        _ = try await admin.query("SET GLOBAL max_allowed_packet = 67108864", database: "", id: "x")
        let columns = types.enumerated().map { "c\($0) \($1.0)" + ($1.0 == "timestamp" ? " NULL" : "") }.joined(separator: ", ")
        let casts = types.indices.map { types[$0].2 == nil ? "CAST(c\($0) AS CHAR)" : "''" }.joined(separator: ", ")
        let batch = try await engine.query("""
            DROP TABLE IF EXISTS typed; CREATE TABLE typed(\(columns)); INSERT INTO typed VALUES (\(types.map(\.1).joined(separator: ", ")));
            SELECT * FROM typed; SELECT \(casts) FROM typed; DROP TABLE typed
            """, database: "", id: "a")
        for (index, type) in types.enumerated() {
            XCTAssertEqual(batch.results[0].rows[0][index], type.2 ?? batch.results[1].rows[0][index], type.0)
        }
        let zero = try await engine.query("SET sql_mode = ''; CREATE TEMPORARY TABLE z(a datetime, b date); INSERT INTO z VALUES ('0000-00-00', '2026-00-00'); SELECT * FROM z", database: "", id: "b")
        XCTAssertEqual(zero.results[0].rows, [["0000-00-00", "2026-00-00"]])
    }

    // MARK: statements

    func testSeveralResultsChangesAndMessages() async throws {
        let engine = try await engine()
        let batch = try await engine.query("""
            CREATE TEMPORARY TABLE t(a int); INSERT INTO t VALUES (1), (2), (3); SELECT * FROM t; UPDATE t SET a = 0 WHERE a > 1;
            SELECT 'x' AS b, NULL AS c; SELECT 1 FROM t WHERE false; SELECT CAST('12abc' AS int) AS n
            """, database: "", id: "a")
        XCTAssertEqual(batch.results.map(\.columns), [["a"], ["b", "c"], ["1"], ["n"]])
        XCTAssertEqual(batch.results.map(\.rows), [[["1"], ["2"], ["3"]], [["x", nil]], [], [["12"]]])
        XCTAssertEqual(batch.affected, 5)
        XCTAssertEqual(batch.messages, [DbMessage("Truncated incorrect INTEGER value: '12abc'", kind: .warning)])
        _ = try await engine.query("CREATE OR REPLACE PROCEDURE two() BEGIN SELECT 1 AS a; SELECT 2 AS b; END", database: "", id: "b")
        let called = try await engine.query("CALL two(); SELECT 3 AS c", database: "", id: "c")
        XCTAssertEqual(called.results.map(\.columns), [["a"], ["b"], ["c"]])
        let many = try await engine.query(Array(repeating: "SELECT 1", count: 25).joined(separator: ";"), database: "", id: "d")
        XCTAssertEqual(many.results.count, 20)
        XCTAssertTrue(many.truncated)
        let modes = try await engine.query("SELECT @@sql_mode, @@character_set_results, @@collation_connection = @@collation_server", database: "", id: "e")
        XCTAssertEqual(modes.results[0].rows[0][1], "utf8mb4")
    }

    func testErrorsSayWhereAndWhy() async throws {
        let engine = try await engine()
        let one = await databaseError { _ = try await engine.query("\r\n \nSELECT 1,\n nope nope nope FROM x", database: "", id: "a") }
        XCTAssertEqual(one?.code, "1064")
        XCTAssertEqual(one?.line, 4)
        XCTAssertTrue(one?.serverMessage?.hasPrefix("You have an error in your SQL syntax") ?? false)
        let later = await databaseError { _ = try await engine.query("SELECT 1;\nSELECT 2;\nSELEC 3", database: "", id: "b") }
        XCTAssertEqual(later?.code, "1064")
        XCTAssertNil(later?.line, "the server counts from the third statement on")
        let column = await databaseError { _ = try await engine.query("SELECT nope", database: "", id: "c") }
        XCTAssertEqual(column, DatabaseError(.statement, "The server refused the statement.", serverMessage: "Unknown column 'nope' in 'SELECT'", code: "1054"))
        let inside = await databaseError { _ = try await engine.query("SELECT (SELECT seq FROM seq_1_to_3)", database: "", id: "d") }
        XCTAssertEqual(inside?.code, "1242")
        let file = await databaseError { _ = try await engine.query("CREATE TEMPORARY TABLE f(a text); LOAD DATA LOCAL INFILE '/etc/passwd' INTO TABLE f", database: "", id: "e") }
        XCTAssertNotNil(file?.code, "the server knows that this client gives no files")
        let comment = try await engine.query("-- nothing", database: "", id: "f")
        XCTAssertEqual(comment.results, [])
    }

    func testManyRowsTakeNoMemory() async throws {
        for port in [LiveDatabase.mysqlTLS, LiveDatabase.mysqlPlain] {
            let engine = try await engine(port)
            let growth = try await LiveDatabase.growth {
                let batch = try await engine.query("SELECT seq, REPEAT('x', 1000) FROM seq_1_to_100000; SELECT 'after'", database: "", id: "a")
                XCTAssertEqual(batch.results[0].rows.count, 1000)
                XCTAssertTrue(batch.results[0].truncated)
                XCTAssertEqual(batch.results[1].rows, [["after"]])
                print("100,000 rows in \(batch.elapsedMs) ms")
            }
            print("took \(growth / 1024) KB")
            XCTAssertLessThan(growth, 25 << 20)
        }
    }

    // MARK: stopping

    func testAStopReachesTheServer() async throws {
        for port in [LiveDatabase.mysqlTLS, LiveDatabase.mysqlPlain] {
            let engine = try await engine(port)
            _ = try await engine.query("CREATE OR REPLACE TABLE stopped(a int)", database: "", id: "x")
            for sql in ["SELECT SLEEP(60), 'stopme'", "SELECT 1; SELECT SLEEP(60), 'stopme'; INSERT INTO stopped VALUES (1)",
                        "SELECT COUNT(*) FROM seq_1_to_1000000 a, seq_1_to_1000000 b WHERE a.seq + b.seq = 0 /* stopme */"] {
                let running = Task { try await engine.query(sql, database: "", id: "long") }
                try await Task.sleep(nanoseconds: 700_000_000)
                let began = ContinuousClock.now
                engine.cancel(id: "long")
                let error = await databaseError { _ = try await running.value }
                XCTAssertEqual(error?.kind, .cancelled)
                XCTAssertNil(error?.reason)
                XCTAssertLessThan(ContinuousClock.now - began, .seconds(3))
                try await Task.sleep(nanoseconds: 200_000_000)
                let left = try await engine.query("SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE INFO LIKE '%stopme%' AND ID <> CONNECTION_ID()", database: "", id: "b")
                XCTAssertEqual(left.results[0].rows, [["0"]])
            }
            let rows = try await engine.query("SELECT COUNT(*) FROM stopped", database: "", id: "c")
            XCTAssertEqual(rows.results[0].rows, [["0"]], "the statements behind the stopped one did not run")
        }
    }

    /// The server takes no second connection of this account: nobody is told that the statement was stopped.
    func testAStopThatCannotReachTheServerSaysSo() async throws {
        let admin = try await root()
        _ = try await admin.query("""
            CREATE OR REPLACE TABLE single(a int); CREATE OR REPLACE USER single@'%' IDENTIFIED BY 'single-test-pw' WITH MAX_USER_CONNECTIONS 1; GRANT ALL ON demo.* TO single@'%'
            """, database: "", id: "a")
        let engine = try await engine(user: "single", password: "single-test-pw")
        try await Task.sleep(nanoseconds: 300_000_000)
        let running = Task { try await engine.query("INSERT INTO single SELECT SLEEP(12)", database: "", id: "long") }
        try await Task.sleep(nanoseconds: 700_000_000)
        engine.cancel(id: "long")
        let error = await databaseError { _ = try await running.value }
        XCTAssertEqual(error?.kind, .cancelled)
        XCTAssertEqual(error?.reason, .stopUnconfirmed)
        try await Task.sleep(nanoseconds: 5_000_000_000)
        let rows = try await admin.query("SELECT COUNT(*) FROM single; DROP TABLE single; DROP USER single@'%'", database: "", id: "b")
        XCTAssertEqual(rows.results[0].rows, [["1"]], "it was carried out all the same")
    }

    /// One address, two servers (a proxy before a cluster): the number of a connection is somebody else's on the other.
    func testAStopHitsNobodyOnAnotherServer() async throws {
        let host = try LiveDatabase.target(.mysql, port: 0).host
        let relay = try await Relay(host: host, ports: [LiveDatabase.mysqlPlain])
        let target = DatabaseTarget(kind: .mysql, host: "127.0.0.1", port: relay.port, userName: "root", password: "my-root-test-pw", database: "demo", certificateRule: .ignore)
        let here = DatabaseEngines.make(target), hereDirect = try await engine(LiveDatabase.mysqlPlain, user: "root", password: "my-root-test-pw")
        let there = try await engine(LiveDatabase.mysqlOther, user: "root", password: "my-root-test-pw")
        try await here.connect(host: FakeDatabaseHost(unencrypted: true))
        func number(_ engine: DatabaseEngine) async throws -> Int {
            let value = try await engine.query("SELECT CONNECTION_ID()", database: "", id: "n")
            return try XCTUnwrap(value.results[0].rows[0][0].flatMap(Int.init))
        }
        let ahead = try await number(there) + 10
        while try await number(hereDirect) < ahead {}

        let running = Task { try await here.query("SELECT SLEEP(60), 'stopme3'", database: "", id: "long") }
        try await Task.sleep(nanoseconds: 700_000_000)
        let found = try await hereDirect.query("SELECT ID FROM information_schema.PROCESSLIST WHERE INFO LIKE '%stopme3%' AND ID <> CONNECTION_ID()", database: "", id: "a")
        let thread = try XCTUnwrap(found.results[0].rows.first?[0].flatMap(Int.init))
        // A call takes two connections on a server without TLS (the first asks for it), so the numbers come in twos.
        if try await (thread - number(there)) % 2 != 0 { try await NetworkTransport.connect(host: host, port: LiveDatabase.mysqlOther).close() }
        while try await number(there) < thread - 2 {}
        let other = Task { try await there.query("SELECT CONNECTION_ID(), SLEEP(12)", database: "", id: "other") }
        try await Task.sleep(nanoseconds: 700_000_000)

        relay.lead(to: [LiveDatabase.mysqlOther])
        here.cancel(id: "long")
        let error = await databaseError { _ = try await running.value }
        XCTAssertEqual(error?.kind, .cancelled)
        XCTAssertEqual(error?.reason, .stopUnconfirmed)
        let untouched = try await other.value
        XCTAssertEqual(untouched.results[0].rows, [["\(thread)", "0"]])
        _ = try? await hereDirect.query("KILL \(thread)", database: "", id: "b")

        // In turn: the first word lands on the other server, a later one on the right one.
        relay.lead(to: [LiveDatabase.mysqlPlain])
        let second = Task { try await here.query("SELECT SLEEP(60), 'stopme3'", database: "", id: "long") }
        try await Task.sleep(nanoseconds: 700_000_000)
        relay.lead(to: [LiveDatabase.mysqlOther, LiveDatabase.mysqlOther, LiveDatabase.mysqlPlain])
        here.cancel(id: "long")
        let stopped = await databaseError { _ = try await second.value }
        XCTAssertEqual(stopped?.kind, .cancelled)
        XCTAssertNil(stopped?.reason)
        let left = try await hereDirect.query("SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE INFO LIKE '%stopme3%' AND ID <> CONNECTION_ID()", database: "", id: "c")
        XCTAssertEqual(left.results[0].rows, [["0"]])
    }

    func testATableTooBigToCountGoesWithoutItsNumber() async throws {
        let engine = try await engine()
        _ = try await engine.query("CREATE OR REPLACE VIEW slow AS SELECT seq FROM seq_1_to_2 WHERE SLEEP(8) = 0", database: "", id: "a")
        let page = try await engine.rows(of: DbObject(schema: "demo", name: "slow", kind: .view), database: "", order: nil, offset: 0, limit: 1)
        XCTAssertEqual(page.rows.count, 1)
        XCTAssertNil(page.total)
        let left = try await engine.query("SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE INFO LIKE '%slow%' AND ID <> CONNECTION_ID()", database: "", id: "b")
        XCTAssertEqual(left.results[0].rows, [["0"]])
    }

    func testCloseStopsAndADroppedConnectionIsSaid() async throws {
        let engine = try await engine(), watcher = try await self.engine()
        let running = Task { try await engine.query("SELECT SLEEP(60), 'stopme2'", database: "", id: "a") }
        try await Task.sleep(nanoseconds: 700_000_000)
        let id = try await watcher.query("SELECT ID FROM information_schema.PROCESSLIST WHERE INFO LIKE '%stopme2%' AND ID <> CONNECTION_ID()", database: "", id: "b")
        _ = try await watcher.query("KILL \(id.results[0].rows[0][0] ?? "")", database: "", id: "c")
        let dropped = await databaseError { _ = try await running.value }
        XCTAssertEqual(dropped?.kind, .network)
        let after = try await engine.query("SELECT 1", database: "", id: "d")
        XCTAssertEqual(after.results[0].rows, [["1"]])

        let second = Task { try await engine.query("SELECT SLEEP(60), 'stopme2'", database: "", id: "e") }
        try await Task.sleep(nanoseconds: 700_000_000)
        engine.close()
        let error = await databaseError { _ = try await second.value }
        XCTAssertEqual(error?.kind, .cancelled)
        try await Task.sleep(nanoseconds: 300_000_000)
        let left = try await watcher.query("SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE INFO LIKE '%stopme2%' AND ID <> CONNECTION_ID()", database: "", id: "f")
        XCTAssertEqual(left.results[0].rows, [["0"]])
    }
}

/// Goes on without encryption, but not with a readable password.
private final class OnlyData: DatabaseHost, @unchecked Sendable {
    func credentials(_ request: CredentialRequest) async -> Credentials? { nil }
    func trust(_ certificate: CertificateInfo) async -> TrustDecision { .reject }
    func allowUnencrypted(_ request: UnencryptedRequest) async -> Bool { request.exposure == .data }
}
