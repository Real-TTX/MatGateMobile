import Foundation
import MatFiles
import MatRemoteCore

/// Where the server is and how one signs in, shared by the connections of a file system.
final class SMBServer: @unchecked Sendable {
    let host: String
    let port: Int
    let limits: Limits
    let offer: SMBOffer
    private let lock = NSLock()
    private var _login: SMBLogin

    /// How long is waited. (`SMBSession` itself waits for ever.)
    struct Limits: Sendable {
        /// Reaching the server.
        var reach: Duration = .seconds(12)
        /// Looking at it, signing in and opening the share, all together.
        var open: Duration = .seconds(45)
        /// One answer; the disks of a NAS that slept take some seconds.
        var answer: Duration = .seconds(40)
        /// A whole folder: it is asked for until every name is there.
        var list: Duration = .seconds(100)
        /// A cancelled call: what runs may end within this time, else the connection is closed.
        var grace: Duration = .seconds(1)
        /// A connection not used for so long is asked whether it still stands before it is used …
        var idle: Duration = .seconds(20)
        /// … and has this long to say so.
        var echo: Duration = .seconds(4)
        /// Closed: how long an upload may take to clear away its half file. (A replacement it began is ended, however long that takes.)
        var closing: Duration = .seconds(8)
    }

    init(host: String, port: Int, login: SMBLogin, limits: Limits = Limits(), offer: SMBOffer = SMBOffer()) {
        self.host = host; self.port = port; self.limits = limits; self.offer = offer
        _login = login
    }

    var login: SMBLogin {
        get { lock.withLock { _login } }
        set { lock.withLock { _login = newValue } }
    }
}

/// One share over one connection: a file system has one of these for every share it uses. It opens itself when it is needed, again after it was lost, and does
/// one request at a time. A transfer asks piece by piece, so a folder can be listed in between.
final class SMBConnection: @unchecked Sendable {
    /// An open connection. A file is open only on the one it was opened with.
    final class Link: @unchecked Sendable {
        let session: SMBSession
        fileprivate var lastUsed = ContinuousClock.now
        fileprivate var isDead = false
        /// Files open for a transfer.
        fileprivate var transfers = 0
        fileprivate init(_ session: SMBSession) { self.session = session }
        deinit { session.disconnect() }
    }

    let share: String
    private let server: SMBServer
    private let gate = Gate()
    private let lock = NSLock()
    private var link: Link?
    private var closed = false
    private var _isEncrypted: Bool?
    /// Whether what goes over it is encrypted; nil before it was open.
    var isEncrypted: Bool? { lock.withLock { _isEncrypted } }

    init(server: SMBServer, share: String) {
        self.server = server
        self.share = share
    }

    /// Ends it at once; what runs ends with an error.
    func close() {
        let old = lock.withLock { () -> Link? in
            closed = true
            defer { link = nil }
            return link
        }
        old?.session.disconnect()
        gate.close()
    }

    private var isClosed: Bool { lock.withLock { closed } }

    /// Runs requests on the connection, opening it when there is none. `on`: only on that one (an open file). `transfers`: how many files the caller itself
    /// has open. Throws `FileError`, `SMBLost`, `SMBRefused` or `CancellationError`.
    ///
    /// Cancelled, it returns within `Limits.grace`: a request that is not answered by then is given up, with its connection – unless another transfer has
    /// a file open there; then the request runs out by itself and the next one waits for it.
    func perform<T: Sendable>(on wanted: Link? = nil, transfers own: Int = 0, within limit: Duration? = nil,
                              _ work: @escaping @Sendable (Link) async throws -> T) async throws -> T {
        try await gate.enter()
        let link: Link
        do {
            try Task.checkCancellation()
            if let wanted {
                guard isCurrent(wanted) else { throw SMBLost(error: FileError(.network, "The connection to the server broke off.")) }
                link = wanted
            } else {
                link = try await ready()
            }
        } catch {
            gate.leave()
            throw problem(error)
        }
        do {
            // from here on the run lets the next one through the gate
            return try await Run<T>(gate: gate).result(limit: limit ?? server.limits.answer, grace: server.limits.grace, work: { try await work(link) }) { reason in
                // out of time, or cancelled
                if case .cancelled = reason, self.lock.withLock({ link.transfers > own }) { return false }
                self.drop(link)
                return true
            } finally: { result in
                // (an answer that was not genuine ended it as well)
                if case .failure(let error) = result, SMBStatus.read(error) is SMBLost || link.session.isEnded {
                    self.drop(link)
                } else {
                    self.lock.withLock { link.lastUsed = .now }
                }
            }
        } catch {
            throw problem(error)
        }
    }

    private func problem(_ error: Error) -> Error {
        isClosed ? FileError(.cancelled, "The connection was closed.") : SMBStatus.read(error)
    }

    /// Signs in (or, when the connection stands already, does nothing).
    func open() async throws { try await perform { _ in } }

    /// Counts a file opened for a transfer (+1) or closed (-1).
    func count(_ change: Int, on link: Link) { lock.withLock { link.transfers += change } }

    private func isCurrent(_ link: Link) -> Bool { lock.withLock { self.link === link && !link.isDead } }

    private func drop(_ link: Link) {
        lock.withLock {
            link.isDead = true
            if self.link === link { self.link = nil }
        }
        link.session.disconnect()
    }

    /// The connection, standing: a new one when there is none or the old one no longer answers. (Behind the gate.)
    private func ready() async throws -> Link {
        let known = lock.withLock { link }
        if let known {
            if known.lastUsed.duration(to: .now) < server.limits.idle { return known }
            // The server may have closed it, or the device changed its network: then nothing would come back for a long time.
            let echo: Void? = try? await Run<Void>(gate: nil).result(limit: server.limits.echo, grace: .zero, work: { _ = try await known.session.echo() },
                                                                      giveUp: { _ in true }, finally: { _ in })
            if echo != nil {
                lock.withLock { known.lastUsed = .now }
                return known
            }
            drop(known)
            try Task.checkCancellation()
        }
        let made = try await Self.signedIn(server, share: share)
        let kept = lock.withLock { () -> Bool in
            guard !closed else { return false }
            link = made
            _isEncrypted = made.session.isEncrypted
            return true
        }
        guard kept else {
            made.session.disconnect()
            throw FileError(.cancelled, "The connection was closed.")
        }
        return made
    }

    // MARK: - signing in

    private static func signedIn(_ server: SMBServer, share: String) async throws -> Link {
        let login = server.login
        var refused: Error?
        for account in login.accounts {
            let current = Current()
            do {
                let link = try await Run<Link>(gate: nil).result(limit: server.limits.open, grace: .zero, work: {
                    // finds names the system's resolver does not (docs/MATGATE.md › 2)
                    let stream = try await NetworkTransport.connect(host: server.host, port: server.port, timeout: server.limits.reach)
                    let address = (stream as? NetworkStream)?.remoteAddress ?? server.host
                    let session = SMBSession(stream: stream, host: server.host, address: address, offer: server.offer)
                    guard current.set(session) else {
                        session.disconnect()
                        throw CancellationError()
                    }
                    do {
                        try await signIn(session, account: account, password: login.password)
                        try await openShare(session, share)
                    } catch {
                        session.disconnect()
                        throw error
                    }
                    return Link(session)
                }, giveUp: { _ in
                    current.end()
                    return true
                }, finally: { _ in })
                // the form of the name the server took is the only one asked from now on
                if login.accounts.count > 1, server.login == login { server.login.accounts = [account] }
                return link
            } catch let error as SMBRefused where error.asks {
                refused = error
            }
        }
        throw refused ?? FileError(.signIn, "No user name.")
    }

    private static func signIn(_ session: SMBSession, account: SMBLogin.Account, password: String) async throws {
        let agreed = try await session.negotiate()
        let flags: SMBSessionFlags
        do {
            flags = try await session.signIn(user: account.user, password: password, domain: account.domain)
        } catch let error as SMBFailure {
            let status = error.status
            let isGuest = account.user.lowercased() == "guest"
            if status == SMBStatus.accessDenied, !isGuest {
                // a wrong password is LOGON_FAILURE; this is the server's rule for everybody
                throw FileError(.unsupported, "The server refuses the session. (" + SMBStatus.hex(status) + ")",
                                reason: agreed.dialect.isThree ? .signInMethod : .noCommonSMB)
            }
            if status == SMBStatus.notSupported {
                throw FileError(.unsupported, "The server takes no sign-in with a password (NTLM). (" + SMBStatus.hex(status) + ")", reason: .signInMethod)
            }
            let problem = SMBStatus.error(status)
            if problem.kind == .signIn || status == SMBStatus.accessDenied {
                throw SMBRefused(error: FileError(.signIn, problem.message), asks: isGuest || !SMBStatus.accountTrouble.contains(status))
            }
            throw problem
        }
        // A NAS lets a name it does not know in as a guest (Samba's "map to guest"), who then sees the shares and may do nothing. Windows takes no such
        // sign-in either; whoever wants to be a guest says so.
        // Nor would the connection be protected then: anybody in between could say "guest" to be rid of the signatures.
        if !flags.isDisjoint(with: [.guest, .null]), account.user.lowercased() != "guest", !password.isEmpty {
            throw SMBRefused(error: FileError(.signIn, "The server does not know the user \(account.user) and lets in only a guest (user name \"guest\")."),
                             asks: true)
        }
        guard session.isEncrypted || !flags.contains(.encryptData) else { throw FileError.noCommonSMB }
    }

    private static func openShare(_ session: SMBSession, _ share: String) async throws {
        let tree: SMBSession.Tree
        do {
            tree = try await session.openShare(share)
        } catch let error as SMBFailure where error.status == SMBStatus.accessDenied {
            throw FileError(.denied, "The account may not use the share \(share). (" + SMBStatus.hex(error.status) + ")")
        } catch let error as SMBFailure where error.status == SMBStatus.nameNotFound {
            throw FileError(.notFound, "There is no share \(share).")
        }
        guard session.isEncrypted || !tree.demandsEncryption else { throw FileError.noCommonSMB }
        guard tree.isDisk || share == SMBFileSystem.pipes else {
            throw FileError(.unsupported, "\(share) is no share with files.")
        }
    }

    /// The session being signed in, for whoever gives up on it.
    private final class Current: @unchecked Sendable {
        private let lock = NSLock()
        private var session: SMBSession?
        private var ended = false
        func set(_ session: SMBSession) -> Bool {
            lock.withLock {
                self.session = session
                return !ended
            }
        }
        func end() {
            lock.withLock { () -> SMBSession? in
                ended = true
                return session
            }?.disconnect()
        }
    }
}

// MARK: - waiting

/// Why nobody waits for a request any more.
enum GivenUp { case late, cancelled }

/// One piece of work that must not wait for ever, and the gate it holds meanwhile.
private final class Run<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<T, Error>?
    private var early: Result<T, Error>?
    private var ended = false
    private var gate: Gate?

    init(gate: Gate?) { self.gate = gate }

    /// Lets the next one through the gate (once).
    func leave() {
        lock.withLock { () -> Gate? in
            defer { gate = nil }
            return gate
        }?.leave()
    }

    /// `giveUp`: ends what the work waits for (true), or leaves it running (false: nobody waits for it any more, and the gate stays held until it ends).
    /// `finally`: how the work ended, before the next one goes through the gate; not called for work given up.
    func result(limit: Duration, grace: Duration, work: @escaping @Sendable () async throws -> T, giveUp: @escaping @Sendable (GivenUp) -> Bool,
                finally: @escaping @Sendable (Result<T, Error>) -> Void) async throws -> T {
        let priority = Task.currentPriority
        let clock = Task.detached(priority: priority) { [self] in
            var overslept = false
            repeat {
                let start = ContinuousClock.now
                guard (try? await Task.sleep(for: limit)) != nil else { return }
                // iOS had suspended the app meanwhile: the server gets its time from now on, once
                overslept = !overslept && start.duration(to: .now) > limit + .seconds(5)
            } while overslept
            stop(.failure(FileError(.network, "The server does not answer.")), late: true) { giveUp(.late) }
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                let result = lock.withLock { () -> Result<T, Error>? in
                    if let early { return early }
                    waiting = continuation
                    return nil
                }
                if let result { continuation.resume(with: result) }
                Task.detached(priority: priority) { [self] in
                    let result: Result<T, Error>
                    do { result = .success(try await work()) } catch { result = .failure(error) }
                    clock.cancel()
                    if lock.withLock({ () -> Bool in
                        defer { ended = true }
                        return !ended
                    }) { finally(result) }
                    leave()
                    resume(result)
                }
            }
        } onCancel: {
            Task.detached(priority: priority) { [self] in
                if grace > .zero { try? await Task.sleep(for: grace) }
                stop(.failure(CancellationError()), late: false) { giveUp(.cancelled) }
            }
        }
    }

    private func stop(_ result: Result<T, Error>, late: Bool, _ giveUp: () -> Bool) {
        guard !lock.withLock({ ended }) else { return }
        if giveUp() {
            lock.withLock { ended = true }
            leave()
        }
        resume(result)
    }

    private func resume(_ result: Result<T, Error>) {
        lock.withLock { () -> CheckedContinuation<T, Error>? in
            guard early == nil else { return nil }
            early = result
            defer { waiting = nil }
            return waiting
        }?.resume(with: result)
    }
}

/// One at a time, in the order they came; a cancelled one leaves the queue.
final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var isTaken = false
    private var isClosed = false
    private var queue: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    func enter() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let answer = lock.withLock { () -> Result<Void, Error>? in
                    if isClosed { return .failure(FileError(.cancelled, "The connection was closed.")) }
                    // (a cancel before this point found nobody in the queue)
                    if Task.isCancelled { return .failure(CancellationError()) }
                    if !isTaken {
                        isTaken = true
                        return .success(())
                    }
                    queue.append((id, continuation))
                    return nil
                }
                if let answer { continuation.resume(with: answer) }
            }
        } onCancel: {
            lock.withLock { () -> CheckedContinuation<Void, Error>? in
                guard let index = queue.firstIndex(where: { $0.id == id }) else { return nil }
                return queue.remove(at: index).continuation
            }?.resume(throwing: CancellationError())
        }
    }

    func leave() {
        lock.withLock { () -> CheckedContinuation<Void, Error>? in
            guard !queue.isEmpty else {
                isTaken = false
                return nil
            }
            return queue.removeFirst().continuation
        }?.resume()
    }

    /// Everyone who waits, and whoever still comes, is turned away.
    func close() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
            isClosed = true
            defer { queue = [] }
            return queue.map(\.continuation)
        }
        for continuation in waiting { continuation.resume(throwing: FileError(.cancelled, "The connection was closed.")) }
    }
}
