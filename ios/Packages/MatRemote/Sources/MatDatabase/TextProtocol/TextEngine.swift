import Foundation
import MatRemoteCore

/// A signed-in connection of PostgreSQL or MySQL, for one call of the contract.
protocol TextConnection: AnyObject, Sendable {
    /// Runs a text of one or more statements to its end. Not stoppable by itself (`TextEngine.run`). `isOwn`: a statement of the engine's own, which
    /// gives few rows by itself – the server need not be asked for fewer.
    func run(_ sql: String, rowLimit: Int, isOwn: Bool) async throws -> DbBatch
    /// Has the server stop what this connection runs, over another connection; within a few seconds, never throwing. True: the server said that it does –
    /// false when it said nothing, or could not be told.
    func stop() async -> Bool
    /// Says goodbye and closes.
    func end() async
    /// Closes at once.
    func abort()
    /// What a refused statement of the catalogue or of a page of rows was refused for.
    static func kind(ofCode code: String) -> DatabaseError.Kind?
}

/// The calls of the contract for the two servers that are alike in them; `open` gives a connection to a database, signed in.
struct TextEngine<Connection: TextConnection>: Sendable {
    let session: DatabaseSession
    let open: @Sendable (_ database: String, _ login: Credentials) async throws -> Connection

    func connect(host: DatabaseHost) async throws {
        try await session.connect(host: host) { try await with("") { _ in } }
    }

    func databases() async throws -> DbDatabases {
        try await session.run {
            try await with("") { connection in
                let batch = try await own(connection, session.target.kind.listDatabases)
                let names = batch.results.first?.rows.compactMap { $0.first ?? nil }.filter { !$0.isEmpty } ?? []
                return DbDatabases(names: names, current: session.target.database)
            }
        }
    }

    func objects(database: String) async throws -> [DbObject] {
        try await session.run {
            let database = database.isEmpty ? session.target.database : database
            return try await with(database) { connection in
                let batch = try await own(connection, session.target.kind.listObjects(database: database), rowLimit: DatabaseLimits.objects)
                return batch.results.first?.rows.compactMap(DatabaseKind.object) ?? []
            }
        }
    }

    func rows(of object: DbObject, database: String, order: DbOrder?, offset: Int, limit: Int) async throws -> DbResult {
        try await session.run {
            let kind = session.target.kind
            let table = try kind.table(object)
            return try await with(database) { connection in
                let columns = try await own(connection, kind.columns(of: table), seconds: DatabaseLimits.columnsSeconds).results.first?.columns ?? []
                let order = try await kind.rowOrder(of: object, by: DatabaseKind.order(order, in: columns), columns: columns) {
                    try await own(connection, $0, seconds: DatabaseLimits.columnsSeconds).results.first?.rows ?? []
                }
                let sql = kind.page(of: table, order: order, offset: offset, limit: limit)
                var page = try await own(connection, sql, rowLimit: DatabaseKind.limit(limit)).results.first ?? DbResult(columns: columns)
                do {
                    let count = try await own(connection, kind.count(of: table), seconds: DatabaseLimits.countSeconds)
                    page.total = count.results.first?.rows.first?.first.flatMap { $0 }.flatMap(Int.init)
                } catch let error as DatabaseError where error.kind != .cancelled {
                    // Too many to count in time: the page does without the number.
                }
                return page
            }
        }
    }

    func query(_ sql: String, database: String, id: String) async throws -> DbBatch {
        guard sql.unicodeScalars.contains(where: { !$0.properties.isWhitespace }) else {
            throw DatabaseError(.other, "There is no statement.", reason: .noStatement)
        }
        return try await session.run(id: id) {
            try await with(database) { try await run($0, sql, seconds: nil, rowLimit: DatabaseLimits.rows, isOwn: false) }
        }
    }

    /// Does `body` on a connection of its own to `database` ("" = the connection's own).
    private func with<T: Sendable>(_ database: String, _ body: @escaping @Sendable (Connection) async throws -> T) async throws -> T {
        try await session.signIn { login in
            let connection = try await open(database.isEmpty ? session.target.database : database, login)
            do {
                let value = try await body(connection)
                await connection.end()
                return value
            } catch {
                connection.abort()
                throw error
            }
        }
    }

    private func run(_ connection: Connection, _ sql: String, seconds: Double?, rowLimit: Int, isOwn: Bool) async throws -> DbBatch {
        try await databaseStoppable(seconds: seconds, stop: { await connection.stop() }, abort: { connection.abort() }) {
            try await connection.run(sql, rowLimit: rowLimit, isOwn: isOwn)
        }
    }

    /// A statement of the engine's own: what is refused is said as what it means there.
    private func own(_ connection: Connection, _ sql: String, seconds: Double = DatabaseLimits.statementSeconds,
                     rowLimit: Int = DatabaseLimits.rows) async throws -> DbBatch {
        do {
            return try await run(connection, sql, seconds: seconds, rowLimit: rowLimit, isOwn: true)
        } catch var error as DatabaseError {
            if error.kind == .statement, let kind = error.code.flatMap(Connection.kind(ofCode:)) { error.kind = kind }
            error.line = nil // of a statement the person never saw
            if error.reason == .stopUnconfirmed { error.reason = nil } // it changes nothing
            throw error
        }
    }
}

extension DatabaseSession {
    /// TLS on a connection of `open()`; its certificate. Nil: begin anew with a new connection, because the person looked at the certificate for longer than
    /// the server waits (MySQL ten seconds for all of the sign-in); it is trusted now.
    func encrypt(_ stream: StartTLSStream) async throws -> CertificateInfo? {
        let started = ContinuousClock.now
        var tookLong: Bool { ContinuousClock.now - started > .seconds(5) }
        do {
            let peer = try await databaseRace { try await stream.startTLS() }
            secured(peer.info)
            return tookLong ? nil : peer.info
        } catch {
            stream.close()
            guard let error = error as? ScreenError, error.kind == .network else { throw error }
            switch try await openQuestion() {
            case true?: return nil
            case false?: throw DatabaseError(.certificate, "The server's certificate was refused.")
            case nil: if tookLong, error.tlsStatus == nil { return nil }
            }
            throw error
        }
    }
}

/// Thrown while signing in when the server's readable password was allowed by the person, or a question took so long that the server may have hung up:
/// begin anew with a new connection.
struct SignInAgain: Error {}

extension DatabaseError {
    static func broken(_ kind: DatabaseKind, _ what: String) -> DatabaseError {
        DatabaseError(.other, "\(kind == .postgres ? "PostgreSQL" : "MySQL"): \(what)")
    }
    static func tooLarge(_ kind: DatabaseKind, _ what: String) -> DatabaseError {
        var error = broken(kind, what)
        error.reason = .tooLarge
        return error
    }
}

/// A flag the connections of an engine share: the person allowed the password to go readable.
final class PasswordAllowed: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

enum DatabaseText {
    /// The line (from 1) of the character `offset` (from 0) of a text; a line ends with LF, CR LF or CR.
    static func line(ofScalar offset: Int, in text: String) -> Int {
        var line = 1, before: Unicode.Scalar?
        for scalar in text.unicodeScalars.prefix(max(0, offset)) {
            if scalar == "\n" ? before != "\r" : scalar == "\r" { line += 1 }
            before = scalar
        }
        return line
    }
}
