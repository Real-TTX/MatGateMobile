import Foundation
import MatFiles
import MatRemoteCore
import NIOCore
import NIOSSH

/// The connection ended before the answer came (never leaves `SFTPFileSystem`: it connects again or says `.network`).
struct SFTPLost: Error, Sendable {
    var message: String
}

/// One SFTP session on one SSH connection: requests by number, many at a time, each answer to its request. Lives until the connection ends;
/// `SFTPFileSystem` makes a new one then.
final class SFTPSession: @unchecked Sendable {
    let connection: SSHConnection
    fileprivate let handler: SFTPHandler
    /// "posix-rename@openssh.com" → "1", …
    var extensions: [String: String] { handler.extensions }

    private init(connection: SSHConnection, handler: SFTPHandler) {
        self.connection = connection
        self.handler = handler
    }

    /// Connects, signs in and starts SFTP. Throws ScreenError (`SSHConnection.open`) or FileError (no SFTP there).
    /// `silence`: how long the server may leave requests unanswered before the connection counts as dead.
    static func open(_ connection: SSHConnection, host: SSHHost, timeout: TimeAmount, silence: TimeAmount) async throws -> SFTPSession {
        let handler = SFTPHandler(silence: silence)
        do {
            try await connection.open(host: host, timeout: timeout) { started in
                handler.started = started
                return handler
            }
        } catch {
            // what the handler refused with (`open` words it as a ScreenError)
            if let refused = handler.refused { throw refused }
            throw error
        }
        return SFTPSession(connection: connection, handler: handler)
    }

    var isAlive: Bool { handler.isAlive }

    func close() { connection.abort() }

    // MARK: - requests

    /// Sends a request; the answer comes in the future. In the order of the calls (of one task).
    func send(_ request: SFTP.Request, capacity: Int = 256, _ body: (inout ByteBuffer) -> Void) -> EventLoopFuture<SFTPReply> {
        handler.send(request, capacity: capacity, body)
    }

    private func ask(_ request: SFTP.Request, _ what: String, _ body: (inout ByteBuffer) -> Void) async throws -> SFTPReply {
        let reply = try await send(request, body).get()
        if case .status(let status) = reply, status.code != SFTPStatus.ok { throw SFTPRefusal(status: status, what: what) }
        return reply
    }

    private func path(_ request: SFTP.Request, _ path: [UInt8]) async throws -> SFTPReply {
        try await ask(request, Self.words(path)) { $0.writeSFTPString(path) }
    }

    /// A path as it stands in a message.
    static func words(_ path: [UInt8]) -> String { String(decoding: path, as: UTF8.self) }

    static func unexpected(_ reply: SFTPReply) -> FileError { FileError(.other, "The server answered something else than asked for: \(String(describing: reply).prefix(100))") }

    func realPath(_ path: [UInt8]) async throws -> [UInt8] {
        let reply = try await self.path(.realpath, path)
        guard case .names(let names) = reply, let first = names.first, !first.name.isEmpty else { throw Self.unexpected(reply) }
        return first.name
    }

    /// STAT (what a link leads to) or LSTAT (the link itself).
    func attributes(_ path: [UInt8], followLinks: Bool) async throws -> SFTPAttributes {
        let reply = try await self.path(followLinks ? .stat : .lstat, path)
        guard case .attributes(let attributes) = reply else { throw Self.unexpected(reply) }
        return attributes
    }

    /// The same, nil when nothing is there.
    func attributesIfThere(_ path: [UInt8], followLinks: Bool = false) async throws -> SFTPAttributes? {
        do {
            return try await attributes(path, followLinks: followLinks)
        } catch let refusal as SFTPRefusal where refusal.status.kind == .notFound {
            return nil
        }
    }

    func openFile(_ path: [UInt8], _ flags: SFTP.OpenFlags, mode: UInt32? = nil) async throws -> [UInt8] {
        let reply = try await ask(.open, Self.words(path)) {
            $0.writeSFTPString(path)
            $0.writeInteger(flags.rawValue)
            $0.writeSFTPAttributes(SFTPAttributes(mode: mode))
        }
        guard case .handle(let handle) = reply else { throw Self.unexpected(reply) }
        return handle
    }

    func openFolder(_ path: [UInt8]) async throws -> [UInt8] {
        let reply = try await self.path(.opendir, path)
        guard case .handle(let handle) = reply else { throw Self.unexpected(reply) }
        return handle
    }

    /// The next entries of an open folder; nil at its end.
    func readFolder(_ handle: [UInt8], _ what: [UInt8]) async throws -> [SFTPName]? {
        let reply = try await send(.readdir) { $0.writeSFTPString(handle) }.get()
        switch reply {
        case .names(let names): return names
        case .status(let status) where status.code == SFTPStatus.eof: return nil
        case .status(let status): throw SFTPRefusal(status: status, what: Self.words(what))
        default: throw Self.unexpected(reply)
        }
    }

    /// Closes a handle and hears about it (a file written: the last errors come now).
    func closeHandle(_ handle: [UInt8], _ what: [UInt8]) async throws {
        _ = try await ask(.close, Self.words(what)) { $0.writeSFTPString(handle) }
    }

    /// Closes a handle whose answer does not matter.
    func release(_ handle: [UInt8]) { _ = send(.close) { $0.writeSFTPString(handle) } }

    func remove(_ path: [UInt8]) async throws { _ = try await self.path(.remove, path) }
    func removeFolder(_ path: [UInt8]) async throws { _ = try await self.path(.rmdir, path) }

    func makeFolder(_ path: [UInt8]) async throws {
        _ = try await ask(.mkdir, Self.words(path)) { $0.writeSFTPString(path); $0.writeSFTPAttributes(SFTPAttributes()) }
    }

    func rename(_ path: [UInt8], to newPath: [UInt8]) async throws {
        _ = try await ask(.rename, Self.words(newPath)) { $0.writeSFTPString(path); $0.writeSFTPString(newPath) }
    }

    /// rename(2): over the file that is there, in one step. Only with the extension.
    func renameOver(_ path: [UInt8], to newPath: [UInt8]) async throws {
        _ = try await ask(.extended, Self.words(newPath)) {
            $0.writeSFTPString(SFTP.posixRename)
            $0.writeSFTPString(path)
            $0.writeSFTPString(newPath)
        }
    }

    func setAttributes(_ handle: [UInt8], _ attributes: SFTPAttributes) async throws {
        _ = try await ask(.fsetstat, "The rights of a file") { $0.writeSFTPString(handle); $0.writeSFTPAttributes(attributes) }
    }

    /// The space of the file system of a path; nil: the server does not say.
    func space(_ path: [UInt8]) async throws -> SFTPSpace? {
        guard extensions[SFTP.statvfs] != nil else { return nil }
        let reply = try await send(.extended) { $0.writeSFTPString(SFTP.statvfs); $0.writeSFTPString(path) }.get()
        guard case .extended(let bytes) = reply else { return nil }
        // bsize, frsize, blocks, bfree, bavail, files, ffree, favail, fsid, flag, namemax
        var buffer = ByteBuffer(bytes: bytes)
        guard let values = buffer.readMultipleSpaceIntegers() else { return nil }
        let (available, overflow) = values[4].multipliedReportingOverflow(by: max(1, values[1]))
        return SFTPSpace(available: overflow ? .max : available, readOnly: values[9] & 1 != 0)
    }
}

private extension ByteBuffer {
    mutating func readMultipleSpaceIntegers() -> [UInt64]? {
        guard readableBytes >= 11 * 8 else { return nil }
        return (0..<11).compactMap { _ in readInteger(as: UInt64.self) }
    }
}

/// The server refused a request: its status and what it was about.
struct SFTPRefusal: Error, Sendable, Equatable {
    var status: SFTPStatus
    var what: String
    var fileError: FileError { status.error(what) }
}

/// The session channel: asks for the subsystem, says INIT, then sends requests and hands each answer to the one who waits for it. Its state belongs
/// to the event loop, except what `lock` guards.
final class SFTPHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData

    var started: EventLoopPromise<Void>?
    private let silence: TimeAmount

    private let lock = NSLock()
    private var channel: Channel?
    private var alive = false
    private var _refused: FileError?
    private var _extensions: [String: String] = [:]
    private var nextID: UInt32 = 0

    private var framer = SFTPFramer()
    private var pending: [UInt32: EventLoopPromise<SFTPReply>] = [:]
    private var ended: Error?
    private var greeted = false
    private var heard = NIODeadline.now()
    private var watch: Scheduled<Void>?

    init(silence: TimeAmount) {
        self.silence = silence
    }

    var isAlive: Bool { lock.withLock { alive } }
    /// Why there is no SFTP, when that is the server's doing (not the network's).
    var refused: FileError? { lock.withLock { _refused } }
    var extensions: [String: String] { lock.withLock { _extensions } }

    func send(_ request: SFTP.Request, capacity: Int, _ body: (inout ByteBuffer) -> Void) -> EventLoopFuture<SFTPReply> {
        let (channel, id) = lock.withLock { () -> (Channel?, UInt32) in
            nextID &+= 1
            return (self.channel, nextID)
        }
        guard let channel else { preconditionFailure("SFTP before its channel") }
        var packet = channel.allocator.buffer(capacity: capacity)
        packet.writeInteger(UInt32(0))
        packet.writeInteger(request.rawValue)
        packet.writeInteger(id)
        body(&packet)
        packet.setInteger(UInt32(packet.readableBytes - 4), at: 0)
        let promise = channel.eventLoop.makePromise(of: SFTPReply.self)
        let whole = packet
        channel.eventLoop.execute {
            if let ended = self.ended { return promise.fail(ended) }
            if self.pending.isEmpty { self.waitingSince() }
            self.pending[id] = promise
            channel.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(whole)), promise: nil)
        }
        return promise.futureResult
    }

    // MARK: - a server that says nothing

    /// Requests wait from now on. After a long pause the connection may be gone without a word (a router forgot it): less patience then.
    private func waitingSince() {
        let now = NIODeadline.now()
        let paused = now - heard > .seconds(60)
        heard = now
        guard watch == nil else { return }
        let limit = paused ? min(silence, .seconds(10)) : silence
        look(after: limit, limit: limit)
    }

    private func look(after time: TimeAmount, limit: TimeAmount) {
        guard let channel = lock.withLock({ self.channel }) else { return }
        watch = channel.eventLoop.scheduleTask(in: time) { [weak self] in
            guard let self else { return }
            self.watch = nil
            guard self.ended == nil, !self.pending.isEmpty || !self.greeted else { return }
            let quiet = NIODeadline.now() - self.heard
            if quiet >= limit {
                self.end(SFTPLost(message: "The server does not answer any more."), channel)
            } else {
                self.look(after: max(.milliseconds(10), limit - quiet), limit: limit)
            }
        }
    }

    // MARK: - the channel

    func handlerAdded(context: ChannelHandlerContext) {
        lock.withLock { channel = context.channel }
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.SubsystemRequest(subsystem: "sftp", wantReply: true), promise: nil)
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case is ChannelSuccessEvent:
            guard !greeted else { return }
            var hello = context.channel.allocator.buffer(capacity: 9)
            hello.writeInteger(UInt32(5))
            hello.writeInteger(SFTP.Request.initialize.rawValue)
            hello.writeInteger(SFTP.version)
            context.channel.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(hello)), promise: nil)
            heard = .now()
            look(after: silence, limit: silence)
        case is ChannelFailureEvent:
            refuse(FileError(.unsupported, "The server offers no SFTP.", reason: .noSFTP), context.channel)
        case let channel as ChannelEvent where channel == .inputClosed:
            end(SFTPLost(message: "The server ended the SFTP session."), context.channel)
        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let message = unwrapInboundIn(data)
        guard ended == nil, message.type == .channel, case .byteBuffer(var bytes) = message.data else { return }
        heard = .now()
        framer.append(&bytes)
        do {
            while ended == nil, let packet = try framer.next() { try received(packet, context.channel) }
        } catch {
            let words = (error as? SFTPMalformed)?.message ?? String(describing: error)
            refuse(FileError(.other, "The server does not speak SFTP as expected: \(words)"), context.channel)
        }
    }

    private func received(_ packet: ByteBuffer, _ channel: Channel) throws {
        var packet = packet
        let type: UInt8 = try packet.readSFTPInteger()
        guard let answer = SFTP.Answer(rawValue: type) else { throw SFTPMalformed(message: "A packet of type \(type).") }
        guard greeted else {
            guard answer == .version else { throw SFTPMalformed(message: "No version first.") }
            let (version, extensions) = try packet.readSFTPVersion()
            guard version >= SFTP.version else {
                return refuse(FileError(.unsupported, "The server only speaks version \(version) of SFTP."), channel)
            }
            greeted = true
            lock.withLock {
                _extensions = extensions
                alive = true
            }
            started?.succeed(())
            return
        }
        let id: UInt32 = try packet.readSFTPInteger()
        let reply = try packet.readSFTPReply(answer)
        // an answer nobody asked for is dropped
        pending.removeValue(forKey: id)?.succeed(reply)
    }

    func channelInactive(context: ChannelHandlerContext) {
        end(SFTPLost(message: "The connection was closed."), context.channel)
        context.fireChannelInactive()
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        end(SFTPLost(message: "The connection was closed."), context.channel)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        end(SFTPLost(message: "The connection broke: \(error)"), context.channel)
    }

    /// Ends it for a reason of the server's that connecting again would not change.
    private func refuse(_ error: FileError, _ channel: Channel) {
        lock.withLock { if _refused == nil { _refused = error } }
        end(error, channel)
    }

    private func end(_ error: Error, _ channel: Channel) {
        guard ended == nil else { return }
        ended = error
        lock.withLock { alive = false }
        watch?.cancel()
        watch = nil
        started?.fail(ScreenError(.network, (error as? FileError)?.message ?? (error as? SFTPLost)?.message ?? "\(error)"))
        let waiting = pending
        pending = [:]
        for promise in waiting.values { promise.fail(error) }
        // the SSH connection with it: it has no other use
        (channel.parent ?? channel).close(promise: nil)
    }
}
