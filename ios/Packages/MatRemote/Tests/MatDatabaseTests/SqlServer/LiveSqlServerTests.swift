import Foundation
import MatRemoteCore
import XCTest
@testable import MatDatabase

/// Against a real SQL Server (docs/MATGATE.md › 17): MATGATE_LIVE_MSSQL=host:port and MATGATE_LIVE_MSSQL_PASSWORD (of `sa`), else skipped. Only for a
/// throwaway server: it makes the database `matgate_lane` and logins anew.
final class LiveSqlServerTests: XCTestCase {
    private static let database = "matgate_lane"
    /// Tables with odd names, 250 rows, logins that may not or may no longer.
    private static let setUp = """
        IF DB_ID('matgate_lane') IS NOT NULL BEGIN ALTER DATABASE matgate_lane SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE matgate_lane END
        CREATE DATABASE matgate_lane
        """
    private static let logins = """
        DECLARE @n sysname, @s nvarchar(max) = N''
        SELECT @s += N'DROP LOGIN ' + QUOTENAME(name) + N';' FROM sys.server_principals WHERE name LIKE 'lane[_]%'
        EXEC (@s)
        CREATE LOGIN [lane_größe'] WITH PASSWORD = N'Pä€ß''漢;"-1x', CHECK_POLICY = OFF, DEFAULT_DATABASE = matgate_lane
        CREATE LOGIN lane_old WITH PASSWORD = 'Lane-Old-4711x' MUST_CHANGE, CHECK_EXPIRATION = ON
        CREATE LOGIN lane_off WITH PASSWORD = 'Lane-Off-4711x', CHECK_POLICY = OFF
        ALTER LOGIN lane_off DISABLE
        """
    private static let tables = [
        "CREATE SCHEMA [od]]d]", "CREATE USER [lane_größe'] FOR LOGIN [lane_größe']",
        """
        CREATE TABLE dbo.people (id int IDENTITY PRIMARY KEY, name nvarchar(50), note varchar(max) NULL)
        INSERT dbo.people (name) SELECT TOP 250 CONCAT(N'Név ', ROW_NUMBER() OVER (ORDER BY (SELECT 1))) FROM sys.all_columns
        CREATE TABLE [od]]d].[ta'b]] ]].le] ([select] int, [ä;--] int)
        INSERT [od]]d].[ta'b]] ]].le] VALUES (1, 2)
        CREATE TABLE dbo.empty_one (a int)
        CREATE TABLE dbo.secret (a int)
        GRANT SELECT ON dbo.people TO [lane_größe']
        """,
        "CREATE VIEW dbo.some_people AS SELECT id, name FROM dbo.people WHERE id <= 5",
        "CREATE PROCEDURE dbo.fails AS BEGIN\n\nSELECT 1/0 END",
    ]
    nonisolated(unsafe) private static var isSetUp = false

    private var server = "", port = 0, password = ""

    override func setUp() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let place = environment["MATGATE_LIVE_MSSQL"], let password = environment["MATGATE_LIVE_MSSQL_PASSWORD"] else {
            throw XCTSkip("MATGATE_LIVE_MSSQL and MATGATE_LIVE_MSSQL_PASSWORD are not set")
        }
        let parts = place.split(separator: ":")
        (server, port, self.password) = (String(parts[0]), Int(parts.last ?? "") ?? 1433, password)
        if Self.isSetUp { return }
        let engine = try await connected(database: "")
        for sql in Self.setUp.components(separatedBy: "\n") + [Self.logins] { _ = try await engine.query(sql, database: "", id: "s") }
        for sql in Self.tables { _ = try await engine.query(sql, database: Self.database, id: "s") }
        engine.close()
        Self.isSetUp = true
    }

    private func target(user: String = "sa", password: String? = nil, database: String = LiveSqlServerTests.database,
                        rule: DatabaseTarget.CertificateRule = .ask) -> DatabaseTarget {
        DatabaseTarget(kind: .sqlServer, host: server, port: port, userName: user, password: password ?? self.password, database: database, certificateRule: rule)
    }

    private func connected(database: String = LiveSqlServerTests.database) async throws -> SqlServerEngine {
        let engine = SqlServerEngine(target(database: database))
        try await engine.connect(host: FakeDatabaseHost(trusts: .trustOnce))
        return engine
    }

    private func error(_ body: () async throws -> Void) async -> DatabaseError? {
        do { try await body(); return nil } catch { return error as? DatabaseError }
    }

    private func rows(_ engine: SqlServerEngine, _ sql: String) async throws -> [[String?]] {
        try await engine.query(sql, database: Self.database, id: "q").results.first?.rows ?? []
    }

    // MARK: connecting

    func testSignIn() async throws {
        let engine = SqlServerEngine(target()), host = FakeDatabaseHost(trusts: .trustOnce)
        try await engine.connect(host: host)
        XCTAssertEqual(host.certificates.count, 1)
        XCTAssertEqual(engine.security.isEncrypted, true)
        XCTAssertEqual(engine.security.certificateCheck, .person)
        let encrypted = try await rows(engine, "SELECT encrypt_option, auth_scheme, program_name FROM sys.dm_exec_connections c JOIN sys.dm_exec_sessions s ON s.session_id = c.session_id WHERE c.session_id = @@SPID")
        XCTAssertEqual(encrypted, [["TRUE", "SQL", "MatGate"]])
        XCTAssertEqual(host.certificates.count, 1, "asked once")
        let databases = try await engine.databases()
        XCTAssertEqual(databases.current, Self.database)
        XCTAssertTrue(databases.names.contains("master") && databases.names.contains(Self.database), "\(databases.names)")
        engine.close()
    }

    func testTheCertificate() async throws {
        let refused = await error { try await SqlServerEngine(self.target()).connect(host: FakeDatabaseHost(trusts: .reject)) }
        XCTAssertEqual(refused?.kind, .certificate)
        let engine = SqlServerEngine(target(rule: .ignore)), host = FakeDatabaseHost()
        try await engine.connect(host: host)
        XCTAssertEqual(host.certificates, [])
        XCTAssertEqual(engine.security.certificateCheck, .notChecked)
    }

    /// TDS 8: TLS before everything else. SQL Server 2022 in a container hangs up ("A valid TLS certificate is not configured to accept strict"), also
    /// on Microsoft's own sqlcmd -Ns: then nothing is checked here.
    func testStrictEncryption() async throws {
        let engine = SqlServerEngine(target(), strict: true)
        do { try await engine.connect(host: FakeDatabaseHost(trusts: .trustOnce)) } catch let error as DatabaseError where error.reason == .tlsFailed {
            throw XCTSkip("This server is not set up for strict encryption.")
        }
        XCTAssertTrue(engine.security.isEncrypted)
        let version = try await rows(engine, "SELECT CONVERT(varchar(20), CAST(protocol_version AS varbinary(4)), 1), encrypt_option FROM sys.dm_exec_connections WHERE session_id = @@SPID")
        XCTAssertEqual(version, [["0x08000000", "TRUE"]])
    }

    func testRefusedLogins() async throws {
        let wrong = SqlServerEngine(target(password: "wrong-1"))
        let host = FakeDatabaseHost(logins: [Credentials(userName: "sa", password: "wrong-2"), Credentials(userName: "sa", password: password)], trusts: .trustOnce)
        try await wrong.connect(host: host)
        XCTAssertEqual(host.loginRequests.map(\.failed), [true, true])
        let never = FakeDatabaseHost(logins: Array(repeating: Credentials(userName: "sa", password: "wrong-3"), count: 9), trusts: .trustOnce)
        let error = await error { try await SqlServerEngine(self.target(password: "wrong-1")).connect(host: never) }
        XCTAssertEqual(error?.kind, .signIn)
        XCTAssertEqual(error?.code, "18456")
        XCTAssertEqual(never.loginRequests.count, 3)
        let old = await self.error { try await SqlServerEngine(self.target(user: "lane_old", password: "Lane-Old-4711x")).connect(host: FakeDatabaseHost(trusts: .trustOnce)) }
        XCTAssertEqual(old?.reason, .passwordExpired)
        let off = await self.error { try await SqlServerEngine(self.target(user: "lane_off", password: "Lane-Off-4711x")).connect(host: FakeDatabaseHost(trusts: .trustOnce)) }
        XCTAssertEqual(off?.kind, .cancelled, "another account may help: the person was asked, and gave none")
        let nowhere = await self.error { try await SqlServerEngine(self.target(database: "nowhere")).connect(host: FakeDatabaseHost(trusts: .trustOnce)) }
        XCTAssertEqual(nowhere?.kind, .notFound)
        XCTAssertEqual(nowhere?.code, "4060")
    }

    func testALimitedLoginWithAnOddPassword() async throws {
        let engine = SqlServerEngine(target(user: "lane_größe'", password: "Pä€ß'漢;\"-1x", database: ""))
        try await engine.connect(host: FakeDatabaseHost(trusts: .trustOnce))
        let who = try await engine.query("SELECT SUSER_SNAME(), DB_NAME()", database: "", id: "q")
        XCTAssertEqual(who.results.first?.rows, [["lane_größe'", Self.database]])
        let objects = try await engine.objects(database: "")
        XCTAssertEqual(objects.map(\.name), ["people"])
        let denied = await error { _ = try await engine.rows(of: DbObject(schema: "dbo", name: "secret", kind: .table), database: "", order: nil, offset: 0, limit: 10) }
        XCTAssertEqual(denied?.kind, .denied)
        XCTAssertEqual(denied?.code, "229")
    }

    // MARK: the catalogue and pages

    func testCatalogueAndPages() async throws {
        let engine = try await connected()
        let objects = try await engine.objects(database: Self.database)
        XCTAssertEqual(objects, [
            DbObject(schema: "dbo", name: "empty_one", kind: .table), DbObject(schema: "dbo", name: "people", kind: .table),
            DbObject(schema: "dbo", name: "secret", kind: .table), DbObject(schema: "dbo", name: "some_people", kind: .view),
            DbObject(schema: "od]d", name: "ta'b] ].le", kind: .table),
        ])
        let people = objects[1]
        let page = try await engine.rows(of: people, database: "", order: DbOrder(column: "id"), offset: 100, limit: 100)
        XCTAssertEqual(page.columns, ["id", "name", "note"])
        XCTAssertEqual(page.rows.count, 100)
        XCTAssertEqual(page.rows.first, ["101", "Név 101", nil])
        XCTAssertEqual(page.total, 250)
        XCTAssertFalse(page.truncated)
        let last = try await engine.rows(of: people, database: Self.database, order: DbOrder(column: "id", descending: true), offset: 240, limit: 100)
        XCTAssertEqual(last.rows.map { $0[0] }, (1...10).reversed().map { "\($0)" })
        let unknown = try await engine.rows(of: people, database: "", order: DbOrder(column: "id] DESC; DROP TABLE people--"), offset: -5, limit: 0)
        XCTAssertEqual(unknown.rows.count, 1)
        let odd = try await engine.rows(of: objects[4], database: "", order: DbOrder(column: "ä;--"), offset: 0, limit: 5)
        XCTAssertEqual(odd.rows, [["1", "2"]])
        let view = try await engine.rows(of: objects[3], database: "", order: nil, offset: 0, limit: 1000)
        XCTAssertEqual(view.total, 5)
        let empty = try await engine.rows(of: objects[0], database: "", order: nil, offset: 0, limit: 10)
        XCTAssertEqual(empty.columns, ["a"])
        XCTAssertEqual(empty.rows, [])
        let gone = await error { _ = try await engine.rows(of: DbObject(schema: "dbo", name: "gone", kind: .table), database: "", order: nil, offset: 0, limit: 10) }
        XCTAssertEqual(gone?.kind, .notFound)
        let nowhere = await error { _ = try await engine.objects(database: "nowhere") }
        XCTAssertEqual(nowhere?.kind, .notFound)
    }

    /// Equal values in the column chosen: every row comes once, also without a key and with columns that cannot be sorted by.
    func testThePagesOfAColumnWithEqualValues() async throws {
        let engine = try await connected()
        _ = try await engine.query("""
            CREATE TABLE dbo.[ties'1] (id int, ort nvarchar(20), part int, PRIMARY KEY (part, id));
            INSERT dbo.[ties'1] SELECT TOP 2000 ROW_NUMBER() OVER (ORDER BY (SELECT 1)), NULL, 0 FROM sys.all_columns a CROSS JOIN sys.all_columns b;
            UPDATE dbo.[ties'1] SET ort = CHOOSE(1 + id % 3, N'Kiel', N'Ulm', N'Jena'), part = id % 2;
            CREATE TABLE dbo.ties_bare (ort nvarchar(20), a xml, b text, c geometry, d nvarchar(max), e nvarchar(400), f nvarchar(400), id int);
            INSERT dbo.ties_bare SELECT ort, '<a/>', 'b', geometry::Point(id, 1, 0), REPLICATE(N'd', 100), REPLICATE(N'e', 30), REPLICATE(N'f', 30), id FROM dbo.[ties'1]
            """, database: Self.database, id: "s")
        _ = try await engine.query("CREATE VIEW dbo.ties_seen AS SELECT * FROM dbo.ties_bare", database: Self.database, id: "s")
        for (name, id, ort) in [("ties'1", 0, 1), ("ties_bare", 7, 0), ("ties_seen", 7, 0)] {
            for descending in [false, true] {
                let rows = try await engine.pages(of: name, schema: "dbo", kind: name == "ties_seen" ? .view : .table, order: DbOrder(column: "ort", descending: descending), limit: 500)
                XCTAssertEqual(rows.count, 2000, name)
                XCTAssertEqual(Set(rows.map { $0[id] }).count, 2000, name)
                XCTAssertEqual(rows.first?[ort], descending ? "Ulm" : "Jena", name)
            }
        }
        let long = try await engine.pages(of: "ties_bare", schema: "dbo", order: DbOrder(column: "e"), limit: 500)
        XCTAssertEqual(Set(long.map { $0[7] }).count, 2000, "another column first")
        let refused = await error { _ = try await engine.rows(of: DbObject(schema: "dbo", name: "ties_bare", kind: .table), database: "", order: DbOrder(column: "a"), offset: 0, limit: 10) }
        XCTAssertEqual(refused?.kind, .statement)
        _ = try await engine.query("DROP VIEW dbo.ties_seen; DROP TABLE dbo.ties_bare, dbo.[ties'1]", database: Self.database, id: "s")
    }

    // MARK: values

    /// Every type beside what the server itself makes of it (`CONVERT` in the style nearest to ours; what differs in form only is evened out).
    func testEveryTypeAsTheServerPrintsIt() async throws {
        let engine = try await connected()
        func date(_ text: String) -> String { // "2026-12-27 10:30:00.1230000 +01:00", as .NET's "FFFFFFF"
            var (clock, zone) = (text, "")
            if let space = text.range(of: " [+-]\\d\\d:\\d\\d$", options: .regularExpression) { (clock, zone) = (String(text[..<space.lowerBound]), String(text[space].dropFirst())) }
            if clock.contains(".") { while clock.hasSuffix("0") { clock.removeLast() } }
            if clock.hasSuffix(".") { clock.removeLast() }
            if zone.isEmpty && clock.hasSuffix(" 00:00:00") { clock.removeLast(9) }
            return clock + zone
        }
        func time(_ text: String) -> String { // TimeSpan has seven digits or none
            let parts = text.split(separator: ".")
            guard parts.count == 2, parts[1].contains(where: { $0 != "0" }) else { return String(parts[0]) }
            return parts[0] + "." + parts[1].padding(toLength: 7, withPad: "0", startingAt: 0)
        }
        func same(_ text: String) -> String { text }
        let cases: [(type: String, values: [String], style: Int?, form: (String) -> String)] = [
            ("tinyint", ["0", "255"], nil, same), ("smallint", ["-32768", "32767"], nil, same), ("int", ["-2147483648", "2147483647"], nil, same),
            ("bigint", ["-9223372036854775808", "9223372036854775807"], nil, same), ("bit", ["0", "1"], nil, { $0 == "1" ? "true" : "false" }),
            ("decimal(5,2)", ["-123.45", "0", "0.05"], nil, same), ("numeric(18,0)", ["999999999999999999"], nil, same),
            ("decimal(38,0)", ["-99999999999999999999999999999999999999"], nil, same), ("decimal(38,38)", ["0.12345678901234567890123456789012345678"], nil, same),
            ("decimal(28,10)", ["123456789012345678.0123456789"], nil, same),
            ("money", ["-922337203685477.5808", "922337203685477.5807", "0", "1.5", "-0.0001"], 2, same), ("smallmoney", ["-214748.3648", "12.3"], 2, same),
            ("date", ["'0001-01-01'", "'2024-02-29'", "'1900-03-01'", "'9999-12-31'"], 23, same),
            ("smalldatetime", ["'1900-01-01 00:01'", "'2079-06-06 23:59'", "'2026-12-27'"], 120, date),
            ("datetime", ["'1753-01-01'", "'2026-12-27 10:30:00.123'", "'2026-12-27 10:30:00.997'", "'9999-12-31 23:59:59.997'", "'1899-12-31 12:00'"], 121, date),
            ("datetime2", ["'0001-01-01'", "'2026-12-27 23:59:59.9999999'", "'2000-01-01 00:00:00.0000001'"], 121, date),
            ("datetime2(0)", ["'2026-12-27 10:30:01'"], 121, date), ("datetime2(3)", ["'2026-12-27 10:30:01.120'"], 121, date),
            ("datetimeoffset", ["'2026-12-27 00:30:00.5 +14:00'", "'2026-12-27 23:30:00 -11:30'", "'0001-01-01 14:00 +14:00'", "'2026-12-27 00:00 +00:00'"], 121, date),
            ("datetimeoffset(2)", ["'2026-12-27 10:30:00.25 +05:45'"], 121, date),
            ("time", ["'00:00'", "'23:59:59.9999999'", "'10:30'"], 114, time), ("time(0)", ["'10:30:59'"], 108, time), ("time(4)", ["'10:30:59.1234'"], 121, time),
            ("char(5)", ["'ab'"], nil, same), ("varchar(20)", ["''", "'Größe €'"], nil, same), ("nchar(3)", ["N'漢'"], nil, same),
            ("nvarchar(20)", ["N''", "N'漢字 😀 é'"], nil, same), ("varchar(max)", ["'x'", "''"], nil, same), ("nvarchar(max)", ["N'😀'"], nil, same),
            ("text", ["'Text ä'", "''"], nil, same), ("ntext", ["N'ntext 漢'"], nil, same),
            ("binary(4)", ["0x01"], 1, same), ("varbinary(10)", ["0x", "0xABCDEF"], 1, same), ("varbinary(max)", ["0x00FF"], 1, same),
            ("uniqueidentifier", ["'6F9619FF-8B86-D011-B42D-00C04FC964FF'"], nil, { $0.lowercased() }),
            ("xml", ["N'<a b=\"1\">ä漢<c/></a>'", "''"], nil, same), ("sysname", ["N'name'"], nil, same),
        ]
        var checked = 0
        for (type, values, style, form) in cases {
            for value in values + ["NULL"] {
                let cast = "CAST(\(value) AS \(type))"
                let text = "CONVERT(nvarchar(max), \(cast)\(style.map { ", \($0)" } ?? ""))"
                let variant = ["text", "ntext", "xml", "varchar(max)", "nvarchar(max)", "varbinary(max)"].contains(type) ? "NULL" : "CAST(\(cast) AS sql_variant)"
                let result = try await rows(engine, "SELECT \(cast) a, \(text) b, \(variant) c, \(cast) d")
                guard let row = result.first, row.count == 4 else { return XCTFail("\(type) \(value)") }
                XCTAssertEqual(row[0], row[1].map(form), "\(type) \(value)")
                XCTAssertEqual(row[3], row[0])
                if variant != "NULL" { XCTAssertEqual(row[2], row[0], "\(type) \(value) as sql_variant") }
                checked += 1
            }
        }
        print("types checked: \(checked)")
        let image = try await rows(engine, "SELECT CAST(0x0102 AS image), CAST(NULL AS image), CAST('/1/2/' AS hierarchyid), geometry::Point(1, 2, 0), geography::Point(48, 11, 4326), CAST(NULL AS geometry), CAST(1 AS timestamp), NULL")
        XCTAssertEqual(image, [["0x0102", nil, "0x5B40", "0x00000000010C000000000000F03F0000000000000040", "0xE6100000010C00000000000048400000000000002640", nil, "0x0000000000000001", nil]])
    }

    /// Many values made by the server: floats must read back as the same number, the others be the same text.
    func testManyValuesOfTheServer() async throws {
        let engine = try await connected()
        let sql = """
            SELECT f, CONVERT(varchar(50), f, 3), r, CONVERT(varchar(50), r, 3), m, CONVERT(varchar(50), m, 2), d, CONVERT(varchar(50), d), t, CONVERT(varchar(50), t, 121), g, CONVERT(varchar(50), DATEADD(day, k, CAST('0001-01-01' AS date)), 23), DATEADD(day, k, CAST('0001-01-01' AS date))
            FROM (SELECT TOP 1000 (RAND(CHECKSUM(NEWID())) - 0.5) * POWER(10e0, ABS(CHECKSUM(NEWID())) % 60 - 30) f, CAST((RAND(CHECKSUM(NEWID())) - 0.5) * POWER(10e0, ABS(CHECKSUM(NEWID())) % 30 - 15) AS real) r,
                CAST(CHECKSUM(NEWID()) * 1234.5678 AS money) m, CAST(CHECKSUM(NEWID()) AS decimal(38, 7)) * CHECKSUM(NEWID()) / 977 d,
                DATEADD(ms, ABS(CHECKSUM(NEWID())) % 86400000, DATEADD(day, CHECKSUM(NEWID()) % 50000, CAST('1950-01-01' AS datetime))) t, 1 g, ABS(CHECKSUM(NEWID())) % 3652059 k
                FROM sys.all_columns) x
            """
        let result = try await rows(engine, sql)
        XCTAssertEqual(result.count, 1000)
        for row in result {
            XCTAssertEqual(row[0].flatMap(Double.init), row[1].flatMap(Double.init))
            XCTAssertEqual(row[2].flatMap(Float.init), row[3].flatMap(Float.init))
            XCTAssertEqual(row[4], row[5])
            XCTAssertEqual(row[6], row[7])
            var clock = row[9]!
            while clock.hasSuffix("0") { clock.removeLast() }
            if !clock.hasSuffix(" 00:00:00.") { XCTAssertEqual(row[8], clock.hasSuffix(".") ? String(clock.dropLast()) : clock) }
            XCTAssertEqual(row[12], row[11])
        }
    }

    /// Every collation family's code page: what we make of the bytes beside what the server makes of them.
    func testCodePages() async throws {
        let engine = try await connected()
        let names = try await rows(engine, """
            SELECT MIN(name), CAST(COLLATIONPROPERTY(name, 'CodePage') AS int) FROM sys.fn_helpcollations()
            WHERE COLLATIONPROPERTY(name, 'CodePage') NOT IN (0, 65001)
            GROUP BY COLLATIONPROPERTY(name, 'CodePage'), CASE WHEN name LIKE 'SQL[_]%' THEN name ELSE CAST(COLLATIONPROPERTY(name, 'LCID') AS varchar(20)) END
            """).map { ($0[0]!, Int($0[1]!)!) }
        XCTAssertGreaterThan(names.count, 100)
        let single = "0x" + DbText.hex((0x80...0xFF).map { UInt8($0) })
        var different: [String: Int] = [:]
        for (name, page) in names {
            let isDouble = [932, 936, 949, 950].contains(page)
            // The East Asian ones by characters of theirs, the others by every byte.
            let sql = """
                DECLARE @t table (c varchar(1000) COLLATE \(name)); INSERT @t \(isDouble ? "VALUES (N'aé日本語中文한국어ｱア、。Я漢字')" : "SELECT CAST(\(single) AS varbinary(1000))")
                SELECT c, CAST(c AS nvarchar(1000)) FROM @t
                """
            let result = try await rows(engine, sql)
            guard let ours = result.first?[0], let theirs = result.first?[1] else { return XCTFail(name) }
            if ours == theirs { continue }
            for (a, b) in zip(ours.unicodeScalars, theirs.unicodeScalars) where a != b { different["\(page): \(String(a.value, radix: 16)) – \(String(b.value, radix: 16))", default: 0] += 1 }
        }
        XCTAssertEqual(different, [:])
        let utf8 = try await rows(engine, "DECLARE @t table (c varchar(100) COLLATE Latin1_General_100_CI_AS_SC_UTF8, d char(8) COLLATE Latin1_General_100_CI_AS_SC_UTF8); INSERT @t VALUES (N'ä漢😀', N'é'); SELECT c, d, CAST(c AS sql_variant) FROM @t")
        XCTAssertEqual(utf8.first?.prefix(2), ["ä漢😀", "é      "])
        XCTAssertEqual(utf8.first?[2], "ä漢😀")
    }

    /// Every pair of bytes of the East Asian pages, and every upper byte alone.
    func testEveryPairOfTheDoubleBytePages() async throws {
        let engine = try await connected()
        for (page, name) in [(932, "Japanese_CI_AS"), (936, "Chinese_PRC_CI_AS"), (949, "Korean_Wansung_CI_AS"), (950, "Chinese_Taiwan_Stroke_CI_AS")] {
            var different: [String] = [], same = 0
            for first in stride(from: 0x80, through: 0xFF, by: 5) {
                let result = try await rows(engine, """
                    DECLARE @t table (n int, c varchar(2) COLLATE \(name));
                    WITH b AS (SELECT TOP 256 CAST(ROW_NUMBER() OVER (ORDER BY (SELECT 1)) AS int) - 1 AS v FROM sys.all_columns)
                    INSERT @t SELECT l.v * 256 + t.v, CAST(CASE t.v WHEN 0 THEN CAST(l.v AS binary(1)) ELSE CAST(l.v * 256 + t.v AS binary(2)) END AS varbinary(2))
                    FROM b l, b t WHERE l.v BETWEEN \(first) AND \(min(first + 4, 255)) AND (t.v = 0 OR t.v BETWEEN 64 AND 254);
                    SELECT n, c, CAST(CAST(c AS nvarchar(4)) AS varbinary(8)) FROM @t ORDER BY n
                    """)
                XCTAssertGreaterThan(result.count, 180)
                for row in result {
                    let ours = (row[1] ?? "").utf16.map { String(format: "%04X", $0) }
                    let hex = Array((row[2] ?? "").dropFirst(2))
                    let theirs = stride(from: 0, to: hex.count, by: 4).map { String(hex[($0 + 2)..<($0 + 4)] + hex[$0..<($0 + 2)]).uppercased() }
                    // Its marks for "no character" and the areas for the user's own are not ours, but they are as long.
                    let open = theirs.contains { $0 == "003F" || $0 == "30FB" || ("E000"..."F8EF").contains($0) }
                    if open ? ours.count == theirs.count : ours == theirs { same += open ? 0 : 1 } else {
                        different.append("\(String(Int(row[0]!)!, radix: 16)): \(ours) – \(theirs)")
                    }
                }
            }
            print("page \(page): \(same) characters as the server has them")
            XCTAssertGreaterThan(same, 7000)
            XCTAssertEqual(different, [], "\(page)")
        }
    }

    /// A batch on a slow way, stopped before all of it went out, does nothing.
    func testAStopWhileSendingChangesNothing() async throws {
        let engine = try await connected()
        _ = try await engine.query("DROP TABLE IF EXISTS sent; CREATE TABLE sent (a int)", database: "", id: "q")
        let slow = SqlServerEngine(target()) { SqlServerSlowStream(base: try await NetworkTransport.connect(host: $0, port: $1), milliseconds: 40) }
        try await slow.connect(host: FakeDatabaseHost(trusts: .trustOnce))
        for _ in 0..<5 {
            let task = Task { try await slow.query("INSERT sent VALUES (1) --" + String(repeating: "x", count: 100_000), database: "", id: "long") }
            // Signing in takes a few slow writes too.
            try await Task.sleep(nanoseconds: 900_000_000)
            slow.cancel(id: "long")
            let error = await error { _ = try await task.value }
            XCTAssertEqual(error?.kind, .cancelled)
        }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let count = try await rows(engine, "SELECT COUNT(*) FROM sent")
        XCTAssertEqual(count, [["0"]])
        _ = try await engine.query("DROP TABLE sent", database: "", id: "q")
    }

    /// The person's network goes after an error, then the stop: it ends by itself, after the time the server has for it.
    func testAStopWithoutANetworkBehindAnErrorEnds() async throws {
        let cut = SqlServerSeen<Bool>()
        let engine = SqlServerEngine(target()) { SqlServerCutStream(base: try await NetworkTransport.connect(host: $0, port: $1), cut: cut) }
        try await engine.connect(host: FakeDatabaseHost(trusts: .trustOnce))
        let ended = expectation(description: "ended")
        let result = SqlServerSeen<DatabaseError?>()
        Task {
            result.add(await self.error { _ = try await engine.query("RAISERROR('x', 16, 1) WITH NOWAIT; WAITFOR DELAY '00:00:40'", database: "", id: "long") })
            ended.fulfill()
        }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        cut.add(true)
        engine.cancel(id: "long")
        await fulfillment(of: [ended], timeout: SqlServerConnection.stopSeconds + 3)
        XCTAssertEqual(result.all.first??.kind, .cancelled)
    }

    func testLongValuesAreCut() async throws {
        let engine = try await connected()
        let row = try await rows(engine, """
            SELECT REPLICATE(CAST('a' AS varchar(max)), 3000000), REPLICATE(CAST(N'ä' AS nvarchar(max)), 3000000), CAST(REPLICATE(CAST('b' AS varchar(max)), 3000000) AS varbinary(max)),
                   REPLICATE(CAST('c' AS varchar(max)), 4000), REPLICATE(N'd', 4000), CAST(REPLICATE('e', 64) AS varbinary(64)), CAST(REPLICATE('e', 65) AS varbinary(65)),
                   CAST(REPLICATE(CAST('f' AS varchar(max)), 100000) AS text), 'end'
            """).first ?? []
        XCTAssertEqual(row.count, 9)
        XCTAssertEqual(row[0], String(repeating: "a", count: 4000) + "…")
        XCTAssertEqual(row[1], String(repeating: "ä", count: 4000) + "…")
        XCTAssertEqual(row[2], "0x" + String(repeating: "62", count: 64) + "…")
        XCTAssertEqual(row[3], String(repeating: "c", count: 4000))
        XCTAssertEqual(row[4], String(repeating: "d", count: 4000))
        XCTAssertEqual(row[5], "0x" + String(repeating: "65", count: 64))
        XCTAssertEqual(row[6], "0x" + String(repeating: "65", count: 64) + "…")
        XCTAssertEqual(row[7], String(repeating: "f", count: 4000) + "…")
        XCTAssertEqual(row[8], "end")
        // The same in a table's page, where the server cuts.
        _ = try await engine.query("UPDATE people SET note = REPLICATE(CAST('n' AS varchar(max)), 5000000) WHERE id = 1", database: "", id: "q")
        let page = try await engine.rows(of: DbObject(schema: "dbo", name: "people", kind: .table), database: "", order: DbOrder(column: "id"), offset: 0, limit: 2)
        XCTAssertEqual(page.rows.first?[2], String(repeating: "n", count: 4000) + "…")
        _ = try await engine.query("UPDATE people SET note = NULL", database: "", id: "q")
    }

    // MARK: batches

    func testSeveralResultsAndWords() async throws {
        let engine = try await connected()
        let batch = try await engine.query("""
            SELECT 1 AS a, 2 AS a, 'x'; PRINT N'gedruckt ä'; CREATE TABLE #t (a int NULL, b varchar(5));
            INSERT #t VALUES (1, 'x'), (NULL, 'y'), (3, NULL); UPDATE #t SET b = 'z' OUTPUT inserted.a WHERE a > 0; DELETE #t WHERE a = 77;
            SELECT SUM(a) s FROM #t; RAISERROR('nur ein Hinweis', 5, 1); USE master; SELECT DB_NAME(); SELECT * FROM #t WHERE 1 = 0
            """, database: "", id: "q")
        XCTAssertEqual(batch.results.map(\.columns), [["a", "a", ""], ["a"], ["s"], [""], ["a", "b"]])
        XCTAssertEqual(batch.results.map(\.rows), [[["1", "2", "x"]], [["1"], ["3"]], [["4"]], [["master"]], []])
        XCTAssertEqual(batch.affected, 5)
        XCTAssertEqual(batch.messages.map(\.text).filter { !$0.hasPrefix("Warning") }, ["gedruckt ä", "nur ein Hinweis"])
        let none = try await engine.query("DECLARE @a int = 1", database: "", id: "q")
        XCTAssertEqual(none.results, [])
        XCTAssertNil(none.affected)
        let many = try await engine.query(String(repeating: "SELECT 1; ", count: 25) + "CREATE TABLE after_many (a int)", database: "", id: "q")
        XCTAssertEqual(many.results.count, 20)
        XCTAssertTrue(many.truncated)
        _ = try await engine.query("DROP TABLE after_many", database: "", id: "q")
        // A statement of many packets.
        let long = try await rows(engine, "SELECT LEN(N'" + String(repeating: "ä", count: 60_000) + "')")
        XCTAssertEqual(long, [["60000"]])
        // Nothing stays of the call before.
        let gone = await error { _ = try await engine.query("SELECT * FROM #t", database: "", id: "q") }
        XCTAssertEqual(gone?.kind, .notFound)
    }

    func testErrorsSayWhere() async throws {
        let engine = try await connected()
        func failing(_ sql: String) async -> DatabaseError? { await error { _ = try await engine.query(sql, database: "", id: "q") } }
        let syntax = await failing("SELECT 1\nSELEC 2")
        XCTAssertEqual(syntax?.kind, .statement)
        XCTAssertEqual(syntax?.line, 2)
        XCTAssertEqual(syntax?.serverMessage, "Incorrect syntax near '2'.")
        let division = await failing("SELECT 1\n\nSELECT 1/0\nCREATE TABLE behind (a int)")
        XCTAssertEqual(division?.code, "8134")
        XCTAssertEqual(division?.line, 3)
        let behind = try await rows(engine, "SELECT OBJECT_ID('behind')")
        XCTAssertNotNil(behind.first?[0], "T-SQL goes on behind such an error, and so does the batch")
        _ = try await engine.query("DROP TABLE behind", database: "", id: "q")
        let table = await failing("SELECT * FROM nothing_there")
        XCTAssertEqual(table?.code, "208")
        let inside = await failing("EXEC dbo.fails")
        XCTAssertEqual(inside?.code, "8134")
        XCTAssertNil(inside?.line)
        let go = await failing("DROP TABLE IF EXISTS x\nGO\nGO 5")
        XCTAssertEqual(go?.kind, .statement, "GO is no statement: as with Matgate it goes to the server as typed")
        let fatal = await failing("RAISERROR('end', 20, 1) WITH LOG")
        XCTAssertEqual(fatal?.code, "50000")
    }

    // MARK: stopping

    private func running(_ engine: SqlServerEngine) async throws -> [[String?]] {
        try await rows(engine, "SELECT r.session_id FROM sys.dm_exec_requests r JOIN sys.dm_exec_sessions s ON s.session_id = r.session_id WHERE s.program_name = 'MatGate' AND r.session_id <> @@SPID")
    }

    func testAStatementIsStoppedOnTheServer() async throws {
        let engine = try await connected()
        let statements = ["WAITFOR DELAY '00:01:00'", "SELECT COUNT_BIG(*) FROM sys.all_columns a, sys.all_columns b, sys.all_columns c",
                          "SELECT a.name, b.name FROM sys.all_columns a, sys.all_columns b, sys.all_columns c"]
        for (index, sql) in statements.enumerated() {
            let query = Task { try await engine.query(sql, database: "", id: "long") }
            try await Task.sleep(nanoseconds: 1_500_000_000)
            let before = try await running(engine)
            XCTAssertEqual(before.count, 1, sql)
            let start = ContinuousClock.now
            if index == 0 { query.cancel() } else { engine.cancel(id: "long") }
            do { _ = try await query.value; XCTFail("it was stopped") } catch {
                if index == 0 { XCTAssertTrue(error is CancellationError) } else { XCTAssertEqual((error as? DatabaseError)?.kind, .cancelled); XCTAssertNil((error as? DatabaseError)?.reason, "the server confirmed it") }
            }
            let took = ContinuousClock.now - start
            print("stopped after \(took)")
            XCTAssertLessThan(took, .seconds(5))
            let after = try await running(engine)
            XCTAssertEqual(after, [], sql)
        }
    }

    func testTheConnectionIsUsableAfterAStop() async throws {
        let session = DatabaseSession(target())
        let connection: SqlServerConnection = try await {
            let box = SqlServerSeen<SqlServerConnection>()
            let (server, port, password) = (self.server, self.port, self.password)
            try await session.connect(host: FakeDatabaseHost(trusts: .trustOnce)) {
                box.add(try await SqlServerConnection.open(session, login: Credentials(userName: "sa", password: password), host: server, port: port, database: "") {
                    try await NetworkTransport.connect(host: $0, port: $1)
                })
            }
            return box.all[0]
        }()
        defer { connection.close() }
        let number = try await connection.run("SELECT @@SPID").results.first?.rows
        for _ in 0..<5 {
            let task = Task { try await connection.run("WAITFOR DELAY '00:01:00'") }
            try await Task.sleep(nanoseconds: 300_000_000)
            task.cancel()
            _ = try? await task.value
            let again = try await connection.run("SELECT @@SPID").results.first?.rows
            XCTAssertEqual(again, number)
        }
        // At the moment it ends by itself.
        for index in 0..<40 {
            let task = Task { try await connection.run("WAITFOR DELAY '00:00:00.020'; SELECT 1") }
            try await Task.sleep(nanoseconds: UInt64(15 + index / 2) * 1_000_000)
            task.cancel()
            _ = try? await task.value
            let again = try await connection.run("SELECT @@SPID").results.first?.rows
            XCTAssertEqual(again, number)
        }
        let late = await error { _ = try await connection.run("WAITFOR DELAY '00:01:00'", seconds: 1) }
        XCTAssertEqual(late?.kind, .timeout)
        let after = try await connection.run("SELECT @@SPID").results.first?.rows
        XCTAssertEqual(after, number)
    }

    func testCloseStopsEverything() async throws {
        let engine = try await connected(), other = try await connected()
        let query = Task { try await engine.query("WAITFOR DELAY '00:01:00'", database: "", id: "long") }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        engine.close()
        let error = await error { _ = try await query.value }
        XCTAssertEqual(error?.kind, .cancelled)
        let left = try await running(other)
        XCTAssertEqual(left, [])
    }

    func testADroppedConnection() async throws {
        let engine = try await connected()
        let query = Task { try await engine.query("WAITFOR DELAY '00:01:00'", database: "", id: "long") }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let spid = try await running(engine).first?.first ?? nil
        _ = try await engine.query("KILL \(try XCTUnwrap(spid))", database: "", id: "q")
        let error = await error { _ = try await query.value }
        print("killed: \(error.map(String.init(describing:)) ?? "nothing")")
        XCTAssertEqual(error?.kind, .network)
        let after = try await rows(engine, "SELECT 1")
        XCTAssertEqual(after, [["1"]])
    }

    // MARK: size

    private func memory() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return Int(info.phys_footprint)
    }

    func testManyRowsAreCutWithoutMemory() async throws {
        let engine = try await connected()
        let from = "FROM sys.all_columns a CROSS JOIN sys.all_columns b"
        let before = memory()
        let peak = SqlServerSeen<Int>()
        let watch = Task { while !Task.isCancelled { peak.add(memory()); try? await Task.sleep(nanoseconds: 20_000_000) } }
        let start = ContinuousClock.now
        let batch = try await engine.query("""
            SELECT TOP 100000 ROW_NUMBER() OVER (ORDER BY (SELECT 1)) n, a.name, b.name, a.object_id, CAST(1.5 AS money) m, SYSDATETIME() d, REPLICATE('x', 500) x \(from);
            SELECT 'behind'
            """, database: "", id: "q")
        let took = ContinuousClock.now - start
        watch.cancel()
        let grown = (peak.all.max() ?? 0) - before
        print("100000 rows read past in \(took), memory grew by \(grown / 1024) KB")
        XCTAssertEqual(batch.results.first?.rows.count, 1000)
        XCTAssertEqual(batch.results.first?.truncated, true)
        XCTAssertEqual(batch.results.last?.rows, [["behind"]])
        XCTAssertLessThan(grown, 25 * 1024 * 1024)
    }

    func testCallsBesideEachOther() async throws {
        let engine = try await connected()
        try await withThrowingTaskGroup(of: Int?.self) { group in
            for index in 0..<8 {
                group.addTask { try await engine.query("WAITFOR DELAY '00:00:00.2'; SELECT \(index)", database: "", id: "\(index)").results.first?.rows.first?.first.flatMap { $0 }.flatMap(Int.init) }
            }
            var sum = 0
            for try await one in group { sum += one ?? 0 }
            XCTAssertEqual(sum, 28)
        }
    }
}
