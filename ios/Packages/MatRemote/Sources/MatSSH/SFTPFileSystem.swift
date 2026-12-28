import Foundation
import MatFiles
import MatRemoteCore
import NIOCore

/// The files of an SSH server (docs/MATGATE.md › 19): our own SFTP version 3 client on a session channel of SwiftNIO SSH, signed in as the terminal
/// (`SSHConnection`). One connection for everything; requests of several calls run side by side on it.
///
/// **Root**: `FileTarget.rootPath` "" = the home folder (REALPATH "."), "/…" as it stands, anything else below the home folder.
///
/// **Transfers** keep up to 64 blocks of 32 KB on the way (2 MB, the most a transfer holds in memory) and start with few, so a small file costs little.
/// A download that loses its connection goes on where it was when the file is still the same. A new file is written under its own name and removed
/// again when the upload fails; an existing one is replaced by a neighbour (`.matgate-….part`) once that is complete – or written in place where
/// the account may make no new names in the folder. Where a server cannot replace in one step and the connection ends between the two, a new one puts it
/// right; when that does not work either, both files stay and the error names them (`.notReplaced`).
///
/// **Limits**: the signs of SFTP 3 – "Failure" is all OpenSSH says of a full disk (`explained` asks statvfs then); names that are not UTF-8 are
/// listed with "�" and cannot be opened (deleting the folder around them works).
public final class SFTPFileSystem: RemoteFileSystem, @unchecked Sendable {
    public let target: FileTarget
    /// How long TCP may take, and how long the server may say nothing while something waits for it.
    let connectTimeout: TimeAmount
    let silence: TimeAmount
    /// How long a cancelled call may take to tidy up before its connection is closed.
    let grace: TimeAmount

    static let blockSize = 32 * 1024
    static let maxBlocks = 64
    /// More entries than this are no folder but a server gone wrong.
    static let maxEntries = 500_000

    private let lock = NSLock()
    private var session: SFTPSession?
    private var opening: Task<SFTPSession, Error>?
    private var connecting: SSHConnection?
    private var bridge: HostBridge?
    /// What the sign-in was done with (the person's answers included), for connecting again.
    private var login: SSHLogin?
    private var root: [UInt8] = []
    private var closed = false
    /// Closed, and nothing is tidied up any more.
    private var over = false
    /// What tidies up behind itself, and so may connect once more while the file system is being closed.
    private var uploads = 0
    /// How many are putting a replacement right (`afterwards`) or removing a half file: `close` leaves them their new connection.
    private var mending = 0

    public convenience init(target: FileTarget, connectTimeout: TimeInterval = 15) {
        self.init(target: target, connectTimeout: .milliseconds(Int64(connectTimeout * 1000)), silence: .seconds(30), grace: .seconds(4))
    }

    init(target: FileTarget, connectTimeout: TimeAmount, silence: TimeAmount, grace: TimeAmount) {
        self.target = target
        self.connectTimeout = connectTimeout
        self.silence = silence
        self.grace = grace
    }

    public var capabilities: FileCapabilities { FileCapabilities() }

    // MARK: - connecting

    public func connect(host: FileHost) async throws {
        let login = SSHLogin(host: target.host, port: target.effectivePort, userName: target.userName, password: target.password,
                             privateKey: target.privateKey, passphrase: target.passphrase, knownHostKey: target.knownHostKey)
        let bridge = HostBridge(host)
        try await speakingFileErrors {
            let session = try await self.open(login, bridge)
            do {
                let root = try await withTaskCancellationHandler {
                    let root = try await self.findRoot(session)
                    // "/" can be listed
                    session.release(try await session.openFolder(root))
                    return root
                } onCancel: {
                    session.close()
                }
                try self.lock.withLock {
                    if self.closed { throw FileError(.cancelled, "The connection was closed.") }
                    self.root = root
                    self.session = session
                    self.bridge = bridge
                    var known = login
                    known.userName = session.connection.signedInAs
                    if !session.connection.password.isEmpty { known.password = session.connection.password }
                    known.passphrase = bridge.passphrase ?? login.passphrase
                    known.knownHostKey = session.connection.hostKey ?? login.knownHostKey
                    self.login = known
                }
            } catch {
                session.close()
                throw error
            }
        }
    }

    /// One attempt to connect; ends with the task, with `close`, and when the server says nothing for too long (a question to the person open
    /// does not count).
    private func open(_ login: SSHLogin, _ bridge: HostBridge) async throws -> SFTPSession {
        let connection = SSHConnection(login: login)
        try lock.withLock {
            if over { throw FileError(.cancelled, "The connection was closed.") }
            connecting = connection
        }
        defer { lock.withLock { if connecting === connection { connecting = nil } } }
        let silent = Flag()
        let limit = connectTimeout + silence
        let watch = Task {
            while !Task.isCancelled {
                try await Task.sleep(nanoseconds: 200_000_000)
                if bridge.quiet > limit {
                    silent.set()
                    connection.abort()
                    return
                }
            }
        }
        defer { watch.cancel() }
        bridge.touch()
        do {
            return try await withTaskCancellationHandler {
                try await SFTPSession.open(connection, host: bridge, timeout: connectTimeout, silence: silence)
            } onCancel: {
                connection.abort()
            }
        } catch {
            if silent.isSet { throw FileError(.network, "\(login.host):\(login.port) did not answer.") }
            throw error
        }
    }

    private func findRoot(_ session: SFTPSession) async throws -> [UInt8] {
        let wanted = target.rootPath.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\", with: "/")
        let parts = wanted.utf8.split(separator: UInt8(ascii: "/")).map(Array.init)
        if wanted.hasPrefix("/") { return Array("/".utf8) + parts.joined(separator: Array("/".utf8)) }
        let home = try await session.realPath(Array(".".utf8))
        return parts.isEmpty ? home : Self.join(home, Array(parts.joined(separator: Array("/".utf8))))
    }

    /// The session, or a new one when it ended: one attempt for all who wait, without asking the person anything again. `tidying`: also while closing.
    private func current(tidying: Bool = false) async throws -> SFTPSession {
        let (alive, attempt) = try lock.withLock { () -> (SFTPSession?, Task<SFTPSession, Error>?) in
            if tidying ? over : closed { throw FileError(.cancelled, "The connection was closed.") }
            guard let login, let bridge, let session else { throw FileError(.network, "Not connected.") }
            if session.isAlive { return (session, nil) }
            if let opening { return (nil, opening) }
            bridge.beQuiet()
            let task = Task {
                defer { self.lock.withLock { self.opening = nil } }
                let new: SFTPSession
                do {
                    new = try await self.open(login, bridge)
                } catch let error as ScreenError where error.kind == .cancelled {
                    // the sign-in would have asked: what was right before is refused now
                    throw FileError(.signIn, "The server refused the sign-in when connecting again.")
                }
                try self.lock.withLock {
                    if self.over {
                        new.close()
                        throw FileError(.cancelled, "The connection was closed.")
                    }
                    self.session = new
                }
                return new
            }
            opening = task
            return (nil, task)
        }
        if let alive { return alive }
        guard let attempt else { throw FileError(.network, "Not connected.") }
        return try await value(of: attempt)
    }

    public func close() {
        let (session, connecting, busy) = lock.withLock { () -> (SFTPSession?, SSHConnection?, Bool) in
            closed = true
            if uploads == 0 { end() }
            return (self.session, mending > 0 ? nil : self.connecting, uploads > 0)
        }
        connecting?.abort()
        guard busy else { session?.close(); return }
        // An upload removes its half file first, or ends a replacement it began. One that hangs loses its session, and gets a new one for that alone.
        Task {
            await self.uploadsEnd(within: grace)
            session?.close()
            await self.uploadsEnd(within: .nanoseconds(grace.nanoseconds * 10))
            self.lock.withLock { () -> SFTPSession? in
                self.end()
                return self.session
            }?.close()
        }
    }

    /// (Behind the lock.)
    private func end() {
        over = true
        bridge = nil
        login = nil
    }

    private func uploadsEnd(within time: TimeAmount) async {
        let deadline = NIODeadline.now() + time
        while NIODeadline.now() < deadline, lock.withLock({ uploads > 0 }) { try? await Task.sleep(nanoseconds: 20_000_000) }
    }

    /// Counts what tidies up behind itself.
    private func counted<T>(_ body: () async throws -> T) async throws -> T {
        lock.withLock { uploads += 1 }
        defer { lock.withLock { uploads -= 1 } }
        return try await body()
    }

    // MARK: - running a call

    /// Runs a call on the session; once more on a new connection when the old one turns out dead. What must not run twice is wrapped in `once`.
    /// Cancelled, it gets `grace` to tidy up, then its connection is closed under it.
    private func perform<T>(_ body: (SFTPSession) async throws -> T) async throws -> T {
        try await speakingFileErrors {
            var again = true
            while true {
                try Task.checkCancellation()
                let session = try await self.current()
                let finished = Flag()
                defer { finished.set() }
                do {
                    return try await withTaskCancellationHandler {
                        try await body(session)
                    } onCancel: {
                        let grace = self.grace
                        Task {
                            try? await Task.sleep(nanoseconds: UInt64(grace.nanoseconds))
                            if !finished.isSet { session.close() }
                        }
                    }
                } catch let lost as SFTPLost {
                    try self.going()
                    guard again else { throw lost }
                    again = false
                }
            }
        }
    }

    /// A request whose repetition could do harm or say the wrong thing: a lost connection is final then.
    private func once<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let lost as SFTPLost {
            throw FileError(.network, lost.message)
        }
    }

    /// Throws when the call shall end: cancelled, or the file system closed.
    private func going() throws {
        try Task.checkCancellation()
        if lock.withLock({ closed }) { throw FileError(.cancelled, "The connection was closed.") }
    }

    /// Every error as the contract has it.
    private func speakingFileErrors<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch {
            // where the person's files are now is said whatever else happened
            if let stranded = error as? Stranded { throw stranded.error }
            if let error = error as? FileError, case .notReplaced? = error.reason { throw error }
            if Task.isCancelled { throw CancellationError() }
            if lock.withLock({ closed }) { throw FileError(.cancelled, "The connection was closed.") }
            switch error {
            case let error as FileError: throw error
            case is CancellationError: throw FileError(.cancelled, "The connection was closed.")
            case let refusal as SFTPRefusal: throw refusal.fileError
            case let lost as SFTPLost: throw FileError(.network, lost.message)
            case let screen as ScreenError: throw FileError(Self.kind(screen.kind), screen.message)
            default:
                let isLocal = [NSCocoaErrorDomain, NSPOSIXErrorDomain].contains((error as NSError).domain)
                throw FileError(.other, error.localizedDescription, reason: isLocal ? .localFile : nil)
            }
        }
    }

    /// A file lies under another name than the person knows: `error` names it.
    private struct Stranded: Error { var error: FileError }

    private static func kind(_ kind: ScreenError.Kind) -> FileError.Kind {
        switch kind {
        case .logonFailure: return .signIn
        case .certificate: return .certificate
        case .network: return .network
        case .cancelled: return .cancelled
        case .signedOut: return .signedOut
        case .protocolError, .other: return .other
        }
    }

    /// "Failure" with its reason where the server tells it: no space left, or a file system that takes nothing.
    private func explained(_ error: Error, _ session: SFTPSession, _ path: [UInt8]) async -> Error {
        guard let refusal = error as? SFTPRefusal, refusal.status.code == SFTPStatus.failure,
              let space = try? await session.space(Self.parent(path)) else { return error }
        if space.readOnly { return FileError(.readOnly, "\(refusal.what): the file system is read-only.") }
        if space.available < UInt64(Self.blockSize) { return FileError(.full, "\(refusal.what): no space left.") }
        return error
    }

    // MARK: - paths

    private func remote(_ path: String) throws -> [UInt8] {
        let virtual = try FilePath.normalized(path)
        let root = lock.withLock { self.root }
        return virtual == "/" ? root : Self.join(root, Array(virtual.utf8.dropFirst()))
    }

    /// The same for something that is made, changed or removed: never the root itself.
    private func remoteEntry(_ path: String) throws -> [UInt8] {
        guard try FilePath.normalized(path) != "/" else { throw FileError(.denied, "The root of the connection cannot be changed.") }
        return try remote(path)
    }

    static func join(_ folder: [UInt8], _ name: [UInt8]) -> [UInt8] { folder.last == UInt8(ascii: "/") ? folder + name : folder + [UInt8(ascii: "/")] + name }

    static func parent(_ path: [UInt8]) -> [UInt8] {
        guard let slash = path.lastIndex(of: UInt8(ascii: "/")) else { return Array(".".utf8) }
        return slash == 0 ? [UInt8(ascii: "/")] : Array(path[..<slash])
    }

    /// A name of a listing that can be a name at all: a server that says "../x" would lead a delete out of its folder.
    static func isEntry(_ name: [UInt8]) -> Bool {
        !name.isEmpty && name != Array(".".utf8) && name != Array("..".utf8) && !name.contains(UInt8(ascii: "/")) && !name.contains(0)
    }

    // MARK: - folders

    public func list(_ path: String) async throws -> [RemoteFile] {
        let folder = try remote(path)
        let virtual = try FilePath.normalized(path)
        return try await perform { session in
            let entries = try await self.entries(session, folder)
            // what links lead to, many at a time
            var led: [SFTPAttributes?] = Array(repeating: nil, count: entries.count)
            var waiting: [(Int, EventLoopFuture<SFTPReply>)] = []
            var first = 0
            func take() async throws {
                if case .attributes(let attributes) = try await waiting[first].1.get() { led[waiting[first].0] = attributes }
                first += 1
            }
            for (index, entry) in entries.enumerated() where entry.kind == .link || entry.kind == nil {
                try self.going()
                waiting.append((index, session.send(.stat) { $0.writeSFTPString(Self.join(folder, entry.name)) }))
                if waiting.count - first >= Self.maxBlocks { try await take() }
            }
            while first < waiting.count { try await take() }
            return entries.enumerated().map { index, entry in
                let name = String(decoding: entry.name, as: UTF8.self)
                let attributes = led[index] ?? entry.attributes
                let isLink = entry.kind == .link
                let isFolder = (isLink || entry.kind == nil ? led[index]?.kind : entry.kind) == .folder
                // a link that leads nowhere has no size of its own to show
                let size = isFolder || (isLink && led[index] == nil) ? nil : attributes.fileSize
                return RemoteFile(name: name, path: FilePath.join(virtual, name), isFolder: isFolder, isLink: isLink, size: size,
                                  modified: attributes.modifiedDate)
            }
        }
    }

    /// The entries of a folder as the server says them, without "." and "..".
    private func entries(_ session: SFTPSession, _ folder: [UInt8]) async throws -> [SFTPName] {
        let handle = try await session.openFolder(folder)
        defer { session.release(handle) }
        var all: [SFTPName] = []
        var empty = 0
        while let some = try await session.readFolder(handle, folder) {
            try going()
            all += some.lazy.filter { Self.isEntry($0.name) }
            empty = some.isEmpty ? empty + 1 : 0
            guard all.count <= Self.maxEntries, empty < 100 else {
                throw FileError(.other, "\(SFTPSession.words(folder)): the listing does not end.")
            }
        }
        return all
    }

    public func createFolder(_ path: String) async throws {
        let folder = try remoteEntry(path)
        try await perform { session in
            if try await session.attributesIfThere(folder) != nil { throw FileError(.exists, "\(path) is there already.") }
            try self.going()
            try await self.once {
                do {
                    try await session.makeFolder(folder)
                } catch let refusal as SFTPRefusal {
                    if refusal.status.kind == .other, try await session.attributesIfThere(folder) != nil {
                        throw FileError(.exists, "\(path) is there already.")
                    }
                    throw await self.explained(refusal, session, folder)
                }
            }
        }
    }

    // MARK: - delete

    public func delete(_ file: RemoteFile) async throws {
        let path = try remoteEntry(file.path)
        var begun = false
        try await perform { session in
            // what it is now, not what a listing said: a link is never entered
            guard let attributes = try await session.attributesIfThere(path) else {
                // a second attempt finds what the first one did
                if begun { return }
                throw FileError(.notFound, "\(file.path): No such file")
            }
            begun = true
            guard attributes.kind == .folder else { return try await self.gone { try await session.remove(path) } }
            try await self.deleteFolder(session, path)
        }
    }

    /// Depth first, without recursion (a tree may be deep), the files of a folder many at a time.
    private func deleteFolder(_ session: SFTPSession, _ top: [UInt8]) async throws {
        var folders: [(path: [UInt8], emptied: Bool)] = [(top, false)]
        while let (folder, emptied) = folders.last {
            try going()
            if emptied {
                try await gone { try await session.removeFolder(folder) }
                folders.removeLast()
                continue
            }
            folders[folders.count - 1].emptied = true
            var files: [[UInt8]] = []
            do {
                for entry in try await entries(session, folder) {
                    let path = Self.join(folder, entry.name)
                    // some servers describe in a listing what a link leads to: LSTAT decides before a folder is entered
                    if entry.kind == .folder || entry.kind == nil, try await session.attributesIfThere(path)?.kind == .folder {
                        folders.append((path, false))
                    } else {
                        files.append(path)
                    }
                }
            } catch let refusal as SFTPRefusal where refusal.status.kind == .notFound {
                continue
            }
            try await removeAll(session, files)
        }
    }

    private func removeAll(_ session: SFTPSession, _ paths: [[UInt8]]) async throws {
        var refused: SFTPRefusal?
        for start in stride(from: 0, to: paths.count, by: Self.maxBlocks) {
            try going()
            let some = paths[start..<min(start + Self.maxBlocks, paths.count)]
            let replies = some.map { path in session.send(.remove) { $0.writeSFTPString(path) } }
            for (path, reply) in zip(some, replies) {
                guard case .status(let status) = try await reply.get() else { continue }
                if status.code != SFTPStatus.ok, status.kind != .notFound, refused == nil {
                    refused = SFTPRefusal(status: status, what: SFTPSession.words(path))
                }
            }
            if let refused { throw refused }
        }
    }

    /// Removing what is gone already is no error.
    private func gone(_ body: () async throws -> Void) async throws {
        do {
            try await body()
        } catch let refusal as SFTPRefusal where refusal.status.kind == .notFound {
        }
    }

    // MARK: - move

    public func move(_ path: String, to newPath: String) async throws {
        let old = try remoteEntry(path)
        let new = try remoteEntry(newPath)
        let (from, to) = (try FilePath.normalized(path), try FilePath.normalized(newPath))
        guard from == to || !FilePath.contains(from, to) else { throw FileError(.other, "A folder cannot be moved into itself.", reason: .intoItself) }
        try await perform { session in
            _ = try await session.attributes(old, followLinks: false)
            if old == new { return }
            // RENAME refuses what is there in OpenSSH, other servers replace it: look first
            if try await session.attributesIfThere(new) != nil {
                guard try await self.isSameEntry(session, old, new) else { throw FileError(.exists, "\(newPath) is there already.") }
                return try await self.once { try await self.counted { try await self.respell(session, old, new) } }
            }
            try self.going()
            try await self.once {
                do {
                    try await session.rename(old, to: new)
                } catch let refusal as SFTPRefusal {
                    if refusal.status.kind == .other, try await session.attributesIfThere(new) != nil {
                        throw FileError(.exists, "\(newPath) is there already.")
                    }
                    throw refusal
                } catch let lost as SFTPLost {
                    try self.going()
                    guard case .done = await self.renamed(session, old, to: new) else { throw lost }
                }
            }
        }
    }

    /// "Bericht" → "bericht" on a server that does not tell them apart: the new name is "there", but only as the old one.
    private func isSameEntry(_ session: SFTPSession, _ old: [UInt8], _ new: [UInt8]) async throws -> Bool {
        let (a, b) = (SFTPSession.words(old), SFTPSession.words(new))
        guard Self.parent(old) == Self.parent(new), a.compare(b, options: .caseInsensitive) == .orderedSame else { return false }
        let name = Array(new[(Self.parent(new) == [UInt8(ascii: "/")] ? 1 : Self.parent(new).count + 1)...])
        return try await !entries(session, Self.parent(new)).contains { $0.name == name }
    }

    private func respell(_ session: SFTPSession, _ old: [UInt8], _ new: [UInt8]) async throws {
        let between = Self.neighbour(of: new)
        let nowhere = SFTPLost(message: "The connection broke while the file was renamed.")
        func stranded() -> Stranded {
            Stranded(error: FileError(.other, "\(SFTPSession.words(old)) could not be renamed. It is now called \(SFTPSession.words(Self.name(between)))."))
        }
        switch await rename(session, old, to: between) {
        case .done: break
        case .refused(let refusal): throw refusal
        case .unknown(let isStillThere): throw isStillThere == true ? nowhere : stranded()
        }
        let second = await rename(session, between, to: new)
        if case .done = second { return }
        guard case .done = await rename(session, between, to: old) else {
            if await hasTaken(session, between, new) { return }
            throw stranded()
        }
        if case .refused(let refusal) = second { throw refusal }
        throw nowhere
    }

    // MARK: - a rename whose answer may get lost

    private enum Renamed {
        case done
        /// The server said no: everything is as it was.
        case refused(SFTPRefusal)
        /// The connection broke, and a new one did not settle it. `isStillThere`: whether the old name was seen last; nil: nobody could look.
        case unknown(isStillThere: Bool?)
    }

    private func rename(_ session: SFTPSession, _ old: [UInt8], to new: [UInt8]) async -> Renamed {
        do {
            try await session.rename(old, to: new)
            return .done
        } catch let refusal as SFTPRefusal {
            return .refused(refusal)
        } catch {
            return await renamed(session, old, to: new)
        }
    }

    /// After a lost answer: the names say whether it was done; when it was not, it goes once more.
    private func renamed(_ session: SFTPSession, _ old: [UInt8], to new: [UInt8]) async -> Renamed {
        let found = await afterwards(session) { session, late -> Renamed in
            func look() async throws -> (old: Bool, new: Bool) {
                (try await session.attributesIfThere(old) != nil, try await session.attributesIfThere(new) != nil)
            }
            var there = try await look()
            if there.old, !there.new, !late.isSet {
                do {
                    try await session.rename(old, to: new)
                    return .done
                } catch is SFTPRefusal {
                    // the first one may have come through meanwhile
                    there = try await look()
                }
            }
            return !there.old && there.new ? .done : .unknown(isStillThere: there.old)
        }
        return found ?? .unknown(isStillThere: nil)
    }

    /// Whether a file of ours, whose name nobody else knows, is in its place by now.
    private func hasTaken(_ session: SFTPSession, _ ours: [UInt8], _ place: [UInt8]) async -> Bool {
        await afterwards(session) { session, _ in
            let isGone = try await session.attributesIfThere(ours) == nil
            return try await session.attributesIfThere(place) != nil && isGone
        } ?? false
    }

    /// Runs what must still be done, on the old session or, when that is dead, on a new one – also for a call that was cancelled and while the file
    /// system is being closed. nil: it did not work, or not in time; `late` is set then, and nothing more may be changed.
    private func afterwards<T: Sendable>(_ session: SFTPSession, _ work: @escaping @Sendable (SFTPSession, Flag) async throws -> T) async -> T? {
        lock.withLock { mending += 1 }
        defer { lock.withLock { mending -= 1 } }
        let done = Once<T>()
        let late = Flag()
        let clock = Task {
            guard (try? await Task.sleep(nanoseconds: UInt64(self.grace.nanoseconds * 3))) != nil else { return }
            late.set()
            done.finish(.failure(CancellationError()))
        }
        defer { clock.cancel() }
        return try? await withCheckedThrowingContinuation { continuation in
            done.wait(continuation)
            Task {
                var session = session
                var result: Result<T, Error> = .failure(CancellationError())
                for _ in 0..<2 {
                    do {
                        if !session.isAlive { session = try await self.current(tidying: true) }
                        result = .success(try await work(session, late))
                        break
                    } catch {
                        result = .failure(error)
                        guard error is SFTPLost else { break }
                    }
                }
                done.finish(result)
            }
        }
    }

    static func name(_ path: [UInt8]) -> [UInt8] { Array(path[((path.lastIndex(of: UInt8(ascii: "/")) ?? -1) + 1)...]) }

    static func neighbour(of path: [UInt8]) -> [UInt8] {
        join(parent(path), Array(".matgate-\(UUID().uuidString.prefix(8).lowercased()).part".utf8))
    }

    // MARK: - download

    public func download(_ path: String, to url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let file = try remote(path)
        // beside its place, so that what was there stays until the new one is whole
        let part = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).part")
        try await speakingFileErrors {
            guard FileManager.default.createFile(atPath: part.path, contents: nil) else {
                throw FileError(.other, "The file cannot be written on this device.", reason: .localFile)
            }
            defer { try? FileManager.default.removeItem(at: part) }
            let out = try FileHandle(forWritingTo: part)
            defer { try? out.close() }
            var state = Received()
            try await self.perform { session in try await self.receive(session, file, out, &state, progress) }
            try out.close()
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            try FileManager.default.moveItem(at: part, to: url)
        }
    }

    /// How far a download came, and of which file.
    private struct Received {
        var offset: UInt64 = 0
        var stamp: [UInt64]?
    }

    private func receive(_ session: SFTPSession, _ file: [UInt8], _ out: FileHandle, _ state: inout Received,
                         _ progress: @Sendable (Int64) -> Void) async throws {
        let attributes = try await session.attributes(file, followLinks: true)
        if attributes.kind == .folder { throw FileError(.other, "\(SFTPSession.words(file)) is a folder.", reason: .isFolder) }
        // opening a pipe would wait for the other end
        if attributes.kind == .special { throw FileError(.unsupported, "\(SFTPSession.words(file)) is not a file.", reason: .notAFile) }
        let stamp = [attributes.size ?? 0, UInt64(attributes.modified ?? 0)]
        if state.stamp != stamp {
            if state.offset > 0 { try out.truncate(atOffset: 0) }
            state = Received(stamp: stamp)
        }

        let handle = try await session.openFile(file, .read)
        defer { session.release(handle) }
        func ask(_ offset: UInt64, _ count: Int) -> Block {
            Block(offset: offset, count: count, reply: session.send(.read) {
                $0.writeSFTPString(handle)
                $0.writeInteger(offset)
                $0.writeInteger(UInt32(count))
            })
        }
        var blocks: [Block] = []
        var next = state.offset
        var block = Self.blockSize
        var most = 4
        while true {
            try going()
            // beyond the size the server gave only one at a time (the end, or a file that grew or has no size, as in /proc)
            while blocks.isEmpty || (blocks.count < most && next < attributes.size ?? 0) {
                blocks.append(ask(next, block))
                next += UInt64(block)
            }
            let head = blocks.removeFirst()
            switch try await head.reply.get() {
            case .data(let data):
                guard !data.isEmpty, data.count <= head.count else {
                    throw FileError(.other, "\(SFTPSession.words(file)): the server sent \(data.count) bytes for \(head.count).")
                }
                try out.write(contentsOf: data)
                state.offset += UInt64(data.count)
                progress(Int64(state.offset))
                if data.count < head.count {
                    // short: the rest comes next; a server that always gives less is asked for less
                    blocks.insert(ask(state.offset, head.count - data.count), at: 0)
                    if state.offset < attributes.size ?? 0 { block = min(block, max(512, data.count)) }
                }
                most = min(Self.maxBlocks, most + 1)
            case .status(let status) where status.code == SFTPStatus.eof:
                if state.offset == 0 { progress(0) }
                return
            case .status(let status):
                throw SFTPRefusal(status: status, what: SFTPSession.words(file))
            case let other:
                throw SFTPSession.unexpected(other)
            }
        }
    }

    private struct Block {
        var offset: UInt64
        var count: Int
        var reply: EventLoopFuture<SFTPReply>
    }

    // MARK: - upload

    public func upload(_ url: URL, to path: String, overwrite: Bool, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let place = try remoteEntry(path)
        try await counted { try await self.speakingFileErrors {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue else {
                throw FileError(.other, "\(url.lastPathComponent) is no file on this device.", reason: .localFile)
            }
            let local = try FileHandle(forReadingFrom: url)
            defer { try? local.close() }
            try await self.perform { session in
                guard let there = try await session.attributesIfThere(place) else {
                    try self.going()
                    do {
                        return try await self.once { try await self.sendNew(session, local, place, nil, progress) }
                    } catch let refused as NotCreated {
                        if refused.refusal.status.kind == .other, try await session.attributesIfThere(place) != nil {
                            throw FileError(.exists, "\(path) is there already.")
                        }
                        throw await self.explained(refused.refusal, session, place)
                    }
                }
                guard overwrite else { throw FileError(.exists, "\(path) is there already.") }
                try await self.replace(session, local, place, there, path, progress)
            }
        } }
    }

    /// Over a file that is there: beside it first, then in its place.
    private func replace(_ session: SFTPSession, _ local: FileHandle, _ place: [UInt8], _ there: SFTPAttributes, _ path: String,
                         _ progress: @Sendable (Int64) -> Void) async throws {
        var place = place
        var old: SFTPAttributes? = there
        if there.kind == .link {
            // the file it leads to is replaced, the link stays; one that leads nowhere is written through
            old = try await session.attributesIfThere(place, followLinks: true)
            if old != nil { place = try await session.realPath(place) }
        }
        if old?.kind == .folder { throw FileError(.exists, "\(path) is a folder.", reason: .isFolder) }
        if old?.kind == .special { throw FileError(.unsupported, "\(path) is not a file.", reason: .notAFile) }
        try going()
        guard let old else { return try await once { try await self.sendOver(session, local, place, progress) } }

        let beside = Self.neighbour(of: place)
        do {
            return try await once {
                try await self.sendNew(session, local, beside, old, progress)
                do {
                    try self.going()
                    try await self.swap(session, beside, place)
                } catch let error as FileError where error.reason != nil {
                    // both files stay, under the names it says
                    throw error
                } catch {
                    await self.removeAgain(session, beside)
                    throw error
                }
            }
        } catch let refused as NotCreated {
            // Written in place, the old content is gone at once: only where the account may not make a new name here, never for a full disk or a reason
            // the server does not give.
            guard refused.refusal.status.kind == .denied else { throw await explained(refused.refusal, session, beside) }
        } catch let refusal as SFTPRefusal where refusal.what == Self.swapped {
            // nor may it replace the file (a sticky folder)
            guard refusal.status.kind == .denied else { throw await explained(refusal, session, place) }
        }
        try going()
        try await once { try await self.sendOver(session, local, place, progress) }
    }

    private static let swapped = "The new file could not take the place of the old one"

    /// Puts `beside` in the place of `place`: in one step where the server can, else over a second name. Whatever it throws, the old file is in its place
    /// (or was taken away by somebody else) – except with `.notReplaced`, which says where both are.
    private func swap(_ session: SFTPSession, _ beside: [UInt8], _ place: [UInt8]) async throws {
        func swapped(_ refusal: SFTPRefusal) -> SFTPRefusal { SFTPRefusal(status: refusal.status, what: Self.swapped) }
        if session.extensions[SFTP.posixRename] != nil {
            do {
                return try await session.renameOver(beside, to: place)
            } catch let refusal as SFTPRefusal {
                throw swapped(refusal)
            } catch {
                // done all the same, only the answer got lost?
                if await hasTaken(session, beside, place) { return }
                throw error
            }
        }

        func notReplaced(_ old: [UInt8]) -> FileError {
            let (old, new) = (SFTPSession.words(Self.name(old)), SFTPSession.words(Self.name(beside)))
            return FileError(.other, "The file could not be replaced. The old one is now called \(old), the new one \(new).", reason: .notReplaced(old: old, new: new))
        }
        let aside = Self.neighbour(of: place)
        var stepped = true
        switch await rename(session, place, to: aside) {
        case .done: break
        case .refused(let refusal):
            // somebody else took the old one away: nothing is in the way any more
            guard refusal.status.kind == .notFound else { throw swapped(refusal) }
            stepped = false
        case .unknown(let isStillThere): throw notReplaced(isStillThere == true ? place : aside)
        }
        let second = await rename(session, beside, to: place)
        if case .done = second {
            if stepped { await removeAgain(session, aside) }
            return
        }
        if stepped {
            guard case .done = await rename(session, aside, to: place) else {
                guard await hasTaken(session, beside, place) else { throw notReplaced(aside) }
                return await removeAgain(session, aside)
            }
        }
        if case .refused(let refusal) = second { throw swapped(refusal) }
        throw FileError(.network, "The connection broke while the file was replaced.")
    }

    /// A new file was refused before anything was made.
    private struct NotCreated: Error { var refusal: SFTPRefusal }

    /// A file that was not there; removed again when it fails. `like`: the rights (and the owner, where allowed) of the file it will replace.
    private func sendNew(_ session: SFTPSession, _ local: FileHandle, _ path: [UInt8], _ like: SFTPAttributes?,
                         _ progress: @Sendable (Int64) -> Void) async throws {
        let handle: [UInt8]
        do {
            handle = try await session.openFile(path, [.write, .create, .exclusive], mode: like?.mode.map { $0 & 0o777 })
        } catch let refusal as SFTPRefusal {
            throw NotCreated(refusal: refusal)
        } catch {
            // made perhaps, only the answer got lost; a neighbour's name is certainly ours
            if like != nil { await removeAgain(session, path) }
            throw error
        }
        do {
            try await pour(session, local, handle, path, progress)
            if let like {
                // the owner first: changing it takes the special bits away
                if let uid = like.uid, let gid = like.gid { try await self.ignoringRefusal { try await session.setAttributes(handle, SFTPAttributes(uid: uid, gid: gid)) } }
                if let mode = like.mode { try await self.ignoringRefusal { try await session.setAttributes(handle, SFTPAttributes(mode: mode & 0o7777)) } }
            }
            try await session.closeHandle(handle, path)
        } catch {
            let why = await explained(error, session, path)
            session.release(handle)
            await removeAgain(session, path)
            throw why
        }
    }

    private func ignoringRefusal(_ body: () async throws -> Void) async throws {
        do { try await body() } catch is SFTPRefusal {}
    }

    /// Into the file that is there: where nothing else is possible.
    private func sendOver(_ session: SFTPSession, _ local: FileHandle, _ path: [UInt8], _ progress: @Sendable (Int64) -> Void) async throws {
        let handle = try await session.openFile(path, [.write, .create, .truncate])
        do {
            try await pour(session, local, handle, path, progress)
            try await session.closeHandle(handle, path)
        } catch {
            session.release(handle)
            throw await explained(error, session, path)
        }
    }

    private func pour(_ session: SFTPSession, _ local: FileHandle, _ handle: [UInt8], _ path: [UInt8], _ progress: @Sendable (Int64) -> Void) async throws {
        try local.seek(toOffset: 0)
        var blocks: [Block] = []
        var offset: UInt64 = 0
        var ended = false
        var most = 8
        while true {
            try going()
            while !ended, blocks.count < most {
                guard let data = try autoreleasepool(invoking: { try local.read(upToCount: Self.blockSize) }), !data.isEmpty else {
                    ended = true
                    break
                }
                blocks.append(Block(offset: offset, count: data.count, reply: session.send(.write, capacity: data.count + 64 + handle.count) {
                    $0.writeSFTPString(handle)
                    $0.writeInteger(offset)
                    $0.writeSFTPString(data)
                }))
                offset += UInt64(data.count)
            }
            guard !blocks.isEmpty else { break }
            let head = blocks.removeFirst()
            guard case .status(let status) = try await head.reply.get() else { throw FileError(.other, "The server answered a write with something else.") }
            guard status.code == SFTPStatus.ok else { throw SFTPRefusal(status: status, what: SFTPSession.words(path)) }
            progress(Int64(head.offset) + Int64(head.count))
            most = min(Self.maxBlocks, most + 1)
        }
        if offset == 0 { progress(0) }
    }

    /// Removes a half file, on a new connection when the old one broke – for a few seconds at most, also for a cancelled call.
    private func removeAgain(_ session: SFTPSession, _ path: [UInt8]) async {
        if session.isAlive, (try? await session.remove(path)) != nil { return }
        if session.isAlive { return }
        lock.withLock { mending += 1 }
        defer { lock.withLock { mending -= 1 } }
        let done = Once<Void>()
        let late = Flag()
        try? await withCheckedThrowingContinuation { continuation in
            done.wait(continuation)
            Task {
                // too late: by now the name may be somebody else's
                if let new = try? await self.current(tidying: true), !late.isSet { try? await new.remove(path) }
                done.finish(.success(()))
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(self.grace.nanoseconds))
                late.set()
                done.finish(.success(()))
            }
        }
    }
}

// MARK: - helpers

/// Waits for a task that others may wait for too: a cancelled waiter leaves, the task goes on.
private func value<T: Sendable>(of task: Task<T, Error>) async throws -> T {
    let once = Once<T>()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            once.wait(continuation)
            Task { once.finish(await task.result) }
        }
    } onCancel: {
        once.finish(.failure(CancellationError()))
    }
}

private final class Once<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var result: Result<T, Error>?

    func wait(_ continuation: CheckedContinuation<T, Error>) {
        let known: Result<T, Error>? = lock.withLock {
            if result == nil { self.continuation = continuation }
            return result
        }
        if let known { continuation.resume(with: known) }
    }

    func finish(_ result: Result<T, Error>) {
        let waiting: CheckedContinuation<T, Error>? = lock.withLock {
            guard self.result == nil else { return nil }
            self.result = result
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(with: result)
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

/// The app's `FileHost` as the `SSHHost` of a connection. Remembers what connecting again needs – the passphrase and the host key accepted – and asks
/// nothing more once `beQuiet`: a server with another key then is asked about all the same, a refused password is not.
final class HostBridge: SSHHost, @unchecked Sendable {
    private let host: FileHost
    private let lock = NSLock()
    private var isQuiet = false
    private var accepted: String?
    private var _passphrase: String?
    private var questions = 0
    private var heard = NIODeadline.now()

    init(_ host: FileHost) {
        self.host = host
    }

    /// The passphrase given last, if one was asked for.
    var passphrase: String? { lock.withLock { _passphrase } }
    /// Since when nothing happened; zero while the person is asked.
    var quiet: TimeAmount { lock.withLock { questions > 0 ? .zero : NIODeadline.now() - heard } }
    func touch() { lock.withLock { heard = .now() } }
    func beQuiet() { lock.withLock { isQuiet = true } }

    private func asking<T>(_ question: () async -> T) async -> T {
        lock.withLock { questions += 1 }
        defer { lock.withLock { questions -= 1; heard = .now() } }
        return await question()
    }

    func credentials(_ request: CredentialRequest) async -> Credentials? {
        if lock.withLock({ isQuiet }) { return nil }
        return await asking { await host.credentials(request) }
    }

    func passphrase(failed: Bool) async -> String? {
        if lock.withLock({ isQuiet }) { return nil }
        let answer = await asking { await host.passphrase(failed: failed) }
        lock.withLock { _passphrase = answer }
        return answer
    }

    func trust(_ key: SSHHostKey) async -> TrustDecision {
        if lock.withLock({ accepted == key.publicKey }) {
            touch()
            return .trustOnce
        }
        let decision = await asking {
            await host.trust(FileHostKey(host: key.host, port: key.port, algorithm: key.algorithm, sha256: key.sha256, fingerprint: key.fingerprint))
        }
        if decision != .reject { lock.withLock { accepted = key.publicKey } }
        return decision
    }
}
