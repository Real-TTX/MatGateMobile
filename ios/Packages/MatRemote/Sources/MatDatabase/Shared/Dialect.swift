import Foundation

/// What differs between the servers in the statements the engines write themselves: Matgate's `IDatabaseDialect` with the same SQL.
extension DatabaseKind {
    /// The database of a connection that names none (nil: the server's choice for the login).
    var fallbackDatabase: String? { self == .postgres ? "postgres" : nil }

    var listDatabases: String {
        switch self {
        case .postgres: return "SELECT datname FROM pg_database WHERE NOT datistemplate AND has_database_privilege(datname, 'CONNECT') ORDER BY datname"
        case .mysql: return "SHOW DATABASES"
        case .sqlServer: return "SELECT name FROM sys.databases WHERE HAS_DBACCESS(name) = 1 ORDER BY name"
        }
    }

    /// Schema, name and type of the tables and views. PostgreSQL and SQL Server: of the database the connection is in; MySQL: of `database`.
    func listObjects(database: String) -> String {
        switch self {
        case .postgres:
            return "SELECT table_schema, table_name, table_type FROM information_schema.tables "
                + "WHERE table_schema NOT IN ('pg_catalog', 'information_schema') ORDER BY table_schema, table_name"
        case .mysql:
            return "SELECT TABLE_SCHEMA, TABLE_NAME, TABLE_TYPE FROM information_schema.TABLES "
                + "WHERE TABLE_SCHEMA = \(Self.mysqlLiteral(database)) ORDER BY TABLE_NAME"
        case .sqlServer:
            return "SELECT TABLE_SCHEMA, TABLE_NAME, TABLE_TYPE FROM INFORMATION_SCHEMA.TABLES ORDER BY TABLE_SCHEMA, TABLE_NAME"
        }
    }

    /// An object from a row of `listObjects` ("BASE TABLE", "VIEW", "SYSTEM VIEW", "FOREIGN", …); nil without a name.
    static func object(_ row: [String?]) -> DbObject? {
        guard row.count >= 3, let name = row[1], !name.isEmpty else { return nil }
        let isView = (row[2] ?? "").uppercased().contains("VIEW")
        return DbObject(schema: row[0] ?? "", name: name, kind: isView ? .view : .table)
    }

    /// A name inside a statement, whatever is in it. Throws for what no database can have as a name: nothing, and a NUL (it would end the statement
    /// early on the wire of PostgreSQL).
    func quote(_ identifier: String) throws -> String {
        guard !identifier.isEmpty, !identifier.utf8.contains(0) else {
            throw DatabaseError(.other, "Not a valid name.", reason: .invalidName)
        }
        // By scalars, not by characters: in Swift a quote with a combining accent behind it is another Character than the quote, for the server it is
        // the quote.
        func doubled(_ close: Unicode.Scalar) -> String {
            var text = String.UnicodeScalarView()
            for scalar in identifier.unicodeScalars {
                text.append(scalar)
                if scalar == close { text.append(scalar) }
            }
            return String(text)
        }
        switch self {
        case .postgres: return "\"" + doubled("\"") + "\""
        case .mysql: return "`" + doubled("`") + "`"
        case .sqlServer: return "[" + doubled("]") + "]"
        }
    }

    func table(_ object: DbObject) throws -> String { try quote(object.schema) + "." + quote(object.name) }

    /// Gives the columns of a table and no rows; `table` is quoted.
    func columns(of table: String) -> String { "SELECT * FROM \(table) WHERE 1 = 0" }
    func count(of table: String) -> String { "SELECT COUNT(*) FROM \(table)" }

    /// A page of a table; `table` is quoted, `order` a column it has.
    func page(of table: String, order: DbOrder?, offset: Int, limit: Int) throws -> String {
        let (offset, limit) = (max(0, offset), Self.limit(limit))
        let column = try order.map { try quote($0.column) + ($0.descending ? " DESC" : "") }
        if self == .sqlServer {
            return "SELECT * FROM \(table) ORDER BY \(column ?? "(SELECT NULL)") OFFSET \(offset) ROWS FETCH NEXT \(limit) ROWS ONLY"
        }
        return "SELECT * FROM \(table)\(column.map { " ORDER BY " + $0 } ?? "") LIMIT \(limit) OFFSET \(offset)"
    }

    static func limit(_ limit: Int) -> Int { min(max(limit, 1), DatabaseLimits.rows) }

    /// `order` when the table has a column of exactly that name (byte for byte, as the C#'s ordinal comparison).
    static func order(_ order: DbOrder?, in columns: [String]) -> DbOrder? {
        guard let order, columns.contains(where: { $0.utf8.elementsEqual(order.column.utf8) }) else { return nil }
        return order
    }

    /// A text inside a statement of MySQL as hex: nothing in it can end the literal, whatever the server's `sql_mode` (NO_BACKSLASH_ESCAPES) or
    /// character set.
    static func mysqlLiteral(_ text: String) -> String { "_utf8mb4 X'" + DbText.hex(Array(text.utf8)) + "'" }
}
