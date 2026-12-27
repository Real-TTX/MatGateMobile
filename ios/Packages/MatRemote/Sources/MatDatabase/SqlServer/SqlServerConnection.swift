import Foundation
import MatRemoteCore
import MatRDP
import Security

/// One signed-in connection: it runs one batch after the other.
final class SqlServerConnection: @unchecked Sendable {
    typealias Dial = @Sendable (_ host: String, _ port: Int) async throws -> ByteStream

    private let stream: ByteStream
    private let reader: SqlServerReader
    private var packetSize: Int

    private init(stream: ByteStream, packetSize: Int) {
        self.stream = stream
        self.packetSize = packetSize
        reader = SqlServerReader(stream)
    }

    func close() { stream.close() }

    // MARK: - opening

    /// How long the server has for a stop before the connection is closed – then it notices itself that nobody listens.
    static let stopSeconds = 10.0

    /// The person may think longer about a certificate than a server waits for the login (a minute): then once more, with the answer known.
    private final class Patience: @unchecked Sendable {
        private let lock = NSLock()
        private var asked = false
        func question<T>(_ body: () async throws -> T) async rethrows -> T {
            let start = ContinuousClock.now
            defer { if ContinuousClock.now - start > .seconds(5) { lock.withLock { asked = true } } }
            return try await body()
        }
        /// True once.
        func wasLong() -> Bool { lock.withLock { defer { asked = false }; return asked } }
    }

    private enum Opened { case ready(SqlServerConnection), elsewhere(host: String, port: Int), tryStrict }

    static func open(_ session: DatabaseSession, login: Credentials, host: String, port: Int, database: String, strict: Bool = false,
                     dial: @escaping Dial) async throws -> SqlServerConnection {
        var (host, port, strict, hops) = (host, port, strict, 0)
        var hungUp = false
        while true {
            let patience = Patience()
            let opened: Opened
            do {
                opened = try await attempt(session, login, host, port, database, strict, patience, dial)
            } catch let error as DatabaseError where error.kind == .network && error.reason != .encryptionGone && patience.wasLong() {
                try Task.checkCancellation()
                opened = try await attempt(session, login, host, port, database, strict, patience, dial)
            } catch let error as DatabaseError where error.reason == .tlsFailed && hungUp {
                throw DatabaseError(.network, "The server closed the connection before it said anything.")
            }
            switch opened {
            case .ready(let connection): return connection
            case .tryStrict: (strict, hungUp) = (true, true)
            case .elsewhere(let newHost, let newPort):
                hops += 1
                guard hops <= 5 else { throw DatabaseError(.network, "The server sends from one place to the next.") }
                (host, port) = (SqlServerBrowser.split(newHost).host, newPort)
            }
        }
    }

    private static func attempt(_ session: DatabaseSession, _ login: Credentials, _ host: String, _ port: Int, _ database: String, _ strict: Bool,
                                _ patience: Patience, _ dial: @escaping Dial) async throws -> Opened {
        let base = try await dial(host, port)
        do {
            return try await signIn(base, session, login, host, port, database, strict, patience)
        } catch {
            base.close()
            throw error is CancellationError ? error : DatabaseSession.error(error)
        }
    }

    private static func signIn(_ base: ByteStream, _ session: DatabaseSession, _ login: Credentials, _ host: String, _ port: Int, _ database: String,
                               _ strict: Bool, _ patience: Patience) async throws -> Opened {
        var stream = base
        if strict { stream = try await startTLS(base, session, host, port, strict: true, patience) }

        let asking = stream
        let answer: [UInt8]
        do {
            answer = try await databaseTimed(DatabaseLimits.connectSeconds, closing: base) {
                try await SqlServerPacket.send(SqlServerPacket.prelogin, SqlServerPrelogin.request(strict: strict), size: SqlServerPacket.firstSize, to: asking)
                return try await self.answer(asking)
            }
        } catch let error where !strict && (error is StreamClosed || (error as? ScreenError)?.kind == .network) {
            // A server that takes only TDS 8 ("strict") hangs up on the first readable byte.
            base.close()
            return .tryStrict
        }
        let encryption = try SqlServerPrelogin.answer(answer)
        // DOMAIN\user is a Windows account too: a login of SQL Server's own cannot have the backslash.
        let account = NtlmClient.splitUserName(login.userName, login.domain)
        let isWindows = !account.domain.isEmpty
        if !strict {
            switch encryption {
            case .on, .required:
                stream = try await startTLS(base, session, host, port, strict: false, patience)
            case .notSupported:
                try await patience.question { try await session.allowUnencrypted(isWindows ? .data : .password) }
            case .off: // only the login encrypted, against our word
                throw DatabaseError(.network, "The server does not encrypt what was asked to be encrypted.", reason: .tlsFailed)
            }
        }

        var ntlm: NtlmClient?
        var first = SqlServerLogin(strict: strict, server: host, database: database)
        if isWindows {
            do {
                let client = try NtlmClient(user: account.user, domain: account.domain, password: login.password, workstation: SqlServerLogin.program,
                                            targetName: "MSSQLSvc/\(host):\(port)")
                first.sspi = try client.createNegotiate()
                ntlm = client
            } catch {
                throw DatabaseError(.signIn, "Not a Windows account's name.")
            }
        } else {
            first.userName = login.userName
            first.password = login.password
        }
        let connection = SqlServerConnection(stream: stream, packetSize: SqlServerPacket.firstSize)
        let (message, signing) = (try first.message(), SqlServerBox(ntlm))
        let response = try await databaseTimed(DatabaseLimits.connectSeconds, closing: base) {
            try await connection.logIn(message, signing.value)
        }
        if let error = response.error(login: true) { throw error }
        if let route = response.route { base.close(); return .elsewhere(host: route.host, port: route.port) }
        guard response.loggedIn else { throw SqlServerReader.broken }
        return .ready(connection)
    }

    /// The answer to PRELOGIN: small, in one packet or a few.
    private static func answer(_ stream: ByteStream) async throws -> [UInt8] {
        var bytes: [UInt8] = []
        while true {
            let packet = try await SqlServerPacket.read(from: stream, types: [SqlServerPacket.response])
            bytes += packet.payload
            if packet.isLast { return bytes }
            guard bytes.count <= 65536 else { throw SqlServerReader.tooLarge }
        }
    }

    private static func startTLS(_ base: ByteStream, _ session: DatabaseSession, _ host: String, _ port: Int, strict: Bool,
                                 _ patience: Patience) async throws -> ByteStream {
        do {
            let secure = try SqlServerTLSStream(base: base, options: SqlServerTLSOptions(serverName: host, strict: strict))
            var shown: CertificateInfo?
            try await secure.handshake(wrapped: !strict, seconds: DatabaseLimits.connectSeconds) { trust in
                let info = try await certificate(trust, host: host, port: port)
                guard await patience.question({ await session.check(info) }) else {
                    try Task.checkCancellation()
                    throw DatabaseError(.certificate, "The server's certificate was refused.")
                }
                shown = info
            }
            guard let shown else { throw DatabaseError(.certificate, "The server showed no certificate.") }
            session.secured(shown)
            return secure
        } catch let error as SqlServerTLSError {
            throw DatabaseError(.network, error.message, reason: .tlsFailed)
        } catch is StreamClosed {
            // So an old server ends it that knows only TLS 1.0.
            throw DatabaseError(.network, "The server closed the connection while the encryption was agreed on.", reason: .tlsFailed)
        }
    }

    /// What the system says of the certificate, away from the tasks' threads: it may ask the network (revocation, a missing certificate between).
    private static func certificate(_ trust: SecTrust, host: String, port: Int) async throws -> CertificateInfo {
        let box = SqlServerBox(trust)
        return try await databaseRace {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let trust = box.value
                    guard let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else {
                        return continuation.resume(throwing: DatabaseError(.certificate, "The server showed no certificate."))
                    }
                    let isTrusted = SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString)) == errSecSuccess
                        && SecTrustEvaluateWithError(trust, nil)
                    continuation.resume(returning: Certificate.info(der: [UInt8](SecCertificateCopyData(leaf) as Data), host: host, port: port, systemTrusted: isTrusted))
                }
            }
        }
    }

    private func logIn(_ message: [UInt8], _ ntlm: NtlmClient?) async throws -> SqlServerResponse {
        try await send(SqlServerPacket.login, message)
        var response = SqlServerResponse()
        try await receiveLogin(&response)
        if let challenge = response.challenge, response.errors.isEmpty {
            guard let ntlm else { throw SqlServerReader.broken }
            let proof: [UInt8]
            do {
                proof = try ntlm.createAuthenticate(challenge)
            } catch {
                // Kerberos only, or half an NTLM.
                throw DatabaseError(.unsupported, "The Windows sign-in with this server did not work.", reason: .signInMethod("NTLM"))
            }
            response.challenge = nil
            try await send(SqlServerPacket.sspi, proof)
            try await receiveLogin(&response)
        }
        return response
    }

    private func send(_ type: UInt8, _ payload: [UInt8]) async throws {
        try await SqlServerPacket.send(type, payload, size: packetSize, to: stream)
    }

    private func receiveLogin(_ response: inout SqlServerResponse) async throws {
        do {
            try await receive(&response)
        } catch {
            // The server says why it refuses and hangs up.
            if response.errors.isEmpty || error is DatabaseError { throw error }
        }
    }

    private func receive(_ response: inout SqlServerResponse) async throws {
        try await response.read(reader)
        if let size = response.packetSize { packetSize = size }
    }

    // MARK: - running

    /// Runs a batch to its end and gives all of it; `seconds` nil: as long as it takes. A cancelled task and the end of the time stop it on the server
    /// (ATTENTION); the connection can be used on afterwards – unless it was stopped with half the batch sent: then it is closed, and nothing ran.
    /// What a person typed (no `seconds`) may have changed something: when the server had the whole batch and did not say that it stopped it, or was done
    /// before the stop came, the error is `.stopUnconfirmed`.
    func run(_ sql: String, seconds: Double? = nil, rowLimit: Int = DatabaseLimits.rows) async throws -> DbBatch {
        let stop = SqlServerStop(stream)
        return try await withTaskCancellationHandler {
            let timer = seconds.map { seconds in
                Task.detached {
                    guard (try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))) != nil else { return }
                    stop.stop(DatabaseError(.timeout, "The server did not finish in time; the statement was stopped."))
                }
            }
            defer { timer?.cancel() }
            var response = SqlServerResponse(collector: ResultCollector(rowLimit: rowLimit))
            var wasDone = false
            do {
                try await SqlServerPacket.send(SqlServerPacket.batch, Self.batch(sql), size: packetSize, to: stream, before: stop.sending)
                stop.sent()
                try await receive(&response)
                if stop.ended(), !response.stopped {
                    // The stop's answer comes in a message of its own: always from SQL Server 2022, whose statement ends as broken off before it.
                    // One that ended as if nothing had been was done before the stop came.
                    wasDone = !response.brokenOff
                    while !response.stopped { try await receive(&response) }
                }
            } catch {
                stop.finished()
                if seconds == nil, stop.reason != nil, stop.serverHasTheBatch, wasDone || !response.stopped { throw DatabaseSession.unconfirmedStop }
                throw stop.reason ?? (error is DatabaseError ? error : response.lost(error))
            }
            stop.finished()
            if seconds == nil, stop.reason != nil, wasDone { throw DatabaseSession.unconfirmedStop }
            if let reason = stop.reason { throw reason }
            if let error = response.error(login: false) { throw error }
            return response.collector.finish()
        } onCancel: {
            stop.stop(CancellationError())
        }
    }

    /// SQLBatch: a header that says "no transaction", then the text.
    static func batch(_ sql: String) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(22 + sql.utf16.count * 2)
        out.put32(22)
        out.put32(18)
        out.put16(2)
        out += [0, 0, 0, 0, 0, 0, 0, 0]
        out.put32(1)
        out.putText(sql)
        return out
    }
}

/// The stop of one batch. The server runs nothing before it has the last packet: until that one goes out a stop only keeps it back, and closes the
/// connection when a part is there already. From then on it is the ATTENTION – after the whole batch and before its answer is read; the reading goes on
/// until the server said that it stopped.
private final class SqlServerStop: @unchecked Sendable {
    private enum State { case waiting, incomplete, last, running, ended }
    private let stream: ByteStream
    private let lock = NSLock()
    private var state = State.waiting
    private var why: Error?
    private var hasAll = false
    private var grace: Task<Void, Never>?

    init(_ stream: ByteStream) { self.stream = stream }

    var reason: Error? { lock.withLock { why } }
    /// The last packet went out, or may have: the server can run the batch.
    var serverHasTheBatch: Bool { lock.withLock { hasAll } }

    func stop(_ reason: Error) {
        let state = lock.withLock { () -> State in
            guard self.state != .ended, why == nil else { return .ended }
            why = reason
            if self.state == .last || self.state == .running {
                // Tasks of their own: the one that is stopped starts nothing any more.
                grace = Task.detached { [stream] in
                    guard (try? await Task.sleep(nanoseconds: UInt64(SqlServerConnection.stopSeconds * 1_000_000_000))) != nil else { return }
                    stream.close()
                }
            }
            return self.state
        }
        switch state {
        case .incomplete: stream.close() // also ends a write that waits for the network
        case .running: attention()
        case .waiting, .last, .ended: break
        }
    }

    /// The next packet of the batch goes out now, unless it was stopped.
    func sending(isLast: Bool) throws {
        try lock.withLock {
            if let why { throw why }
            state = isLast ? .last : .incomplete
            hasAll = isLast
        }
    }

    func sent() {
        let late = lock.withLock { () -> Bool in
            state = .running
            return why != nil
        }
        if late { attention() }
    }

    /// The answer is read; true: a stop is on its way, and the server will answer that too.
    func ended() -> Bool {
        lock.withLock { state = .ended; return why != nil }
    }

    func finished() {
        lock.withLock { state = .ended; grace?.cancel() }
    }

    private func attention() {
        Task.detached { [stream] in
            do {
                try await SqlServerPacket.send(SqlServerPacket.attention, size: SqlServerPacket.firstSize, to: stream)
            } catch {
                stream.close()
            }
        }
    }
}

/// Carries what the compiler cannot know to be used by one task at a time.
private struct SqlServerBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
