import Darwin
import Foundation
import MatRemoteCore
import XCTest
@testable import MatDatabase

/// The throwaway servers of the live tests (docs/MATGATE.md › 17): `MATGATE_LIVE_DB=<host>`; their passwords are invented and stand here.
enum LiveDatabase {
    static let postgresTLS = 14840, postgresPlain = 14841, mysqlTLS = 14842, mysqlPlain = 14843, mysqlOther = 14844

    static func target(_ kind: DatabaseKind, port: Int, user: String = "demo", password: String? = nil, database: String = "demo",
                       rule: DatabaseTarget.CertificateRule = .ignore) throws -> DatabaseTarget {
        guard let host = ProcessInfo.processInfo.environment["MATGATE_LIVE_DB"] else { throw XCTSkip("MATGATE_LIVE_DB") }
        return DatabaseTarget(kind: kind, host: host, port: port, userName: user, password: password ?? (kind == .postgres ? "pg-test-pw" : "my-test-pw"),
                              database: database, certificateRule: rule)
    }

    /// An engine that is connected; to a server without TLS the person says yes to everything.
    static func engine(_ kind: DatabaseKind, port: Int, user: String = "demo", password: String? = nil, database: String = "demo") async throws -> DatabaseEngine {
        let engine = DatabaseEngines.make(try target(kind, port: port, user: user, password: password, database: database))
        try await engine.connect(host: FakeDatabaseHost(unencrypted: true))
        return engine
    }

    /// The memory of this process as iOS counts it.
    static var footprint: Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return Int(info.phys_footprint)
    }

    /// The most memory `body` took on top of what was there.
    static func growth(_ body: () async throws -> Void) async rethrows -> Int {
        let before = footprint
        let watcher = Task.detached { () -> Int in
            var most = 0
            while !Task.isCancelled {
                most = max(most, footprint)
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
            return most
        }
        try await body()
        watcher.cancel()
        return await watcher.value - before
    }
}

extension DatabaseEngine {
    /// Every row of a table as the browser reads it: page after page.
    func pages(of name: String, schema: String, kind: DbObject.Kind = .table, order: DbOrder?, limit: Int = 100) async throws -> [[String?]] {
        var rows: [[String?]] = []
        while true {
            let page = try await self.rows(of: DbObject(schema: schema, name: name, kind: kind), database: "", order: order, offset: rows.count, limit: limit)
            rows += page.rows
            if page.rows.count < limit { return rows }
        }
    }
}

func databaseError(_ body: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async -> DatabaseError? {
    do {
        try await body()
        XCTFail("nothing was thrown", file: file, line: line)
        return nil
    } catch {
        XCTAssertTrue(error is DatabaseError, "\(type(of: error))", file: file, line: line)
        return error as? DatabaseError
    }
}

/// Looks at the certificate for a while before it says yes.
final class SlowHost: DatabaseHost, @unchecked Sendable {
    private let seconds: Double, answer: TrustDecision
    private let lock = NSLock()
    private var asked = 0
    init(seconds: Double, answer: TrustDecision) { self.seconds = seconds; self.answer = answer }
    var questions: Int { lock.withLock { asked } }

    func credentials(_ request: CredentialRequest) async -> Credentials? { nil }
    func allowUnencrypted(_ request: UnencryptedRequest) async -> Bool { false }
    func trust(_ certificate: CertificateInfo) async -> TrustDecision {
        lock.withLock { asked += 1 }
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        return answer
    }
}
