import CryptoKit
import Foundation
import MatRemoteCore

/// A connection to PostgreSQL (protocol 3.0): encryption, sign-in, statements, and the word that stops one.
///
/// One statement goes through the extended protocol, because there the server can be asked for no more rows than are shown; the rest of its rows is then
/// run through on the server without being sent (`MOVE`). Several at once go through the simple protocol, where all rows come and are read past. Which
/// of the two it is, the server says: nothing here takes SQL apart.
final class PostgresConnection: TextConnection, @unchecked Sendable {
    /// Longer than any message but a row's; of what the server says in words the rest is read past.
    private static let messageBytes = 1 << 20

    private let session: DatabaseSession
    private let stream: ByteStream
    private let reader: DatabaseReader
    private let encrypted: Bool
    /// Where this connection went, for the word that stops it.
    private let address: String?
    // Written while signing in, by the one task that has the connection; read afterwards.
    private var stopKey: [UInt8]?
    private var parameters: [String: String] = [:]

    init(_ session: DatabaseSession, stream: ByteStream, encrypted: Bool) {
        self.session = session; self.stream = stream; self.encrypted = encrypted
        reader = DatabaseReader(stream)
        address = DatabaseSession.address(of: stream)
    }

    static func kind(ofCode code: String) -> DatabaseError.Kind? {
        switch code {
        case "42501": return .denied
        case "42P01", "3F000", "3D000": return .notFound
        default: return nil
        }
    }

    // MARK: - connecting

    static func open(_ session: DatabaseSession, database: String, login: Credentials, readable: PasswordAllowed) async throws -> PostgresConnection {
        for value in [database, login.userName, login.password] where value.utf8.contains(0) {
            throw DatabaseError(.other, "Not a valid name.", reason: .invalidName)
        }
        // Again after a question that took its time (the server hangs up meanwhile); each question is asked once.
        for _ in 0..<3 {
            let (stream, certificate) = try await encryptedOrAllowed(session)
            let connection = PostgresConnection(session, stream: stream, encrypted: certificate != nil)
            do {
                let database = database.isEmpty ? session.target.kind.fallbackDatabase ?? "" : database
                try await connection.signIn(login, database: database, certificate: certificate, readable: readable)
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

    /// A connection inside TLS, with its certificate; without one where the server has no TLS and the person goes on.
    private static func encryptedOrAllowed(_ session: DatabaseSession) async throws -> (StartTLSStream, CertificateInfo?) {
        for _ in 0..<3 {
            let stream = try await session.open()
            do {
                guard try await asksForTLS(stream) else {
                    stream.close()
                    try await session.allowUnencrypted(.data)
                    return (try await session.open(tls: false), nil)
                }
                guard let certificate = try await session.encrypt(stream) else { stream.close(); continue }
                return (stream, certificate)
            } catch {
                stream.close()
                throw error
            }
        }
        throw DatabaseError(.timeout, "The TLS handshake took too long.")
    }

    /// SSLRequest. Read byte for byte: whatever comes behind the answer before TLS begins is refused by the transport.
    private static func asksForTLS(_ stream: ByteStream) async throws -> Bool {
        let answer = try await databaseTimed(DatabaseLimits.connectSeconds, closing: stream) {
            try await stream.write(WireWriter().u32be(8).u32be(80_877_103).bytes)
            return try await stream.readExactly(1)[0]
        }
        switch answer {
        case UInt8(ascii: "S"): return true
        case UInt8(ascii: "N"): return false
        default: throw DatabaseError(.other, "The server does not answer like PostgreSQL.", reason: .notThisServer)
        }
    }

    // MARK: - signing in

    private func signIn(_ login: Credentials, database: String, certificate: CertificateInfo?, readable: PasswordAllowed) async throws {
        let start = WireWriter().u32be(3 << 16)
        for (name, value) in [("user", login.userName), ("database", database), ("application_name", "MatGate"), ("client_encoding", "UTF8")] {
            start.text(name).text(value)
        }
        try await timed { try await self.send([("", start.u8(0).bytes)]) }

        var scram: PostgresScram?
        var isIn = false
        for _ in 0..<1000 { // a server that never comes to an end is none
            let message = try await timed { try await self.next() }
            switch message.type {
            case UInt8(ascii: "E"):
                throw Self.signInError(try await timed { try await self.fields(message) })
            case UInt8(ascii: "R"):
                let body = try await timed { try await self.body(message) }
                guard !isIn else { throw Self.broken("signed in twice.") }
                var reader = Self.reader(body)
                let method = try Self.checked { try reader.u32be() }
                switch method {
                case 0:
                    guard scram?.isFinished ?? true else { throw Self.broken("the server let us in without its proof.") }
                    isIn = true
                case 3:
                    if !encrypted {
                        let wasAllowed = readable.isSet
                        if !wasAllowed { stream.close() }
                        try await session.allowUnencrypted(.password)
                        readable.set()
                        if !wasAllowed { throw SignInAgain() }
                    }
                    try await timed { try await self.send([("p", WireWriter().text(login.password).bytes)]) }
                case 5:
                    let salt = try Self.checked { try reader.bytes(4) }
                    try await timed { try await self.send([("p", WireWriter().text(Self.md5(login, salt: salt)).bytes)]) }
                case 10 where scram == nil:
                    let offered = String(decoding: reader.rest(), as: UTF8.self).split(separator: "\0").map(String.init)
                    let binding = encrypted ? certificate.flatMap { PostgresScram.endPoint($0.der) } : nil
                    guard let new = PostgresScram(offered: offered, password: login.password, binding: binding, encrypted: encrypted) else {
                        throw Self.unsupported(offered.first ?? "SASL")
                    }
                    scram = new
                    let first = WireWriter().text(new.mechanism).u32be(new.first.count).bytes(new.first).bytes
                    try await timed { try await self.send([("p", first)]) }
                case 11 where scram != nil:
                    guard let answer = try scram?.final(reader.rest()) else { continue }
                    try await timed { try await self.send([("p", answer)]) }
                case 12 where scram != nil:
                    try scram?.finish(reader.rest())
                case 2: throw Self.unsupported("kerberos")
                case 7, 8: throw Self.unsupported("gss")
                case 9: throw Self.unsupported("sspi")
                case 10, 11, 12: throw Self.broken("the sign-in is out of order.")
                default: throw Self.unsupported("method \(method)")
                }
            case UInt8(ascii: "K") where isIn:
                let key = try await timed { try await self.body(message) }
                if (8...260).contains(key.count) { stopKey = key }
            case UInt8(ascii: "S"):
                let body = try await timed { try await self.body(message) }
                remember(body)
            case UInt8(ascii: "N"), UInt8(ascii: "v"):
                try await timed { try await self.reader.skip(message.count) }
            case UInt8(ascii: "Z") where isIn:
                try await timed { try await self.reader.skip(message.count) }
                try await setUp()
                return
            default:
                throw isIn ? Self.broken("an unexpected message while signing in.")
                    : DatabaseError(.other, "The server does not answer like PostgreSQL.", reason: .notThisServer)
            }
        }
        throw Self.broken("the sign-in does not end.")
    }

    /// Dates as ISO, whatever the role's setting; the order of day and month in what is typed stays as it is set. And floating point numbers in full: before
    /// PostgreSQL 12 they came rounded to 15 or 6 digits, and a role or database may still have it so. Not in the start message: PgBouncer refuses it there.
    private func setUp() async throws {
        do {
            _ = try await timed { try await self.simple("SET extra_float_digits TO 3", rowLimit: 1) }
        } catch let error as DatabaseError where error.kind == .statement {
            // Something that only speaks PostgreSQL's protocol and does not know it.
        }
        guard let style = parameters["DateStyle"], !style.hasPrefix("ISO") else { return }
        _ = try await timed { try await self.simple("SET DateStyle TO ISO", rowLimit: 1) }
    }

    private static func md5(_ login: Credentials, salt: [UInt8]) -> String {
        func hex(_ bytes: [UInt8]) -> String { DbText.hex(Array(Insecure.MD5.hash(data: Data(bytes)))).lowercased() }
        return "md5" + hex(Array(hex(Array((login.password + login.userName).utf8)).utf8) + salt)
    }

    private static func unsupported(_ method: String) -> DatabaseError {
        DatabaseError(.unsupported, "The server wants a way to sign in that MatGate does not have.", reason: .signInMethod(DbText.cell(method)))
    }

    private static func signInError(_ fields: Fields) -> DatabaseError {
        let code = fields["C"] ?? ""
        let (kind, reason): (DatabaseError.Kind, DatabaseError.Reason?)
        switch code {
        case "28P01": (kind, reason) = (.signIn, nil)
        case "28000", "42501": (kind, reason) = (.denied, nil) // this user, from here, to this database: no other password helps
        case "3D000": (kind, reason) = (.notFound, nil)
        case "53300": (kind, reason) = (.other, .tooManyConnections)
        case let code where code.hasPrefix("57P"): (kind, reason) = (.network, nil) // starting, shutting down
        default: (kind, reason) = (.other, nil)
        }
        return DatabaseError(kind, "The server refused the sign-in.", reason: reason, serverMessage: words(fields), code: fields["C"])
    }

    // MARK: - statements

    func run(_ sql: String, rowLimit: Int, isOwn: Bool) async throws -> DbBatch {
        guard !sql.utf8.contains(0) else { throw DatabaseError(.other, "A statement cannot have a NUL.", reason: .invalidName) }
        if let batch = try await single(sql, rowLimit: rowLimit, isOwn: isOwn) { return batch }
        return try await simple(sql, rowLimit: rowLimit)
    }

    private static let portal = "matgate_rows"

    /// The extended protocol; nil when the text is more than one statement (nothing of it has run then). The server runs a statement it is asked only a part
    /// of without parallel workers: the engine's own, above all the count of a large table, are asked for whole.
    private func single(_ sql: String, rowLimit: Int, isOwn: Bool) async throws -> DbBatch? {
        var collector = ResultCollector(rowLimit: rowLimit)
        // Parse and describe it. Flush, not Sync: all of it stays one transaction, also behind a pooler.
        try await send([("P", WireWriter().text("").text(sql).u16be(0).bytes), ("D", WireWriter().u8(UInt8(ascii: "S")).text("").bytes), ("H", [])])
        var columns: [Column]?
        parsing: while true {
            let message = try await next()
            switch message.type {
            case UInt8(ascii: "1"): try await reader.skip(message.count)
            case UInt8(ascii: "t"):
                var body = Self.reader(try await body(message))
                if try Self.checked({ try body.u16be() }) > 0 { return try await synced() } // "$1": the simple protocol has the clear words
            case UInt8(ascii: "T"):
                columns = try Self.columns(try await body(message))
                break parsing
            case UInt8(ascii: "n"):
                try await reader.skip(message.count)
                break parsing
            case UInt8(ascii: "E"):
                let fields = try await fields(message)
                // "cannot insert multiple commands into a prepared statement": known by the place in the server's source, the words are translated.
                if fields["C"] == "42601", fields["R"] == "exec_parse_message" { return try await synced() }
                throw Self.statementError(fields, sql: sql)
            default: try await aside(message, &collector)
            }
        }

        let bind = WireWriter().text(Self.portal).text("").u16be(0).u16be(0).u16be(0).bytes
        // Without a result, or with one that has rows but no columns ("SELECT FROM t").
        guard let columns, !columns.isEmpty else {
            try await send([("B", bind), ("E", WireWriter().text(Self.portal).u32be(0).bytes), ("S", [])])
            _ = try await results(&collector, sql: sql, columns: columns)
            return collector.finish()
        }
        collector.begin(columns: columns.map(\.name))
        // One more than is shown: so the result knows that it was cut.
        try await send([("B", bind), ("E", WireWriter().text(Self.portal).u32be(isOwn ? 0 : rowLimit + 1).bytes), ("H", [])])
        if try await results(&collector, sql: sql, columns: columns, untilPause: true) {
            // The statement runs to its end (what its functions do and change counts, and so do errors in later rows), but the rows stay there.
            // The last Execute says what kind of statement it was.
            try await send([
                ("P", WireWriter().text("matgate_rest").text("MOVE FORWARD ALL IN \(Self.portal)").u16be(0).bytes),
                ("B", WireWriter().text("").text("matgate_rest").u16be(0).u16be(0).u16be(0).bytes),
                ("E", WireWriter().text("").u32be(0).bytes), ("E", WireWriter().text(Self.portal).u32be(0).bytes), ("S", []),
            ])
            _ = try await results(&collector, sql: sql, columns: columns, sent: rowLimit + 1)
        } else {
            try await send([("S", [])])
            _ = try await results(&collector, sql: sql, columns: columns)
        }
        return collector.finish()
    }

    /// Ends the extended protocol's part; always nil.
    private func synced() async throws -> DbBatch? {
        try await send([("S", [])])
        while true {
            let message = try await next()
            try await reader.skip(message.count)
            if message.type == UInt8(ascii: "Z") { return nil }
        }
    }

    private func simple(_ sql: String, rowLimit: Int) async throws -> DbBatch {
        var collector = ResultCollector(rowLimit: rowLimit)
        try await send([("Q", WireWriter(capacity: sql.utf8.count + 1).text(sql).bytes)])
        _ = try await results(&collector, sql: sql, columns: nil)
        return collector.finish()
    }

    /// Reads what statements give until the server is ready for the next – or, with `untilPause`, until the statement is through (false) or gave as many
    /// rows as it was asked for (true). `sent`: the rows a statement gave before it was asked to go on.
    private func results(_ collector: inout ResultCollector, sql: String, columns known: [Column]?, untilPause: Bool = false,
                         sent: Int? = nil) async throws -> Bool {
        var moved = 0
        var columns = known
        var refused: DatabaseError?
        while true {
            let message = try await next()
            switch message.type {
            case UInt8(ascii: "D"):
                guard let columns, refused == nil else { throw Self.broken("a row without columns.") }
                if collector.keepsRows {
                    collector.row(try await row(message, columns))
                } else {
                    try await reader.skip(message.count)
                    collector.skippedRow()
                }
            case UInt8(ascii: "T"):
                let new = try Self.columns(try await body(message))
                columns = new
                collector.begin(columns: new.map(\.name))
            case UInt8(ascii: "C"):
                let (verb, count) = Self.tag(try await body(message))
                if sent != nil, verb == "MOVE" { moved = count; continue }
                // "INSERT … RETURNING" that was cut: its last count is only of the rows after the MOVE.
                if ["INSERT", "UPDATE", "DELETE", "MERGE", "COPY"].contains(verb) { collector.changed(sent.map { $0 + moved } ?? count) }
                if untilPause { return false }
                collector.end()
                columns = nil
            case UInt8(ascii: "s"):
                try await reader.skip(message.count)
                if untilPause { return true }
            case UInt8(ascii: "Z"):
                try await reader.skip(message.count)
                if let refused { throw refused }
                return false
            case UInt8(ascii: "E"):
                let fields = try await fields(message)
                let error = Self.statementError(fields, sql: sql)
                // Nothing more comes, or nothing more is wanted: the connection goes with the error.
                if untilPause || error.kind == .network || fields["V"] == "FATAL" { throw error }
                if refused == nil { refused = error }
            case UInt8(ascii: "1"), UInt8(ascii: "2"), UInt8(ascii: "3"), UInt8(ascii: "n"), UInt8(ascii: "t"), UInt8(ascii: "I"):
                try await reader.skip(message.count)
            case UInt8(ascii: "G"), UInt8(ascii: "H"), UInt8(ascii: "W"):
                // COPY … FROM STDIN / TO STDOUT: the connection is closed and the server takes everything back.
                throw DatabaseError(.unsupported, "COPY from or to the client is not possible here.")
            default: try await aside(message, &collector)
            }
        }
    }

    /// What the server may say at any time.
    private func aside(_ message: Message, _ collector: inout ResultCollector) async throws {
        switch message.type {
        case UInt8(ascii: "N"):
            let fields = try await fields(message)
            let isWarning = (fields["V"] ?? fields["S"]) == "WARNING"
            if let words = Self.words(fields) { collector.message(words, kind: isWarning ? .warning : .info) }
        case UInt8(ascii: "S"), UInt8(ascii: "A"): try await reader.skip(message.count)
        default: throw Self.broken("an unexpected message.")
        }
    }

    private struct Column {
        var name: String
        var type: UInt32
        var isBinary: Bool
    }

    private static func columns(_ body: [UInt8]) throws -> [Column] {
        var reader = reader(body)
        return try checked {
            let count = Int(try reader.u16be())
            guard count <= DatabaseLimits.columns else { throw DatabaseError.tooLarge(.postgres, "too many columns.") }
            return try (0..<count).map { _ in
                let name = try reader.text()
                try reader.skip(6)
                let type = try reader.u32be()
                try reader.skip(6)
                return Column(name: name, type: type, isBinary: try reader.u16be() != 0)
            }
        }
    }

    private func row(_ message: Message, _ columns: [Column]) async throws -> [String?] {
        var left = message.count - 2
        guard left >= 0 else { throw Self.broken("a row that ends early.") }
        guard Int(try await number(2)) == columns.count else { throw Self.broken("a row that does not fit its columns.") }
        var cells: [String?] = []
        cells.reserveCapacity(columns.count)
        for column in columns {
            left -= 4
            guard left >= 0 else { throw Self.broken("a row that ends early.") }
            let length = Int(Int32(bitPattern: try await number(4)))
            if length == -1 { cells.append(nil); continue }
            guard length >= 0, length <= left else { throw Self.broken("a value longer than its row.") }
            left -= length
            let bytes = try await reader.take(length, keep: DatabaseLimits.cellBytes)
            cells.append(PostgresValues.text(type: column.type, binary: column.isBinary, bytes, count: length))
        }
        guard left == 0 else { throw Self.broken("a row longer than its values.") }
        return cells
    }

    /// "INSERT 0 5", "UPDATE 5", "CREATE TABLE": the first word and the number at the end.
    private static func tag(_ body: [UInt8]) -> (verb: String, count: Int) {
        let words = String(decoding: body.prefix { $0 != 0 }, as: UTF8.self).split(separator: " ")
        return (words.first.map(String.init) ?? "", words.last.flatMap { Int($0) }.map { min(max($0, 0), Int(Int32.max) << 16) } ?? 0)
    }

    // MARK: - the server's words

    private typealias Fields = [Character: String]

    private func fields(_ message: Message) async throws -> Fields {
        let bytes = try await reader.take(message.count, keep: Self.messageBytes)
        var out: Fields = [:]
        for part in bytes.split(separator: 0) {
            let name = Character(Unicode.Scalar(part[part.startIndex]))
            if out[name] == nil { out[name] = String(decoding: part.dropFirst(), as: UTF8.self) }
        }
        return out
    }

    /// Message, detail and hint.
    private static func words(_ fields: Fields) -> String? {
        let lines = ["M", "D", "H"].compactMap { fields[$0] }.map(DbText.cell)
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private static func statementError(_ fields: Fields, sql: String) -> DatabaseError {
        let code = fields["C"] ?? ""
        // The server goes: 57P01 … 57P05 (57014 is a statement that was stopped).
        let kind: DatabaseError.Kind = code.hasPrefix("57P") ? .network : .statement
        let line = fields["P"].flatMap(Int.init).flatMap { $0 > 0 ? DatabaseText.line(ofScalar: $0 - 1, in: sql) : nil }
        return DatabaseError(kind, kind == .network ? "The server ended the connection." : "The server refused the statement.",
                             serverMessage: words(fields), code: fields["C"].map(DbText.cell), line: line)
    }

    // MARK: - messages

    private struct Message { var type: UInt8; var count: Int }

    private func next() async throws -> Message {
        let type = try await reader.byte()
        let length = Int(Int32(bitPattern: try await number(4)))
        guard length >= 4 else { throw Self.broken("a message with an impossible length.") }
        return Message(type: type, count: length - 4)
    }

    private func body(_ message: Message) async throws -> [UInt8] {
        guard message.count <= Self.messageBytes else { throw DatabaseError.tooLarge(.postgres, "a message longer than allowed.") }
        return try await reader.take(message.count)
    }

    private func number(_ bytes: Int) async throws -> UInt32 {
        try await reader.take(bytes).reduce(0) { $0 << 8 | UInt32($1) }
    }

    /// Messages in one piece: type and body; the start message has no type.
    private func send(_ messages: [(type: String, body: [UInt8])]) async throws {
        let out = WireWriter()
        for message in messages {
            guard message.body.count <= Int(Int32.max) - 4 else { throw DatabaseError.tooLarge(.postgres, "the statement is too long.") }
            out.bytes(message.type.utf8).u32be(message.body.count + 4).bytes(message.body)
        }
        try await stream.write(out.bytes)
    }

    private func remember(_ body: [UInt8]) {
        let parts = body.split(separator: 0, omittingEmptySubsequences: false)
        guard parts.count >= 2, parameters.count < 100 else { return }
        parameters[String(decoding: parts[0], as: UTF8.self)] = String(decoding: parts[1], as: UTF8.self)
    }

    private func timed<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) async throws -> T {
        try await databaseTimed(DatabaseLimits.connectSeconds, closing: stream, body)
    }

    private static func broken(_ what: String) -> DatabaseError { .broken(.postgres, what) }
    private static func reader(_ body: [UInt8]) -> WireReader { WireReader(body, endedEarly: "a message that ends early.") }

    private static func checked<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch let error as ProtocolError { throw broken(error.message) }
    }

    // MARK: - the end

    /// CancelRequest: a connection of its own, encrypted when this one is, with the key the server gave this one. The server answers nothing and hangs up
    /// once it passed the word on: whether it stopped anything only the statement's own end tells.
    func stop() async -> Bool {
        guard let key = stopKey else { return false }
        let session = session, encrypted = encrypted, address = address
        _ = try? await databaseRace {
            let stream = try await session.open(tls: encrypted, address: address)
            defer { stream.close() }
            try await databaseTimed(5, closing: stream) {
                if encrypted {
                    guard try await Self.asksForTLS(stream) else { return }
                    _ = try await stream.startTLS()
                }
                try await stream.write(WireWriter().u32be(8 + key.count).u32be(80_877_102).bytes(key).bytes)
                _ = try await stream.read(max: 1)
            }
        }
        return false
    }

    func end() async {
        _ = try? await databaseTimed(2, closing: stream) { try await self.send([("X", [])]) }
        stream.close()
    }

    func abort() { stream.close() }
}

extension WireWriter {
    /// A text and its NUL.
    @discardableResult func text(_ text: String) -> WireWriter { bytes(text.utf8).u8(0) }
}

extension WireReader {
    /// A text up to its NUL.
    mutating func text() throws -> String {
        var ahead = self
        var count = 0
        while try ahead.u8() != 0 { count += 1 }
        defer { try? skip(1) }
        return String(decoding: try bytes(count), as: UTF8.self)
    }
}
