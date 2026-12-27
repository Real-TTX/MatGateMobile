import XCTest
@testable import MatDatabase

final class PostgresEngineTests: XCTestCase {
    func testItIsNotBuiltYet() async {
        let engine = PostgresEngine(DatabaseTarget(kind: .postgres, host: "127.0.0.1"))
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
