import Foundation

/// PostgreSQL over its protocol 3.0 (`PostgresConnection`): a connection per call.
final class PostgresEngine: DatabaseEngine, @unchecked Sendable {
    private let session: DatabaseSession
    private let calls: TextEngine<PostgresConnection>

    init(_ target: DatabaseTarget) {
        let session = DatabaseSession(target), readable = PasswordAllowed()
        self.session = session
        calls = TextEngine(session: session) { database, login in
            try await PostgresConnection.open(session, database: database, login: login, readable: readable)
        }
    }

    var security: DatabaseSecurity { session.security }

    func connect(host: DatabaseHost) async throws { try await calls.connect(host: host) }
    func databases() async throws -> DbDatabases { try await calls.databases() }
    func objects(database: String) async throws -> [DbObject] { try await calls.objects(database: database) }
    func rows(of object: DbObject, database: String, order: DbOrder?, offset: Int, limit: Int) async throws -> DbResult {
        try await calls.rows(of: object, database: database, order: order, offset: offset, limit: limit)
    }
    func query(_ sql: String, database: String, id: String) async throws -> DbBatch { try await calls.query(sql, database: database, id: id) }
    func cancel(id: String) { session.cancel(id) }
    func close() { session.close() }
}
