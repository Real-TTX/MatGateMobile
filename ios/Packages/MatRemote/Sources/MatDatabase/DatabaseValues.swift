import Foundation

// What an engine gives back: the shapes of Matgate's gateway (`DbObject`, `DbResult`, `DbBatch`) and of the app's `Shared/MatgateData.swift`. The names are
// the gateway's, so that they do not meet the app's own `DatabaseObject`, `DatabaseResult`, … .

public struct DbDatabases: Sendable, Equatable {
    public var names: [String]
    /// The connection's own database (`DatabaseTarget.database`); "" = none is chosen.
    public var current: String
    public init(names: [String], current: String) { self.names = names; self.current = current }
}

/// A table or view.
public struct DbObject: Sendable, Hashable, Identifiable {
    /// The raw values are those of Matgate's answer.
    public enum Kind: String, Sendable { case table, view }
    /// MySQL has no schemas of its own: there it is the database.
    public var schema: String
    public var name: String
    public var kind: Kind
    public var id: String { schema + "." + name }
    public init(schema: String, name: String, kind: Kind) { self.schema = schema; self.name = name; self.kind = kind }
}

public struct DbOrder: Sendable, Hashable {
    public var column: String
    public var descending: Bool
    public init(column: String, descending: Bool = false) { self.column = column; self.descending = descending }
}

/// The columns and rows of one result; a value is its text as Matgate shows it, nil = NULL. Every row has as many values as there are columns.
public struct DbResult: Sendable, Hashable {
    public var columns: [String]
    public var rows: [[String?]]
    /// There were more rows than were kept.
    public var truncated: Bool
    public var elapsedMs: Int
    /// All rows of the table (only `rows`; nil: not counted in time).
    public var total: Int?
    public init(columns: [String] = [], rows: [[String?]] = [], truncated: Bool = false, elapsedMs: Int = 0, total: Int? = nil) {
        self.columns = columns; self.rows = rows; self.truncated = truncated; self.elapsedMs = elapsedMs; self.total = total
    }
}

/// What the server says beside its results: PostgreSQL's NOTICE, SQL Server's PRINT, MySQL's warnings.
public struct DbMessage: Sendable, Hashable {
    public enum Kind: Sendable { case info, warning }
    public var kind: Kind
    public var text: String
    public init(_ text: String, kind: Kind = .info) { self.kind = kind; self.text = text }
}

/// Everything a statement (or several) gave back.
public struct DbBatch: Sendable, Hashable {
    /// The results that have columns, in their order.
    public var results: [DbResult]
    /// The rows changed by all statements together; nil: none said a number.
    public var affected: Int?
    public var messages: [DbMessage]
    /// There were more results than `DatabaseLimits.results`.
    public var truncated: Bool
    public var elapsedMs: Int
    public init(results: [DbResult] = [], affected: Int? = nil, messages: [DbMessage] = [], truncated: Bool = false, elapsedMs: Int = 0) {
        self.results = results; self.affected = affected; self.messages = messages; self.truncated = truncated; self.elapsedMs = elapsedMs
    }
}

/// What is read at most, and how long is waited. The first group is `DatabaseGateway`'s, the second ours: a phone has less memory than a server.
public enum DatabaseLimits {
    /// Rows of one result, and the names of databases.
    public static let rows = 1000
    /// Results of one batch.
    public static let results = 20
    /// Tables and views of a database.
    public static let objects = 20_000
    /// UTF-16 units of a value; "…" follows a longer one.
    public static let cell = 4000
    /// Bytes of a binary value.
    public static let binary = 64
    public static let connectSeconds = 15.0
    /// The columns of a table before its page.
    public static let columnsSeconds = 15.0
    /// The catalogue and a page of rows; what a person typed has no limit.
    public static let statementSeconds = 60.0
    public static let countSeconds = 10.0

    /// Columns of one result: more no server gives.
    public static let columns = 4096
    /// Bytes of the definitions of a result's columns, all together: 4096 of the longest names a server allows.
    public static let columnBytes = 5 * 1024 * 1024
    /// Memory for the values of one batch, all results together; then its results are cut.
    public static let batchBytes = 32 * 1024 * 1024
    public static let messages = 100
    /// Bytes of a UTF-8 value worth keeping (`cell` units have at most three each); the rest is read past (`DbText.cell(utf8:more:)`).
    public static let cellBytes = 3 * (cell + 1)
}
