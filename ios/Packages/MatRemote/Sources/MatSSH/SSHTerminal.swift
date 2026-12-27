import Foundation
import MatRemoteCore
import NIOCore
import NIOSSH

/// What an SSH session asks of the app while it connects: the host key (trust on first use, as an RDP certificate), a user name and password, the
/// passphrase of a key. All of them may take as long as the person needs (a sheet).
public protocol SSHHost: AnyObject, Sendable {
    /// The user name and/or password (`request.need`); nil = cancelled.
    func credentials(_ request: CredentialRequest) async -> Credentials?
    /// The passphrase of the key file (`failed`: the one before did not open it); nil = go on without the key.
    func passphrase(failed: Bool) async -> String?
    func trust(_ key: SSHHostKey) async -> TrustDecision
}

/// A terminal on an SSH server (docs/MATGATE.md › SSH): SwiftNIO SSH over Network.framework (`NIOTransportServices`), a session channel with a PTY
/// (`xterm-256color`) and a shell; the bytes both ways, the window size when the view changes. Signs in with a key (Ed25519, ECDSA – OpenSSH,
/// PKCS#8, SEC1; a passphrase asked) and/or a password (asked when none is stored or the one stored was refused; three tries, as OpenSSH).
/// No agent, no port forwarding, no keyboard-interactive (SwiftNIO SSH offers only public key and password).
public final class SSHTerminal: @unchecked Sendable {
    public struct Target: Sendable, Equatable {
        public var host: String
        public var port: Int
        public var userName: String
        /// The stored password ("" = none: asked when the server wants one).
        public var password: String
        /// The text of the key file, if any.
        public var privateKey: String?
        /// The stored passphrase of the key, if any.
        public var passphrase: String?
        public var term: String
        /// The host key the server is known by, asked for first: its algorithm or that one's name (`SSHHostKey`); nil: not known yet.
        public var knownHostKey: String?

        public init(host: String, port: Int = 22, userName: String = "", password: String = "", privateKey: String? = nil, passphrase: String? = nil,
                    term: String = "xterm-256color", knownHostKey: String? = nil) {
            self.host = host
            self.port = port
            self.userName = userName
            self.password = password
            self.privateKey = privateKey
            self.passphrase = passphrase
            self.term = term
            self.knownHostKey = knownHostKey
        }
    }

    public let target: Target
    /// The bytes the shell printed (stdout and stderr), on NIO's thread in the order they came.
    public var onOutput: (@Sendable ([UInt8]) -> Void)?
    public var connectTimeout: TimeAmount = .seconds(15)

    private let lock = NSLock()
    private let connection: SSHConnection
    private var exitStatus: Int?
    private var exitSignal: String?
    private var size: (columns: Int, rows: Int) = (80, 24)

    public init(target: Target) {
        self.target = target
        connection = SSHConnection(login: SSHLogin(host: target.host, port: target.port, userName: target.userName, password: target.password,
                                                   privateKey: target.privateKey, passphrase: target.passphrase, knownHostKey: target.knownHostKey))
    }

    /// The user name the server accepted (asked when none was stored), once connected.
    public var signedInAs: String { connection.signedInAs }

    // MARK: - connecting

    /// Connects, checks the host key and signs in, then opens the shell. Throws ScreenError: `.network`, `.certificate` (host key refused),
    /// `.logonFailure` (refused three times or no way to sign in), `.cancelled` (a sheet was cancelled, `close()`), `.protocolError`.
    public func connect(host: SSHHost, columns: Int, rows: Int) async throws {
        lock.withLock { size = (Self.clampColumns(columns), Self.clampRows(rows)) }
        let term = target.term
        try await connection.open(host: host, timeout: connectTimeout) { started in
            let (columns, rows) = self.lock.withLock { self.size }
            return ShellHandler(terminal: self, started: started, term: term, columns: columns, rows: rows)
        }
    }

    // MARK: - running

    /// Waits until the shell ends: `exit` on the server (`.remoteClosed("exit N")` – never reconnected by itself), the connection broke
    /// (`.network`), `close()` (`.userClosed`).
    public func run() async -> EndReason {
        guard await connection.ended() else { return connection.closedByUser ? .userClosed : .error("Not connected.") }
        if connection.closedByUser { return .userClosed }
        return lock.withLock {
            if let exitSignal { return .remoteClosed("signal \(exitSignal)") }
            if let exitStatus { return .remoteClosed("exit \(exitStatus)") }
            return .network(connection.failure ?? "The connection was closed.")
        }
    }

    /// Bytes typed (UTF-8, escape sequences); dropped while not connected.
    public func send(_ bytes: [UInt8]) {
        guard !bytes.isEmpty, let shell = connection.session else { return }
        var buffer = shell.allocator.buffer(capacity: bytes.count)
        buffer.writeBytes(bytes)
        shell.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(buffer)), promise: nil)
    }

    /// The terminal's size in characters (the view changed: a window-change request).
    public func resize(columns: Int, rows: Int) {
        let wanted = (Self.clampColumns(columns), Self.clampRows(rows))
        let changed: Bool = lock.withLock {
            guard size != wanted else { return false }
            size = wanted
            return true
        }
        guard changed, let shell = connection.session else { return }
        let request = SSHChannelRequestEvent.WindowChangeRequest(terminalCharacterWidth: wanted.0, terminalRowHeight: wanted.1,
                                                                terminalPixelWidth: 0, terminalPixelHeight: 0)
        shell.triggerUserOutboundEvent(request, promise: nil)
    }

    public var columns: Int { lock.withLock { size.columns } }
    public var rows: Int { lock.withLock { size.rows } }

    public func close() {
        connection.close()
    }

    // MARK: - what the handlers say

    fileprivate func received(_ bytes: [UInt8]) {
        onOutput?(bytes)
    }

    fileprivate func exited(status: Int?, signal: String?) {
        lock.withLock {
            if let status { exitStatus = status }
            if let signal { exitSignal = signal }
        }
    }

    fileprivate func failed(_ error: Error) {
        connection.failed(error)
    }

    // MARK: - helpers

    static func clampColumns(_ value: Int) -> Int { min(1000, max(10, value)) }
    static func clampRows(_ value: Int) -> Int { min(500, max(5, value)) }
}

extension SSHTerminal {
    /// A key that cannot be used, in words.
    public static func keyProblem(_ error: Error) -> String {
        switch error as? SSHPrivateKey.ParseError {
        case .unsupportedType(let type)?:
            return "\(type) keys are not supported; use an Ed25519, ECDSA or RSA key."
        case .rsaSize(let bits)?:
            return "The RSA key has \(bits) bits; 2048 to 8192 are supported."
        case .unsupportedCipher(let cipher)?:
            return "The key file is encrypted with \(cipher), which is not supported."
        case .notAKey?:
            return "The key file is not a private key."
        case .wrongPassphrase?:
            return "The passphrase does not open the key."
        case .needsPassphrase?:
            return "The key needs its passphrase."
        default:
            return "The key file is damaged."
        }
    }
}

// MARK: - the handlers

/// The session channel: asks for the PTY and the shell, hands on what the shell prints, notes how it ended.
private final class ShellHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData

    private weak var terminal: SSHTerminal?
    private let started: EventLoopPromise<Void>
    private let term: String
    private let columns: Int
    private let rows: Int
    private var shellAsked = false

    init(terminal: SSHTerminal, started: EventLoopPromise<Void>, term: String, columns: Int, rows: Int) {
        self.terminal = terminal
        self.started = started
        self.term = term
        self.columns = columns
        self.rows = rows
    }

    func handlerAdded(context: ChannelHandlerContext) {
        // the PTY without a reply (a server that refuses it still gives a shell), then the shell with one
        let pty = SSHChannelRequestEvent.PseudoTerminalRequest(wantReply: false, term: term, terminalCharacterWidth: columns, terminalRowHeight: rows,
                                                               terminalPixelWidth: 0, terminalPixelHeight: 0, terminalModes: SSHTerminalModes([:]))
        context.triggerUserOutboundEvent(pty, promise: nil)
        shellAsked = true
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.ShellRequest(wantReply: true), promise: nil)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let message = unwrapInboundIn(data)
        guard case .byteBuffer(let buffer) = message.data, buffer.readableBytes > 0 else { return }
        terminal?.received(Array(buffer.readableBytesView))
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case is ChannelSuccessEvent:
            started.succeed(())
        case is ChannelFailureEvent:
            started.fail(ScreenError(.protocolError, "The server refused a shell."))
            context.close(promise: nil)
        case let status as SSHChannelRequestEvent.ExitStatus:
            terminal?.exited(status: status.exitStatus, signal: nil)
        case let signal as SSHChannelRequestEvent.ExitSignal:
            terminal?.exited(status: nil, signal: signal.signalName)
        case let channel as ChannelEvent where channel == .inputClosed:
            // the server sent EOF: the channel closes when it says close
            break
        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        terminal?.failed(error)
        started.fail(error)
        context.close(promise: nil)
    }
}
