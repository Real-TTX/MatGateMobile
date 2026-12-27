import Foundation
import Network
import Security
import XCTest
@testable import MatFiles
@testable import MatRemoteCore

/// An FTP server in memory on the loopback: enough of RFC 959/2428/3659/4217 for `FTPFileSystem`, and the oddities of real servers as switches.
/// Paths are kept as the bytes the client sent, read as Latin-1 (`key`): so a test sees exactly what went over the wire.
final class FTPFakeServer: @unchecked Sendable {
    enum Node { case folder, file([UInt8]), link(String) }
    enum Style { case facts, unix, dos }

    struct Options {
        var style = Style.unix
        var user = "demo", password = "geheim"
        var home = "/"
        var extendedPassive = true
        /// The address PASV names.
        var passiveAddress = "10,99,99,99"
        /// "-a" is a name for this server.
        var ignoresHiddenSwitch = false
        /// A link is listed as the folder it leads to (MLSD without a word for links).
        var hidesLinks = false
        /// AUTH TLS: offered in FEAT, and demanded before USER.
        var offersTLS = false, demandsTLS = false
        var refusesAuth = false, refusesProtection = false
        /// "522 … session reuse required" for the first so many protected data connections.
        var refusedSessions = 0
        /// Fixed answers instead of what the server would do ("STOR": "552 Quota exceeded").
        var answers: [String: String] = [:]
        /// RETR sends so many bytes and then nothing more.
        var stallsAfter: Int?
        /// STOR breaks off after so many bytes: "452 No space left".
        var fullAfter: Int?
        /// An upload lies in a file of its own until it is complete (ProFTPD's HiddenStores).
        var swapsAtEnd = false
        /// "Report.pdf" and "report.pdf" are the same file (Windows).
        var ignoresCase = false
        /// What may not be deleted (its folder is read-only), and what DELE and RMD say to it.
        var locked: Set<String> = []
        var lockedAnswer = "550 Permission denied."
    }

    static func key(_ text: String) -> String { String(String.UnicodeScalarView(text.utf8.map { Unicode.Scalar($0) })) }
    static func bytes(_ key: String) -> [UInt8] { key.unicodeScalars.map { UInt8($0.value) } }

    private let lock = NSLock()
    private var _options: Options
    private var _nodes: [String: Node] = ["/": .folder]
    private var _log: [String] = []
    private var connections: [NetworkStream] = []
    private var _connected = 0
    private let listener: NWListener
    private let queue = DispatchQueue(label: "ftp-fake-server")
    private var identity: SecIdentity?
    private let sessionID = Array(UUID().uuidString.utf8)

    var port: Int { Int(listener.port?.rawValue ?? 0) }
    var options: Options { get { lock.withLock { _options } } set { lock.withLock { _options = newValue } } }
    var log: [String] { lock.withLock { _log } }
    /// Control connections so far.
    var connected: Int { lock.withLock { _connected } }

    init(_ options: Options = Options()) async throws {
        _options = options
        if options.offersTLS || options.demandsTLS { identity = try Self.testIdentity() }
        listener = try await Self.listen(queue: queue) { _ in }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            let stream = NetworkStream(connection: connection)
            self.lock.withLock { self.connections.append(stream); self._connected += 1 }
            Task { await self.serve(stream) }
        }
    }

    func stop() {
        listener.cancel()
        dropAll()
    }

    /// As a server that throws idle connections out.
    func dropAll() {
        let all = lock.withLock { () -> [NetworkStream] in defer { connections = [] }; return connections }
        all.forEach { $0.close() }
    }

    func put(_ path: String, _ node: Node) { lock.withLock { _nodes[path] = node } }
    subscript(_ path: String) -> Node? { lock.withLock { _nodes[path] } }
    func content(_ path: String) -> [UInt8]? { if case .file(let bytes)? = self[path] { return bytes }; return nil }
    var paths: [String] { lock.withLock { _nodes.keys.sorted() } }

    private static func listen(queue: DispatchQueue, _ accept: @escaping @Sendable (NWConnection) -> Void) async throws -> NWListener {
        let parameters = NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = accept
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Once()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: once.run { continuation.resume() }
                case .failed(let error): once.run { continuation.resume(throwing: error) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
        return listener
    }

    // MARK: one control connection

    private final class Data {
        let listener: NWListener
        let accepted: AsyncStream<NetworkStream>
        init(queue: DispatchQueue) async throws {
            var put: AsyncStream<NetworkStream>.Continuation!
            accepted = AsyncStream { put = $0 }
            let into = put!
            listener = try await FTPFakeServer.listen(queue: queue) { into.yield(NetworkStream(connection: $0)) }
        }
    }

    private func names(_ path: String) -> [String] {
        let prefix = path == "/" ? "/" : path + "/"
        return lock.withLock { _nodes.keys.filter { $0 != "/" && $0.hasPrefix(prefix) && !$0.dropFirst(prefix.count).contains("/") }.sorted() }
    }

    /// The node behind links.
    private func resolved(_ path: String) -> (String, Node)? {
        guard let node = self[path] else { return nil }
        if case .link(let target) = node { return resolved(target) }
        return (path, node)
    }

    /// The path with the links of its folders followed, the last name as it is.
    private func behindLinks(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/"), slash != path.startIndex else { return path }
        let folder = behindLinks(String(path[..<slash]))
        return (resolved(folder)?.0 ?? folder) + path[slash...]
    }

    private func serve(_ base: NetworkStream) async {
        var stream: ByteStream = base
        var user = "", signedIn = false, protected = false, folder = "/", from: String?
        var data: Data?
        defer { stream.close(); data?.listener.cancel() }
        var buffer: [UInt8] = []

        func say(_ text: String) async throws { try await stream.write(Self.bytes(text + "\r\n")) }
        func open() async throws -> ByteStream? {
            guard let ready = data else { return nil }
            data = nil
            defer { ready.listener.cancel() }
            guard let accepted = await ready.accepted.first(where: { _ in true }) else { return nil }
            try await accepted.open(timeout: .seconds(5))
            guard protected else { return accepted }
            let secure = try FTPTLSStream(base: accepted, options: FTPTLSOptions(sessionID: sessionID, identity: identity))
            try await secure.handshake(seconds: 5) { _ in }
            return secure
        }
        func finish(_ stream: ByteStream) async throws {
            if let secure = stream as? FTPTLSStream { try await secure.finishWriting() } else { try await (stream as? NetworkStream)?.finishWriting() }
        }

        do {
            try await base.open(timeout: .seconds(5))
            try await say("220-Welcome\r\n220 to the fake")
            while true {
                while !buffer.contains(0x0A) { buffer += try await stream.read(max: 4096) }
                let end = buffer.firstIndex(of: 0x0A)!
                let line = String(String.UnicodeScalarView(buffer[..<end].filter { $0 != 0x0D }.map { Unicode.Scalar($0) }))
                buffer.removeFirst(end + 1)
                lock.withLock { _log.append(line) }
                let verb = String(line.prefix { $0 != " " }).uppercased(), argument = String(line.dropFirst(verb.count + 1))
                var path = argument.hasPrefix("/") ? (argument.count > 1 && argument.hasSuffix("/") ? String(argument.dropLast()) : argument)
                    : (folder == "/" ? "/" : folder + "/") + argument
                let options = options
                if options.ignoresCase, ["SIZE", "STOR", "RETR", "DELE"].contains(verb) { path = paths.first { $0.lowercased() == path.lowercased() } ?? path }
                if ["DELE", "RMD"].contains(verb) {
                    path = behindLinks(path)
                    if options.locked.contains(path) { try await say(options.lockedAnswer); continue }
                }
                if let fixed = options.answers[verb] { try await say(fixed); continue }
                if !signedIn && !["USER", "PASS", "FEAT", "AUTH", "PBSZ", "PROT", "OPTS"].contains(verb) { try await say("530 Please login with USER and PASS."); continue }

                switch verb {
                case "FEAT":
                    var lines = ["211-Features:"]
                    if options.offersTLS { lines.append(" AUTH TLS") }
                    if options.extendedPassive { lines.append(" EPSV") }
                    if options.style == .facts { lines.append(" MLST type*;size*;modify;") }
                    lines += [" SIZE", " UTF8", "211 End"]
                    try await say(lines.joined(separator: "\r\n"))
                case "AUTH":
                    guard identity != nil, !options.refusesAuth else { try await say("502 No."); continue }
                    try await say("234 Go")
                    let secure = try FTPTLSStream(base: base, options: FTPTLSOptions(sessionID: sessionID, identity: identity))
                    try await secure.handshake(seconds: 5) { _ in }
                    stream = secure
                case "PBSZ": try await say("200 0")
                case "PROT":
                    if options.refusesProtection { try await say("536 Not supported.") } else { protected = true; try await say("200 Private") }
                case "USER":
                    if options.demandsTLS && !(stream is FTPTLSStream) { try await say("530 Non-anonymous sessions must use encryption."); return }
                    user = argument
                    try await say("331 Password please")
                case "PASS":
                    signedIn = user == Self.key(options.user) && argument == Self.key(options.password)
                    try await say(signedIn ? "230 Hello" : "530 Login incorrect.")
                case "OPTS", "TYPE": try await say("200 Fine")
                case "PWD": try await say("257 \"\(options.home)\" is it")
                case "CWD":
                    if case .folder? = resolved(path)?.1 { folder = path; try await say("250 There") } else { try await say("550 Failed to change directory.") }
                case "EPSV":
                    guard options.extendedPassive else { try await say("500 What?"); continue }
                    data = try await Data(queue: queue)
                    try await say("229 Entering Extended Passive Mode (|||\(data!.listener.port!.rawValue)|)")
                case "PASV":
                    data = try await Data(queue: queue)
                    let port = data!.listener.port!.rawValue
                    try await say("227 Entering Passive Mode (\(options.passiveAddress),\(port / 256),\(port % 256)).")
                case "LIST", "MLSD":
                    if verb == "MLSD" && options.style != .facts { try await say("500 Unknown command."); continue }
                    try await say("150 Here it comes")
                    guard let out = try await open() else { return }
                    let empty = verb == "LIST" && argument == "-a" && options.ignoresHiddenSwitch
                    let text = empty ? "" : listing(resolved(folder)!.0, options, facts: verb == "MLSD", hidden: argument == "-a")
                    if !text.isEmpty { try await out.write(Self.bytes(text)) }
                    try await finish(out)
                    out.close()
                    try await say("226 Done")
                case "MLST":
                    guard options.style == .facts else { try await say("500 Unknown command."); continue }
                    guard let node = self[path] else { try await say("550 Can't check for file existence"); continue }
                    try await say("250-Here\r\n \(facts(node, options))\(path)\r\n250 End")
                case "SIZE":
                    if case .file(let bytes)? = resolved(path)?.1 { try await say("213 \(bytes.count)") } else { try await say("550 Could not get file size.") }
                case "MDTM": try await say("550 Could not get file modification time.")
                case "RETR":
                    guard case .file(let bytes)? = resolved(path)?.1 else { try await say("550 Failed to open file."); continue }
                    try await say("150 Here it comes")
                    guard let out = try await open() else { return }
                    if protected, options.refusedSessions > 0 {
                        self.options.refusedSessions -= 1
                        out.close()
                        try await say("522 SSL connection failed: session reuse required")
                        continue
                    }
                    if let stall = options.stallsAfter {
                        try await out.write(Array(bytes.prefix(stall)))
                        _ = try? await stream.read(max: 1) // until the client goes
                        out.close()
                        return
                    }
                    for start in stride(from: 0, to: bytes.count, by: 100_000) { try await out.write(Array(bytes[start..<min(start + 100_000, bytes.count)])) }
                    try await finish(out)
                    out.close()
                    try await say("226 Done")
                case "STOR":
                    guard case .folder? = resolved(String(path[..<path.lastIndex(of: "/")!]).isEmpty ? "/" : String(path[..<path.lastIndex(of: "/")!]))?.1 else {
                        try await say("553 Could not create file."); continue
                    }
                    if !options.swapsAtEnd { put(path, .file([])) }
                    try await say("150 Send")
                    guard let input = try await open() else { return }
                    var bytes: [UInt8] = []
                    var full = false
                    do {
                        while !full {
                            bytes += try await input.read(max: 65536)
                            if !options.swapsAtEnd { put(path, .file(bytes)) }
                            if let most = options.fullAfter, bytes.count > most { full = true }
                        }
                    } catch is StreamClosed {}
                    input.close()
                    if !full { put(path, .file(bytes)) }
                    try await say(full ? "452 No space left on device." : "226 Done")
                case "MKD":
                    if self[path] != nil { try await say("550 Create directory operation failed.") } else { put(path, .folder); try await say("257 Made") }
                case "RMD":
                    if case .folder? = self[path], names(path).isEmpty { lock.withLock { _nodes[path] = nil }; try await say("250 Gone") }
                    else { try await say("550 Remove directory operation failed.") }
                case "DELE":
                    switch self[path] {
                    case .file?, .link?: lock.withLock { _nodes[path] = nil }; try await say("250 Gone")
                    default: try await say("550 Delete operation failed.")
                    }
                case "RNFR":
                    if self[path] == nil { try await say("550 RNFR command failed.") } else { from = path; try await say("350 Ready") }
                case "RNTO":
                    guard let old = from else { try await say("503 RNFR first"); continue }
                    lock.withLock {
                        for key in _nodes.keys where key == old || key.hasPrefix(old + "/") { _nodes[path + key.dropFirst(old.count)] = _nodes.removeValue(forKey: key) }
                    }
                    from = nil
                    try await say("250 Renamed")
                default: try await say("500 Unknown command.")
                }
            }
        } catch {}
    }

    private func facts(_ node: Node, _ options: Options) -> String {
        switch node {
        case .folder: return "type=dir;modify=20261224180000; "
        case .file(let bytes): return "type=file;size=\(bytes.count);modify=20261224180000; "
        case .link(let target):
            if options.hidesLinks, let (_, node) = resolved(target) { return facts(node, options) }
            return "type=OS.unix=slink:\(target);modify=20261224180000; "
        }
    }

    private func listing(_ folder: String, _ options: Options, facts isFacts: Bool, hidden: Bool) -> String {
        // LIST of a server with MLSD is the Unix one
        let style = options.style == .facts && !isFacts ? Style.unix : options.style
        var lines: [String] = []
        if style == .facts { lines = ["type=cdir;modify=20261224180000; \(folder)", "type=pdir; .."] }
        if style == .unix {
            lines = ["total 8"]
            if hidden { lines += ["drwxr-xr-x    2 1000     1000         4096 Dec 24  2025 .", "drwxr-xr-x    2 1000     1000         4096 Dec 24  2025 .."] }
        }
        for path in names(folder) {
            let name = path[path.index(after: path.lastIndex(of: "/")!)...]
            let node = self[path]!
            switch style {
            case .facts: lines.append(facts(node, options) + name)
            case .unix:
                if name.hasPrefix(".") && !hidden { continue }
                switch node {
                case .folder: lines.append("drwxr-xr-x    2 1000     1000         4096 Dec 24  2025 \(name)")
                case .file(let bytes): lines.append("-rw-r--r--    1 1000     1000     \(bytes.count) Dec 24  2025 \(name)")
                case .link(let target): lines.append("lrwxrwxrwx    1 1000     1000     \(target.utf8.count) Dec 24  2025 \(name) -> \(target)")
                }
            case .dos:
                if case .file(let bytes) = node { lines.append("12-24-25  06:00PM             \(bytes.count) \(name)") }
                else { lines.append("12-24-25  06:00PM       <DIR>          \(name)") }
            }
        }
        return lines.map { $0 + "\r\n" }.joined()
    }

    // MARK: TLS

    static func testIdentity() throws -> SecIdentity {
        guard #available(macOS 15.0, iOS 18.0, *) else { throw XCTSkip("kSecImportToMemoryOnly needs macOS 15") }
        let data = try XCTUnwrap(Foundation.Data(base64Encoded: identityP12, options: .ignoreUnknownCharacters))
        var items: CFArray?
        let options: [String: Any] = [kSecImportExportPassphrase as String: "matremote", kSecImportToMemoryOnly as String: true]
        XCTAssertEqual(SecPKCS12Import(data as CFData, options as CFDictionary, &items), errSecSuccess)
        let first = try XCTUnwrap((items as? [[String: Any]])?.first)
        return try XCTUnwrap(first[kSecImportItemIdentity as String]) as! SecIdentity
    }

    /// The identity of `LoopbackTLSTests` (matremote-test.local, made for the tests only).
    static let identityP12 = """
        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
        zAQINHkhf2Kc/hACAggA
        """
}

/// Answers what a file system asks, and counts it.
final class FTPTestHost: FileHost, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [Credentials?]
    private let decision: TrustDecision
    private var _requests: [CredentialRequest] = []
    private var _certificates: [CertificateInfo] = []
    /// Runs before an answer (a server that loses its patience meanwhile).
    var before: (@Sendable () async -> Void)?

    init(_ answers: [Credentials?] = [], decision: TrustDecision = .trustOnce) { self.answers = answers; self.decision = decision }

    var requests: [CredentialRequest] { lock.withLock { _requests } }
    var certificates: [CertificateInfo] { lock.withLock { _certificates } }

    func credentials(_ request: CredentialRequest) async -> Credentials? {
        await before?()
        return lock.withLock { _requests.append(request); return answers.isEmpty ? nil : answers.removeFirst() }
    }
    func passphrase(failed: Bool) async -> String? { nil }
    func trust(_ key: FileHostKey) async -> TrustDecision { .reject }
    func trust(_ certificate: CertificateInfo) async -> TrustDecision {
        lock.withLock { _certificates.append(certificate) }
        return decision
    }
}
