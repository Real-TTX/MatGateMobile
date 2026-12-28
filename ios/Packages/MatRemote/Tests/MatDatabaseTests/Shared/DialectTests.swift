import XCTest
@testable import MatDatabase

final class DialectTests: XCTestCase {
    func testNamesAreQuotedPerServer() throws {
        XCTAssertEqual(try DatabaseKind.postgres.quote("Kun\"den"), "\"Kun\"\"den\"")
        XCTAssertEqual(try DatabaseKind.mysql.quote("a`; DROP TABLE x; --"), "`a``; DROP TABLE x; --`")
        XCTAssertEqual(try DatabaseKind.sqlServer.quote("a]b[c"), "[a]]b[c]")
        XCTAssertEqual(try DatabaseKind.postgres.table(DbObject(schema: "public", name: "Straße", kind: .table)), "\"public\".\"Straße\"")
    }

    /// In Swift `"` and a combining accent are one Character, which is not `"`: quoted by characters, the name would end early on the server.
    func testAQuoteBehindACombiningAccentIsDoubledToo() throws {
        for (kind, close) in [(DatabaseKind.postgres, "\""), (.mysql, "`"), (.sqlServer, "]")] {
            let quoted = try kind.quote("a" + close + "\u{301} x")
            XCTAssertEqual(quoted.unicodeScalars.filter { String($0) == close }.count, kind == .sqlServer ? 3 : 4, kind.rawValue)
        }
    }

    func testImpossibleNamesAreRefused() {
        for kind in DatabaseKind.allCases {
            for name in ["", "a\0b"] {
                XCTAssertThrowsError(try kind.quote(name)) { XCTAssertEqual(($0 as? DatabaseError)?.reason, .invalidName) }
            }
        }
    }

    func testAPage() {
        XCTAssertEqual(DatabaseKind.postgres.page(of: "\"s\".\"t\"", order: [], offset: 0, limit: 100), "SELECT * FROM \"s\".\"t\" LIMIT 100 OFFSET 0")
        XCTAssertEqual(DatabaseKind.mysql.page(of: "`s`.`t`", order: ["`ort` DESC", "`id`"], offset: 200, limit: 100),
                       "SELECT * FROM `s`.`t` ORDER BY `ort` DESC, `id` LIMIT 100 OFFSET 200")
        XCTAssertEqual(DatabaseKind.sqlServer.page(of: "[s].[t]", order: [], offset: 5, limit: 10),
                       "SELECT * FROM [s].[t] ORDER BY (SELECT NULL) OFFSET 5 ROWS FETCH NEXT 10 ROWS ONLY")
        XCTAssertEqual(DatabaseKind.sqlServer.page(of: "[s].[t]", order: ["[id]"], offset: -5, limit: 0),
                       "SELECT * FROM [s].[t] ORDER BY [id] OFFSET 0 ROWS FETCH NEXT 1 ROWS ONLY")
        XCTAssertTrue(DatabaseKind.postgres.page(of: "t", order: [], offset: 0, limit: .max).contains("LIMIT 1000 "))
    }

    /// Behind the column chosen something that tells equal rows apart: the key, else what the server has.
    func testTheOrderOfThePages() async throws {
        let object = DbObject(schema: "s", name: "t'1", kind: .table), columns = ["ort", "id", "x]"]
        func order(_ kind: DatabaseKind, _ by: String?, _ answers: [[[String?]]], _ failure: DatabaseError? = nil) async throws -> [String] {
            var answers = answers
            return try await kind.rowOrder(of: object, by: by.map { DbOrder(column: $0, descending: true) }, columns: columns) { sql in
                XCTAssertFalse(sql.contains("t'1"), "quoted: \(sql)")
                if let failure { throw failure }
                return answers.isEmpty ? [] : answers.removeFirst()
            }
        }
        for (kind, ort, id) in [(DatabaseKind.postgres, "\"ort\" DESC", "\"id\""), (.mysql, "`ort` DESC", "`id`"), (.sqlServer, "[ort] DESC", "[id]")] {
            var terms = try await order(kind, "ort", [[["id", "stored"]]])
            XCTAssertEqual(terms, [ort, id])
            terms = try await order(kind, "id", [[["id", "stored"]]])
            XCTAssertEqual(terms, [id + " DESC"], "never twice")
            terms = try await order(kind, nil, [[["id", "stored"]]])
            XCTAssertEqual(terms, [id])
            terms = try await order(kind, nil, [])
            XCTAssertEqual(terms, [])
        }
        let place = try await order(.postgres, "ort", [[[nil, "stored"]]])
        XCTAssertEqual(place, ["\"ort\" DESC", "\"s\".\"t'1\".tableoid", "\"s\".\"t'1\".ctid"])
        let whole = try await order(.postgres, "ort", [[[nil, ""]]])
        XCTAssertEqual(whole, ["\"ort\" DESC", "(\"s\".\"t'1\".*)::text"])
        let hash = try await order(.mysql, "ort", [[["id2"]]])
        XCTAssertEqual(hash, ["`ort` DESC", "SHA1(CONCAT(IFNULL(SHA1(`ort`), '-'), IFNULL(SHA1(`id`), '-'), IFNULL(SHA1(`x]`), '-')))"], "a key of another table is none")
        let narrow = try await order(.sqlServer, "ort", [[], [["id", "4"], ["ort", "80"], ["x]", "7996"], ["y", "7997"]]])
        XCTAssertEqual(narrow, ["[ort] DESC", "[id]", "[x]]]"], "not every long column")
        let refused = try await order(.sqlServer, "ort", [], DatabaseError(.denied, "no"))
        XCTAssertEqual(refused, ["[ort] DESC"])
        do {
            _ = try await order(.mysql, "ort", [], DatabaseError(.cancelled, "stopped"))
            XCTFail("a stop is a stop")
        } catch { XCTAssertEqual((error as? DatabaseError)?.kind, .cancelled) }
    }

    func testOnlyAColumnOfTheTableOrders() {
        let columns = ["id", "Name", "\u{E9}"]
        XCTAssertEqual(DatabaseKind.order(DbOrder(column: "Name"), in: columns), DbOrder(column: "Name"))
        XCTAssertNil(DatabaseKind.order(DbOrder(column: "name"), in: columns))
        XCTAssertNil(DatabaseKind.order(DbOrder(column: "id; DROP TABLE x"), in: columns))
        XCTAssertNil(DatabaseKind.order(DbOrder(column: "e\u{301}"), in: columns), "equal for Swift, another column for the server")
        XCTAssertNil(DatabaseKind.order(nil, in: columns))
    }

    func testTheCatalogue() {
        XCTAssertTrue(DatabaseKind.mysql.listObjects(database: "x' OR '1'='1").contains("TABLE_SCHEMA = _utf8mb4 X'7827204F52202731273D2731' ORDER"))
        XCTAssertEqual(DatabaseKind.object(["public", "kunden", "BASE TABLE"]), DbObject(schema: "public", name: "kunden", kind: .table))
        XCTAssertEqual(DatabaseKind.object(["information_schema", "x", "SYSTEM VIEW"])?.kind, .view)
        XCTAssertNil(DatabaseKind.object(["public", nil, "VIEW"]))
        XCTAssertNil(DatabaseKind.object(["public"]))
    }

    func testTheKinds() {
        XCTAssertEqual(DatabaseKind.allCases.map(\.rawValue), ["postgres", "mysql", "mssql"])
        XCTAssertEqual(DatabaseKind.allCases.map { DatabaseTarget(kind: $0, host: "h").effectivePort }, [5432, 3306, 1433])
        XCTAssertEqual(DatabaseTarget(kind: .mysql, host: "h", port: 3307).effectivePort, 3307)
    }
}
