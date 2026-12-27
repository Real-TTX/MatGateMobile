import Foundation

/// An error of a database. `message` is the engine's own, English, for the log: never a password, never a statement, never a value of a row. What the
/// SERVER said is `serverMessage` alone: shown to the person as it is, never logged – it may name values ("Key (mail)=(…) already exists").
public struct DatabaseError: Error, Sendable, Equatable, CustomStringConvertible {
    public enum Kind: Sendable, Equatable {
        /// The user name or password was refused (three times), or this account cannot sign in at all (`reason`).
        case signIn
        /// The certificate was not trusted.
        case certificate
        /// The server offers no encryption and the person did not want to go on without.
        case unencrypted
        /// The server cannot be reached, or the connection broke.
        case network
        /// The server did not finish within the time limit; the statement was stopped.
        case timeout
        /// The account may not do that.
        case denied
        /// The database, table or view is not there.
        case notFound
        /// The server refused the statement: `serverMessage`, `code` and `line` say why.
        case statement
        /// Stopped by the person: `cancel`, `close`, a question answered with no.
        case cancelled
        /// The server wants something this app does not have (`reason`).
        case unsupported
        /// The other side does not speak the protocol as expected, or something else.
        case other
    }

    /// What an engine knows about the cause, for the app to say in the person's language.
    public enum Reason: Sendable, Equatable {
        /// The password has expired or must be changed first.
        case passwordExpired
        case accountLocked
        /// A way to sign in that the app does not have, by the server's name of it ("gss", "auth_gssapi_client", "FEDAUTH").
        case signInMethod(String)
        /// No TLS version in common, or the handshake failed.
        case tlsFailed
        /// A connection before was encrypted, the server now says it cannot: refused without asking.
        case encryptionGone
        /// The host name is not known.
        case unknownHost
        case tooManyConnections
        /// Something answers there, but no such database server.
        case notThisServer
        /// The server is too old, with its version.
        case serverTooOld(String)
        /// The server sent something longer than allowed.
        case tooLarge
        /// Nothing was typed but spaces.
        case noStatement
        /// A name the database cannot have (empty, or with a NUL).
        case invalidName
        /// Called before `connect`.
        case notConnected
        /// Beside `.cancelled` and `.timeout`: the statement was to be stopped, but the server did not confirm it – it could not be told, or it was through
        /// already. The connection is closed; what the statement changes may have been done, or may still be.
        case stopUnconfirmed
        /// This engine does not exist yet.
        case notBuilt
    }

    public var kind: Kind
    public var message: String
    public var reason: Reason?
    public var serverMessage: String?
    /// PostgreSQL's SQLSTATE ("42P01"), the number of MySQL ("1146") and SQL Server ("208").
    public var code: String?
    /// The line of the statement, from 1, where the server says it.
    public var line: Int?

    public init(_ kind: Kind, _ message: String, reason: Reason? = nil, serverMessage: String? = nil, code: String? = nil, line: Int? = nil) {
        self.kind = kind; self.message = message; self.reason = reason
        self.serverMessage = serverMessage.map { DbText.cell($0) }; self.code = code; self.line = line
    }

    /// Without the server's words: this is what lands in a log.
    public var description: String { code.map { "\(message) (\($0))" } ?? message }
}
