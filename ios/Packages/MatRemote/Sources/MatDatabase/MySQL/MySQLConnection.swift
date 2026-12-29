import Foundation
import MatRemoteCore

/// A connection to MySQL or MariaDB (protocol 10, texts): encryption, sign-in, statements, and the word that stops one. Files of this device are never
/// sent (LOCAL INFILE): the capability is not offered, and a server that asks nevertheless gets a closed connection.
final class MySQLConnection: TextConnection, @unchecked Sendable {
    private static let messageBytes = 1 << 20
    /// utf8mb4_general_ci: the oldest number every server knows; `SET NAMES` then takes the server's own.
    private static let collation: UInt8 = 45

    private enum Capability {
        static let longPassword: UInt32 = 1, foundRows: UInt32 = 2, longFlag: UInt32 = 4, connectWithDatabase: UInt32 = 8
        static let protocol41: UInt32 = 0x200, tls: UInt32 = 0x800, transactions: UInt32 = 0x2000, secureConnection: UInt32 = 0x8000
        static let multiStatements: UInt32 = 0x1_0000, multiResults: UInt32 = 0x2_0000, pluginAuth: UInt32 = 0x8_0000, longAuth: UInt32 = 0x20_0000
    }

    private let session: DatabaseSession
    private let stream: ByteStream
    private let packets: MySQLPackets
    private let login: Credentials
    private let readable: PasswordAllowed
    private let greeting: Greeting
    /// Written while signing in, by the one task that has the connection; read afterwards.
    private var origin: Origin?

    init(_ session: DatabaseSession, stream: ByteStream, packets: MySQLPackets, greeting: Greeting, login: Credentials, readable: PasswordAllowed) {
        self.session = session; self.stream = stream; self.packets = packets; self.greeting = greeting; self.login = login; self.readable = readable
    }

    static func kind(ofCode code: String) -> DatabaseError.Kind? {
        switch code {
        case "1044", "1045", "1142", "1143", "1227", "1370": return .denied
        case "1049", "1146": return .notFound
        default: return nil
        }
    }

    // MARK: - connecting

    static func open(_ session: DatabaseSession, database: String, login: Credentials, readable: PasswordAllowed,
                     address: String? = nil) async throws -> MySQLConnection {
        for value in [database, login.userName, login.password] where value.utf8.contains(0) {
            throw DatabaseError(.other, "Not a valid name.", reason: .invalidName)
        }
        var tls = true
        // Again without the framer for TLS where the server has none, with it when it suddenly has, and after a question that took its time.
        for _ in 0..<5 {
            let stream = try await session.open(tls: tls, address: address)
            do {
                // Before TLS nothing is read ahead: what comes behind the greeting is refused by the transport.
                var packets = MySQLPackets(stream, ahead: !tls)
                let greeting = try await databaseTimed(DatabaseLimits.connectSeconds, closing: stream) { [packets] in try await Self.greeting(packets) }
                let hasTLS = greeting.capabilities & Capability.tls != 0
                if hasTLS != tls {
                    stream.close()
                    if !hasTLS { try await session.allowUnencrypted(.data) }
                    tls = hasTLS
                    continue
                }
                let capabilities = capabilities(greeting, tls: tls, database: database)
                if tls {
                    try await databaseTimed(DatabaseLimits.connectSeconds, closing: stream) { [packets] in
                        try await packets.send(start(capabilities).bytes)
                    }
                    guard try await session.encrypt(stream) != nil else { stream.close(); continue }
                    packets = MySQLPackets(stream, after: packets)
                }
                let connection = MySQLConnection(session, stream: stream, packets: packets, greeting: greeting, login: login, readable: readable)
                try await connection.signIn(database: database, capabilities: capabilities, encrypted: tls)
                return connection
            } catch is SignInAgain {
                stream.close()
            } catch {
                stream.close()
                throw error
            }
        }
        throw DatabaseError(.network, "The server closed the connection while it was being asked about.")
    }

    struct Greeting: Sendable {
        var thread: UInt32
        var capabilities: UInt32
        var salt: [UInt8]
        var plugin: String
    }

    private static func greeting(_ packets: MySQLPackets) async throws -> Greeting {
        try await packets.next()
        let strange = DatabaseError(.other, "The server does not answer like MySQL.", reason: .notThisServer)
        guard packets.count <= 4096 else { throw strange }
        let body = try await packets.rest(limit: 4096)
        if body.first == 0xFF { throw signInError(refusal(body)) }
        guard let version = body.first, version == 9 || version == 10 else { throw strange }
        var reader = reader(body)
        do {
            try reader.skip(1)
            let name = try reader.text()
            let tooOld = DatabaseError(.unsupported, "The server is too old.", reason: .serverTooOld(DbText.cell(name)))
            guard version == 10 else { throw tooOld }
            let thread = try reader.u32()
            var salt = try reader.bytes(8)
            try reader.skip(1)
            var capabilities = UInt32(try reader.u16())
            guard reader.remaining > 0 else { throw tooOld }
            try reader.skip(3)
            capabilities |= UInt32(try reader.u16()) << 16
            guard capabilities & Capability.protocol41 != 0, capabilities & Capability.secureConnection != 0 else { throw tooOld }
            let length = max(13, Int(try reader.u8()) - 8)
            try reader.skip(10)
            salt += try reader.bytes(min(length, reader.remaining))
            if salt.last == 0 { salt.removeLast() }
            var plugin = MySQLAuth.native.rawValue
            if capabilities & Capability.pluginAuth != 0 {
                plugin = String(decoding: reader.rest().prefix { $0 != 0 }, as: UTF8.self) // some servers forget the NUL
            }
            guard salt.count == 20 else { throw strange }
            return Greeting(thread: thread, capabilities: capabilities, salt: salt, plugin: plugin)
        } catch is ProtocolError {
            throw strange
        }
    }

    private static func capabilities(_ greeting: Greeting, tls: Bool, database: String) -> UInt32 {
        var wanted = Capability.longPassword | Capability.longFlag | Capability.protocol41 | Capability.transactions | Capability.secureConnection
            | Capability.multiStatements | Capability.multiResults | Capability.pluginAuth | Capability.longAuth
            | Capability.foundRows // as the gateway: an UPDATE counts the rows it found, also those that had the value before
        if !database.isEmpty { wanted |= Capability.connectWithDatabase }
        if tls { wanted |= Capability.tls }
        return wanted & (greeting.capabilities | Capability.longPassword)
    }

    /// What both the request for TLS and the sign-in begin with.
    private static func start(_ capabilities: UInt32) -> WireWriter {
        WireWriter().u32(capabilities).u32(0x100_0000).u8(collation).zero(23)
    }

    // MARK: - signing in

    private func signIn(database: String, capabilities: UInt32, encrypted: Bool) async throws {
        var salt = greeting.salt
        var way = MySQLAuth(rawValue: greeting.plugin) ?? .native // the server asks for another when the account has one
        let first = try await answer(way, salt: salt, encrypted: encrypted)
        let start = Self.start(capabilities).text(login.userName)
        if capabilities & Capability.longAuth != 0 {
            start.mysqlBytes(first)
        } else {
            guard first.count <= 255 else { throw DatabaseError.tooLarge(.mysql, "the password is too long.") }
            start.u8(first.count).bytes(first)
        }
        if capabilities & Capability.connectWithDatabase != 0 { start.text(database) }
        if capabilities & Capability.pluginAuth != 0 { start.text(way.rawValue) }
        try await timed { [packets] in try await packets.send(start.bytes) }

        for _ in 0..<10 {
            let body = try await timed { [packets] in try await packets.next(); return try await packets.rest(limit: Self.messageBytes) }
            switch body.first {
            case 0x00:
                try await setUp()
                return
            case 0xFF:
                throw Self.signInError(Self.refusal(body))
            case 0xFE: // another way, with a salt of its own
                let parts = body.dropFirst().split(separator: 0, maxSplits: 1, omittingEmptySubsequences: false)
                let name = body.count == 1 ? "mysql_old_password" : String(decoding: parts[0], as: UTF8.self)
                guard let new = MySQLAuth(rawValue: name) else {
                    throw DatabaseError(.unsupported, "The server wants a way to sign in that MatGate does not have.",
                                        reason: .signInMethod(DbText.cell(name)))
                }
                way = new
                salt = parts.count > 1 ? Array(parts[1]) : []
                if salt.last == 0 { salt.removeLast() }
                let next = try await answer(way, salt: salt, encrypted: encrypted)
                try await timed { [packets] in try await packets.send(next) }
            case 0x01:
                let said = Array(body.dropFirst())
                switch (way, said) {
                case (.cachingSha2, [3]): continue // the server knew the proof; its OK follows
                case (.cachingSha2, [4]): // it has to see the password itself once
                    let next = encrypted ? MySQLAuth.readable(login.password) : [2] // 2: the RSA key, please
                    if !encrypted { try await allowReadable() }
                    try await timed { [packets] in try await packets.send(next) }
                case (.cachingSha2, _) where !encrypted, (.sha256, _) where !encrypted:
                    try await allowReadable()
                    let next = try MySQLAuth.encrypted(login.password, salt: salt, key: said)
                    try await timed { [packets] in try await packets.send(next) }
                default: throw Self.broken("an unexpected message while signing in.")
                }
            default: throw Self.broken("an unexpected message while signing in.")
            }
        }
        throw Self.broken("the sign-in does not end.")
    }

    /// Behind SET NAMES a statement that does nothing: MariaDB lets an expired password in and then refuses every statement but SET. The last one takes the
    /// warnings away that ours may have given.
    private func setUp() async throws {
        let names = "SET NAMES utf8mb4; DO 0"
        do {
            origin = Origin(try await timed { try await self.batch("\(names); \(Origin.question("CONNECTION_ID()")); DO 0", rowLimit: 10).0 })
        } catch let error as DatabaseError where error.kind == .statement {
            try await timed { _ = try await self.batch(names, rowLimit: 1) }
        }
        // Something in between that counts its own connections (ProxySQL): the number would mean another one to it than to the server.
        if let id = origin?.thread, UInt32(truncatingIfNeeded: id) != greeting.thread { origin = nil }
    }

    /// The first answer of a way: a proof where there is one.
    private func answer(_ way: MySQLAuth, salt: [UInt8], encrypted: Bool) async throws -> [UInt8] {
        if let proof = way.proof(login.password, salt: salt) { return proof }
        if encrypted { return MySQLAuth.readable(login.password) }
        try await allowReadable()
        return way == .sha256 ? [1] : MySQLAuth.readable(login.password) // 1: the RSA key, please
    }

    /// Without TLS: the server – or one that only pretends to be it – will be able to read the password. The server does not wait for the person: after a
    /// yes the sign-in begins anew.
    private func allowReadable() async throws {
        let wasAllowed = readable.isSet
        if !wasAllowed { stream.close() }
        try await session.allowUnencrypted(.password)
        readable.set()
        if !wasAllowed { throw SignInAgain() }
    }

    private static func signInError(_ refusal: Refusal) -> DatabaseError {
        let (kind, reason): (DatabaseError.Kind, DatabaseError.Reason?)
        switch refusal.code {
        case 1045, 1698: (kind, reason) = (.signIn, nil)
        case 1820, 1862: (kind, reason) = (.signIn, .passwordExpired)
        case 3118, 4151: (kind, reason) = (.signIn, .accountLocked)
        case 1044, 1129, 1130: (kind, reason) = (.denied, nil)
        case 1049: (kind, reason) = (.notFound, nil)
        case 1040, 1203, 1226: (kind, reason) = (.other, .tooManyConnections)
        case 1053: (kind, reason) = (.network, nil)
        default: (kind, reason) = (.other, nil)
        }
        return DatabaseError(kind, "The server refused the sign-in.", reason: reason, serverMessage: refusal.words, code: String(refusal.code))
    }

    // MARK: - statements

    func run(_ sql: String, rowLimit: Int, isOwn: Bool) async throws -> DbBatch {
        var (batch, warnings) = try await batch(sql, rowLimit: rowLimit)
        // Only the last statement's are still there.
        if warnings > 0, let said = try? await self.batch("SHOW WARNINGS LIMIT \(DatabaseLimits.messages)", rowLimit: DatabaseLimits.messages).0.results.first {
            batch.messages = said.rows.compactMap { row in
                guard row.count == 3, let text = row[2] else { return nil }
                return DbMessage(text, kind: row[0] == "Note" ? .info : .warning)
            }
        }
        return batch
    }

    /// All statements of a text; and how many warnings the last one gave.
    private func batch(_ sql: String, rowLimit: Int) async throws -> (DbBatch, Int) {
        try await packets.send([3] + Array(sql.utf8), anew: true)
        var collector = ResultCollector(rowLimit: rowLimit)
        var isFirst = true
        while true {
            try await packets.next()
            let first = try await packets.byte()
            let end: (warnings: Int, goesOn: Bool)
            switch first {
            case 0x00:
                let changed = try await packets.number(packets.byte()) ?? 0
                _ = try await packets.number(packets.byte())
                let status = try await packets.take(4, keep: 4)
                collector.changed(Int(clamping: changed))
                end = (Int(status[2]) | Int(status[3]) << 8, status[0] & 8 != 0)
            case 0xFF:
                throw Self.statementError(try await refusal(), sql: isFirst ? sql : nil)
            case 0xFB:
                throw DatabaseError(.unsupported, "LOAD DATA LOCAL is not possible here.")
            default:
                guard let count = try await packets.number(first), (1...UInt64(DatabaseLimits.columns)).contains(count) else {
                    throw DatabaseError.tooLarge(.mysql, "too many columns.")
                }
                end = try await result(Int(count), &collector, sql: isFirst ? sql : nil)
            }
            isFirst = false
            if !end.goesOn { return (collector.finish(), end.warnings) }
        }
    }

    private func result(_ count: Int, _ collector: inout ResultCollector, sql: String?) async throws -> (warnings: Int, goesOn: Bool) {
        var columns: [MySQLValues.Column] = []
        var left = DatabaseLimits.columnBytes
        for _ in 0..<count {
            try await packets.next()
            let definition = try await packets.rest(limit: min(left, Self.messageBytes))
            left -= definition.count
            columns.append(try Self.column(definition))
        }
        try await packets.next()
        guard try await packets.byte() == 0xFE else { throw Self.broken("columns without an end.") }
        collector.begin(columns: columns.map(\.name))

        while true {
            try await packets.next()
            let first = try await packets.byte()
            if first == 0xFF { throw Self.statementError(try await refusal(), sql: sql) }
            if first == 0xFE, packets.count < 9 {
                let status = try await packets.take(4, keep: 4)
                collector.end()
                return (Int(status[0]) | Int(status[1]) << 8, status[2] & 8 != 0)
            }
            guard collector.keepsRows else { collector.skippedRow(); continue } // `next` reads past it
            var cells: [String?] = []
            cells.reserveCapacity(count)
            for (index, column) in columns.enumerated() {
                let head = index == 0 ? first : try await packets.byte()
                guard let length = try await packets.number(head) else { cells.append(nil); continue }
                let bytes = try await packets.take(length, keep: DatabaseLimits.cellBytes)
                cells.append(MySQLValues.text(column, bytes, count: Int(clamping: length)))
            }
            collector.row(cells)
        }
    }

    private static func column(_ body: [UInt8]) throws -> MySQLValues.Column {
        var reader = reader(body)
        do {
            for _ in 0..<4 { _ = try reader.mysqlText() } // catalogue, database, table and its own name
            let name = try reader.mysqlText()
            _ = try reader.mysqlText()
            _ = try reader.mysqlNumber()
            let charset = try reader.u16(), length = try reader.u32(), type = try reader.u8(), flags = try reader.u16()
            return MySQLValues.Column(name: name, type: type, charset: charset, length: length, isUnsigned: flags & 0x20 != 0)
        } catch let error as ProtocolError {
            throw broken(error.message)
        }
    }

    // MARK: - the server's words

    private struct Refusal { var code: Int; var words: String }

    /// Of a message whose first byte (0xFF) was read; what is longer than the server's own limit (512 bytes) by far is read past.
    private func refusal() async throws -> Refusal {
        Self.refusal([0xFF] + (try await packets.rest(limit: Self.messageBytes)))
    }

    private static func refusal(_ body: [UInt8]) -> Refusal {
        guard body.count >= 3 else { return Refusal(code: 0, words: "") }
        let text = body.dropFirst(3)
        // "#42S02" before the words; not in what is said before the greeting.
        let words = text.first == UInt8(ascii: "#") && text.count >= 6 ? text.dropFirst(6) : text
        return Refusal(code: Int(body[1]) | Int(body[2]) << 8, words: String(decoding: words, as: UTF8.self))
    }

    /// `sql`: the text when the refused statement is its first – the server counts the lines from each statement's own beginning.
    private static func statementError(_ refusal: Refusal, sql: String?) -> DatabaseError {
        if refusal.code == 1820 { return signInError(refusal) }
        // 1053 the server goes, 1927 the connection was ended by somebody
        let isGone = refusal.code == 1053 || refusal.code == 1927
        var line: Int?
        if let sql, refusal.code == 1064 || refusal.code == 1149,
           let number = Int(refusal.words.reversed().prefix { $0.isASCII && $0.isNumber }.reversed().map(String.init).joined()), number > 0 {
            // "… at line 3", in every language at the end; the server drops the spaces and lines before the statement first.
            let blank = sql.unicodeScalars.prefix { $0.value == 32 || (9...13).contains($0.value) }.count
            let (sum, overflow) = number.addingReportingOverflow(DatabaseText.line(ofScalar: blank, in: sql) - 1)
            line = overflow ? nil : sum
        }
        return DatabaseError(isGone ? .network : .statement, isGone ? "The server ended the connection." : "The server refused the statement.",
                             serverMessage: refusal.words, code: String(refusal.code), line: line)
    }

    // MARK: - the end

    /// Ends the connection with its statement (KILL) – not only the statement (KILL QUERY), which would miss a batch between two of its statements or before
    /// the first. Nothing else runs on this connection, and what it had not committed is taken back.
    ///
    /// The number of a connection holds for one server only, and the same address may lead to another (HAProxy before a Galera cluster): there it would be
    /// somebody else's. So the word goes out only where this very connection is found; else false – the next try may get to the right one.
    func stop() async -> Bool {
        guard let origin else { return false }
        let session = session, login = login, readable = readable, address = DatabaseSession.address(of: stream)
        return (try? await databaseRace {
            let other = try await Self.open(session, database: "", login: login, readable: readable, address: address)
            let isStopped = try? await other.timed {
                guard Origin(try await other.batch(Origin.question("\(origin.thread)"), rowLimit: 10).0) == origin else { return false }
                _ = try await other.batch("KILL \(origin.thread)", rowLimit: 1)
                return true
            }
            await other.end()
            return isStopped ?? false
        }) ?? false
    }

    /// Which connection of which server this is: the server's names, and where the server sees the connection come from.
    struct Origin: Equatable, Sendable {
        let thread: UInt64
        private let from: String
        private let server: [[String?]]

        /// `SHOW` leaves out what a server does not have (`server_uuid` is MySQL's, `server_uid` MariaDB's); one's own connections everybody may see.
        static func question(_ thread: String) -> String {
            "SHOW GLOBAL VARIABLES WHERE Variable_name IN ('hostname', 'port', 'server_uuid', 'server_uid'); "
                + "SELECT ID, HOST FROM information_schema.PROCESSLIST WHERE ID = \(thread)"
        }

        init?(_ answer: DbBatch) {
            guard answer.results.count == 2, !answer.results[0].rows.isEmpty, answer.results[1].rows.count == 1,
                  let row = answer.results.last?.rows.first, row.count == 2, let id = row[0], let thread = UInt64(id), let from = row[1] else { return nil }
            self.thread = thread; self.from = from; server = answer.results[0].rows
        }
    }

    func end() async {
        _ = try? await databaseTimed(2, closing: stream) { [packets] in try await packets.send([1], anew: true) }
        stream.close()
    }

    func abort() { stream.close() }

    // MARK: - helpers

    private func timed<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) async throws -> T {
        try await databaseTimed(DatabaseLimits.connectSeconds, closing: stream, body)
    }

    private static func reader(_ body: [UInt8]) -> WireReader { WireReader(body, endedEarly: "a message that ends early.") }
    private static func broken(_ what: String) -> DatabaseError { .broken(.mysql, what) }
}
