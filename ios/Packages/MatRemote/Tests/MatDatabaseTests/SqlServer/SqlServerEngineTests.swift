import XCTest
@testable import MatDatabase

final class SqlServerEngineTests: XCTestCase {
    func testItIsNotBuiltYet() async {
        let engine = SqlServerEngine(DatabaseTarget(kind: .sqlServer, host: "127.0.0.1"))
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
