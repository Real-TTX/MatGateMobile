#if DEBUG
import Foundation
import MatDatabase
import MatRemoteCore

/// Invented database servers of this device (`MATGATE_DEMO` with `MATGATE_DEMO_OWN=1`): every page, sheet and message of the browser without a server. Nothing is sent
/// anywhere. A certificate nobody knows and no saved password (only "demo" is taken); a server without encryption that had it before; one whose certificate changed.
/// A statement with "warten" runs until it is stopped, "weg" loses the connection, "gibtsnicht" is refused, "; " gives two results.
final class DemoEngine: DatabaseEngine, @unchecked Sendable {
    static let suffix = ".example.invalid"
    private static let unencrypted = "lager" + suffix, changed = "buchhaltung" + suffix

    private let target: DatabaseTarget
    private let lock = NSLock()
    private var running: [String: CheckedContinuation<Void, Never>] = [:]

    init(_ target: DatabaseTarget) { self.target = target }

    static func connections() -> [(RemoteConnection, String)] {
        func one(_ name: String, _ kind: RemoteProtocol, _ host: String, database: String, password: String = "") -> (RemoteConnection, String) {
            var c = RemoteConnection()
            c.name = name
            c.protocolKind = kind
            c.host = host
            c.userName = "anna"
            c.database = database
            c.ignoreCertificate = false
            return (LibraryRules.normalize(c), password)
        }
        return [one("Kundendatenbank Großhandel Mitte", .postgres, "datenbank-01.standort-mitte" + suffix, database: "kundenverwaltung_produktiv"),
                one("Lagerdaten", .mySQL, unencrypted, database: "lager", password: "demo"), one("Rechnungswesen Großhandel Mitte", .sqlServer, changed, database: "", password: "demo")]
    }

    /// What this device knows of them already.
    static func seed(_ hosts: KnownHosts) {
        hosts.sawEncryption(host: unencrypted, port: 3306)
        hosts.trust(host: changed, port: 1433, sha256: String(repeating: "5e", count: 32), subject: "CN=" + changed)
    }

    private var isEncrypted: Bool { target.host != Self.unencrypted }

    private var certificate: CertificateInfo {
        CertificateInfo(host: target.host, port: target.effectivePort, sha256: String(repeating: "a7", count: 32), subject: "CN=" + target.host,
                        issuer: "CN=Interne Zertifizierungsstelle, O=Großhandel Mitte", systemTrusted: false, der: [])
    }

    var security: DatabaseSecurity {
        isEncrypted ? DatabaseSecurity(isEncrypted: true, certificateCheck: .person, certificate: certificate) : DatabaseSecurity()
    }

    func connect(host: DatabaseHost) async throws {
        if isEncrypted {
            guard await host.trust(certificate) != .reject else { throw DatabaseError(.certificate, "Not trusted.") }
        } else {
            let request = UnencryptedRequest(kind: target.kind, host: target.host, port: target.effectivePort, exposure: .password)
            guard await host.allowUnencrypted(request) else { throw DatabaseError(.unencrypted, "No encryption.") }
        }
        guard target.password.isEmpty else { return }
        for failed in [false, true, true] {
            let request = CredentialRequest(need: [.username, .password], userName: target.userName, failed: failed)
            guard let login = await host.credentials(request) else { throw DatabaseError(.cancelled, "No answer.") }
            if login.password == "demo" { return }
        }
        throw DatabaseError(.signIn, "Refused three times.")
    }

    func databases() async throws -> DbDatabases {
        DbDatabases(names: ["auswertung_vertrieb_und_marketing_2026", "kundenverwaltung_produktiv", "lager", "postgres"], current: target.database)
    }

    func objects(database: String) async throws -> [DbObject] {
        let tables = ["belege", "bestellpositionen_mit_lieferterminen_archiv", "bestellungen", "kunden", "lieferanten", "mahnungen", "preise", "rechnungen", "zahlungen"]
        return tables.map { DbObject(schema: "public", name: $0, kind: .table) } + (1...12).map { DbObject(schema: "auswertung", name: "umsatz_2026_\($0)", kind: .view) }
    }

    /// 240 rows; "inhalt" cannot be sorted by, and the last page does not come.
    func rows(of object: DbObject, database: String, order: DbOrder?, offset: Int, limit: Int) async throws -> DbResult {
        if order?.column == "inhalt" {
            throw DatabaseError(.statement, "Refused.", serverMessage: "could not identify an ordering operator for type json", code: "42883", line: 1)
        }
        if offset >= 200 { throw DatabaseError(.network, "Lost.") }
        var numbers = Array(1...240)
        if order?.descending == true { numbers.reverse() }
        return DbResult(columns: ["id", "name", "ort", "inhalt"], rows: numbers.dropFirst(offset).prefix(limit).map { Self.row($0) }, elapsedMs: 3, total: numbers.count)
    }

    private static func row(_ number: Int) -> [String?] {
        [String(number), String(format: "Kunde %03d", number), number % 3 == 0 ? nil : "Hamburg", #"{"rabatt": 5, "bemerkung": "liefert nur vormittags, bitte vorher anrufen"}"#]
    }

    func query(_ sql: String, database: String, id: String) async throws -> DbBatch {
        if sql.contains("warten") {
            await withCheckedContinuation { continuation in lock.withLock { running[id] = continuation } }
            throw DatabaseError(.cancelled, "Stopped.")
        }
        if sql.contains("weg") { throw DatabaseError(.network, "Lost.") }
        if sql.contains("gibtsnicht") {
            throw DatabaseError(.statement, "Refused.", serverMessage: "relation \"gibtsnicht\" does not exist", code: "42P01", line: 1)
        }
        let result = DbResult(columns: ["id", "name", "ort", "inhalt"], rows: (1...30).map { Self.row($0) }, elapsedMs: 12)
        guard sql.contains("; ") else { return DbBatch(results: [result], elapsedMs: 12) }
        let messages = ["table \"zwischenstand\" does not exist, skipping", "Hallo", "word is too long to be indexed", "identifier will be truncated", "there is no transaction in progress"]
        return DbBatch(results: [result, DbResult(columns: ["sieben"], rows: [["7"]], elapsedMs: 1)], affected: 2, messages: messages.map { DbMessage($0) }, elapsedMs: 13)
    }

    func cancel(id: String) { lock.withLock { running.removeValue(forKey: id) }?.resume() }

    func close() {
        let all = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            defer { running = [:] }
            return Array(running.values)
        }
        all.forEach { $0.resume() }
    }
}
#endif
