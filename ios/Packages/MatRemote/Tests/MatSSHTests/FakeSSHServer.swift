import CryptoKit
import Foundation
import MatFiles
import MatRemoteCore
import NIOCore
import NIOSSH
import NIOTransportServices
@testable import MatSSH

/// An SSH server on the loopback for the tests: SwiftNIO SSH's server side, a password, a shell that greets and ends, and SFTP on a tree in memory
/// (`FakeTree`) that can be told to misbehave.
final class FakeSSHServer: @unchecked Sendable {
    let tree: FakeTree
    private let lock = NSLock()
    private var listener: Channel?
    private var children: [Channel] = []
    private var _password = "right"
    private var _keys = [NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey())]
    private var _userKey: NIOSSHPublicKey?
    private var _connections = 0
    private var _passwordsSeen: [String] = []
    /// The subsystem is refused / answers this instead of SFTP.
    var noSFTP = false
    var greeting: [UInt8]?
    /// Called in the middle of a sign-in, before the password is answered.
    var signingIn: (@Sendable () -> Void)?
    private(set) var port = 0

    init(tree: FakeTree = FakeTree()) { self.tree = tree }

    var password: String { get { lock.withLock { _password } } set { lock.withLock { _password = newValue } } }
    var connections: Int { lock.withLock { _connections } }
    var passwordsSeen: [String] { lock.withLock { _passwordsSeen } }
    fileprivate func seen(_ password: String) -> Bool { lock.withLock { _passwordsSeen.append(password); return password == _password } }
    func newHostKey() { hostKeys = [NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey())] }
    var hostKeys: [NIOSSHPrivateKey] { get { lock.withLock { _keys } } set { lock.withLock { _keys = newValue } } }
    /// A key that signs in besides the password.
    var userKey: NIOSSHPublicKey? { get { lock.withLock { _userKey } } set { lock.withLock { _userKey = newValue } } }

    func start() async throws {
        let listener = try await NIOTSListenerBootstrap(group: NIOTSEventLoopGroup.singleton)
            .childChannelInitializer { channel in
                let keys = self.lock.withLock { () -> [NIOSSHPrivateKey] in
                    self._connections += 1
                    self.children.append(channel)
                    return self._keys
                }
                return channel.eventLoop.makeCompletedFuture {
                    let ssh = NIOSSHHandler(role: .server(.init(hostKeys: keys, userAuthDelegate: FakeSignIn(server: self))), allocator: channel.allocator) { child, _ in
                        child.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).flatMap {
                            child.eventLoop.makeCompletedFuture { try child.pipeline.syncOperations.addHandler(FakeSession(server: self)) }
                        }
                    }
                    try channel.pipeline.syncOperations.addHandler(ssh)
                }
            }
            .bind(host: "127.0.0.1", port: 0).get()
        lock.withLock { self.listener = listener }
        port = listener.localAddress?.port ?? 0
    }

    /// Ends every connection, as a server that drops idle ones.
    func drop() async {
        let some = lock.withLock { () -> [Channel] in
            defer { children = [] }
            return children
        }
        for channel in some { try? await channel.close().get() }
    }

    func stop() async {
        await drop()
        try? await lock.withLock { listener }?.close().get()
    }
}

private final class FakeSignIn: NIOSSHServerUserAuthenticationDelegate {
    let server: FakeSSHServer
    init(server: FakeSSHServer) { self.server = server }
    var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods { server.userKey == nil ? .password : [.publicKey, .password] }

    func requestReceived(request: NIOSSHUserAuthenticationRequest, responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>) {
        server.signingIn?()
        if case .publicKey(let given) = request.request { return responsePromise.succeed(given.publicKey == server.userKey ? .success : .failure) }
        guard case .password(let given) = request.request, server.seen(given.password) else { return responsePromise.succeed(.failure) }
        responsePromise.succeed(.success)
    }
}

/// A session channel: a shell or SFTP.
private final class FakeSession: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    typealias OutboundOut = SSHChannelData
    let server: FakeSSHServer
    var isSFTP = false
    var framer = SFTPFramer()
    var held: [ByteBuffer] = []
    init(server: FakeSSHServer) { self.server = server }

    func write(_ buffer: ByteBuffer, _ context: ChannelHandlerContext) {
        context.writeAndFlush(wrapOutboundOut(SSHChannelData(type: .channel, data: .byteBuffer(buffer))), promise: nil)
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case let request as SSHChannelRequestEvent.SubsystemRequest:
            guard request.subsystem == "sftp", !server.noSFTP else { return context.triggerUserOutboundEvent(ChannelFailureEvent(), promise: nil) }
            isSFTP = true
            context.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil)
            if let greeting = server.greeting { write(ByteBuffer(bytes: greeting), context) }
        case is SSHChannelRequestEvent.ShellRequest:
            context.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil)
            write(ByteBuffer(string: "welcome\n"), context)
        default:
            break
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard case .byteBuffer(var bytes) = unwrapInboundIn(data).data else { return }
        guard isSFTP else {
            let text = String(buffer: bytes)
            if text.hasPrefix("exit ") {
                context.triggerUserOutboundEvent(SSHChannelRequestEvent.ExitStatus(exitStatus: Int(text.dropFirst(5).prefix(1)) ?? 0), promise: nil)
                context.close(promise: nil)
            } else {
                write(bytes, context)
            }
            return
        }
        framer.append(&bytes)
        while let packet = try? framer.next() {
            switch server.tree.answer(packet) {
            case .reply(let body):
                var whole = ByteBuffer(integer: UInt32(body.readableBytes))
                whole.writeImmutableBuffer(body)
                if server.tree.reversed { held.append(whole) } else { write(whole, context) }
            case .silence:
                break
            case .hangUp:
                context.channel.parent?.close(promise: nil)
                return
            }
        }
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        // out of order: what came together is answered backwards
        for buffer in held.reversed() { write(buffer, context) }
        held = []
        context.fireChannelReadComplete()
    }
}

/// A tree of files as an SFTP server shows it, over the bytes of its names.
final class FakeTree: @unchecked Sendable {
    enum Node { case file(Data), folder, link([UInt8]), pipe }
    enum Outcome { case reply(ByteBuffer), silence, hangUp }
    struct Entry { var node: Node; var mode: UInt32; var modified: UInt32 = 1_700_000_000 }
    struct Call { var type: SFTP.Request; var path: [UInt8]; var offset: UInt64 = 0 }

    private let lock = NSLock()
    private var entries: [[UInt8]: Entry] = [Array("/".utf8): Entry(node: .folder, mode: 0o755)]
    private var handles: [UInt32: (path: [UInt8], listed: Bool)] = [:]
    private var nextHandle: UInt32 = 0
    private var _calls: [Call] = []

    var home = "/home/demo"
    var extensions = [SFTP.posixRename: "1", SFTP.statvfs: "2"]
    var version: UInt32 = 3
    /// The most a READ gives.
    var readLimit: Int { get { lock.withLock { _readLimit } } set { lock.withLock { _readLimit = newValue } } }
    /// Answers what came together backwards.
    var reversed: Bool { get { lock.withLock { _reversed } } set { lock.withLock { _reversed = newValue } } }
    private var _readLimit = Int.max
    private var _reversed = false
    private var _before: (@Sendable (Call) -> Answer?)?
    var foldsCase = false
    var available: UInt64 = 1 << 30
    /// Names a server should never say, added to every listing.
    var extraNames: [[UInt8]] = []
    /// Asked before every request: another answer instead of its own.
    var before: (@Sendable (Call) -> Answer?)? { get { lock.withLock { _before } } set { lock.withLock { _before = newValue } } }
    /// `lost`: done, but the connection ends before the answer.
    enum Answer { case status(UInt32), silence, hangUp, lost }
    private var losing = false

    init() {
        folder("/home"); folder("/home/demo")
    }

    var calls: [Call] { lock.withLock { _calls } }
    func forgetCalls() { lock.withLock { _calls = [] } }

    private func key(_ path: [UInt8]) -> [UInt8] { foldsCase ? Array(String(decoding: path, as: UTF8.self).lowercased().utf8) : path }
    func folder(_ path: String) { put(Array(path.utf8), Entry(node: .folder, mode: 0o755)) }
    func file(_ path: String, _ data: Data = Data(), mode: UInt32 = 0o644) { put(Array(path.utf8), Entry(node: .file(data), mode: mode)) }
    func link(_ path: String, to target: String) { put(Array(path.utf8), Entry(node: .link(Array(target.utf8)), mode: 0o777)) }
    func put(_ path: [UInt8], _ entry: Entry) { lock.withLock { entries[path] = entry } }
    func data(_ path: String) -> Data? { lock.withLock { if case .file(let data)? = entries[Array(path.utf8)]?.node { return data } else { return nil } } }
    func mode(_ path: String) -> UInt32? { lock.withLock { entries[Array(path.utf8)]?.mode } }
    var paths: [String] { lock.withLock { entries.keys.map { String(decoding: $0, as: UTF8.self) }.sorted() } }
    /// What lies below the home folder.
    var below: [String] { paths.filter { $0.hasPrefix(home + "/") }.map { String($0.dropFirst(home.count + 1)) } }

    /// The place of a path: links on the way followed, the last one when asked.
    private func resolve(_ path: [UInt8], follow: Bool, depth: Int = 0) -> [UInt8] {
        var done: [UInt8] = []
        let start = path.first == UInt8(ascii: "/") ? path : Array(home.utf8) + [UInt8(ascii: "/")] + path
        let parts = start.split(separator: UInt8(ascii: "/")).map(Array.init).filter { $0 != Array(".".utf8) }
        for (index, part) in parts.enumerated() {
            var here = done + [UInt8(ascii: "/")] + part
            if foldsCase, let known = entries.keys.first(where: { key($0) == key(here) }) { here = known }
            if case .link(let target)? = entries[here]?.node, follow || index < parts.count - 1, depth < 8 {
                here = resolve(target.first == UInt8(ascii: "/") ? target : done + [UInt8(ascii: "/")] + target, follow: true, depth: depth + 1)
            }
            done = here == [UInt8(ascii: "/")] ? [] : here
        }
        return done.isEmpty ? [UInt8(ascii: "/")] : done
    }

    private func attributes(_ entry: Entry) -> SFTPAttributes {
        let (type, size): (UInt32, UInt64) = switch entry.node {
        case .file(let data): (0o100000, UInt64(data.count))
        case .folder: (0o040000, 4096)
        case .link(let target): (0o120000, UInt64(target.count))
        case .pipe: (0o010000, 0)
        }
        return SFTPAttributes(size: size, uid: 1000, gid: 1000, mode: type | entry.mode, accessed: entry.modified, modified: entry.modified)
    }

    func answer(_ packet: ByteBuffer) -> Outcome {
        lock.withLock {
            losing = false
            let outcome = respond(packet)
            return losing ? .hangUp : outcome
        }
    }

    /// (Behind the lock.)
    private func respond(_ packet: ByteBuffer) -> Outcome {
        do {
            var packet = packet
            let type = SFTP.Request(rawValue: packet.readInteger()!)!
            if type == .initialize {
                var body = ByteBuffer(integer: SFTP.Answer.version.rawValue)
                body.writeInteger(version)
                for (name, value) in extensions { body.writeSFTPString(name); body.writeSFTPString(value) }
                return .reply(body)
            }
            let id: UInt32 = packet.readInteger()!
            func status(_ code: UInt32) -> Outcome {
                var body = ByteBuffer(integer: SFTP.Answer.status.rawValue)
                body.writeInteger(id); body.writeInteger(code)
                body.writeSFTPString(code == 0 ? "Success" : code == 4 ? "Failure" : ""); body.writeSFTPString("")
                return .reply(body)
            }
            func reply(_ answer: SFTP.Answer, _ write: (inout ByteBuffer) -> Void) -> Outcome {
                var body = ByteBuffer(integer: answer.rawValue)
                body.writeInteger(id)
                write(&body)
                return .reply(body)
            }
            let first = (try? packet.readSFTPString()) ?? []
            let handle = first.count == 4 ? first.reduce(UInt32(0)) { $0 << 8 | UInt32($1) } : 0
            var call = Call(type: type, path: first)
            switch type {
            case .read, .write: call.offset = packet.readInteger() ?? 0; call.path = handles[handle]?.path ?? []
            case .readdir, .close, .fsetstat, .fstat: call.path = handles[handle]?.path ?? []
            case .extended: call.path = (try? packet.readSFTPString()) ?? []
            default: break
            }
            _calls.append(call)
            switch _before?(call) {
            case .status(let code)?: return status(code)
            case .silence?: return .silence
            case .hangUp?: return .hangUp
            case .lost?: losing = true
            case nil: break
            }
            func exists(_ path: [UInt8]) -> Bool { entries[path] != nil }
            func parentIsFolder(_ path: [UInt8]) -> Bool { if case .folder? = entries[resolve(SFTPFileSystem.parent(path), follow: true)]?.node { return true } else { return false } }
            func newHandle(_ path: [UInt8]) -> Outcome {
                nextHandle += 1
                handles[nextHandle] = (path, false)
                let number = nextHandle
                return reply(.handle) { $0.writeInteger(UInt32(4)); $0.writeInteger(number) }
            }
            /// The tree below a path under another name.
            func rename(_ from: [UInt8], _ to: [UInt8]) {
                for (path, entry) in entries where path == from || path.starts(with: from + [UInt8(ascii: "/")]) {
                    entries[path] = nil
                    entries[to + path.dropFirst(from.count)] = entry
                }
            }

            switch type {
            case .realpath:
                let path = resolve(first, follow: true)
                return reply(.name) { $0.writeInteger(UInt32(1)); $0.writeSFTPString(path); $0.writeSFTPString(path); $0.writeSFTPAttributes(SFTPAttributes()) }
            case .stat, .lstat:
                guard let entry = entries[resolve(first, follow: type == .stat)] else { return status(2) }
                if case .link = entry.node, type == .stat { return status(2) }
                return reply(.attributes) { $0.writeSFTPAttributes(attributes(entry)) }
            case .opendir:
                let path = resolve(first, follow: true)
                guard case .folder? = entries[path]?.node else { return status(2) }
                return newHandle(path)
            case .readdir:
                guard let open = handles[handle], !open.listed else { return status(1) }
                handles[handle]?.listed = true
                let prefix = open.path == [UInt8(ascii: "/")] ? open.path : open.path + [UInt8(ascii: "/")]
                var names = entries.filter { $0.key.count > prefix.count && $0.key.starts(with: prefix) && !$0.key.dropFirst(prefix.count).contains(UInt8(ascii: "/")) }
                    .map { (Array($0.key.dropFirst(prefix.count)), attributes($0.value)) }
                names += ([Array(".".utf8), Array("..".utf8)] + extraNames).map { ($0, SFTPAttributes(mode: 0o040755)) }
                return reply(.name) {
                    $0.writeInteger(UInt32(names.count))
                    for (name, attributes) in names { $0.writeSFTPString(name); $0.writeSFTPString("?"); $0.writeSFTPAttributes(attributes) }
                }
            case .open:
                let flags = SFTP.OpenFlags(rawValue: packet.readInteger()!)
                let wanted = try! packet.readSFTPAttributes()
                let path = resolve(first, follow: true)
                if flags.contains(.create) {
                    guard parentIsFolder(path) else { return status(2) }
                    if exists(path), flags.contains(.exclusive) { return status(4) }
                    if !exists(path) { entries[path] = Entry(node: .file(Data()), mode: (wanted.mode ?? 0o666) & 0o755) }
                }
                guard case .file? = entries[path]?.node else { return status(exists(path) ? 4 : 2) }
                if flags.contains(.truncate) { entries[path]!.node = .file(Data()) }
                return newHandle(path)
            case .read:
                guard let open = handles[handle], case .file(let data)? = entries[open.path]?.node else { return status(4) }
                let count = min(Int(packet.readInteger(as: UInt32.self)!), _readLimit)
                guard call.offset < data.count else { return status(1) }
                let part = data[Int(call.offset)..<min(data.count, Int(call.offset) + count)]
                return reply(.data) { $0.writeSFTPString(part) }
            case .write:
                guard let open = handles[handle], case .file(var data)? = entries[open.path]?.node else { return status(4) }
                let bytes = try! packet.readSFTPString()
                let end = Int(call.offset) + bytes.count
                if data.count < end { data.append(Data(count: end - data.count)) }
                data.replaceSubrange(Int(call.offset)..<end, with: bytes)
                entries[open.path]!.node = .file(data)
                return status(0)
            case .close:
                handles[handle] = nil
                return status(0)
            case .fsetstat:
                guard let open = handles[handle] else { return status(4) }
                if let mode = try! packet.readSFTPAttributes().mode { entries[open.path]?.mode = mode & 0o7777 }
                return status(0)
            case .mkdir:
                let path = resolve(first, follow: false)
                guard parentIsFolder(path) else { return status(2) }
                guard !exists(path) else { return status(4) }
                entries[path] = Entry(node: .folder, mode: 0o755)
                return status(0)
            case .remove:
                let path = resolve(first, follow: false)
                guard let entry = entries[path] else { return status(2) }
                if case .folder = entry.node { return status(4) }
                entries[path] = nil
                return status(0)
            case .rmdir:
                let path = resolve(first, follow: false)
                guard exists(path) else { return status(2) }
                guard !entries.keys.contains(where: { $0.starts(with: path + [UInt8(ascii: "/")]) }) else { return status(4) }
                entries[path] = nil
                return status(0)
            case .rename:
                let from = resolve(first, follow: false)
                let to = resolve((try? packet.readSFTPString()) ?? [], follow: false)
                guard exists(from) else { return status(2) }
                guard !exists(to) else { return status(4) }
                rename(from, to)
                return status(0)
            case .extended:
                switch String(decoding: first, as: UTF8.self) {
                case SFTP.posixRename:
                    let from = resolve(call.path, follow: false)
                    let to = resolve((try? packet.readSFTPString()) ?? [], follow: false)
                    guard exists(from) else { return status(2) }
                    entries[to] = nil
                    rename(from, to)
                    return status(0)
                case SFTP.statvfs:
                    return reply(.extendedReply) { body in
                        for value in [4096, 1, 0, 0, available, 0, 0, 0, 0, 0, 255] as [UInt64] { body.writeInteger(value) }
                    }
                default:
                    return status(8)
                }
            default:
                return status(8)
            }
        }
    }
}

/// The app's side: passwords from a list (none left = cancelled), the host key as told.
final class FakeFileHost: FileHost, @unchecked Sendable {
    private let lock = NSLock()
    private var passwords: [String]
    private var user: String
    private var _decision: TrustDecision
    private var _requests: [CredentialRequest] = []
    private var _keys: [FileHostKey] = []

    init(_ passwords: [String] = ["right"], user: String = "demo", trust: TrustDecision = .trustOnce) {
        self.passwords = passwords
        self.user = user
        _decision = trust
    }

    var requests: [CredentialRequest] { lock.withLock { _requests } }
    var keys: [FileHostKey] { lock.withLock { _keys } }
    var decision: TrustDecision { get { lock.withLock { _decision } } set { lock.withLock { _decision = newValue } } }

    func credentials(_ request: CredentialRequest) async -> Credentials? {
        lock.withLock {
            _requests.append(request)
            guard !passwords.isEmpty else { return nil }
            return Credentials(userName: request.need.contains(.username) ? user : request.userName, password: passwords.removeFirst())
        }
    }

    func passphrase(failed: Bool) async -> String? { nil }
    func trust(_ certificate: CertificateInfo) async -> TrustDecision { .reject }
    func trust(_ key: FileHostKey) async -> TrustDecision {
        lock.withLock {
            _keys.append(key)
            return _decision
        }
    }
}
