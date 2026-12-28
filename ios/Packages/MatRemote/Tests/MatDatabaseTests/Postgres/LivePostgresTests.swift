import MatRemoteCore
import XCTest
@testable import MatDatabase

/// Against PostgreSQL itself: 14840 with TLS, 14841 without (docs/MATGATE.md › 17).
final class LivePostgresTests: XCTestCase {
    private func engine(_ port: Int = LiveDatabase.postgresTLS, user: String = "demo", password: String? = nil) async throws -> DatabaseEngine {
        try await LiveDatabase.engine(.postgres, port: port, user: user, password: password)
    }

    // MARK: signing in

    func testTheCertificateIsAskedAboutOnce() async throws {
        let engine = DatabaseEngines.make(try LiveDatabase.target(.postgres, port: LiveDatabase.postgresTLS, rule: .ask))
        let host = FakeDatabaseHost(trusts: .trustOnce)
        try await engine.connect(host: host)
        XCTAssertEqual(engine.security.isEncrypted, true)
        XCTAssertEqual(engine.security.certificateCheck, .person)
        XCTAssertEqual(engine.security.certificate?.subject, "matgate-lane-db")
        let batch = try await engine.query("SELECT ssl, version FROM pg_stat_ssl WHERE pid = pg_backend_pid()", database: "", id: "a")
        XCTAssertEqual(batch.results.first?.rows.first?.first, "true")
        XCTAssertEqual(host.certificates.count, 1)
        engine.close()
    }

    func testARefusedCertificateEndsIt() async throws {
        let engine = DatabaseEngines.make(try LiveDatabase.target(.postgres, port: LiveDatabase.postgresTLS, rule: .ask))
        let host = FakeDatabaseHost(trusts: .reject)
        let error = await databaseError { try await engine.connect(host: host) }
        XCTAssertEqual(error?.kind, .certificate)
        XCTAssertEqual(host.loginRequests, [])
    }

    func testAnUncheckedCertificateSaysSo() async throws {
        let engine = try await engine()
        XCTAssertEqual(engine.security.certificateCheck, .notChecked)
        XCTAssertTrue(engine.security.isEncrypted)
    }

    func testWithoutTLSThePersonDecides() async throws {
        let engine = DatabaseEngines.make(try LiveDatabase.target(.postgres, port: LiveDatabase.postgresPlain))
        let no = FakeDatabaseHost(unencrypted: false)
        let error = await databaseError { try await engine.connect(host: no) }
        XCTAssertEqual(error?.kind, .unencrypted)
        XCTAssertEqual(no.unencryptedRequests.map(\.exposure), [.data])

        let yes = FakeDatabaseHost(unencrypted: true)
        try await engine.connect(host: yes)
        _ = try await engine.databases()
        XCTAssertEqual(yes.unencryptedRequests.map(\.exposure), [.data], "SCRAM shows no password")
        XCTAssertEqual(engine.security, DatabaseSecurity())
    }

    func testAReadablePasswordIsAskedAboutOnItsOwn() async throws {
        let target = try LiveDatabase.target(.postgres, port: LiveDatabase.postgresPlain, user: "clear_user", password: "clear-test-pw")
        let host = FakeDatabaseHost(unencrypted: true)
        let engine = DatabaseEngines.make(target)
        try await engine.connect(host: host)
        _ = try await engine.databases()
        XCTAssertEqual(host.unencryptedRequests.map(\.exposure), [.data, .password])
        // Inside TLS nobody has to be asked.
        let inside = FakeDatabaseHost()
        let encrypted = DatabaseEngines.make(try LiveDatabase.target(.postgres, port: LiveDatabase.postgresTLS, user: "clear_user", password: "clear-test-pw"))
        try await encrypted.connect(host: inside)
        XCTAssertEqual(inside.unencryptedRequests, [])
    }

    func testTheWaysToSignIn() async throws {
        for port in [LiveDatabase.postgresTLS, LiveDatabase.postgresPlain] {
            for (user, password) in [("md5_user", "md5-test-pw"), ("umlaut", "Grüße-１２"), ("umlaut", "Gru\u{308}ße-12")] {
                let engine = try await engine(port, user: user, password: password)
                let batch = try await engine.query("SELECT current_user", database: "", id: "a")
                XCTAssertEqual(batch.results.first?.rows, [[user]])
            }
        }
    }

    func testAWrongPasswordIsAskedForAgain() async throws {
        for user in ["demo", "md5_user", "nobody"] {
            let engine = DatabaseEngines.make(try LiveDatabase.target(.postgres, port: LiveDatabase.postgresTLS, user: user, password: "wrong"))
            let host = FakeDatabaseHost(logins: [Credentials(userName: "demo", password: "also wrong"), Credentials(userName: "demo", password: "pg-test-pw")])
            try await engine.connect(host: host)
            XCTAssertEqual(host.loginRequests.count, 2)
        }
        let engine = DatabaseEngines.make(try LiveDatabase.target(.postgres, port: LiveDatabase.postgresTLS, password: "wrong"))
        let error = await databaseError { try await engine.connect(host: FakeDatabaseHost()) }
        XCTAssertEqual(error?.kind, .cancelled)
    }

    func testWhatNoPasswordHelpsAgainst() async throws {
        func refused(user: String, password: String, database: String = "demo") async throws -> DatabaseError? {
            let engine = DatabaseEngines.make(try LiveDatabase.target(.postgres, port: LiveDatabase.postgresTLS, user: user, password: password, database: database))
            let host = FakeDatabaseHost()
            let error = await databaseError { try await engine.connect(host: host) }
            XCTAssertEqual(host.loginRequests, [])
            return error
        }
        let few = try await refused(user: "few", password: "few-test-pw")
        XCTAssertEqual(few?.reason, .tooManyConnections)
        let noLogin = try await refused(user: "nolog", password: "nolog-test-pw")
        XCTAssertEqual(noLogin?.kind, .denied)
        let none = try await refused(user: "demo", password: "pg-test-pw", database: "none")
        XCTAssertEqual(none?.kind, .notFound)
        XCTAssertEqual(none?.code, "3D000")
    }

    func testOtherServersAreNotPostgres() async throws {
        let engine = DatabaseEngines.make(try LiveDatabase.target(.postgres, port: LiveDatabase.mysqlTLS))
        let error = await databaseError { try await engine.connect(host: FakeDatabaseHost(unencrypted: true)) }
        XCTAssertEqual(error?.reason, .notThisServer)
    }

    // MARK: the catalogue and pages

    func testDatabasesObjectsAndPages() async throws {
        let engine = try await engine()
        _ = try await engine.query(#"""
            DROP SCHEMA IF EXISTS "Übung ""1""" CASCADE; CREATE SCHEMA "Übung ""1""";
            CREATE TABLE "Übung ""1"""."Größen; --" ("Id" int PRIMARY KEY, "na""me" text);
            INSERT INTO "Übung ""1"""."Größen; --" SELECT g, 'n' || g FROM generate_series(1, 250) g;
            CREATE VIEW "Übung ""1""".v AS SELECT 1 AS one;
            """#, database: "", id: "setup")
        let databases = try await engine.databases()
        XCTAssertEqual(databases, DbDatabases(names: ["demo", "postgres"], current: "demo"))
        let objects = try await engine.objects(database: "").filter { $0.schema.hasPrefix("Ü") }
        XCTAssertEqual(objects, [DbObject(schema: "Übung \"1\"", name: "Größen; --", kind: .table), DbObject(schema: "Übung \"1\"", name: "v", kind: .view)])
        let elsewhere = try await engine.objects(database: "postgres")
        XCTAssertEqual(elsewhere, [])

        let table = objects[0]
        let first = try await engine.rows(of: table, database: "", order: DbOrder(column: "Id"), offset: 0, limit: 100)
        XCTAssertEqual(first.columns, ["Id", "na\"me"])
        XCTAssertEqual(first.rows.count, 100)
        XCTAssertEqual(first.rows.first, ["1", "n1"])
        XCTAssertEqual(first.total, 250)
        XCTAssertFalse(first.truncated)
        let last = try await engine.rows(of: table, database: "demo", order: DbOrder(column: "Id", descending: true), offset: 200, limit: 100)
        XCTAssertEqual(last.rows.map { $0[0] }, (1...50).reversed().map { "\($0)" })
        let beyond = try await engine.rows(of: table, database: "", order: DbOrder(column: "id; DROP TABLE x"), offset: 999, limit: 100)
        XCTAssertEqual(beyond.columns, ["Id", "na\"me"])
        XCTAssertEqual(beyond.rows, [])

        let gone = await databaseError { _ = try await engine.rows(of: DbObject(schema: "public", name: "gone", kind: .table), database: "", order: nil, offset: 0, limit: 10) }
        XCTAssertEqual(gone?.kind, .notFound)
        XCTAssertNil(gone?.line)
        let few = try await self.engine(user: "md5_user", password: "md5-test-pw")
        let denied = await databaseError { _ = try await few.rows(of: table, database: "", order: nil, offset: 0, limit: 10) }
        XCTAssertEqual(denied?.kind, .denied)
    }

    /// Equal values in the column chosen: every row comes once, whatever the table is.
    func testThePagesOfAColumnWithEqualValues() async throws {
        let engine = try await engine()
        _ = try await engine.query(#"""
            DROP SCHEMA IF EXISTS ties CASCADE; CREATE SCHEMA ties;
            CREATE TABLE ties.keyed (id int, "Ort" text, part int, note json, PRIMARY KEY (part, id) INCLUDE ("Ort"));
            INSERT INTO ties.keyed SELECT g, (ARRAY['Kiel','Ulm','Jena'])[1 + g % 3], g % 2, '{}' FROM generate_series(1, 5000) g;
            CREATE TABLE ties.bare AS SELECT id, "Ort", note FROM ties.keyed;
            CREATE VIEW ties.seen AS SELECT * FROM ties.bare;
            CREATE MATERIALIZED VIEW ties.kept AS SELECT * FROM ties.bare;
            CREATE TABLE ties.parts (id int, "Ort" text) PARTITION BY RANGE (id);
            CREATE TABLE ties.parts1 PARTITION OF ties.parts FOR VALUES FROM (0) TO (2500); CREATE TABLE ties.parts2 PARTITION OF ties.parts FOR VALUES FROM (2500) TO (9999);
            INSERT INTO ties.parts SELECT id, "Ort" FROM ties.bare;
            CREATE TABLE ties.parent (id int PRIMARY KEY, "Ort" text); CREATE TABLE ties.child () INHERITS (ties.parent);
            INSERT INTO ties.parent SELECT id, "Ort" FROM ties.bare WHERE id <= 2500; INSERT INTO ties.child SELECT id - 2500, "Ort" FROM ties.bare WHERE id > 2500;
            """#, database: "", id: "setup")
        for (name, kind) in [("keyed", DbObject.Kind.table), ("bare", .table), ("seen", .view), ("kept", .table), ("parts", .table), ("parent", .table)] {
            for descending in [false, true] {
                let rows = try await engine.pages(of: name, schema: "ties", kind: kind, order: DbOrder(column: "Ort", descending: descending), limit: 1000)
                XCTAssertEqual(rows.count, 5000, name)
                XCTAssertEqual(Set(rows.map { "\($0[0] ?? "") \($0[1] ?? "")" }).count, name == "parent" ? Set((1...5000).map { "\($0 > 2500 ? $0 - 2500 : $0) \($0 % 3)" }).count : 5000, name)
                XCTAssertEqual(rows.first?[1], descending ? "Ulm" : "Jena", name)
            }
        }
        let keyed = try await engine.pages(of: "keyed", schema: "ties", order: nil, limit: 1000)
        XCTAssertEqual(Set(keyed.map { $0[0] }).count, 5000)
        XCTAssertEqual(keyed.prefix(2).map { $0[0] }, ["2", "4"], "by the key, in its order")
        let json = await databaseError { _ = try await engine.rows(of: DbObject(schema: "ties", name: "keyed", kind: .table), database: "", order: DbOrder(column: "note"), offset: 0, limit: 10) }
        XCTAssertEqual(json?.kind, .statement)
        _ = try await engine.query("DROP SCHEMA ties CASCADE", database: "", id: "away")
    }

    func testATableTooBigToCountGoesWithoutItsNumber() async throws {
        let engine = try await engine()
        _ = try await engine.query("CREATE OR REPLACE VIEW slow AS SELECT g FROM generate_series(1, 2) g WHERE pg_sleep(8) IS NOT NULL", database: "", id: "a")
        // Eight seconds a row: the page has a minute, the count only ten seconds.
        let page = try await engine.rows(of: DbObject(schema: "public", name: "slow", kind: .view), database: "", order: nil, offset: 0, limit: 1)
        XCTAssertEqual(page.rows.count, 1)
        XCTAssertNil(page.total)
        let left = try await engine.query("SELECT count(*) FROM pg_stat_activity WHERE query LIKE 'SELECT COUNT%' AND state = 'active'", database: "", id: "b")
        XCTAssertEqual(left.results.first?.rows, [["0"]], "it was stopped on the server")
    }

    // MARK: values

    func testEveryTypeReadsAsTheServerPrintsIt() async throws {
        let engine = try await engine()
        // literal, type: what is shown is the server's own text …
        let same: [(String, String)] = [
            ("-32768", "int2"), ("2147483647", "int4"), ("-9223372036854775808", "int8"), ("4294967295", "oid"),
            ("-12345678901234567890.123456789000", "numeric"), ("NaN", "numeric"), ("Infinity", "numeric"), ("1.50", "numeric(10,2)"), ("0", "numeric"),
            ("12.34", "money"), ("Grüße 🎉 \u{65e5}\u{672c}", "text"), ("", "text"), ("ab", "char(5)"), ("x", "\"char\""), ("name", "name"),
            ("2026-12-27", "date"), ("infinity", "date"), ("0044-03-15 BC", "date"), ("10:30:00.5", "time"), ("24:00:00", "time"), ("10:30:00+02", "timetz"),
            ("1 year 2 mons -3 days 04:05:06.789", "interval"), ("infinity", "timestamp"), ("2026-12-27 10:30:00.123456", "timestamp"),
            ("0044-03-15 00:00:00 BC", "timestamp"), ("-infinity", "timestamptz"),
            ("{\"a\": [1, null, \"ü\"],   \"b\":1e3}", "json"), ("{\"a\": [1, null, \"ü\"]}", "jsonb"), ("$.a[*]", "jsonpath"), ("<a>ü</a>", "xml"),
            ("a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11", "uuid"), ("10101", "bit(5)"), ("1", "bit(1)"), ("101", "bit varying"),
            ("{1,NULL,3}", "int[]"), ("{{\"a b\",c},{\"\\\"\",NULL}}", "text[]"), ("[1,5)", "int4range"), ("{[1,3),[5,8)}", "int4multirange"),
            ("192.168.0.1/24", "inet"), ("10.0.0.0/8", "cidr"), ("08:00:2b:01:02:03", "macaddr"), ("(1.5,2)", "point"), ("((0,0),(1,1))", "polygon"),
            ("<(0,0),1>", "circle"), ("'a' & 'b'", "tsquery"), ("'a':1 'b':2", "tsvector"), ("16/B374D848", "pg_lsn"), ("pg_class", "regclass"),
        ]
        let list = same.map { "'\($0.0.replacingOccurrences(of: "'", with: "''"))'::\($0.1)" }
        // "char(5)" loses its spaces when it is made text; format() has the type's own output.
        let own = try await engine.query("SELECT \(list.joined(separator: ", "))", database: "", id: "a")
        let texts = try await engine.query("SELECT \(list.map { "format('%s', \($0))" }.joined(separator: ", "))", database: "", id: "b")
        for (index, value) in same.enumerated() { XCTAssertEqual(own.results[0].rows[0][index], texts.results[0].rows[0][index], value.1) }

        // … but for these it is the gateway's form.
        let other: [(String, String)] = [
            ("true", "true"), ("false", "false"), ("'2026-12-27'::timestamp", "2026-12-27"), ("'2026-12-27 10:30:00.5'::timestamp", "2026-12-27 10:30:00.5"),
            ("'0.1'::float8", "0.1"), ("'1e300'::float8", "1E+300"), ("'-1.5e-7'::float8", "-1.5E-07"), ("'NaN'::float8", "NaN"), ("'-Infinity'::float8", "-Infinity"),
            ("'0.1'::float4", "0.1"), ("'16777216'::float4", "16777216"), ("'123456789012'::float8", "123456789012"),
            ("'\\x00ff5c'::bytea", "0x00FF5C"), ("''::bytea", "0x"), ("decode(repeat('ab', 64), 'hex')", "0x" + String(repeating: "AB", count: 64)),
            ("decode(repeat('ab', 65), 'hex')", "0x" + String(repeating: "AB", count: 64) + "…"), ("repeat('ü', 5000)", String(repeating: "ü", count: 4000) + "…"),
            ("repeat('x', 4000)", String(repeating: "x", count: 4000)), ("decode(repeat('00', 20000000), 'hex')", "0x" + String(repeating: "00", count: 64) + "…"),
        ]
        let batch = try await engine.query("SELECT \(other.map(\.0).joined(separator: ", ")), NULL", database: "", id: "c")
        for (index, value) in other.enumerated() { XCTAssertEqual(batch.results[0].rows[0][index], value.1, value.0) }
        XCTAssertEqual(batch.results[0].rows[0].last, .some(nil))
    }

    func testValuesDoNotHangOnTheServersSettings() async throws {
        let engine = try await engine()
        let batch = try await engine.query("""
            SET timezone TO 'Europe/Berlin'; SELECT '2026-12-27 12:00:00+00'::timestamptz, '2026-06-01 22:00:00.25+00'::timestamptz;
            SET timezone TO 'Asia/Kolkata'; SELECT '2026-12-27 12:00:00+00'::timestamptz, '0044-03-15 00:00:00+00 BC'::timestamptz;
            SET bytea_output TO 'escape'; SELECT '\\x005c78ff41'::bytea, repeat('a', 70)::bytea;
            """, database: "", id: "a")
        XCTAssertEqual(batch.results.map { $0.rows[0] }, [
            ["2026-12-27 13:00:00+01:00", "2026-06-02 00:00:00.25+02:00"], ["2026-12-27 17:30:00+05:30", "0044-03-15 05:53:28+05:53:28 BC"],
            ["0x005C78FF41", "0x" + String(repeating: "61", count: 64) + "…"],
        ])
        _ = try await engine.query("ALTER ROLE md5_user SET datestyle TO 'German'", database: "", id: "b")
        let german = try await self.engine(user: "md5_user", password: "md5-test-pw")
        let dates = try await german.query("SELECT '3.2.2026'::date, '2026-02-03 04:05:06'::timestamp", database: "", id: "c")
        XCTAssertEqual(dates.results[0].rows, [["2026-02-03", "2026-02-03 04:05:06"]])
        _ = try await engine.query("ALTER ROLE md5_user RESET datestyle", database: "", id: "d")
    }

    /// Before PostgreSQL 12 floating point numbers came rounded; a role may still have it so.
    func testFloatingPointNumbersComeInFull() async throws {
        let engine = try await engine()
        _ = try await engine.query("ALTER ROLE md5_user SET extra_float_digits TO 0", database: "", id: "a")
        let rounding = try await self.engine(user: "md5_user", password: "md5-test-pw")
        let batch = try await rounding.query("SELECT 0.1::float8 + 0.2::float8, 123456.789::float4, 0.1::float8", database: "", id: "b")
        XCTAssertEqual(batch.results[0].rows, [["0.30000000000000004", "123456.79", "0.1"]])
        _ = try await engine.query("ALTER ROLE md5_user RESET extra_float_digits", database: "", id: "c")
    }

    func testRowsWithoutColumns() async throws {
        let engine = try await engine()
        for sql in ["SELECT FROM generate_series(1, 3)", "SELECT FROM generate_series(1, 3000)"] {
            let batch = try await engine.query(sql, database: "", id: "a")
            XCTAssertEqual(batch.results, [])
        }
        _ = try await engine.query("CREATE TABLE IF NOT EXISTS bare(); INSERT INTO bare DEFAULT VALUES", database: "", id: "b")
        let page = try await engine.rows(of: DbObject(schema: "public", name: "bare", kind: .table), database: "", order: nil, offset: 0, limit: 100)
        XCTAssertEqual(page.columns, [])
        XCTAssertEqual(page.total, 1)
        _ = try await engine.query("DROP TABLE bare", database: "", id: "c")
    }

    /// A row limit in `Execute` would take the parallel workers from the count of a large table.
    func testALargeTableIsCountedInParallel() async throws {
        let engine = try await engine()
        _ = try await engine.query("DROP TABLE IF EXISTS large; CREATE TABLE large AS SELECT g FROM generate_series(1, 300000) g; ALTER TABLE large SET (parallel_workers = 2)",
                                   database: "", id: "a")
        _ = try await engine.query("VACUUM ANALYZE large", database: "", id: "b")
        let plan = try await engine.query("EXPLAIN SELECT COUNT(*) FROM large", database: "", id: "c")
        XCTAssertTrue(plan.results[0].rows.contains { $0[0]?.contains("Workers Planned: 2") ?? false }, "\(plan.results[0].rows)")
        func launched() async throws -> Int {
            try await Task.sleep(nanoseconds: 500_000_000)
            let value = try await engine.query("SELECT parallel_workers_launched FROM pg_stat_database WHERE datname = current_database()", database: "", id: "d")
            return try XCTUnwrap(value.results[0].rows[0][0].flatMap(Int.init))
        }
        let before = try await launched()
        let page = try await engine.rows(of: DbObject(schema: "public", name: "large", kind: .table), database: "", order: nil, offset: 0, limit: 5)
        XCTAssertEqual(page.total, 300_000)
        let after = try await launched()
        XCTAssertGreaterThan(after, before)
        _ = try await engine.query("DROP TABLE large", database: "", id: "e")
    }

    // MARK: statements

    func testSeveralResultsChangesAndMessages() async throws {
        let engine = try await engine()
        let batch = try await engine.query("""
            CREATE TEMP TABLE t(a int); INSERT INTO t SELECT generate_series(1, 3); SELECT * FROM t; UPDATE t SET a = 0 WHERE a > 1;
            DO $$ BEGIN RAISE NOTICE 'hello; %', 1; RAISE WARNING 'careful'; END $$; SELECT 'x' AS b, NULL AS c; SELECT 1 WHERE false
            """, database: "", id: "a")
        XCTAssertEqual(batch.results.map(\.columns), [["a"], ["b", "c"], ["?column?"]])
        XCTAssertEqual(batch.results.map(\.rows), [[["1"], ["2"], ["3"]], [["x", nil]], []])
        XCTAssertEqual(batch.affected, 5)
        XCTAssertEqual(batch.messages, [DbMessage("hello; 1"), DbMessage("careful", kind: .warning)])
        let none = try await engine.query("-- nothing", database: "", id: "b")
        XCTAssertEqual(none.results, [])
        XCTAssertNil(none.affected)
        let noTable = await databaseError { _ = try await engine.query("SELECT * FROM t", database: "", id: "c") }
        XCTAssertEqual(noTable?.code, "42P01", "a call finds nothing of the one before")
        // What must not stand in a transaction, alone:
        _ = try await engine.query("VACUUM pg_class", database: "", id: "d")
        let explained = try await engine.query("EXPLAIN SELECT 1", database: "", id: "e")
        XCTAssertEqual(explained.results.first?.columns, ["QUERY PLAN"])
        let many = try await engine.query(Array(repeating: "SELECT 1", count: 25).joined(separator: ";"), database: "", id: "f")
        XCTAssertEqual(many.results.count, 20)
        XCTAssertTrue(many.truncated)
    }

    func testErrorsSayWhereAndWhy() async throws {
        let engine = try await engine()
        let one = await databaseError { _ = try await engine.query("SELECT 'ü🎉',\r\n\r\n  nope FROM pg_class", database: "", id: "a") }
        XCTAssertEqual(one, DatabaseError(.statement, "The server refused the statement.", serverMessage: "column \"nope\" does not exist", code: "42703", line: 3))
        let several = await databaseError { _ = try await engine.query("SELECT 1;\nSELECT 2;\nSELEC 3", database: "", id: "b") }
        XCTAssertEqual(several?.code, "42601")
        XCTAssertEqual(several?.line, 3)
        _ = try await engine.query("CREATE TABLE IF NOT EXISTS keyed(mail text PRIMARY KEY); INSERT INTO keyed VALUES ('a@b') ON CONFLICT DO NOTHING", database: "", id: "c")
        let detail = await databaseError { _ = try await engine.query("INSERT INTO keyed VALUES ('a@b')", database: "", id: "d") }
        XCTAssertEqual(detail?.serverMessage, "duplicate key value violates unique constraint \"keyed_pkey\"\nKey (mail)=(a@b) already exists.")
        XCTAssertFalse("\(detail!)".contains("a@b"), "a value in the log")
        let parameter = await databaseError { _ = try await engine.query("SELECT $1::int", database: "", id: "e") }
        XCTAssertEqual(parameter?.serverMessage, "there is no parameter $1")
        for copy in ["COPY keyed TO STDOUT", "COPY keyed FROM STDIN", "SELECT 1; COPY keyed TO STDOUT"] {
            let error = await databaseError { _ = try await engine.query(copy, database: "", id: "f") }
            XCTAssertEqual(error?.kind, .unsupported, copy)
        }
        // Everything before the refused statement is taken back.
        let half = await databaseError { _ = try await engine.query("INSERT INTO keyed VALUES ('c@d'); SELECT 1/0", database: "", id: "g") }
        XCTAssertEqual(half?.code, "22012")
        let left = try await engine.query("SELECT count(*) FROM keyed", database: "", id: "h")
        XCTAssertEqual(left.results[0].rows, [["1"]])
    }

    func testACutResultRunsToItsEndOnTheServer() async throws {
        let engine = try await engine()
        _ = try await engine.query("DROP SEQUENCE IF EXISTS counted; CREATE SEQUENCE counted; DROP TABLE IF EXISTS filled; CREATE TABLE filled(a int)", database: "", id: "a")
        for (sql, last) in [("SELECT nextval('counted') FROM generate_series(1, 5000)", "5000"), ("SELECT nextval('counted') FROM generate_series(1, 5000); SELECT 1", "10000")] {
            let batch = try await engine.query(sql, database: "", id: "b")
            XCTAssertEqual(batch.results[0].rows.count, 1000)
            XCTAssertTrue(batch.results[0].truncated)
            let value = try await engine.query("SELECT last_value FROM counted", database: "", id: "c")
            XCTAssertEqual(value.results[0].rows, [[last]])
        }
        let late = await databaseError { _ = try await engine.query("SELECT 1 / (3000 - g) FROM generate_series(1, 5000) g", database: "", id: "d") }
        XCTAssertEqual(late?.code, "22012", "an error behind the rows that are shown")
        let exact = try await engine.query("SELECT generate_series(1, 1000)", database: "", id: "e")
        XCTAssertFalse(exact.results[0].truncated)
        let returning = try await engine.query("INSERT INTO filled SELECT generate_series(1, 3000) RETURNING a", database: "", id: "f")
        XCTAssertEqual(returning.affected, 3000)
        XCTAssertEqual(returning.results[0].rows.count, 1000)
        let count = try await engine.query("SELECT count(*) FROM filled", database: "", id: "g")
        XCTAssertEqual(count.results[0].rows, [["3000"]])
    }

    func testManyRowsTakeNoMemory() async throws {
        for port in [LiveDatabase.postgresTLS, LiveDatabase.postgresPlain] {
            let engine = try await engine(port)
            let rows = "SELECT g, repeat('x', 1000) FROM generate_series(1, 100000) g"
            for sql in [rows, rows + "; SELECT 'after'"] {
                let growth = try await LiveDatabase.growth {
                    let batch = try await engine.query(sql, database: "", id: "a")
                    XCTAssertEqual(batch.results[0].rows.count, 1000)
                    XCTAssertTrue(batch.results[0].truncated)
                    if batch.results.count > 1 { XCTAssertEqual(batch.results[1].rows, [["after"]]) }
                    print("100,000 rows in \(batch.elapsedMs) ms")
                }
                print("took \(growth / 1024) KB")
                XCTAssertLessThan(growth, 25 << 20)
            }
        }
    }

    // MARK: stopping

    func testAStopReachesTheServer() async throws {
        for port in [LiveDatabase.postgresTLS, LiveDatabase.postgresPlain] {
            let engine = try await engine(port)
            for sql in ["SELECT pg_sleep(60), 'stopme'", "SELECT 1; SELECT pg_sleep(60), 'stopme'"] {
                let running = Task { try await engine.query(sql, database: "", id: "long") }
                try await Task.sleep(nanoseconds: 700_000_000)
                engine.cancel(id: "other")
                let began = ContinuousClock.now
                engine.cancel(id: "long")
                let error = await databaseError { _ = try await running.value }
                XCTAssertEqual(error?.kind, .cancelled)
                XCTAssertNil(error?.reason)
                XCTAssertLessThan(ContinuousClock.now - began, .seconds(3))
                let left = try await engine.query("SELECT count(*) FROM pg_stat_activity WHERE query LIKE '%stopme%' AND pid <> pg_backend_pid()", database: "", id: "b")
                XCTAssertEqual(left.results[0].rows, [["0"]])
            }
        }
    }

    func testCloseAndACancelledTaskStopToo() async throws {
        let engine = try await engine(), watcher = try await self.engine()
        let first = Task { try await engine.query("SELECT pg_sleep(60), 'stopme2'", database: "", id: "a") }
        try await Task.sleep(nanoseconds: 700_000_000)
        first.cancel()
        do { _ = try await first.value; XCTFail("it went on") } catch { XCTAssertTrue(error is CancellationError) }
        let second = Task { try await engine.query("SELECT pg_sleep(60), 'stopme2'", database: "", id: "b") }
        try await Task.sleep(nanoseconds: 700_000_000)
        engine.close()
        let error = await databaseError { _ = try await second.value }
        XCTAssertEqual(error?.kind, .cancelled)
        try await Task.sleep(nanoseconds: 300_000_000)
        let left = try await watcher.query("SELECT count(*) FROM pg_stat_activity WHERE query LIKE '%stopme2%' AND pid <> pg_backend_pid()", database: "", id: "c")
        XCTAssertEqual(left.results[0].rows, [["0"]])
    }

    func testADroppedConnectionIsSaidAndTheNextCallWorks() async throws {
        let engine = try await engine()
        for sql in ["SELECT pg_terminate_backend(pg_backend_pid()), pg_sleep(5)", "SELECT 1; SELECT pg_terminate_backend(pg_backend_pid()); SELECT pg_sleep(5)"] {
            let error = await databaseError { _ = try await engine.query(sql, database: "", id: "a") }
            XCTAssertEqual(error?.kind, .network)
            XCTAssertEqual(error?.code, "57P01")
        }
        let after = try await engine.query("SELECT 1", database: "", id: "b")
        XCTAssertEqual(after.results[0].rows, [["1"]])
    }

    func testCallsRunBesideEachOther() async throws {
        let engine = try await engine()
        try await withThrowingTaskGroup(of: String??.self) { group in
            for index in 0..<8 { group.addTask { try await engine.query("SELECT \(index), pg_sleep(0.2)", database: "", id: "\(index)").results[0].rows[0][0] } }
            var seen: Set<String> = []
            for try await value in group { if let value, let value { seen.insert(value) } }
            XCTAssertEqual(seen.count, 8)
        }
    }
}
