import Foundation

/// The order of a table's pages. A server gives rows that are equal in the column chosen in any order, and in another one for every page: without something
/// behind the column that tells them apart, rows would come twice and others never.
extension DatabaseKind {
    /// What stands behind ORDER BY for a page (nothing: the server's own order). `ask` runs a statement of the catalogue on the page's connection.
    /// - With a primary key: the key, also when no column was chosen (the pages are then in its order, and the index gives them).
    /// - Without one, behind a column: PostgreSQL the place of the row, of a view the whole row; MySQL a hash of the row; SQL Server the columns that can be
    ///   sorted by, the narrow ones first, up to a limit.
    func rowOrder(of object: DbObject, by order: DbOrder?, columns: [String], ask: (String) async throws -> [[String?]]) async throws -> [String] {
        func rows(_ sql: String) async throws -> [[String?]] {
            do {
                return try await ask(sql)
            } catch let error as DatabaseError where [.statement, .denied, .notFound].contains(error.kind) {
                return [] // a server without this catalogue: the page comes all the same
            }
        }
        func others(_ names: [String]) throws -> [String] {
            // (SQL Server refuses a column that is named twice)
            try names.filter { name in order.map { !$0.column.utf8.elementsEqual(name.utf8) } ?? true }.map(quote)
        }
        let first = try order.map { [try quote($0.column) + ($0.descending ? " DESC" : "")] } ?? []

        let found = try await rows(key(of: object))
        let key = found.compactMap { $0.first ?? nil }
        if !key.isEmpty, key.allSatisfy({ name in columns.contains { $0.utf8.elementsEqual(name.utf8) } }) { return first + (try others(key)) }
        guard let order else { return [] }

        let table = try table(object)
        switch self {
        case .postgres:
            let isStored = found.contains { $0.count > 1 && $0[1] == "stored" }
            return first + (isStored ? [table + ".tableoid", table + ".ctid"] : ["(" + table + ".*)::text"])
        case .mysql:
            // One hash of all: many long columns would be more than the server's memory for sorting holds.
            return first + ["SHA1(CONCAT(" + (try columns.map { "IFNULL(SHA1(\(try quote($0))), '-')" }.joined(separator: ", ")) + "))"]
        case .sqlServer:
            let sortable = try await rows(sortableColumns(of: object)).compactMap { row -> (name: String, bytes: Int)? in
                guard row.count > 1, let name = row[0], let bytes = row[1].flatMap(Int.init) else { return nil }
                return (name, bytes)
            }
            var left = Self.sortedBytes
            var names: [String] = []
            for column in sortable where !column.name.utf8.elementsEqual(order.column.utf8) {
                left -= column.bytes
                guard left >= 0 else { break }
                names.append(column.name)
            }
            return first + (try others(names))
        }
    }

    /// Of the columns behind the one chosen: SQL Server's documentation has 8060 for all (2022 takes more, tried).
    private static let sortedBytes = 8000

    /// The columns of the primary key, in its order. PostgreSQL: a second column says "stored" for what has rows of its own (no view, no foreign table).
    /// A parent of inherited tables has no key here: it holds for its own rows only.
    private func key(of object: DbObject) throws -> String {
        switch self {
        case .postgres:
            return "SELECT a.attname, CASE WHEN c.relkind IN ('r', 'm', 'p') THEN 'stored' ELSE '' END FROM pg_catalog.pg_class c "
                + "JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace "
                + "LEFT JOIN pg_catalog.pg_constraint k ON k.conrelid = c.oid AND k.contype = 'p' AND NOT (c.relkind = 'r' AND c.relhassubclass) "
                + "LEFT JOIN pg_catalog.pg_attribute a ON a.attrelid = c.oid AND a.attnum = ANY (k.conkey) "
                + "WHERE n.nspname = \(Self.postgresLiteral(object.schema)) AND c.relname = \(Self.postgresLiteral(object.name)) "
                + "ORDER BY position(' ' || a.attnum || ' ' IN ' ' || array_to_string(k.conkey, ' ') || ' ')"
        case .mysql:
            // (compared as bytes too: `Kunden` and `kunden` may be two tables)
            return "SELECT COLUMN_NAME FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = \(Self.mysqlLiteral(object.schema)) "
                + "AND TABLE_NAME = \(Self.mysqlLiteral(object.name)) AND CAST(TABLE_NAME AS BINARY) = X'\(DbText.hex(Array(object.name.utf8)))' "
                + "AND INDEX_NAME = 'PRIMARY' ORDER BY SEQ_IN_INDEX"
        case .sqlServer:
            return "SELECT c.name FROM sys.indexes i JOIN sys.index_columns k ON k.object_id = i.object_id AND k.index_id = i.index_id "
                + "JOIN sys.columns c ON c.object_id = k.object_id AND c.column_id = k.column_id "
                + "WHERE i.is_primary_key = 1 AND k.key_ordinal > 0 AND i.object_id = \(try sqlServerObject(object)) ORDER BY k.key_ordinal"
        }
    }

    /// SQL Server: name and bytes of the columns with a plain type of a limited length (not `text`, `xml`, `geometry`, `nvarchar(max)` …), the narrow ones first.
    private func sortableColumns(of object: DbObject) throws -> String {
        "SELECT name, max_length FROM sys.columns WHERE object_id = \(try sqlServerObject(object)) AND max_length > 0 "
            + "AND system_type_id IN (36, 40, 41, 42, 43, 48, 52, 56, 58, 59, 60, 61, 62, 104, 106, 108, 122, 127, 165, 167, 173, 175, 189, 231, 239) ORDER BY max_length, column_id"
    }

    private func sqlServerObject(_ object: DbObject) throws -> String {
        var text = String.UnicodeScalarView()
        for scalar in try table(object).unicodeScalars {
            text.append(scalar)
            if scalar == "'" { text.append(scalar) }
        }
        return "OBJECT_ID(N'" + String(text) + "')"
    }

    /// A text inside a statement of PostgreSQL, whatever its `standard_conforming_strings`.
    private static func postgresLiteral(_ text: String) -> String { "convert_from(decode('" + DbText.hex(Array(text.utf8)) + "', 'hex'), 'UTF8')" }
}
