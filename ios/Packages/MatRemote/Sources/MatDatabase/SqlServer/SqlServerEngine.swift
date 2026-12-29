import Foundation
import MatRemoteCore

/// SQL Server over TDS 7.4 (MS-TDS), our own code: docs/MATGATE.md › 17. Every call has a connection of its own.
final class SqlServerEngine: DatabaseEngine, @unchecked Sendable {
    private let session: DatabaseSession
    private let dial: SqlServerConnection.Dial
    /// Tests only: TDS 8 from the start.
    private let strict: Bool

    init(_ target: DatabaseTarget, strict: Bool = false, dial: @escaping SqlServerConnection.Dial = SqlServerEngine.connect) {
        session = DatabaseSession(target)
        self.strict = strict
        self.dial = dial
    }

    /// Without `tls:`, so with backpressure: the TLS is our own (`SqlServerTLSStream`).
    @Sendable private static func connect(host: String, port: Int) async throws -> ByteStream {
        try await databaseRace(late: { $0.close() }) {
            try await NetworkTransport.connect(host: host, port: port, timeout: .seconds(DatabaseLimits.connectSeconds)) as ByteStream
        }
    }

    var security: DatabaseSecurity { session.security }

    func connect(host: DatabaseHost) async throws {
        try await session.connect(host: host) { try await self.open("").close() }
    }

    func databases() async throws -> DbDatabases {
        let batch = try await call("") { try await $0.run(DatabaseKind.sqlServer.listDatabases, seconds: DatabaseLimits.statementSeconds) }
        let names = (batch.results.first?.rows ?? []).compactMap { $0.first ?? nil }.filter { !$0.isEmpty }
        return DbDatabases(names: names, current: session.target.database)
    }

    func objects(database: String) async throws -> [DbObject] {
        let batch = try await call(database) {
            try await $0.run(DatabaseKind.sqlServer.listObjects(database: database), seconds: DatabaseLimits.statementSeconds, rowLimit: DatabaseLimits.objects)
        }
        return (batch.results.first?.rows ?? []).compactMap(DatabaseKind.object)
    }

    func rows(of object: DbObject, database: String, order: DbOrder?, offset: Int, limit: Int) async throws -> DbResult {
        let kind = DatabaseKind.sqlServer
        let table = try kind.table(object)
        return try await call(database) { connection in
            let columns = try await connection.run(kind.columns(of: table), seconds: DatabaseLimits.columnsSeconds).results.first?.columns ?? []
            let order = try await kind.rowOrder(of: object, by: DatabaseKind.order(order, in: columns), columns: columns) {
                try await connection.run($0, seconds: DatabaseLimits.columnsSeconds).results.first?.rows ?? []
            }
            let page = kind.page(of: table, order: order, offset: offset, limit: limit)
            // The server cuts long values itself, behind what is shown of them. Not for what a person typed: there it could cut what a statement stores.
            let batch = try await connection.run("SET TEXTSIZE \(Self.pageTextSize); " + page, seconds: DatabaseLimits.statementSeconds,
                                                 rowLimit: DatabaseKind.limit(limit))
            guard var result = batch.results.first else { throw SqlServerReader.broken }
            do {
                let count = try await connection.run(kind.count(of: table), seconds: DatabaseLimits.countSeconds)
                result.total = count.results.first?.rows.first?.first.flatMap { $0 }.flatMap(Int.init)
            } catch let error as DatabaseError where error.kind != .network {
                // Too many to count in time: it does without the number.
            }
            return result
        }
    }

    /// More bytes than any value keeps (`SqlServerType`).
    static let pageTextSize = 16_384

    func query(_ sql: String, database: String, id: String) async throws -> DbBatch {
        guard sql.contains(where: { !$0.isWhitespace }) else { throw DatabaseError(.statement, "Nothing was typed.", reason: .noStatement) }
        return try await call(database, id: id) { try await $0.run(sql) }
    }

    func cancel(id: String) { session.cancel(id) }
    func close() { session.close() }

    // MARK: -

    private func call<T: Sendable>(_ database: String, id: String? = nil, _ body: @escaping @Sendable (SqlServerConnection) async throws -> T) async throws -> T {
        try await session.run(id: id) {
            let connection = try await self.open(database)
            defer { connection.close() }
            return try await body(connection)
        }
    }

    /// A signed-in connection in `database` ("" = the connection's own, or the login's).
    private func open(_ database: String) async throws -> SqlServerConnection {
        let target = session.target
        let chosen = database.allSatisfy(\.isWhitespace) ? target.database.allSatisfy(\.isWhitespace) ? "" : target.database : database
        let (host, instance) = SqlServerBrowser.split(target.host)
        return try await session.signIn { [session, dial, strict] login in
            // With a port the instance is only a name, as with SqlClient.
            let port = instance.isEmpty || target.port > 0 ? target.effectivePort : try await SqlServerBrowser.find(host: host, instance: instance)
            return try await SqlServerConnection.open(session, login: login, host: host, port: port, database: chosen, strict: strict, dial: dial)
        }
    }
}
