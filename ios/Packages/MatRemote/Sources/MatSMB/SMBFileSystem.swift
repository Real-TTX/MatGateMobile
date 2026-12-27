import Foundation
import MatFiles
import MatRemoteCore
import SMBClient

/// The files of a Windows computer, a NAS or a Samba (SMB 2.0.2 and 2.1, NTLMv2, signed where the server asks for it) on the package SMBClient –
/// Matgate's `Mat.Remote/Files/RemoteFiles.cs` is the reference of behaviour (docs/MATGATE.md › 19).
///
/// `FileTarget.rootPath` "" = "/" lists the shares, "share" or "share/folder" is the root itself; below a list of shares the first part of a path is the
/// share. The library is used at its lowest level (`Session`): its helpers open files so that nobody else may have them open, follow links when
/// they delete, and hold a transfer in pieces of 8 MB; it knows no time limits and no cancelling (`SMBConnection`), and what it reads it does not check
/// (`SMBDoor`, `SMBShareList`).
public final class SMBFileSystem: RemoteFileSystem, @unchecked Sendable {
    /// The share of the services, over which the server lists its shares.
    static let pipes = "IPC$"

    private let target: FileTarget
    private let limits: SMBServer.Limits
    private let lock = NSLock()
    private var host: FileHost?
    private var root: SMBRoot?
    private var server: SMBServer?
    /// By the name of the share in small letters: SMB takes "Data" and "data" for one.
    private var connections: [String: SMBConnection] = [:]
    private var closed = false
    /// Closed, and nothing is cleared away any more.
    private var isOver = false
    /// `holds`: itself, and what it still clears away when nobody waits for that any more.
    private struct Upload { var share: String?; var task: Task<Void, Error>; var holds = 1 }
    private var uploads: [UUID: Upload] = [:]
    /// How many files are changing places right now.
    private var replacing = 0
    /// The upload whose work this is: it still gets a connection while the file system is being closed.
    @TaskLocal private static var current: UUID?

    public convenience init(target: FileTarget) { self.init(target: target, limits: SMBServer.Limits()) }

    init(target: FileTarget, limits: SMBServer.Limits) {
        self.target = target
        self.limits = limits
    }

    /// Signed at most, never encrypted: that begins with SMB 3. (The password itself does not go over the line: NTLM.)
    public var capabilities: FileCapabilities {
        FileCapabilities(readOnly: false, unencrypted: true, rootIsFixed: lock.withLock { root }.map { $0.share == nil } ?? isRootOfShares)
    }

    private var isRootOfShares: Bool { (try? SMBRoot(target.rootPath, host: target.host))?.share == nil }

    public func close() {
        let (idle, running) = lock.withLock { () -> ([SMBConnection], [Upload]) in
            closed = true
            host = nil
            let used = Set(uploads.values.map { $0.share?.lowercased() ?? "" })
            let idle = connections.filter { !used.contains($0.key) }
            for share in idle.keys { connections[share] = nil }
            if uploads.isEmpty { isOver = true }
            return (Array(idle.values), Array(uploads.values))
        }
        for connection in idle { connection.close() }
        guard !running.isEmpty else { return }
        // An upload ends as a cancelled one does: it clears its half file away or ends the replacement it began, and the last one closes the rest.
        for upload in running { upload.task.cancel() }
        Task.detached {
            try? await Task.sleep(for: self.limits.closing)
            while !self.end() { try? await Task.sleep(for: .milliseconds(100)) }
        }
    }

    /// Closes what is still open; not (false) in the middle of a replacement.
    @discardableResult
    private func end() -> Bool {
        let open = lock.withLock { () -> [SMBConnection]? in
            guard replacing == 0 else { return nil }
            isOver = true
            defer { connections = [:] }
            return Array(connections.values)
        }
        guard let open else { return false }
        for connection in open { connection.close() }
        return true
    }

    /// An upload, or something it clears away, ended: the last one closes the connections of a closed file system.
    private func release(_ upload: UUID) {
        let isLast = lock.withLock { () -> Bool in
            uploads[upload]?.holds -= 1
            if uploads[upload]?.holds == 0 { uploads[upload] = nil }
            return closed && uploads.isEmpty
        }
        if isLast { end() }
    }

    // MARK: - connecting

    public func connect(host: FileHost) async throws {
        try await outside {
            let name = self.target.host.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { throw FileError(.network, "No server is named.") }
            guard (1...65535).contains(self.target.effectivePort) else { throw FileError(.network, "The port \(self.target.effectivePort) is not valid.") }
            let root = try SMBRoot(self.target.rootPath, host: name)
            try self.lock.withLock {
                guard !self.closed else { throw Self.ended }
                self.host = host
                self.root = root
            }
            do {
                try await self.signIn(host: host, name: name, share: root.share ?? Self.pipes)
                try await self.checkRoot(root)
            } catch {
                let open = self.lock.withLock { () -> [SMBConnection] in
                    defer { self.connections = [:]; self.server = nil }
                    return Array(self.connections.values)
                }
                for connection in open { connection.close() }
                throw error
            }
        }
    }

    /// "/" can be listed.
    private func checkRoot(_ root: SMBRoot) async throws {
        guard root.share != nil else {
            _ = try await shares()
            return
        }
        guard !root.folder.isEmpty else { return }
        let name = root.folder.joined(separator: "/")
        guard let found = try await look(SMBPlace(share: root.share, parts: root.folder, isRoot: true)) else {
            throw FileError(.notFound, "There is no folder \(name) in the share.")
        }
        guard found.isFolder else { throw FileError(.notFound, "\(name) is a file, not a folder.") }
    }

    /// The stored name and password first, then what the person types, three times.
    private func signIn(host: FileHost, name: String, share: String) async throws {
        var given = Credentials(userName: target.userName, password: target.password, domain: target.domain)
        var asked = 0
        var refused: SMBRefused?
        while true {
            let login = SMBLogin(userName: given.userName, password: given.password, domain: given.domain)
            let isMissing = asked == 0 && (given.userName.trimmingCharacters(in: .whitespaces).isEmpty || (given.password.isEmpty && !login.isGuest))
            if refused != nil || isMissing {
                guard asked < 3 else { throw refused?.error ?? FileError(.signIn, "The server does not accept the user name or the password.") }
                asked += 1
                let request = CredentialRequest(need: target.domain.isEmpty ? [.username, .password] : [.username, .password, .domain],
                                                userName: given.userName, domain: given.domain, failed: refused != nil)
                guard let answer = await host.credentials(request) else { throw FileError(.cancelled, "Nobody signed in.") }
                try Task.checkCancellation()
                // a domain that was not asked for stays the one of the connection
                given = Credentials(userName: answer.userName, password: answer.password, domain: answer.domain.isEmpty ? target.domain : answer.domain)
                refused = nil
                continue
            }
            let server = SMBServer(host: name, port: target.effectivePort, login: login, limits: limits)
            let connection = SMBConnection(server: server, share: share)
            do {
                try lock.withLock {
                    guard !closed else { throw Self.ended }
                    self.server = server
                    connections = [share.lowercased(): connection]
                }
                try await connection.open()
                return
            } catch let error as SMBRefused where error.asks {
                connection.close()
                refused = error
            } catch {
                connection.close()
                throw error
            }
        }
    }

    private static let ended = FileError(.cancelled, "The connection was closed.")

    // MARK: - looking

    public func list(_ path: String) async throws -> [RemoteFile] {
        try await outside {
            let folder = try FilePath.normalized(path)
            let place = try self.place(folder)
            guard place.share != nil else {
                return try await self.shares().map { RemoteFile(name: $0.name, path: FilePath.join("/", $0.name), isFolder: true, isHidden: $0.isHidden) }
            }
            return try await self.entries(place).map { entry in
                RemoteFile(name: entry.name, path: FilePath.join(folder, entry.name), isFolder: entry.isFolder, isLink: entry.isLink,
                           size: entry.isFolder ? nil : entry.size, modified: entry.modified, isHidden: entry.isHidden || entry.name.hasPrefix("."))
            }
        }
    }

    /// What a folder of a share has, or what `look` found.
    private struct Entry: Sendable {
        var name: String
        var isFolder: Bool
        var isLink: Bool
        var isHidden: Bool
        var isWriteProtected: Bool
        var size: Int64
        var modified: Date?
        var rawModified: UInt64

        init(name: String, attributes: UInt32, size: UInt64, written: UInt64) {
            self.name = name
            isFolder = attributes & 0x10 != 0
            // A reparse point: a symbolic link, a junction or a mounted drive. A file with content is none of these – Windows' deduplication and OneDrive
            // mark their files the same way.
            isLink = attributes & 0x400 != 0 && (attributes & 0x10 != 0 || size == 0)
            isHidden = attributes & 0x6 != 0 // hidden, system
            isWriteProtected = attributes & 0x1 != 0 && attributes & 0x10 == 0 // on a folder it means something else
            self.size = Int64(clamping: size)
            // FILETIME: steps of 100 ns since 1601
            modified = written == 0 ? nil : Date(timeIntervalSince1970: Double(written) / 10_000_000 - 11_644_473_600)
            rawModified = written
        }
    }

    private func entries(_ place: SMBPlace) async throws -> [Entry] {
        try await retrying(place) { connection in
            try await connection.perform(within: self.limits.list) { link in
                do {
                    return try await link.session.queryDirectory(path: place.path, pattern: "*")
                        .filter { $0.fileName != "." && $0.fileName != ".." && !$0.fileName.isEmpty }
                        .map { Entry(name: $0.fileName, attributes: $0.fileAttributes.rawValue, size: $0.endOfFile, written: $0.lastWriteTime) }
                } catch let error as ErrorResponse where error.header.status == SMBStatus.noSuchFile {
                    return [] // the root of a drive with nothing in it, where not even "." is
                }
            }
        }
    }

    private func shares() async throws -> [SMBShareList.Share] {
        guard let server = lock.withLock({ server }) else { throw Self.notConnected }
        return try await retrying(Self.pipes) { connection in
            try await connection.perform { link in
                let session = link.session
                let pipe = try await session.create(desiredAccess: [.readData, .writeData, .appendData, .readAttributes], fileAttributes: [.normal],
                                                    shareAccess: [.read, .write], createDisposition: .open, createOptions: [.nonDirectoryFile],
                                                    name: "srvsvc").fileId
                do {
                    let found = try await SMBShareList.ask(server: server.host, write: { try await session.write(data: $0, fileId: pipe, offset: 0) },
                                                           read: { try await session.read(fileId: pipe, offset: 0, length: 65536).buffer })
                    _ = try? await session.close(fileId: pipe)
                    return found.filter(\.isDisk)
                } catch {
                    if !(SMBStatus.read(error) is SMBLost) { _ = try? await session.close(fileId: pipe) }
                    throw error
                }
            }
        }
    }

    /// What is there, the link itself where it is one; nil: nothing.
    private func look(_ place: SMBPlace) async throws -> Entry? {
        try await retrying(place) { connection in
            try await connection.perform { link in
                do {
                    let found = try await link.session.create(desiredAccess: [.readAttributes], fileAttributes: [], shareAccess: Self.everyone,
                                                              createDisposition: .open, createOptions: [.openReparsePoint], name: place.path)
                    _ = try await link.session.close(fileId: found.fileId)
                    return Entry(name: place.name, attributes: found.fileAttributes.rawValue, size: found.endOfFile, written: found.lastWriteTime)
                } catch let error as ErrorResponse where error.header.status == SMBStatus.nameNotFound || error.header.status == SMBStatus.noSuchFile {
                    return nil
                }
            }
        }
    }

    /// Others may read, write and delete what is open here (an Explorer that shows a folder has it open).
    private static let everyone: Create.ShareAccess = [.read, .write, .delete]

    // MARK: - transfers

    /// A file open for a transfer, on the connection it was opened with.
    private final class OpenFile: @unchecked Sendable {
        let connection: SMBConnection
        let link: SMBConnection.Link
        let id: Data
        let entry: Entry
        private let lock = NSLock()
        private var isDone = false

        init(connection: SMBConnection, link: SMBConnection.Link, id: Data, entry: Entry) {
            self.connection = connection; self.link = link; self.id = id; self.entry = entry
            connection.count(1, on: link)
        }

        /// No longer needed (closed, or its connection is gone): true the first time.
        @discardableResult
        func finish() -> Bool {
            let isFirst = lock.withLock { () -> Bool in
                defer { isDone = true }
                return !isDone
            }
            if isFirst { connection.count(-1, on: link) }
            return isFirst
        }

        // opened for a call that was cancelled and no longer waited
        deinit {
            guard finish() else { return }
            let connection = connection, link = link, id = id
            Task.detached { _ = try? await connection.perform(on: link) { try await $0.session.close(fileId: id) } }
        }
    }

    /// How much goes at once: little at first, more while the line is fast – up to 1 MB, and never so much that a cancel or another request waits long. (The
    /// library would take what the server allows, 8 MB, for which it may not even have the credits yet.)
    struct Pace {
        private(set) var size = 128 << 10

        mutating func took(_ time: Duration) {
            if time < .milliseconds(150) { size = min(size * 2, 1 << 20) } else if time > .seconds(1) { size = max(size / 2, 64 << 10) }
        }
    }

    public func download(_ path: String, to url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        try await outside {
            let place = try self.place(path)
            guard !place.isRoot, !place.parts.isEmpty else { throw FileError(.other, "This is a folder, not a file.", reason: .isFolder) }
            var file = try await self.openForReading(place)
            // beside its place until it is whole: a file that is there stays until then
            let part = url.deletingLastPathComponent().appendingPathComponent(SMBName.temporary("part"))
            do {
                try Data().write(to: part)
                let copy = try FileHandle(forWritingTo: part)
                defer { try? copy.close() }
                var pace = Pace()
                var offset: UInt64 = 0
                let size = UInt64(file.entry.size)
                var reopened = false
                while offset < size {
                    let from = offset, length = UInt32(min(UInt64(pace.size), size - offset)), open = file
                    let start = ContinuousClock.now
                    let piece: Data
                    do {
                        piece = try await open.connection.perform(on: open.link, transfers: 1) {
                            try await $0.session.read(fileId: open.id, offset: from, length: length).buffer
                        }
                    } catch let error as SMBLost {
                        // once more over a new connection, where it stopped, when it is still the same file
                        guard !reopened else { throw error }
                        reopened = true
                        file.finish()
                        file = try await self.openForReading(place)
                        guard file.entry.size == open.entry.size, file.entry.rawModified == open.entry.rawModified else { throw Self.changed }
                        continue
                    }
                    guard !piece.isEmpty else { throw Self.changed }
                    if self.lock.withLock({ self.closed }) { throw Self.ended }
                    try copy.write(contentsOf: piece)
                    offset += UInt64(piece.count)
                    reopened = false
                    progress(Int64(offset))
                    pace.took(start.duration(to: .now))
                    try Task.checkCancellation()
                }
                await self.close(file)
                try copy.close()
                if size == 0 { progress(0) }
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                try FileManager.default.moveItem(at: part, to: url)
            } catch {
                await self.close(file)
                try? FileManager.default.removeItem(at: part)
                throw error
            }
        }
    }

    private static let changed = FileError(.other, "The file was changed on the server while it was read.", reason: .changedWhileReading)

    private func openForReading(_ place: SMBPlace) async throws -> OpenFile {
        try await retrying(place) { connection in
            try await connection.perform { link in
                let found = try await link.session.create(desiredAccess: [.readData, .readAttributes], fileAttributes: [], shareAccess: Self.everyone,
                                                          createDisposition: .open, createOptions: [.nonDirectoryFile, .sequentialOnly], name: place.path)
                return OpenFile(connection: connection, link: link, id: found.fileId,
                                entry: Entry(name: place.name, attributes: found.fileAttributes.rawValue, size: found.endOfFile, written: found.lastWriteTime))
            }
        }
    }

    /// Closes a file whatever became of the task, waiting only a moment: the server closes it with the connection at the latest.
    private func close(_ file: OpenFile) async {
        guard file.finish() else { return }
        await tidy { _ = try? await file.connection.perform(on: file.link) { try await $0.session.close(fileId: file.id) } }
    }

    /// Work after a transfer that goes on when its task was cancelled; waited for three seconds at most.
    private func tidy(_ work: @escaping @Sendable () async -> Void) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = Once()
            let upload = Self.current
            if let upload { lock.withLock { uploads[upload]?.holds += 1 } }
            Task.detached {
                await Self.$current.withValue(upload) { await work() }
                if let upload { self.release(upload) }
                once.run { continuation.resume() }
            }
            Task.detached {
                try? await Task.sleep(for: .seconds(3))
                once.run { continuation.resume() }
            }
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var isDone = false
        func run(_ block: () -> Void) {
            let isFirst = lock.withLock { () -> Bool in
                defer { isDone = true }
                return !isDone
            }
            if isFirst { block() }
        }
    }

    public func upload(_ url: URL, to path: String, overwrite: Bool, progress: @escaping @Sendable (Int64) -> Void) async throws {
        try await outside {
            let exact = try self.place(path)
            try self.checkChangeable(exact)
            // a task of its own, which `close` cancels as the caller may
            let id = UUID()
            let task = try self.lock.withLock { () -> Task<Void, Error> in
                guard !self.closed else { throw Self.ended }
                let task = Task { try await Self.$current.withValue(id) { try await self.upload(url, to: exact, overwrite: overwrite, progress: progress) } }
                self.uploads[id] = Upload(share: exact.share, task: task)
                return task
            }
            defer { self.release(id) }
            try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        }
    }

    private func upload(_ url: URL, to exact: SMBPlace, overwrite: Bool, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let source = try FileHandle(forReadingFrom: url)
        defer { try? source.close() }
        let (place, there) = try await find(exact)
        // Under a name of its own first, beside the place: nobody takes half a file for a whole one, an old one stays until the new one is whole, and what
        // is cleared away after a failure is certainly ours.
        let new = place.sibling(SMBName.temporary("part"))
        guard let there else {
            try SMBName.checkNew(place.name)
            guard canRename(to: place) else { return try await write(source, to: place, isOurs: false, progress: progress) }
            try await write(source, to: new, isOurs: true, progress: progress)
            try await Task {
                do {
                    try await rename(new, to: place)
                } catch {
                    await tidy { try? await self.remove(new) }
                    throw error
                }
            }.value
            return
        }
        guard overwrite, !there.isFolder else { throw FileError(.exists, "\(place.name) is there already.", reason: overwrite ? .isFolder : nil) }
        guard !there.isWriteProtected else { throw FileError(.denied, "\(place.name) is write-protected.") }
        guard !there.isLink else { throw FileError(.unsupported, "\(place.name) is a link; it is not replaced.", reason: .link) }
        try checkMovable(to: place)
        try await write(source, to: new, isOurs: true, progress: progress)
        try await replace(place, by: new)
    }

    /// Writes a new file; whatever goes wrong, half a file does not stay. `isOurs`: the name is one that nobody else uses.
    private func write(_ source: FileHandle, to place: SMBPlace, isOurs: Bool, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let file: OpenFile
        do {
            file = try await create(place)
        } catch {
            // made perhaps, only the answer was not waited for
            if isOurs, error is CancellationError || (error as? FileError)?.kind == .network || error is SMBLost {
                await tidy { try? await self.remove(place) }
            } else if isOurs, (error as? FileError)?.kind == .exists {
                // nobody else has this name: made with a first try, whose answer got lost
                await tidy { try? await self.remove(place) }
                throw FileError(.network, "The connection to the server broke off.")
            }
            throw error
        }

        do {
            var pace = Pace()
            var offset: UInt64 = 0
            try Task.checkCancellation()
            while true {
                let most = file.link.session.maxWriteSize
                guard let piece = try source.read(upToCount: min(pace.size, Int(max(most, 4096)))), !piece.isEmpty else { break }
                let start = ContinuousClock.now
                var sent = 0
                while sent < piece.count {
                    let from = offset, rest = sent == 0 ? piece : Data(piece.dropFirst(sent))
                    let count = try await file.connection.perform(on: file.link, transfers: 1) {
                        Int(try await $0.session.write(data: rest, fileId: file.id, offset: from).count)
                    }
                    guard count > 0, count <= rest.count else { throw FileError(.other, "The server did not write the file.") }
                    sent += count
                    offset += UInt64(count)
                    progress(Int64(offset))
                    try Task.checkCancellation()
                }
                pace.took(start.duration(to: .now))
            }
            // What the server could not store it may say only now, so this is waited for.
            let total = offset
            let size = try await file.connection.perform(on: file.link, transfers: 1) { try await $0.session.close(fileId: file.id).endOfFile }
            file.finish()
            guard size == 0 || size == total else { throw FileError(.other, "The server has \(size) bytes of the file instead of \(total).", reason: .incomplete) }
            if total == 0 { progress(0) }
        } catch {
            if error is SMBLost { file.finish() }
            await close(file)
            await tidy { try? await self.remove(place) }
            throw error
        }
    }

    private func create(_ place: SMBPlace) async throws -> OpenFile {
        try await retrying(place) { connection in
            try await connection.perform { link in
                let made = try await link.session.create(desiredAccess: [.writeData, .appendData, .readAttributes, .writeAttributes], fileAttributes: [.normal],
                                                         shareAccess: Self.everyone, createDisposition: .create, createOptions: [.nonDirectoryFile],
                                                         name: place.path)
                return OpenFile(connection: connection, link: link, id: made.fileId, entry: Entry(name: place.name, attributes: 0, size: 0, written: 0))
            }
        }
    }

    /// Puts `new` in the place of a file: SMBClient renames over nothing, so the old one steps aside first and goes last. At every moment one of the two is
    /// whole; neither a cancel nor `close` comes between. The new one is removed only when the old one is known to be in its place; else both stay, and the
    /// error names them.
    private func replace(_ place: SMBPlace, by new: SMBPlace) async throws {
        lock.withLock { replacing += 1 }
        defer { lock.withLock { replacing -= 1 } }
        try await Task {
            let old = place.sibling(SMBName.temporary("old"))
            func notReplaced(_ old: SMBPlace) -> FileError {
                FileError(.other, "The file could not be replaced. The old one is now called \(old.name), the new one \(new.name).",
                          reason: .notReplaced(old: old.name, new: new.name))
            }
            var stepped = true
            switch await self.renamed(place, to: old) {
            case .done: break
            case .refused(let error) where (error as? FileError)?.kind == .notFound:
                // somebody else took the old one away: nothing is in the way any more
                stepped = false
            case .refused(let error):
                await self.tidy { try? await self.remove(new) }
                throw error
            case .unknown(_, let isStillThere):
                throw notReplaced(isStillThere == true ? place : old)
            }
            switch await self.renamed(new, to: place) {
            case .done: break
            case .refused(let error), .unknown(let error, _):
                if stepped, !(await self.renamed(old, to: place)).isDone {
                    // the new one may have got there after all
                    guard await self.hasTaken(new, place) else { throw notReplaced(old) }
                    break
                }
                await self.tidy { try? await self.remove(new) }
                throw error
            }
            // It is replaced; what remains is only space.
            if stepped { try? await self.remove(old) }
        }.value
    }

    /// Whether a file of ours, whose name nobody else knows, is in its place by now.
    private func hasTaken(_ ours: SMBPlace, _ place: SMBPlace) async -> Bool {
        do {
            let isGone = try await look(ours) == nil
            return try await look(place) != nil && isGone
        } catch {
            return false
        }
    }

    // MARK: - changing

    public func createFolder(_ path: String) async throws {
        try await outside {
            let exact = try self.place(path)
            try self.checkChangeable(exact)
            let (place, there) = try await self.find(exact)
            guard there == nil else { throw FileError(.exists, "\(place.name) is there already.") }
            try SMBName.checkNew(place.name)
            var tries = 0
            do {
                try await self.retrying(place) { connection in
                    tries += 1
                    try await connection.perform { link in
                        let made = try await link.session.create(desiredAccess: [.readAttributes], fileAttributes: [.directory],
                                                                 shareAccess: Self.everyone, createDisposition: .create,
                                                                 createOptions: [.directoryFile], name: place.path)
                        _ = try? await link.session.close(fileId: made.fileId)
                    }
                }
            } catch let error as FileError where error.kind == .exists && tries > 1 {
                // made with the first try, whose answer got lost: a moment ago there was nothing
            }
        }
    }

    public func delete(_ file: RemoteFile) async throws {
        try await outside {
            let place = try self.place(file.path)
            try self.checkChangeable(place)
            // what it is now, not what it was when the folder was listed
            guard let there = try await self.look(place) else { throw FileError(.notFound, "\(place.name) is not there.") }
            try await self.delete(place, there)
        }
    }

    private func delete(_ place: SMBPlace, _ entry: Entry) async throws {
        try Task.checkCancellation()
        if entry.isFolder, !entry.isLink {
            let children = try await entries(place)
            // A name with a backslash or a colon would be a path to another file: seen before the first one goes.
            for child in children { try SMBName.checkEntry(child.name) }
            for child in children {
                do {
                    try await delete(place.child(child.name), child)
                } catch let error as FileError where error.kind == .notFound {
                    // somebody else was faster
                }
            }
        }
        try await remove(place)
        // A folder somebody put something into meanwhile stays, and not every server says so.
        if entry.isFolder, !entry.isLink, try await isStillThere(place) { throw FileError(.other, "The folder \(place.name) is not empty.", reason: .folderNotEmpty) }
    }

    /// Deletes one file, one empty folder or a link itself (`openReparsePoint`): the library's own way opens what the link leads to.
    private func remove(_ place: SMBPlace) async throws {
        var tries = 0
        do {
            try await retrying(place) { connection in
                tries += 1
                try await connection.perform { link in
                    let found = try await link.session.create(desiredAccess: [.delete, .readAttributes], fileAttributes: [], shareAccess: Self.everyone,
                                                              createDisposition: .open, createOptions: [.openReparsePoint, .deleteOnClose], name: place.path)
                    try await link.session.close(fileId: found.fileId)
                }
            }
        } catch let error as FileError where error.kind == .notFound && tries > 1 {
            // gone with the first try, whose answer got lost
        }
    }

    private func isStillThere(_ place: SMBPlace) async throws -> Bool {
        do {
            return try await look(place) != nil
        } catch let error as FileError where error.kind == .notFound {
            return false // going, as soon as the last program closes it
        }
    }

    public func move(_ path: String, to newPath: String) async throws {
        try await outside {
            let from = try self.place(path), exact = try self.place(newPath)
            try self.checkChangeable(from)
            try self.checkChangeable(exact)
            guard from.share?.lowercased() == exact.share?.lowercased() else {
                throw FileError(.unsupported, "Nothing is moved from one share to another.", reason: .betweenShares)
            }
            guard !from.isIdentical(exact) else { return }
            let to = exact.composed
            try SMBName.checkNew(to.name)
            guard !(to.path + "\\").lowercased().hasPrefix((from.path + "\\").lowercased()) || to.parts.count == from.parts.count else {
                throw FileError(.invalidName, "A folder cannot be moved into itself.", reason: .intoItself)
            }
            guard let there = try await self.look(from) else { throw FileError(.notFound, "\(from.name) is not there.") }
            // Opened to be renamed, a junction would be followed by the server: the folder it leads to would be renamed.
            guard !there.isLink else { throw FileError(.unsupported, "\(from.name) is a link; it is not renamed or moved.", reason: .link) }
            try self.checkMovable(to: to)
            try await self.rename(from, to: to)
        }
    }

    private enum Renamed {
        case done
        /// The server said no, or was never asked: everything is as it was.
        case refused(Error)
        /// The answer got lost, and a new connection did not settle it. `isStillThere`: whether the old name was seen last; nil: nobody could look.
        case unknown(Error, isStillThere: Bool?)

        var isDone: Bool { if case .done = self { return true } else { return false } }
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }

    private func rename(_ from: SMBPlace, to: SMBPlace) async throws {
        switch await renamed(from, to: to) {
        case .done: return
        case .refused(let error), .unknown(let error, _): throw error
        }
    }

    /// Never repeated blindly: when an answer got lost, the names say whether it was done; when it was not, it goes once more.
    private func renamed(_ from: SMBPlace, to: SMBPlace) async -> Renamed {
        var lost = false, reopened = false
        while true {
            let asked = Flag()
            do {
                try await connection(from.share ?? "").perform {
                    asked.set()
                    try await $0.session.move(from: from.path, to: to.path)
                }
                return .done
            } catch {
                if Task.isCancelled { return .unknown(error, isStillThere: nil) }
                // (.cancelled: the connection was closed under it)
                let isSilent = error is SMBLost || [.network, .cancelled].contains((error as? FileError)?.kind)
                if !lost {
                    guard isSilent else { return .refused(error) }
                    if !asked.isSet {
                        // the old connection was dead before, or there is no new one
                        guard error is SMBLost, !reopened else { return .refused(error) }
                        reopened = true
                        continue
                    }
                }
                guard let isOld = try? await look(from) != nil, let isNew = try? await look(to) != nil else {
                    return .unknown(error, isStillThere: nil)
                }
                if !isOld, isNew { return .done }
                guard isOld, !lost else { return .unknown(error, isStillThere: isOld) }
                lost = true
            }
        }
    }

    /// The library writes the whole new path in composed form, also the folders: one that the server has in the other form ("u" and two dots) it would miss.
    private func canRename(to place: SMBPlace) -> Bool {
        let folder = place.parts.dropLast().joined(separator: "\\")
        return folder.utf16.elementsEqual(folder.precomposedStringWithCanonicalMapping.utf16)
    }

    private func checkMovable(to place: SMBPlace) throws {
        guard canRename(to: place) else {
            throw FileError(.unsupported, "The name of the folder is written in a way (decomposed umlauts) in which nothing can be renamed there.")
        }
    }

    private func checkChangeable(_ place: SMBPlace) throws {
        guard !place.isRoot else { throw FileError(.readOnly, "The shares themselves cannot be changed here.") }
    }

    /// The path as given when something is there, else with its name as a new one is written.
    private func find(_ place: SMBPlace) async throws -> (SMBPlace, Entry?) {
        if let there = try await look(place) { return (place, there) }
        let composed = place.composed
        return (composed, composed.isIdentical(place) ? nil : try await look(composed))
    }

    // MARK: - the connections

    private static let notConnected = FileError(.network, "Not connected.")

    private func place(_ path: String) throws -> SMBPlace {
        guard let root = lock.withLock({ root }) else { throw Self.notConnected }
        return try root.place(path)
    }

    private func connection(_ share: String) throws -> SMBConnection {
        try lock.withLock {
            guard Self.current != nil ? !isOver : !closed else { throw Self.ended }
            guard let server else { throw Self.notConnected }
            if let known = connections[share.lowercased()] { return known }
            let made = SMBConnection(server: server, share: share)
            connections[share.lowercased()] = made
            return made
        }
    }

    private func retrying<T>(_ place: SMBPlace, _ work: (SMBConnection) async throws -> T) async throws -> T {
        guard let share = place.share else { throw FileError(.readOnly, "This is the list of the shares.") }
        return try await retrying(share, work)
    }

    /// Once more over a new connection when the old one turns out to be dead.
    private func retrying<T>(_ share: String, _ work: (SMBConnection) async throws -> T) async throws -> T {
        let connection = try connection(share)
        do {
            return try await work(connection)
        } catch is SMBLost {
            try Task.checkCancellation()
            return try await work(connection)
        }
    }

    /// Runs a call of the contract: nothing but `FileError` and `CancellationError` leaves it.
    private func outside<T>(_ work: () async throws -> T) async throws -> T {
        do {
            try Task.checkCancellation()
            return try await work()
        } catch {
            let problem = SMBStatus.outside(error)
            // where the person's files are now is said whatever else happened
            if let problem = problem as? FileError, case .notReplaced? = problem.reason { throw problem }
            if !(problem is CancellationError && Task.isCancelled), lock.withLock({ closed }) { throw Self.ended }
            // cancelled while its connection broke off, or by the end of it
            if Task.isCancelled, (problem as? FileError)?.kind == .network { throw CancellationError() }
            throw problem
        }
    }
}
