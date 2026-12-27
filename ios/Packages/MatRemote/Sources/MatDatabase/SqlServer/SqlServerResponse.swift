import Foundation

/// An error or a word of the server (the tokens ERROR and INFO).
struct SqlServerMessage: Equatable {
    var number: Int
    /// 0…10 are informations, 11 on errors, 20 on end the connection.
    var severity: Int
    var text: String
    var procedure: String
    /// From 1; inside the procedure when one is named.
    var line: Int
    /// The server hangs up behind it.
    var isFatal: Bool { severity >= 20 }
}

/// What a message of the server says, token by token (MS-TDS 2.2.7): the answer to a login or to a batch.
struct SqlServerResponse {
    var collector: ResultCollector
    var errors: [SqlServerMessage] = []
    var loggedIn = false
    var serverVersion = ""
    /// The next message of a Windows sign-in.
    var challenge: [UInt8]?
    /// Sign in at another place (Azure, a listener of an availability group).
    var route: (host: String, port: Int)?
    var packetSize: Int?
    /// The server stopped what ran.
    var stopped = false
    /// The last statement did not come to its end: an error, or broken off by a stop, whose own answer then follows in a message of its own.
    var brokenOff = false
    private var types: [SqlServerType] = []

    init(collector: ResultCollector = ResultCollector()) { self.collector = collector }

    /// Reads a message to its end.
    mutating func read(_ reader: SqlServerReader) async throws {
        reader.beginMessage()
        while try await !reader.atEnd() {
            let token = try await reader.nextU8()
            switch token {
            case 0xD1: try await row(reader, withNulls: false)
            case 0xD2: try await row(reader, withNulls: true)
            case 0x81: try await columns(reader)
            case 0xFD, 0xFE, 0xFF: try await done(reader)
            case 0xAA, 0xAB: try await message(reader, isError: token == 0xAA)
            case 0xE3: try await change(reader)
            case 0xAD: try await acknowledged(reader)
            case 0xAE:
                while true {
                    if try await reader.nextU8() == 0xFF { break }
                    try await reader.skip(Int(reader.nextU32()))
                }
            case 0xED: challenge = try await reader.next(reader.nextU16())
            case 0xEE: throw DatabaseError(.unsupported, "The server wants a sign-in this app does not have.", reason: .signInMethod("FEDAUTH"))
            case 0xA4, 0xA5, 0xA9: try await reader.skip(reader.nextU16()) // the names of tables, how columns came about, the order
            case 0x79: try await reader.skip(4) // a procedure's return value
            case 0xE4: try await reader.skip(Int(reader.nextU32()))
            case 0xAC: // an output parameter
                try await reader.skip(2)
                _ = try await reader.shortText()
                try await reader.skip(7)
                _ = try await SqlServerType.read(reader).value(reader, keep: false)
            default: throw SqlServerReader.broken
            }
        }
    }

    private mutating func columns(_ reader: SqlServerReader) async throws {
        let count = try await reader.nextU16()
        if count == 0xFFFF { return }
        guard count <= DatabaseLimits.columns else { throw SqlServerReader.tooLarge }
        types = []
        var names: [String] = []
        for _ in 0..<count {
            try await reader.skip(6) // the user's type, flags
            let type = try await SqlServerType.read(reader)
            if type.hasTableName {
                for _ in 0..<(try await reader.nextU8()) { try await reader.skip(reader.nextU16() * 2) }
            }
            types.append(type)
            names.append(try await reader.shortText())
        }
        collector.begin(columns: names)
    }

    private mutating func row(_ reader: SqlServerReader, withNulls: Bool) async throws {
        guard !types.isEmpty else { throw SqlServerReader.broken }
        let nulls = withNulls ? try await reader.next((types.count + 7) / 8) : []
        let keep = collector.keepsRows
        var cells: [String?] = []
        if keep { cells.reserveCapacity(types.count) }
        for (index, type) in types.enumerated() {
            let isNull = withNulls && nulls[index / 8] & (1 << (index % 8)) != 0
            let value = isNull ? nil : try await type.value(reader, keep: keep)
            if keep { cells.append(value) }
        }
        if keep { collector.row(cells) } else { collector.skippedRow() }
    }

    private mutating func done(_ reader: SqlServerReader) async throws {
        try await reader.need(12)
        let status = reader.u16(), command = reader.u16(), count = reader.u64()
        // The rows of a SELECT are no rows changed – as SqlClient's RecordsAffected.
        if status & 0x10 != 0 && command != 0xC1 { collector.changed(Int(clamping: count)) }
        if status & 0x20 != 0 { stopped = true } else { brokenOff = status & 0x02 != 0 }
        collector.end()
        types = []
    }

    private mutating func message(_ reader: SqlServerReader, isError: Bool) async throws {
        try await reader.skip(2)
        let number = Int(Int32(bitPattern: try await reader.nextU32()))
        try await reader.need(2)
        _ = reader.u8() // the state: which place in the server said it
        let severity = Int(reader.u8())
        let text = try await reader.longText()
        _ = try await reader.shortText()
        let procedure = try await reader.shortText()
        let line = Int(Int32(bitPattern: try await reader.nextU32()))
        if isError {
            let error = SqlServerMessage(number: number, severity: severity, text: text, procedure: procedure, line: line)
            // Ten are enough, but the one that ended the connection is always among them.
            if errors.count < 10 { errors.append(error) } else if error.isFatal { errors[9] = error }
        } else if number != 5701 && number != 5703 { // "Changed database context to …", "Changed language setting to …": Management Studio hides them too
            collector.message(text, kind: severity > 0 ? .warning : .info)
        }
    }

    private mutating func change(_ reader: SqlServerReader) async throws {
        let length = try await reader.nextU16()
        guard length > 0 else { throw SqlServerReader.broken }
        let bytes = try await reader.next(length)
        switch bytes[0] {
        case 4: // the packets' size, as a number in words
            guard length > 1, 2 + Int(bytes[1]) * 2 <= length else { throw SqlServerReader.broken }
            let text = String(decoding: Array(bytes[2..<(2 + Int(bytes[1]) * 2)]).utf16Units, as: UTF16.self)
            guard let size = Int(text), SqlServerPacket.sizes.contains(size) else { throw SqlServerReader.broken }
            packetSize = size
        case 20: // length, protocol (0: TCP), port, the server's name
            guard length >= 8, bytes[3] == 0 else { throw SqlServerReader.broken }
            let port = Int(bytes[4]) | Int(bytes[5]) << 8, units = Int(bytes[6]) | Int(bytes[7]) << 8
            guard port > 0, units > 0, 8 + units * 2 <= length else { throw SqlServerReader.broken }
            route = (String(decoding: Array(bytes[8..<(8 + units * 2)]).utf16Units, as: UTF16.self), port)
        default: break // database, language, collation, transactions
        }
    }

    private mutating func acknowledged(_ reader: SqlServerReader) async throws {
        let length = try await reader.nextU16()
        let bytes = try await reader.next(length)
        // Interface, the version of TDS (big endian), the program's name, its version.
        guard length >= 10, 6 + Int(bytes[5]) * 2 + 4 <= length else { throw SqlServerReader.broken }
        let version = bytes.suffix(4).map(Int.init)
        serverVersion = "\(version[0]).\(version[1]).\(version[2] << 8 | version[3])"
        // 7.2 is SQL Server 2005: the tokens above are its. 0x08 is TDS 8.
        guard bytes[1] >= 0x72 || bytes[1] == 0x08 else {
            throw DatabaseError(.unsupported, "The server is too old.", reason: .serverTooOld(serverVersion))
        }
        loggedIn = true
    }

    // MARK: - errors

    /// The server's refusal in the contract's words, nil when it refused nothing.
    func error(login: Bool) -> DatabaseError? {
        // 3621: "The statement has been terminated."
        guard let first = errors.first(where: \.isFatal) ?? errors.first(where: { $0.number != 3621 }) ?? errors.first else { return nil }
        var (kind, message, reason) = (DatabaseError.Kind.statement, "The server refused the statement.", DatabaseError.Reason?.none)
        // The sign-in's own numbers only there: a linked server may say them in the middle of a statement.
        switch (first.number, login) {
        case (18456, true), (18452, true), (18470, true): (kind, message) = (.signIn, "The server refused the login.")
        case (18486, true): (kind, message, reason) = (.signIn, "The account is locked.", .accountLocked)
        case (18487, true), (18488, true): (kind, message, reason) = (.signIn, "The password has expired or must be changed.", .passwordExpired)
        case (4060, _), (911, _), (208, _), (4902, _), (3701, _): (kind, message) = (.notFound, "The server does not know that, or this account may not see it.")
        case (229, _), (230, _), (262, _), (297, _), (300, _), (916, _), (15247, _), (17892, _), (40615, _):
            (kind, message) = (.denied, "This account may not do that.")
        case (10928, _), (10929, _), (17809, _): (kind, message, reason) = (.network, "The server takes no more connections.", .tooManyConnections)
        case (596, _), (6005, _): (kind, message) = (.network, "The server ended the connection.") // KILL, shutdown
        default: if login { (kind, message) = (.other, "The server refused the connection.") }
        }
        return DatabaseError(kind, message, reason: reason, serverMessage: errors.map(\.text).joined(separator: "\n"), code: String(first.number),
                             line: !login && first.procedure.isEmpty && first.line > 0 ? first.line : nil)
    }

    /// The connection broke while a batch ran, before the server had said the end of it. When the server had not said that it hangs up, an error before
    /// is only one the batch may have gone on behind: then the lost connection is what has to be said, with the server's words beside it.
    func lost(_ cause: Error) -> Error {
        if errors.contains(where: \.isFatal), let error = error(login: false) { return error }
        guard let refused = error(login: false) else { return cause }
        return DatabaseError(.network, "The connection broke behind an error; whether the rest of the batch ran is not known.",
                             serverMessage: refused.serverMessage, code: refused.code)
    }
}
