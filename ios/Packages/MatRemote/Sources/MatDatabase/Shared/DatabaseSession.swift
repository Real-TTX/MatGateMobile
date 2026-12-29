import Foundation
import MatRemoteCore

/// What the engines share about one connection of the app, however many it opens to the server: the questions to the person and their answers (login,
/// certificate, unencrypted), the calls that run and how they are stopped. The rules of security stand here once, not in each engine.
///
/// How an engine uses it:
///
///     func query(…) async throws -> DbBatch {
///         try await session.run(id: id) {                       // stoppable, errors in the contract's words
///             try await self.session.signIn { login in          // a new connection per try
///                 let stream = try await self.session.open()
///                 …the server can TLS:  try await self.session.startTLS(stream)
///                 …it cannot:           try await self.session.allowUnencrypted(.data)   // before anything is sent
///                 …the password would go readable: try await self.session.allowUnencrypted(.password)   // only without TLS
///
/// A stop arrives as the cancellation of the task the body runs in. While a statement runs, the body has to answer it by telling the server
/// (`withTaskCancellationHandler`; a connection for it needs a task of its own, the cancelled one opens none) and then ends within seconds.
final class DatabaseSession: @unchecked Sendable {
    let target: DatabaseTarget
    private let lock = NSLock()
    private var host: DatabaseHost?
    private var closed = false
    private var login: Credentials?
    private var trusted: Set<String> = []
    private var questions: [String: Task<Bool, Never>] = [:]
    private var allowed: UnencryptedRequest.Exposure?
    private var state: DatabaseSecurity?
    private var wasEncrypted = false
    private var calls: [UUID: Call] = [:]

    private struct Call {
        var id: String?
        var stopped = false
        var cancel: @Sendable () -> Void
    }

    init(_ target: DatabaseTarget) { self.target = target }

    var security: DatabaseSecurity { lock.withLock { state ?? DatabaseSecurity() } }

    // MARK: - calls

    /// `connect`: from now on there is somebody to ask. After a `body` that threw it may be called again.
    func connect(host: DatabaseHost, _ body: @escaping @Sendable () async throws -> Void) async throws {
        try lock.withLock {
            guard !closed else { throw Self.closedError }
            self.host = host
        }
        do {
            try await run(body)
        } catch {
            lock.withLock { self.host = nil }
            throw error
        }
    }

    /// Runs a call of the contract: `cancel(id)`, `close()` and the caller's own cancellation cancel the body's task; what it throws is put into the
    /// contract's words.
    func run<T: Sendable>(id: String? = nil, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        let key = UUID()
        let task = try lock.withLock { () -> Task<T, Error> in
            guard !closed else { throw Self.closedError }
            guard host != nil else { throw DatabaseError(.other, "Not connected yet.", reason: .notConnected) }
            let task = Task { try await body() }
            calls[key] = Call(id: id, cancel: { task.cancel() })
            return task
        }
        let result = await withTaskCancellationHandler { await task.result } onCancel: { task.cancel() }
        let stopped = lock.withLock { calls.removeValue(forKey: key)?.stopped ?? false }
        switch result {
        case .success(let value): return value
        case .failure(let error):
            let isUnconfirmed = (error as? DatabaseError)?.reason == .stopUnconfirmed
            if stopped { throw isUnconfirmed ? Self.unconfirmedStop : DatabaseError(.cancelled, "Stopped.") }
            if Task.isCancelled { throw isUnconfirmed ? Self.unconfirmedStop : CancellationError() }
            throw Self.error(error)
        }
    }

    func cancel(_ id: String) { stop { $0.id == id } }

    func close() {
        lock.withLock { closed = true; host = nil; login = nil }
        stop { _ in true }
    }

    private func stop(_ which: (Call) -> Bool) {
        let cancels = lock.withLock { () -> [@Sendable () -> Void] in
            calls.filter { which($0.value) }.keys.compactMap { key in
                calls[key]?.stopped = true
                return calls[key]?.cancel
            }
        }
        for cancel in cancels { cancel() }
    }

    static let unconfirmedStop = DatabaseError(.cancelled, "The server did not confirm that the statement was stopped.", reason: .stopUnconfirmed)
    static let closedError = DatabaseError(.cancelled, "The connection was closed.")
    /// What `NetworkTransport` says of a name nobody knows (internal there; a test holds the two together).
    static let unknownHostMessage = "The host's name is not known."

    /// The contract's error of whatever was thrown below. The messages of the transport are our own and name no content.
    static func error(_ error: Error) -> Error {
        switch error {
        case is DatabaseError, is CancellationError: return error
        case is StreamClosed: return DatabaseError(.network, "The server closed the connection.")
        case let error as ScreenError:
            if error.tlsStatus != nil { return DatabaseError(.network, error.message, reason: .tlsFailed) }
            switch error.kind {
            case .certificate: return DatabaseError(.certificate, error.message)
            case .network:
                return DatabaseError(.network, error.message, reason: error.message == unknownHostMessage ? .unknownHost : nil)
            case .cancelled: return DatabaseError(.cancelled, error.message)
            default: return DatabaseError(.other, error.message)
            }
        default: return DatabaseError(.other, "Unexpected: \(type(of: error))")
        }
    }

    // MARK: - connecting

    /// A TCP connection that can turn into TLS. `tls: false` for a server already known not to have it: the plaintext side of a connection that waits
    /// for TLS has no backpressure (docs/MATGATE.md › 2), so nothing large may be read through it. `address`: of a connection that stands
    /// (`DatabaseSession.address(of:)`), for a second one to the same machine – the name may lead to several.
    func open(tls: Bool = true, address: String? = nil) async throws -> StartTLSStream {
        let settings = tls ? TLSSettings(serverName: target.host) { [weak self] in await self?.check($0) ?? false } : nil
        let (host, port) = (address ?? target.host, target.effectivePort)
        return try await databaseRace(late: { $0.close() }) {
            try await NetworkTransport.connect(host: host, port: port, timeout: .seconds(DatabaseLimits.connectSeconds), tls: settings)
        }
    }

    static func address(of stream: ByteStream) -> String? { (stream as? NetworkStream)?.remoteAddress }

    /// TLS on a connection of `open()`. After a failure the connection is dead; there is no way back to plaintext.
    func startTLS(_ stream: StartTLSStream) async throws {
        secured(try await databaseRace { try await stream.startTLS() }.info)
    }

    /// Whether to go on with this certificate, asking the person when needed – a yes holds for this certificate until `close`.
    func check(_ certificate: CertificateInfo) async -> Bool {
        if target.certificateRule == .ignore || certificate.systemTrusted { return true }
        let question = lock.withLock { () -> Task<Bool, Never>? in
            if trusted.contains(certificate.sha256) { return nil }
            if let open = questions[certificate.sha256] { return open } // one question for however many connections
            let host = host
            let question = Task { [weak self] in
                let isTrusted = if let host { await host.trust(certificate) != .reject } else { false }
                self?.answered(certificate.sha256, isTrusted)
                return isTrusted
            }
            questions[certificate.sha256] = question
            return question
        }
        guard let question else { return true }
        return (try? await databaseRace { await question.value }) ?? false
    }

    private func answered(_ certificate: String, _ isTrusted: Bool) {
        lock.withLock {
            questions[certificate] = nil
            if isTrusted { trusted.insert(certificate) }
        }
    }

    /// The answer to a question about a certificate that is still open; nil: there is none. For a server that hung up while the person was looking.
    func openQuestion() async throws -> Bool? {
        guard let question = lock.withLock({ questions.values.first }) else { return nil }
        return try await databaseRace { await question.value }
    }

    /// The connection runs inside TLS with this certificate, which `check` let pass.
    func secured(_ certificate: CertificateInfo) {
        let check: DatabaseSecurity.CertificateCheck = certificate.systemTrusted ? .system : target.certificateRule == .ignore ? .notChecked : .person
        lock.withLock {
            wasEncrypted = true
            state = DatabaseSecurity(isEncrypted: true, certificateCheck: check, certificate: certificate)
        }
    }

    /// The server has no TLS: throws unless the person goes on without. To be called before the first byte of the person's own is sent, and again with
    /// `.password` before the password goes readable. A server that had TLS before and now says it has none is refused.
    func allowUnencrypted(_ exposure: UnencryptedRequest.Exposure) async throws {
        let (host, allowed, wasEncrypted) = lock.withLock { (self.host, self.allowed, self.wasEncrypted) }
        if wasEncrypted {
            throw DatabaseError(.unencrypted, "The server was encrypted before and now offers no encryption.", reason: .encryptionGone)
        }
        if allowed.map({ $0 < exposure }) ?? true {
            guard let host else { throw Self.closedError }
            let request = UnencryptedRequest(kind: target.kind, host: target.host, port: target.effectivePort, exposure: exposure)
            guard try await databaseRace({ await host.allowUnencrypted(request) }) else {
                throw DatabaseError(.unencrypted, "The server offers no encryption, and the connection was not wanted without.")
            }
        }
        lock.withLock {
            self.allowed = max(self.allowed ?? exposure, exposure)
            state = DatabaseSecurity()
        }
    }

    // MARK: - signing in

    /// Runs `body` (connect, sign in, do the work) with the login: the one that worked before, else the target's; what is missing is asked for. When
    /// `body` throws `.signIn` without a reason, the person is asked again – three times – and `body` runs anew: it must throw that only before
    /// it ran a statement. The login is kept in memory until `close` once `body` returned.
    func signIn<T: Sendable>(_ body: @escaping @Sendable (Credentials) async throws -> T) async throws -> T {
        let known = lock.withLock { self.login }
        // whoever has one may want another, or none
        let domain: Set<CredentialField> = target.domain.isEmpty ? [] : [.domain]
        var login = known ?? Credentials(userName: target.userName, password: target.password, domain: target.domain)
        var asked = 0
        if known == nil {
            var need: Set<CredentialField> = []
            if login.userName.isEmpty { need.insert(.username) }
            if login.password.isEmpty { need.insert(.password) }
            if !need.isEmpty {
                need.formUnion(domain)
                login = try await ask(need, login, failed: false)
                asked = 1
            }
        }
        while true {
            do {
                let value = try await body(login)
                lock.withLock { if !closed { self.login = login } }
                return value
            } catch let error as DatabaseError where error.kind == .signIn && error.reason == nil && asked < 3 {
                login = try await ask(domain.union([.username, .password]), login, failed: true)
                asked += 1
            }
        }
    }

    private func ask(_ need: Set<CredentialField>, _ login: Credentials, failed: Bool) async throws -> Credentials {
        guard let host = lock.withLock({ self.host }) else { throw Self.closedError }
        let request = CredentialRequest(need: need, userName: login.userName, domain: login.domain, failed: failed)
        guard var answer = try await databaseRace({ await host.credentials(request) }) else {
            throw DatabaseError(.cancelled, "The sign-in was cancelled.")
        }
        // The answer counts as it is, also a domain that was cleared: it decides who signs in.
        if answer.userName.isEmpty { answer.userName = login.userName }
        if !need.contains(.password) { answer.password = login.password }
        guard !answer.userName.isEmpty else { throw DatabaseError(.cancelled, "The sign-in was cancelled.") }
        return answer
    }
}
