import Foundation
import MatRemoteCore
import Network
import NIOCore
import NIOSSH
import NIOTransportServices

/// Where an SSH connection goes and what it signs in with (`SSHTerminal.Target` without the terminal, `FileTarget` for SFTP).
struct SSHLogin: Sendable, Equatable {
    var host: String
    var port: Int
    var userName: String
    /// The stored password ("" = none: asked when the server wants one).
    var password: String
    /// The text of the key file, if any, and its stored passphrase.
    var privateKey: String?
    var passphrase: String?
    /// The host key the server is known by, asked for first: its algorithm or that one's name (`SSHHostKey`).
    var knownHostKey: String?
}

/// An SSH connection with one session channel – what the terminal (a shell) and SFTP (a subsystem) share: TCP over Network.framework, the host key
/// (`HostKeyCheck`), the sign-in (`SignIn`), the channel, and why it ended.
final class SSHConnection: @unchecked Sendable {
    let login: SSHLogin

    private let lock = NSLock()
    /// The channel while TCP connects, for `abort`.
    private var connecting: Channel?
    private var parent: Channel?
    private var _session: Channel?
    private var _closedByUser = false
    private var aborted = false
    private var _failure: String?
    private var _signedInAs = ""
    private var _password = ""
    private var _hostKey: String?

    init(login: SSHLogin) {
        self.login = login
    }

    deinit {
        parent?.close(promise: nil)
    }

    /// The user name the server accepted, and the password tried last, once connected.
    var signedInAs: String { lock.withLock { _signedInAs } }
    var password: String { lock.withLock { _password } }
    /// The algorithm of the host key the server showed, once connected.
    var hostKey: String? { lock.withLock { _hostKey } }
    /// The session channel, once open.
    var session: Channel? { lock.withLock { _session } }
    var closedByUser: Bool { lock.withLock { _closedByUser } }
    /// The first error of the connection, in words.
    var failure: String? { lock.withLock { _failure } }

    /// Connects, checks the host key and signs in, then opens the session channel with the handler `session` makes; returns once that handler
    /// succeeded its promise. Throws ScreenError: `.network`, `.certificate` (host key refused), `.logonFailure` (refused three times or no way to
    /// sign in), `.cancelled` (a sheet was cancelled, `close()`), `.protocolError` – or what the handler failed its promise with.
    func open(host: SSHHost, timeout: TimeAmount,
              session: @escaping @Sendable (EventLoopPromise<Void>) -> any ChannelHandler) async throws {
        let hostKeys = HostKeyCheck(host: host, address: login.host, port: login.port)
        let auth = SignIn(target: login, host: host)
        let bootstrap = NIOTSConnectionBootstrap(group: NIOTSEventLoopGroup.singleton)
            .connectTimeout(timeout)
            .channelOption(NIOTSChannelOptions.waitForActivity, value: false)
            .tcpOptions(Self.tcpOptions())
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let stopped: Bool = self.lock.withLock {
                        self.connecting = channel
                        return self.aborted
                    }
                    if stopped { throw ScreenError(.cancelled, "The session was closed.") }
                    auth.connection = channel
                    var configuration = SSHClientConfiguration(userAuthDelegate: auth, serverAuthDelegate: hostKeys)
                    configuration.knownHostKeyType = self.login.knownHostKey.map(SSHHostKey.algorithm(named:))
                    let ssh = NIOSSHHandler(role: .client(configuration),
                                            allocator: channel.allocator, inboundChildChannelInitializer: nil)
                    try channel.pipeline.syncOperations.addHandlers([ssh, ConnectionWatch(connection: self)])
                }
            }

        let channel: Channel
        do {
            channel = try await bootstrap.connect(host: login.host, port: login.port).get()
        } catch {
            if lock.withLock({ aborted }) { throw ScreenError(.cancelled, "The session was closed.") }
            throw ScreenError(.network, Self.describe(error, host: login.host, port: login.port))
        }
        let cancelled: Bool = lock.withLock {
            connecting = nil
            if _closedByUser { return true }
            parent = channel
            return false
        }
        if cancelled {
            channel.close(promise: nil)
            throw ScreenError(.cancelled, "The session was closed.")
        }

        do {
            let child = try await openSession(on: channel, session)
            let closed: Bool = lock.withLock {
                _session = child
                return _closedByUser
            }
            if closed {
                channel.close(promise: nil)
                throw ScreenError(.cancelled, "The session was closed.")
            }
            lock.withLock {
                _signedInAs = auth.userName
                _password = auth.lastPassword
                _hostKey = hostKeys.algorithm
            }
        } catch {
            channel.close(promise: nil)
            if closedByUser { throw ScreenError(.cancelled, "The session was closed.") }
            if hostKeys.rejected { throw ScreenError(.certificate, "The host key was not trusted.") }
            if auth.cancelled { throw ScreenError(.cancelled, "The sign-in was cancelled.") }
            if let words = auth.refusal { throw ScreenError(.logonFailure, words) }
            if let screen = error as? ScreenError { throw screen }
            throw ScreenError(.network, failure ?? Self.describe(error, host: login.host, port: login.port))
        }
    }

    /// The session channel with its handler; fails when the connection ends before (refused sign-in, a host key not trusted, the network).
    private func openSession(on channel: Channel,
                             _ session: @escaping @Sendable (EventLoopPromise<Void>) -> any ChannelHandler) async throws -> Channel {
        let started = channel.eventLoop.makePromise(of: Void.self)
        let opened = channel.eventLoop.makePromise(of: Channel.self)
        channel.pipeline.handler(type: NIOSSHHandler.self).whenComplete { result in
            switch result {
            case .failure(let error):
                opened.fail(error)
            case .success(let ssh):
                ssh.createChannel(opened, channelType: .session) { child, type in
                    guard type == .session else { return child.eventLoop.makeFailedFuture(ScreenError(.protocolError, "Not a session channel.")) }
                    return child.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).flatMap {
                        child.eventLoop.makeCompletedFuture {
                            try child.pipeline.syncOperations.addHandler(session(started))
                        }
                    }
                }
            }
        }
        // the connection ending first (a refusal, the network) fails both
        channel.closeFuture.whenComplete { _ in
            opened.fail(ChannelError.ioOnClosedChannel)
            started.fail(ChannelError.ioOnClosedChannel)
        }
        let child = try await opened.futureResult.get()
        child.closeFuture.whenComplete { _ in started.fail(ChannelError.ioOnClosedChannel) }
        try await started.futureResult.get()
        return child
    }

    /// Waits until the session's channel or the whole connection ends, whichever is first, and closes the rest; false: there is none.
    func ended() async -> Bool {
        guard let (session, parent) = lock.withLock({ () -> (Channel, Channel)? in
            guard let session = _session, let parent = self.parent else { return nil }
            return (session, parent)
        }) else { return false }
        let done = session.eventLoop.makePromise(of: Void.self)
        session.closeFuture.whenComplete { _ in done.succeed(()) }
        parent.closeFuture.whenComplete { _ in done.succeed(()) }
        try? await done.futureResult.get()
        parent.close(promise: nil)
        return true
    }

    func close() {
        let parent: Channel? = lock.withLock {
            _closedByUser = true
            return self.parent
        }
        parent?.close(promise: nil)
    }

    /// `close` that also ends an attempt to connect at once instead of at its timeout.
    func abort() {
        let connecting: Channel? = lock.withLock {
            aborted = true
            return self.connecting
        }
        connecting?.close(promise: nil)
        close()
    }

    /// The words for how it ended: the first error counts.
    func failed(_ error: Error) {
        lock.withLock {
            if _failure == nil { _failure = Self.describe(error, host: login.host, port: login.port) }
        }
    }

    // MARK: - helpers

    /// Keep-alive as Matgate's sockets: after 30 s idle, every 10 s, 3 tries.
    static func tcpOptions() -> NWProtocolTCP.Options {
        let options = NWProtocolTCP.Options()
        options.enableKeepalive = true
        options.keepaliveIdle = 30
        options.keepaliveInterval = 10
        options.keepaliveCount = 3
        options.noDelay = true
        return options
    }

    static func describe(_ error: Error, host: String, port: Int) -> String {
        if let screen = error as? ScreenError { return screen.message }
        if let nw = error as? NWError {
            switch nw {
            case .posix(let code) where code == .ECONNREFUSED:
                return "\(host):\(port) refused the connection (no SSH server there?)."
            case .posix(let code) where code == .ETIMEDOUT:
                return "\(host):\(port) did not answer."
            case .dns:
                return "The name \(host) was not found."
            default:
                return nw.debugDescription
            }
        }
        if error is ChannelError {
            if case ChannelError.connectTimeout = error { return "\(host):\(port) did not answer." }
            return "\(host):\(port) could not be reached."
        }
        // the host key: a key of the person was looked at before (`SSHPrivateKey`)
        if case NIOSSHRSAKeyError.size(let bits) = error { return "The server's RSA key has \(bits) bits; 2048 to 8192 are supported." }
        if error is NIOSSHRSAKeyError { return "The server's RSA key is damaged." }
        if let ssh = error as? NIOSSHError {
            return "SSH: \(ssh)"
        }
        return String(describing: error)
    }
}

// MARK: - the delegates

/// The host key against what the app trusts (it asks the person when it is new or changed).
final class HostKeyCheck: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    private weak var host: SSHHost?
    private let address: String
    private let port: Int
    private let lock = NSLock()
    private var _rejected = false
    private var _algorithm: String?

    init(host: SSHHost, address: String, port: Int) {
        self.host = host
        self.address = address
        self.port = port
    }

    var rejected: Bool { lock.withLock { _rejected } }
    /// The algorithm of the key shown.
    var algorithm: String? { lock.withLock { _algorithm } }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let info = SSHHostKey(host: address, port: port, key: hostKey)
        let host = self.host
        lock.withLock { _algorithm = info.algorithm }
        Task {
            let decision = await host?.trust(info) ?? .reject
            if decision == .reject {
                lock.withLock { _rejected = true }
                validationCompletePromise.fail(ScreenError(.certificate, "The host key was not trusted."))
            } else {
                validationCompletePromise.succeed(())
            }
        }
    }
}

/// The sign-in: the key first (asking for its passphrase), then the password stored, then the password asked – three tries, as OpenSSH.
final class SignIn: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    private enum Offered { case none, key, password }

    private weak var host: SSHHost?
    private let target: SSHLogin
    private let lock = NSLock()
    private var _userName: String
    private var password: String
    private var passwordTried = false
    private var keyTried = false
    private var asked = 0
    private var last = Offered.none
    private var _cancelled = false
    private var _refusal: String?
    /// The connection: closed when the sign-in gives up (SwiftNIO SSH would wait for the server to give up – its LoginGraceTime, two minutes).
    private var _connection: Channel?
    var connection: Channel? {
        get { lock.withLock { _connection } }
        set { lock.withLock { _connection = newValue } }
    }

    init(target: SSHLogin, host: SSHHost) {
        self.target = target
        self.host = host
        _userName = target.userName
        password = target.password
    }

    var userName: String { lock.withLock { _userName } }
    /// The password tried last (the accepted one, once signed in with a password).
    var lastPassword: String { lock.withLock { password } }
    var cancelled: Bool { lock.withLock { _cancelled } }
    /// Why the sign-in failed, in words (nil while it did not).
    var refusal: String? { lock.withLock { _refusal } }

    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        Task {
            let offer = await next(availableMethods)
            nextChallengePromise.succeed(offer)
            if case .none = offer { connection?.close(promise: nil) }
        }
    }

    private func next(_ available: NIOSSHAvailableUserAuthenticationMethods) async -> NIOSSHUserAuthenticationOffer? {
        guard let host else { return nil }
        let refusedBefore = lock.withLock { last == .password }

        // no user name stored: ask for it (with the password, when that is what will be needed)
        if userName.isEmpty {
            let needsPassword = password.isEmpty && (target.privateKey ?? "").isEmpty
            guard let answer = await host.credentials(CredentialRequest(need: needsPassword ? [.username, .password] : [.username])),
                  !answer.userName.isEmpty else {
                return cancel()
            }
            lock.withLock {
                _userName = answer.userName
                if needsPassword { password = answer.password }
            }
        }

        // 1. the key
        if available.contains(.publicKey), let text = target.privateKey, !text.isEmpty, !lock.withLock({ keyTried }) {
            lock.withLock { keyTried = true }
            if let key = await unlock(text, host: host) {
                lock.withLock { last = .key }
                return NIOSSHUserAuthenticationOffer(username: userName, serviceName: "", offer: .privateKey(.init(privateKey: key.key)))
            }
            if cancelled { return nil }
        }

        // 2. the password: the stored one once, then asked (three times at most)
        if available.contains(.password) {
            let stored: String? = lock.withLock {
                if !passwordTried && !password.isEmpty {
                    passwordTried = true
                    return password
                }
                return nil
            }
            if let stored {
                lock.withLock { last = .password }
                return NIOSSHUserAuthenticationOffer(username: userName, serviceName: "", offer: .password(.init(password: stored)))
            }
            guard lock.withLock({ asked < 3 }) else {
                return refuse("The sign-in was refused.")
            }
            lock.withLock { asked += 1 }
            let request = CredentialRequest(need: [.password], userName: userName, failed: refusedBefore)
            guard let answer = await host.credentials(request), !answer.password.isEmpty else {
                return cancel()
            }
            lock.withLock {
                password = answer.password
                passwordTried = true
                last = .password
                if !answer.userName.isEmpty { _userName = answer.userName }
            }
            return NIOSSHUserAuthenticationOffer(username: userName, serviceName: "", offer: .password(.init(password: answer.password)))
        }

        if lock.withLock({ last }) != .none {
            return refuse("The sign-in was refused.")
        }
        if available.isEmpty {
            return refuse("The server offers no way of signing in that MatGate supports (only keyboard-interactive?).")
        }
        if available.contains(.publicKey) && (target.privateKey ?? "").isEmpty {
            return refuse("The server only accepts a key. Add a key file to the connection.")
        }
        return refuse("The sign-in was refused.")
    }

    /// The key, asking for its passphrase when it has one and none is stored (three times at most); nil: not used.
    private func unlock(_ text: String, host: SSHHost) async -> SSHPrivateKey? {
        var passphrase = target.passphrase
        var failed = false
        for _ in 0..<3 {
            do {
                return try SSHPrivateKey(text: text, passphrase: passphrase)
            } catch SSHPrivateKey.ParseError.needsPassphrase {
            } catch SSHPrivateKey.ParseError.wrongPassphrase {
                failed = true
            } catch {
                // a key that cannot be used (DSA, too short, damaged): the password may still do
                lock.withLock { if _refusal == nil { _refusal = SSHTerminal.keyProblem(error) } }
                return nil
            }
            guard let answer = await host.passphrase(failed: failed) else { return nil }
            passphrase = answer
        }
        return nil
    }

    private func cancel() -> NIOSSHUserAuthenticationOffer? {
        lock.withLock { _cancelled = true }
        return nil
    }

    private func refuse(_ words: String) -> NIOSSHUserAuthenticationOffer? {
        lock.withLock { if _refusal == nil || last != .none { _refusal = words } }
        return nil
    }
}

/// Notes an error of the connection (the words for `run`'s end).
private final class ConnectionWatch: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = Any
    private weak var connection: SSHConnection?

    init(connection: SSHConnection) {
        self.connection = connection
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        connection?.failed(error)
        context.close(promise: nil)
    }
}
