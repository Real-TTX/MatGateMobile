import Foundation
import MatRemoteCore

/// A database server this device speaks to itself (docs/MATGATE.md › 17, "Databases of the device itself"): one contract for PostgreSQL,
/// MySQL/MariaDB and SQL Server – what Matgate's `Mat.Remote/Database/DatabaseGateway` is there, in the scope of the app's database browser: look at
/// everything, run SQL, stop it.
///
/// **Calls stand alone**, as the gateway's: none finds a session's state (a `SET`, a temporary table, an open transaction) of the one before. Calls may
/// come from any task and run beside each other – a table can be read while a statement runs. An engine takes a connection per call for that, signed
/// in with what the person gave once.
///
/// **Errors** are `DatabaseError` (and `CancellationError`, when the calling task was cancelled); nothing else leaves an engine.
///
/// **Stopping**: `cancel(id:)`, a cancelled calling task, a time limit and `close` all stop the statement ON THE SERVER, not only the waiting for it. When
/// the server did not confirm that (it takes no second connection, say), the error of `query` carries the reason `.stopUnconfirmed` – also instead of a
/// `CancellationError` –, and the app must say that the statement may be carried out nevertheless.
///
/// **Limits** are `DatabaseLimits`; what is longer is cut and says so (`DbResult.truncated`, "…" in a cell). What the limits leave out is read past,
/// never kept. Every length of the wire is checked before it is believed.
public protocol DatabaseEngine: AnyObject, Sendable {
    /// Connects and signs in once, asking `host` for what is missing or refused (three tries). Called once, before everything else. The engine keeps
    /// `host` strongly until `close` and asks it again only when something changed (another certificate, the login refused later).
    func connect(host: DatabaseHost) async throws
    /// Whether the connection is encrypted and what the certificate was worth – of the newest connection, after `connect`.
    var security: DatabaseSecurity { get }
    /// The databases the login may open, sorted by the server, and the connection's own.
    func databases() async throws -> DbDatabases
    /// The tables and views of a database ("" = the connection's own).
    func objects(database: String) async throws -> [DbObject]
    /// A page of a table's or view's rows, sorted by `order` when the table has a column of exactly that name (else unsorted: a name from outside is
    /// never written into a statement unchecked), and the number of all its rows (`total`), when the server counts them within
    /// `DatabaseLimits.countSeconds`. `limit` is held between 1 and `DatabaseLimits.rows`.
    func rows(of object: DbObject, database: String, order: DbOrder?, offset: Int, limit: Int) async throws -> DbResult
    /// Runs what was typed, as it was typed, with the rights of the login: every result with columns, the rows changed, what the server said beside
    /// it. No time limit. The WHOLE batch runs, also behind a result that was cut at the limit. A statement the server refuses throws
    /// (`.statement`); results of the ones before it are then lost, as in Matgate. `id` is for `cancel`.
    func query(_ sql: String, database: String, id: String) async throws -> DbBatch
    /// Stops the statement of that id on the server; its `query` throws `.cancelled` (look at its `reason`). Nothing runs under that id (any more): nothing happens.
    func cancel(id: String)
    /// Ends it for good; what runs is stopped and throws `.cancelled`.
    func close()
}

/// The engine of a connection.
public enum DatabaseEngines {
    public static func make(_ target: DatabaseTarget) -> DatabaseEngine {
        switch target.kind {
        case .postgres: return PostgresEngine(target)
        case .mysql: return MySQLEngine(target)
        case .sqlServer: return SqlServerEngine(target)
        }
    }
}

/// The database servers; the raw values are the names of Matgate's app API.
public enum DatabaseKind: String, Sendable, CaseIterable {
    case postgres
    /// MySQL and MariaDB.
    case mysql
    case sqlServer = "mssql"

    public var defaultPort: Int {
        switch self {
        case .postgres: return 5432
        case .mysql: return 3306
        case .sqlServer: return 1433
        }
    }
}

/// Where a database connection goes and how it signs in – Matgate's `Mat.Remote/Database/DatabaseTarget.cs`. Printed, it never shows the password.
public struct DatabaseTarget: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// What happens with a certificate the system does not trust. Encrypted is every connection whose server can.
    public enum CertificateRule: Sendable, Equatable {
        /// `DatabaseHost.trust` decides (the app knows which it trusts).
        case ask
        /// Accept any without asking ("Zertifikat nicht prüfen"); `DatabaseSecurity.certificateCheck` says so.
        case ignore
    }

    public var kind: DatabaseKind
    /// A name or an address.
    public var host: String
    /// 0: the default of the kind.
    public var port: Int
    public var userName: String
    /// The stored password ("" = none: asked for).
    public var password: String
    /// SQL Server: the Windows domain – with one the sign-in is Windows' (NTLM), without it SQL Server's own.
    public var domain: String
    /// The connection's own database; "": none chosen, the login's default.
    public var database: String
    public var certificateRule: CertificateRule

    public init(kind: DatabaseKind, host: String, port: Int = 0, userName: String = "", password: String = "", domain: String = "",
                database: String = "", certificateRule: CertificateRule = .ask) {
        self.kind = kind; self.host = host; self.port = port; self.userName = userName; self.password = password; self.domain = domain
        self.database = database; self.certificateRule = certificateRule
    }

    public var effectivePort: Int { port > 0 ? port : kind.defaultPort }

    public var description: String { "\(kind.rawValue)://\(host):\(effectivePort)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["kind": kind, "host": host, "port": effectivePort]) }
}

/// What an engine asks of the app while it connects. Each may take as long as the person needs (a sheet). The first two are those of `FileHost`.
public protocol DatabaseHost: AnyObject, Sendable {
    /// The user name and/or password (`request.need`; `failed`: the ones before were refused); nil = cancelled. An empty password is an answer too,
    /// and so is an empty domain (none); an empty user name stands for the one before.
    func credentials(_ request: CredentialRequest) async -> Credentials?
    /// A certificate the system does not trust (never asked with `CertificateRule.ignore`).
    func trust(_ certificate: CertificateInfo) async -> TrustDecision
    /// The server offers no encryption; false = do not go on. Asked before anything of the person's is sent.
    func allowUnencrypted(_ request: UnencryptedRequest) async -> Bool
}

public struct UnencryptedRequest: Sendable, Equatable {
    public enum Exposure: Int, Sendable, Comparable {
        /// Whoever listens reads the statements and the data; the password goes only as proof (a hash with the server's challenge).
        case data
        /// The password too can be read (also by a server that only pretends to be this one).
        case password
        public static func < (a: Exposure, b: Exposure) -> Bool { a.rawValue < b.rawValue }
    }
    public var kind: DatabaseKind
    public var host: String
    public var port: Int
    /// A yes to `.password` holds for `.data`; a yes to `.data` is asked again when the server then wants the password readable.
    public var exposure: Exposure
    public init(kind: DatabaseKind, host: String, port: Int, exposure: Exposure) {
        self.kind = kind; self.host = host; self.port = port; self.exposure = exposure
    }
}

/// How safe the connection is, for the app to show.
public struct DatabaseSecurity: Sendable, Equatable {
    public enum CertificateCheck: Sendable, Equatable {
        /// Not encrypted: there is no certificate.
        case none
        /// The system trusts it: a known authority and the right name.
        case system
        /// The person (or what the app remembered) trusts it.
        case person
        /// `CertificateRule.ignore`: nobody looked, and the system does not trust it.
        case notChecked
    }
    public var isEncrypted: Bool
    public var certificateCheck: CertificateCheck
    public var certificate: CertificateInfo?
    public init(isEncrypted: Bool = false, certificateCheck: CertificateCheck = .none, certificate: CertificateInfo? = nil) {
        self.isEncrypted = isEncrypted; self.certificateCheck = certificateCheck; self.certificate = certificate
    }
}
