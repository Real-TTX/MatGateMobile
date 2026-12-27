import Foundation

/// MySQL and MariaDB – not built yet: every call throws `.unsupported` with the reason `.notBuilt`.
final class MySQLEngine: DatabaseEngine, @unchecked Sendable {
    private let session: DatabaseSession

    init(_ target: DatabaseTarget) { session = DatabaseSession(target) }

    var security: DatabaseSecurity { session.security }

    private static let notBuilt = DatabaseError(.unsupported, "MySQL and MariaDB: not built yet.", reason: .notBuilt)

    func connect(host: DatabaseHost) async throws { throw Self.notBuilt }
    func databases() async throws -> DbDatabases { throw Self.notBuilt }
    func objects(database: String) async throws -> [DbObject] { throw Self.notBuilt }
    func rows(of object: DbObject, database: String, order: DbOrder?, offset: Int, limit: Int) async throws -> DbResult { throw Self.notBuilt }
    func query(_ sql: String, database: String, id: String) async throws -> DbBatch { throw Self.notBuilt }
    func cancel(id: String) { session.cancel(id) }
    func close() { session.close() }
}
