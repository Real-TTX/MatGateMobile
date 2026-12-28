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

    func testAPage() throws {
        let order = DbOrder(column: "id", descending: true)
        XCTAssertEqual(try DatabaseKind.postgres.page(of: "\"s\".\"t\"", order: nil, offset: 0, limit: 100), "SELECT * FROM \"s\".\"t\" LIMIT 100 OFFSET 0")
        XCTAssertEqual(try DatabaseKind.mysql.page(of: "`s`.`t`", order: order, offset: 200, limit: 100),
                       "SELECT * FROM `s`.`t` ORDER BY `id` DESC LIMIT 100 OFFSET 200")
        XCTAssertEqual(try DatabaseKind.sqlServer.page(of: "[s].[t]", order: nil, offset: 5, limit: 10),
                       "SELECT * FROM [s].[t] ORDER BY (SELECT NULL) OFFSET 5 ROWS FETCH NEXT 10 ROWS ONLY")
        XCTAssertEqual(try DatabaseKind.sqlServer.page(of: "[s].[t]", order: DbOrder(column: "id"), offset: -5, limit: 0),
                       "SELECT * FROM [s].[t] ORDER BY [id] OFFSET 0 ROWS FETCH NEXT 1 ROWS ONLY")
        XCTAssertTrue(try DatabaseKind.postgres.page(of: "t", order: nil, offset: 0, limit: .max).contains("LIMIT 1000 "))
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
