import Foundation
import MatDatabase
import MatRemoteCore
import Observation

/// A database server of this device while its browser is open (docs/MATGATE.md › 17): the engine behind the browser's `MatgateDataSource`, with the sheets, the
/// keychain and the known hosts of the sessions. It connects at the first call and is closed when the browser is really left (`AppModel.browsing`). No statement
/// is ever run twice by itself; neither a statement nor a value of a row nor the server's words are logged.
@MainActor
@Observable
final class OwnDatabase {
    struct Context {
        var knownHosts: KnownHosts
        var makeEngine: @Sendable (DatabaseTarget) -> DatabaseEngine = { DatabaseEngines.make($0) }
        /// "Passwort speichern", once the server took it.
        var remember: (@MainActor (Credentials) -> Void)?
        /// Something is asked of the server: the screen stays on, and iOS gives time in the background.
        var busy: @MainActor (Bool) -> Void = { _ in }
        /// The browser is closed already, and a statement stopped with it may be carried out nevertheless.
        var tell: @MainActor (String) -> Void = { _ in }
    }

    struct UnencryptedPrompt: Identifiable, Equatable {
        let id = UUID()
        let request: UnencryptedRequest
        /// This server was encrypted before, whoever vouched for its certificate: somebody may be in between.
        let wasEncrypted: Bool
    }

    /// One at a time.
    enum Prompt: Identifiable {
        case credentials(SessionModel.CredentialPrompt)
        case certificate(SessionModel.CertificatePrompt)
        case unencrypted(UnencryptedPrompt)

        var id: UUID {
            switch self {
            case .credentials(let prompt): return prompt.id
            case .certificate(let prompt): return prompt.id
            case .unencrypted(let prompt): return prompt.id
            }
        }
    }

    enum Answer {
        case credentials(Credentials)
        case certificate(SessionModel.CertificateAnswer)
        case unencrypted(Bool)
        case no
    }

    /// An engine and how many calls it has: one that is replaced goes on for those that run.
    private final class Link {
        let engine: DatabaseEngine
        var calls = 0
        var isRetired = false
        init(_ engine: DatabaseEngine) { self.engine = engine }
    }

    let target: DatabaseTarget
    private(set) var prompt: Prompt?
    /// Of the newest connection; nil: none yet.
    private(set) var security: DatabaseSecurity?
    /// The statements that run, by the id of the browser.
    private(set) var statements: Set<String> = []

    @ObservationIgnored private let context: Context
    @ObservationIgnored private var links: [Link] = []
    @ObservationIgnored private var link: Link?
    @ObservationIgnored private var connecting: Task<Link, Error>?
    @ObservationIgnored private var closed = false

    /// The login typed in here; a refused one is forgotten.
    @ObservationIgnored private var typed: Credentials?
    /// The stored password was refused: it is not sent again, it could lock the account.
    @ObservationIgnored private var storedRefused = false
    /// The login was refused and nobody gave another one.
    @ObservationIgnored private var refused = false
    @ObservationIgnored private var toRemember: Credentials?
    @ObservationIgnored private var trustedOnce: Set<String> = []
    @ObservationIgnored private var allowed: UnencryptedRequest.Exposure?
    @ObservationIgnored private var wasEncrypted = false

    @ObservationIgnored private var isAsking = false
    @ObservationIgnored private var turns: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var waiter: CheckedContinuation<Answer, Never>?

    @ObservationIgnored private var running: [String: Task<DbBatch, Error>] = [:]
    @ObservationIgnored private var calls = 0 {
        didSet { if (calls > 0) != (oldValue > 0) { context.busy(calls > 0) } }
    }

    init(_ target: DatabaseTarget, context: Context) {
        self.target = target
        self.context = context
    }

    /// "10.0.0.5:5432"
    var address: String { KnownHosts.key(host: target.host, port: target.effectivePort) }

    /// The browser is left: what runs is stopped on the server, and nobody waits for an answer.
    func close() {
        guard !closed else { return }
        closed = true
        connecting?.cancel()
        links.forEach { $0.engine.close() }
        links = []
        link = nil
        answer(.no)
    }

    // MARK: - the connection

    private func connected() async throws -> Link {
        guard !closed else { throw DatabaseError(.cancelled, "The connection was closed.") }
        if let link { return link }
        if let connecting { return try await connecting.value }
        let task = Task { try await connect() }
        connecting = task
        defer { connecting = nil }
        return try await task.value
    }

    private func connect() async throws -> Link {
        var target = target
        if let typed {
            target.userName = typed.userName
            target.password = typed.password
            target.domain = typed.domain
        } else if storedRefused {
            target.password = ""
        }
        let new = Link(context.makeEngine(target))
        links.append(new)
        do {
            try await new.engine.connect(host: Host(database: self))
            guard !closed else { throw DatabaseError(.cancelled, "The connection was closed.") }
            accepted(new)
            link = new
            return new
        } catch {
            forgetRefused(error)
            drop(new)
            throw error
        }
    }

    private func accepted(_ link: Link) {
        security = link.engine.security
        if link.engine.security.isEncrypted {
            wasEncrypted = true
            context.knownHosts.sawEncryption(host: target.host, port: target.effectivePort)
        }
        refused = false
        if let login = toRemember {
            toRemember = nil
            context.remember?(login)
        }
    }

    /// The next try asks first. An engine keeps the login that worked before and would send it once per call.
    private func forgetRefused(_ error: Error) {
        guard refused || (error as? DatabaseError)?.kind == .signIn else { return }
        refused = false
        typed = nil
        toRemember = nil
        storedRefused = true
        if let link {
            link.isRetired = true
            self.link = nil
            if link.calls == 0 { drop(link) }
        }
    }

    private func drop(_ link: Link) {
        link.engine.close()
        links.removeAll { $0 === link }
    }

    private func call<T: Sendable>(ofStatement: Bool = false, _ work: @Sendable (DatabaseEngine) async throws -> T) async throws -> T {
        calls += 1
        defer { calls -= 1 }
        var began = false
        do {
            let link = try await connected()
            try Task.checkCancellation()
            link.calls += 1
            began = true
            defer {
                link.calls -= 1
                if link.isRetired && link.calls == 0 { drop(link) }
            }
            do {
                let value = try await work(link.engine)
                if !closed { accepted(link) }
                return value
            } catch {
                forgetRefused(error)
                throw error
            }
        } catch let error as DatabaseError {
            var error = error
            // a new engine does not know what the one before had
            if error.kind == .unencrypted && wasEncrypted { error.reason = .encryptionGone }
            throw DatabaseProblem(error: error, mayBeDone: ofStatement && began && error.kind == .network && error.reason == nil)
        }
    }

    // MARK: - the questions

    /// The person's answer. Sheets come one after the other: calls run beside each other, and several may ask.
    func answer(_ answer: Answer) {
        guard let waiter else { return }
        self.waiter = nil
        prompt = nil
        waiter.resume(returning: answer)
    }

    private func ask(_ prompt: Prompt) async -> Answer {
        await withCheckedContinuation { continuation in
            waiter = continuation
            self.prompt = prompt
        }
    }

    private func inTurn<T>(_ question: () async -> T) async -> T {
        if isAsking { await withCheckedContinuation { turns.append($0) } } else { isAsking = true }
        let value = await question()
        if turns.isEmpty { isAsking = false } else { turns.removeFirst().resume() }
        return value
    }

    fileprivate func credentials(_ request: CredentialRequest) async -> Credentials? {
        let before = typed
        return await inTurn {
            guard !closed else { return nil }
            // typed already: for a new connection, or while this one waited for its turn
            if let typed, !request.failed || !Self.isSame(typed, before) { return typed }
            if request.failed { refused = true }
            var prompt = SessionModel.CredentialPrompt(request: request, canRemember: context.remember != nil, isUnencrypted: allowed == .password)
            prompt.allowsEmptyPassword = true
            guard case .credentials(let answer) = await ask(.credentials(prompt)), !answer.userName.isEmpty || !request.userName.isEmpty else { return nil }
            var login = answer
            if login.userName.isEmpty { login.userName = request.userName }
            typed = login
            refused = false
            toRemember = login.remember ? login : nil
            return login
        }
    }

    private static func isSame(_ a: Credentials, _ b: Credentials?) -> Bool { a.userName == b?.userName && a.password == b?.password && a.domain == b?.domain }

    /// Trust on first use: known silently, unknown asks, changed warns.
    fileprivate func trust(_ certificate: CertificateInfo) async -> TrustDecision {
        await inTurn {
            guard !closed else { return .reject }
            let fingerprint = KnownHosts.normalized(certificate.sha256)
            let kind: SessionModel.CertificatePrompt.Kind
            switch context.knownHosts.verdict(host: certificate.host, port: certificate.port, sha256: certificate.sha256) {
            case .known: return .trustAndRemember
            case .unknown: kind = .unknown
            case .changed(let previous): kind = .changed(previous: previous)
            }
            if trustedOnce.contains(fingerprint) { return .trustOnce }
            guard case .certificate(let answer) = await ask(.certificate(SessionModel.CertificatePrompt(certificate: certificate, kind: kind))) else { return .reject }
            switch answer {
            case .trust:
                context.knownHosts.trust(host: certificate.host, port: certificate.port, sha256: certificate.sha256, subject: certificate.subject)
                return .trustAndRemember
            case .once:
                trustedOnce.insert(fingerprint)
                return .trustOnce
            case .cancel: return .reject
            }
        }
    }

    /// A yes holds while the browser is open.
    fileprivate func allowUnencrypted(_ request: UnencryptedRequest) async -> Bool {
        await inTurn {
            guard !closed, !wasEncrypted else { return false }
            if let allowed, allowed >= request.exposure { return true }
            let before = context.knownHosts.wasEncrypted(host: request.host, port: request.port)
            guard case .unencrypted(true) = await ask(.unencrypted(UnencryptedPrompt(request: request, wasEncrypted: before))) else { return false }
            allowed = request.exposure
            return true
        }
    }

    /// The engine keeps its host until it is closed.
    private final class Host: DatabaseHost, @unchecked Sendable {
        private weak var database: OwnDatabase?

        @MainActor
        init(database: OwnDatabase) { self.database = database }

        func credentials(_ request: CredentialRequest) async -> Credentials? { await database?.credentials(request) }
        func trust(_ certificate: CertificateInfo) async -> TrustDecision { await database?.trust(certificate) ?? .reject }
        func allowUnencrypted(_ request: UnencryptedRequest) async -> Bool { await database?.allowUnencrypted(request) ?? false }
    }
}

/// What the browser reads. The `login` it sends along is Matgate's: here the engine has its own.
extension OwnDatabase: MatgateDataSource {
    func databases(login: DatabaseLogin?) async throws -> (databases: [String], current: String) {
        let answer = try await call { try await $0.databases() }
        return (answer.names, answer.current)
    }

    func objects(database: String, login: DatabaseLogin?) async throws -> [DatabaseObject] {
        try await call { try await $0.objects(database: database) }.map { DatabaseObject(schema: $0.schema, name: $0.name, kind: $0.kind.rawValue) }
    }

    func rows(database: String, object: DatabaseObject, offset: Int, limit: Int, order: String?, descending: Bool, login: DatabaseLogin?) async throws -> DatabaseResult {
        let object = DbObject(schema: object.schema, name: object.name, kind: object.isView ? .view : .table)
        let order = order.map { DbOrder(column: $0, descending: descending) }
        return DatabaseResult(try await call { try await $0.rows(of: object, database: database, order: order, offset: offset, limit: limit) })
    }

    func query(_ sql: String, database: String, queryId: String, login: DatabaseLogin?) async throws -> DatabaseBatch {
        let task = Task { try await call(ofStatement: true) { try await $0.query(sql, database: database, id: queryId) } }
        running[queryId] = task
        statements.insert(queryId)
        defer {
            running[queryId] = nil
            statements.remove(queryId)
        }
        do {
            return DatabaseBatch(try await task.value)
        } catch is CancellationError {
            // stopped before the engine had it
            throw DatabaseProblem(error: DatabaseError(.cancelled, "Stopped."))
        } catch let problem as DatabaseProblem {
            if closed && (problem.error.reason == .stopUnconfirmed || problem.mayBeDone) { context.tell(problem.words) }
            throw problem
        }
    }

    func cancel(queryId: String, login: DatabaseLogin?) async {
        links.forEach { $0.engine.cancel(id: queryId) }
        running[queryId]?.cancel()
    }

    func openWebsite() async throws -> WebsiteOpening { .noAddress }
}

extension DatabaseResult {
    init(_ result: DbResult) {
        self.init(columns: result.columns, rows: result.rows.map { $0.map(DatabaseValue.init) }, truncated: result.truncated, elapsedMs: result.elapsedMs, total: result.total)
    }
}

extension DatabaseBatch {
    init(_ batch: DbBatch) {
        self.init(results: batch.results.map(DatabaseResult.init), affected: batch.affected, elapsedMs: batch.elapsedMs)
        messages = batch.messages.map(\.text)
        truncated = batch.truncated
    }
}

extension DatabaseTarget {
    /// The database server of an own connection; nil: another kind.
    init?(_ connection: RemoteConnection, password: String) {
        let kind: DatabaseKind
        switch connection.protocolKind {
        case .postgres: kind = .postgres
        case .mySQL: kind = .mysql
        case .sqlServer: kind = .sqlServer
        default: return nil
        }
        self.init(kind: kind, host: connection.host, port: connection.port, userName: connection.userName, password: password,
                  domain: kind == .sqlServer ? connection.domain : "", database: connection.database, certificateRule: connection.ignoreCertificate ? .ignore : .ask)
    }
}

extension AppModel {
    /// An own database to open; nil: it is gone.
    func ownDatabase(_ id: UUID) -> OwnDatabase? {
        guard let connection = connection(id), let target = DatabaseTarget(connection, password: vault.password(for: id) ?? "") else { return nil }
        var context = OwnDatabase.Context(knownHosts: knownHosts)
        if data.connection(id) != nil {
            context.remember = { [weak self] login in
                Task { await self?.rememberLogin(userName: login.userName, password: login.password, domain: login.domain, of: id) }
            }
        }
        #if DEBUG
        if DebugHooks.flag("DEMO_OWN"), target.host.hasSuffix(DemoEngine.suffix) { context.makeEngine = { DemoEngine($0) } }
        #endif
        let activity = FilesActivity(name: "MatGate database")
        context.busy = { on in activity.set(on) {} }
        let name = connection.name
        context.tell = { [weak self] words in
            Task {
                // the browser goes first: nothing can be shown over a page that is leaving
                try? await Task.sleep(nanoseconds: 700_000_000)
                self?.notice = "“\(name)”: " + words
            }
        }
        return OwnDatabase(target, context: context)
    }
}
