import XCTest
@testable import MatDatabase

final class MySQLEngineTests: XCTestCase {
    func testItIsNotBuiltYet() async {
        let engine = MySQLEngine(DatabaseTarget(kind: .mysql, host: "127.0.0.1"))
        do {
            try await engine.connect(host: FakeDatabaseHost())
            XCTFail("nothing is there")
        } catch {
            XCTAssertEqual((error as? DatabaseError)?.reason, .notBuilt)
        }
        XCTAssertFalse(engine.security.isEncrypted)
        engine.close()
    }
}
