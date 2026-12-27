import XCTest
@testable import MatDatabase

final class EnginesTests: XCTestCase {
    func testEveryKindHasItsEngine() {
        XCTAssertTrue(DatabaseEngines.make(DatabaseTarget(kind: .postgres, host: "h")) is PostgresEngine)
        XCTAssertTrue(DatabaseEngines.make(DatabaseTarget(kind: .mysql, host: "h")) is MySQLEngine)
        XCTAssertTrue(DatabaseEngines.make(DatabaseTarget(kind: .sqlServer, host: "h")) is SqlServerEngine)
    }
}
