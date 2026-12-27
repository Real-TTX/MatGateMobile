import Foundation
import MatRemoteCore
import Network
import Security

/// The files of an FTP server (RFC 959, 2428, 3659, 4217; docs/MATGATE.md › 19): one control connection, one operation at a time in the order they
/// came, a passive data connection for each listing and file.
///
/// - **TLS** (AUTH TLS) when the server offers it or demands it, unless `FileTarget.ftpPlain`; once offered there is no way back to plaintext, and
///   the data goes through TLS too or not at all. Secure Transport, TLS 1.2: `FTPTLS.swift` says why.
/// - **Names** are UTF-8; one the server lists in Latin-1 goes back to it in Latin-1 (`latin1`).
/// - A **cancelled** transfer closes both connections – the one sure way to end it (ABOR is answered differently by every server) –, the next
///   operation opens a new one. Half an uploaded file is deleted after that, before anything else runs.
public final class FTPFileSystem: RemoteFileSystem, @unchecked Sendable {
    /// Seconds: tests shorten them.
    struct Timing {
        /// Opening a connection.
        var connect = 10.0
        /// An answer of the server, or the next bytes of a file.
        var answer = 60.0
        /// The answer after a transfer (the server may still be writing an upload).
        var finish = 180.0
    }

    private let target: FileTarget
    private let timing: Timing
    private let turn = FTPTurn()
    /// Every connection of this file system shares its TLS session.
    private let sessionID = Array(UUID().uuidString.utf8)

    // Under the lock: read and written from any thread.
    private let lock = NSLock()
    private var isClosed = false
    private var host: FileHost?
    private var tasks: [UUID: () -> Void] = [:]
    private var found = FileCapabilities()

    // Only touched in the turn.
    private var control: FTPControl?
    private var features = FTPFeatures(nil)
    private var signedIn: Credentials?
    /// TLS was offered, demanded or used once: never without it again.
    private var needsTLS = false
    /// SHA-256 of the certificates accepted on this connection.
    private var accepted: Set<String> = []
    /// The folder on the server that is "/"; without a slash at the end, "" for the server's root.
    private var root = ""
    /// The paths whose last name the server gave in Latin-1.
    private var latin1: Set<String> = []
    /// The path of an upload the server has begun and not confirmed.
    private var half: String?

    public convenience init(target: FileTarget) { self.init(target: target, timing: Timing()) }

    init(target: FileTarget, timing: Timing) {
        self.target = target
        self.timing = timing
        found.unencrypted = true
    }

    deinit { control?.close() }

    public var capabilities: FileCapabilities { lock.withLock { found } }

    public func close() {
        let running = lock.withLock { () -> [() -> Void] in
            isClosed = true
            host = nil
            defer { tasks = [:] }
            return Array(tasks.values)
        }
        for cancel in running { cancel() }
        // Once nothing runs any more (at once when nothing did): the connection itself.
        Task {
            guard (try? await self.turn.take()) != nil else { return }
            self.control?.close()
            self.control = nil
            self.turn.give()
        }
    }

    // MARK: - The operations

    public func connect(host: FileHost) async throws {
        lock.withLock { if !isClosed { self.host = host } }
        try await perform {
            try await self.turn.take()
            defer { self.turn.give() }
            self.control?.close()
            self.control = nil
            let control = try await self.open(host: host)
            do {
                // the root is there, and data connections work
                _ = try await self.entries(control, self.root)
            } catch {
                control.close()
                throw error
            }
            self.control = control
        }
    }

    public func list(_ path: String) async throws -> [RemoteFile] {
        let folder = try FilePath.normalized(path)
        return try await operation { control in
            let remote = self.remote(folder)
            var entries = try await self.entries(control, remote)
            // What a link leads to: a folder can be entered. One question each, so not for a folder with thousands of them.
            for index in entries.indices.filter({ entries[$0].isLink && !entries[$0].isFolder }).prefix(200) {
                entries[index].isFolder = try await control.command("CWD", self.bytes(remote + "/" + entries[index].name)).isDone
            }
            return entries.map {
                RemoteFile(name: $0.name, path: FilePath.join(folder, $0.name), isFolder: $0.isFolder, isLink: $0.isLink,
                           size: $0.isFolder || $0.isLink ? nil : $0.size, modified: $0.modified)
            }
        }
    }

    public func download(_ path: String, to url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let path = try FilePath.normalized(path)
        try await operation { control in
            let remote = self.remote(path)
            var file: FileHandle?
            var finished = false
            defer {
                try? file?.close()
                if file != nil && !finished { try? FileManager.default.removeItem(at: url) }
            }
            var count: Int64 = 0
            do {
                try await self.receive(control, "RETR", self.bytes(remote), begin: {
                    // Only now: a file the server refuses leaves what is at `url`.
                    guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                        throw FileError(.other, "The file could not be created on this device.", reason: .localFile)
                    }
                    file = try Self.local { try FileHandle(forWritingTo: url) }
                }, sink: { bytes in
                    try Self.local { try file?.write(contentsOf: bytes) }
                    count += Int64(bytes.count)
                    progress(count)
                })
            } catch let error as FTPRefused {
                throw try await self.explained(error, control, there: remote)
            }
            finished = true
        }
    }

    public func upload(_ url: URL, to path: String, overwrite: Bool, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let path = try FilePath.normalized(path)
        guard path != "/" else { throw FileError(.invalidName, "A file needs a name.") }
        try await operation { control in
            let remote = self.remote(path)
            if self.half != nil { try await self.removeHalf(control) } // of this upload's first try
            let file: FileHandle
            file = try Self.local { try FileHandle(forReadingFrom: url) }
            defer { try? file.close() }
            // Looked for also with `overwrite`: only a file that surely was not there may be deleted after a failure.
            var isNew = false
            do {
                let before = try await self.look(control, remote)
                if before.entry != nil, !overwrite { throw FileError(.exists, "\(path) is there already.") }
                isNew = before.entry == nil && before.isSure
            } catch where overwrite && control.isUsable && (error is FTPRefused || error is FileError) {
                // the server does not say: replaced as asked, never deleted
            }
            var count: Int64 = 0
            do {
                try await self.send(control, "STOR", self.bytes(remote), begin: { if isNew { self.half = remote } }, source: {
                    // The bytes before went to the system: only now they count.
                    if count > 0 { progress(count) }
                    guard let bytes = try Self.local({ try file.read(upToCount: 65536) }), !bytes.isEmpty else { return nil }
                    count += Int64(bytes.count)
                    return [UInt8](bytes)
                })
            } catch let error as FTPRefused {
                throw try await self.explained(error, control, there: self.parent(remote))
            }
            self.half = nil
        }
    }

    public func createFolder(_ path: String) async throws {
        let path = try FilePath.normalized(path)
        try await operation { control in
            let remote = self.remote(path)
            if try await self.find(control, remote) != nil { throw FileError(.exists, "\(path) is there already.") }
            do {
                try await control.done("MKD", self.bytes(remote))
            } catch let error as FTPRefused {
                throw try await self.explained(error, control, there: self.parent(remote))
            }
        }
    }

    public func delete(_ file: RemoteFile) async throws {
        let path = try FilePath.normalized(file.path)
        guard path != "/" else { throw FileError(.invalidName, "The root cannot be deleted.") }
        try await operation { control in
            let remote = self.remote(path)
            do {
                if file.isFolder && !file.isLink {
                    // Windows does not delete the folder somebody is in.
                    try await self.enter(control, self.root)
                    try await self.deleteFolder(control, remote, depth: 0)
                } else {
                    try await control.done("DELE", self.bytes(remote))
                }
            } catch let error as FTPRefused {
                throw try await self.explained(error, control, there: remote)
            }
        }
    }

    public func move(_ path: String, to newPath: String) async throws {
        let from = try FilePath.normalized(path), to = try FilePath.normalized(newPath)
        guard from != "/", to != "/" else { throw FileError(.invalidName, "The root cannot be renamed.") }
        guard from == to || !FilePath.contains(from, to) else { throw FileError(.invalidName, "A folder cannot be moved into itself.", reason: .intoItself) }
        try await operation { control in
            let old = self.remote(from), new = self.remote(to)
            // "a" to "A": a server that does not tell them apart would say that "A" is there – so its listing is asked, which has the name as it is.
            let onlyCase = old.lowercased() == new.lowercased() && old != new
            if try await self.find(control, new, byName: onlyCase) != nil { throw FileError(.exists, "\(to) is there already.") }
            do {
                // Windows does not rename the folder somebody is in.
                try await self.enter(control, self.root)
                let reply = try await control.command("RNFR", self.bytes(old))
                guard reply.code / 100 == 3 else { throw FTPRefused(command: "RNFR", reply: reply) }
            } catch let error as FTPRefused {
                throw try await self.explained(error, control, there: old)
            }
            do {
                try await control.done("RNTO", self.bytes(new))
            } catch let error as FTPRefused {
                throw try await self.explained(error, control, there: self.parent(new))
            }
        }
    }

    // MARK: - Taking turns, reconnecting, errors

    /// Runs an operation as a task `close()` can end, and turns every error into the contract's.
    private func perform<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) async throws -> T {
        let id = UUID()
        let task = Task { try await body() }
        let open = lock.withLock { () -> Bool in
            if !isClosed { tasks[id] = { task.cancel() } }
            return !isClosed
        }
        if !open { task.cancel() }
        defer { lock.withLock { tasks[id] = nil } }
        do {
            return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        } catch {
            if Task.isCancelled { throw CancellationError() }
            if lock.withLock({ isClosed }) { throw FileError(.cancelled, "The connection was closed.") }
            throw Self.fileError(error)
        }
    }

    /// Work on the file of this device: its errors are not the server's.
    private static func local<T>(_ work: () throws -> T) throws -> T {
        do { return try work() } catch { throw FileError(.other, "The file on this device: \(error.localizedDescription)", reason: .localFile) }
    }

    static func fileError(_ error: Error) -> FileError {
        switch error {
        case let error as FileError: return error
        case let error as FTPRefused:
            if error.reply.wantsSession {
                return FileError(.unsupported, "The server wants the TLS session resumed on data connections and did not accept it. \(error.message)", reason: .tlsFailed)
            }
            return FileError(error.reply.problem ?? .denied, error.message)
        case let error as FTPDropped: return FileError(.network, error.message)
        case let error as FTPTLSError:
            return error.isNegotiation ? FileError(.unsupported, "The server and MatGate have no TLS in common (FTP here speaks TLS 1.2). \(error.message)", reason: .tlsFailed)
                : FileError(.network, error.message)
        case is StreamClosed: return FileError(.network, "The server closed the connection.")
        case is CancellationError: return FileError(.cancelled, "Cancelled.")
        case let error as ScreenError:
            switch error.kind {
            case .network: return FileError(.network, error.message)
            case .certificate: return FileError(.certificate, error.message)
            case .cancelled: return FileError(.cancelled, error.message)
            default: return FileError(.other, error.message)
            }
        default: return FileError(.other, error.localizedDescription)
        }
    }

    /// An operation in its turn, on a connection that lives: one that turns out dead at the first command is opened anew, once.
    private func operation<T: Sendable>(_ body: @escaping @Sendable (FTPControl) async throws -> T) async throws -> T {
        try await perform {
            try await self.turn.take()
            do {
                let value = try await self.withControl(body)
                self.turn.give()
                return value
            } catch {
                if self.half == nil {
                    self.turn.give()
                } else {
                    // The caller need not wait for it, the operations after it do.
                    Task {
                        await self.cleanUp()
                        self.turn.give()
                    }
                }
                throw error
            }
        }
    }

    private func withControl<T>(_ body: (FTPControl) async throws -> T) async throws -> T {
        var again = false
        while true {
            let current: FTPControl
            var fresh = false
            if let control, control.isUsable {
                current = control
            } else {
                self.control?.close()
                self.control = nil
                current = try await open(host: nil)
                control = current
                fresh = true
            }
            let answers = current.answers
            do {
                return try await body(current)
            } catch {
                // An answer that is still to come would be taken for the next command's.
                if Task.isCancelled || !current.isUsable {
                    current.close()
                    control = nil
                }
                if Task.isCancelled { throw CancellationError() }
                if !fresh && !again {
                    if error is FTPDropped && current.answers == answers { again = true; continue }
                    // The TLS session of an old control connection has run out (Secure Transport keeps it ten minutes): with a new one it goes.
                    if let refused = error as? FTPRefused, refused.reply.wantsSession {
                        again = true
                        current.close()
                        control = nil
                        continue
                    }
                }
                throw error
            }
        }
    }

    /// Deletes what a failed or cancelled upload left – also after `close()`, with a connection of its own.
    private func cleanUp() async {
        do {
            if control?.isUsable != true {
                control?.close()
                control = nil
                control = try await open(host: nil)
            }
            if let control { try await removeHalf(control) }
        } catch {
            control?.close()
            control = nil
        }
        half = nil
    }

    private func removeHalf(_ control: FTPControl) async throws {
        guard let path = half else { return }
        half = nil
        // Windows keeps the file locked until the server noticed the end of the transfer.
        for attempt in 0..<4 {
            if attempt > 0 { try await Task.sleep(nanoseconds: 500_000_000) }
            if try await control.command("DELE", bytes(path)).isDone { return }
            if try await find(control, path) == nil { return }
        }
    }

    /// A refusal the server leaves open (550 says "not there" and "not allowed" alike): looks whether `path` is there.
    private func explained(_ refused: FTPRefused, _ control: FTPControl, there path: String) async throws -> Error {
        guard refused.reply.problem == nil, !refused.reply.wantsSession, control.isUsable else { return refused }
        do {
            let entry = try await find(control, path)
            return FileError(entry != nil ? .denied : .notFound, refused.message, reason: refused.command == "RETR" && entry?.isFolder == true ? .isFolder : nil)
        } catch let error where error is FTPRefused || error is FileError {
            return refused
        }
    }

    // MARK: - Paths

    private func remote(_ path: String) -> String { path == "/" ? root : root + path }

    private func parent(_ remote: String) -> String {
        guard let slash = remote.lastIndex(of: "/") else { return "" }
        return String(remote[..<slash])
    }

    /// A path on the server as the bytes it knows it by.
    private func bytes(_ remote: String) -> [UInt8] {
        guard !remote.isEmpty else { return [0x2F] }
        guard !latin1.isEmpty else { return Array(remote.utf8) }
        var out: [UInt8] = []
        var path = ""
        for part in remote.split(separator: "/") {
            path += "/" + part
            out.append(0x2F)
            let scalars = part.unicodeScalars
            if latin1.contains(path), scalars.allSatisfy({ $0.value < 256 }) {
                out += scalars.map { UInt8($0.value) }
            } else {
                out += Array(part.utf8)
            }
        }
        return out
    }

    // MARK: - Listing, finding, deleting

    private func enter(_ control: FTPControl, _ remote: String) async throws {
        do {
            try await control.done("CWD", bytes(remote))
        } catch let refused as FTPRefused where refused.reply.problem == nil {
            // Neither "not there" nor "not allowed": its folder knows.
            guard !remote.isEmpty else { throw refused }
            if try await search(control, remote).entry == nil { throw FileError(.notFound, refused.message) }
            throw refused
        }
    }

    /// The entries of a folder on the server. It is entered and listed without a path: a path with spaces, "*" or "[" means something else to many
    /// servers' LIST.
    private func entries(_ control: FTPControl, _ remote: String) async throws -> [FTPListing.Entry] {
        try await enter(control, remote)
        return keep(try await here(control), remote)
    }

    /// Only names that can be used in a path (a server must not lead out of the folder with "../x"); remembers those in Latin-1.
    private func keep(_ entries: [FTPListing.Entry], _ remote: String) -> [FTPListing.Entry] {
        entries.filter { entry in
            guard (try? FilePath.check(entry.name)) != nil else { return false }
            if entry.isLatin1 { latin1.insert(remote + "/" + entry.name) } else if !latin1.isEmpty { latin1.remove(remote + "/" + entry.name) }
            return true
        }
    }

    private func here(_ control: FTPControl) async throws -> [FTPListing.Entry] {
        if features.facts {
            do {
                return FTPListing.lines(try await listing(control, "MLSD")).compactMap { FTPListing.facts($0) }
            } catch let refused as FTPRefused where refused.reply.isUnknownCommand {
                features.facts = false
            }
        }
        if features.listsHidden {
            do {
                let data = try await listing(control, "LIST -a")
                // With "-a" even an empty folder has "." and "..": nothing at all means that "-a" was taken for a name.
                if !data.isEmpty { return try parsed(data) }
            } catch let refused as FTPRefused where refused.reply.isUnknownCommand || refused.reply.problem == nil || refused.reply.problem == .notFound {
            }
            let data = try await listing(control, "LIST")
            features.listsHidden = data.isEmpty
            return try parsed(data)
        }
        return try parsed(try await listing(control, "LIST"))
    }

    private func parsed(_ data: [UInt8]) throws -> [FTPListing.Entry] {
        guard let entries = FTPListing.list(data) else {
            let line = FTPListing.lines(data).first.map { FTPListing.decode($0.prefix(120)).text } ?? ""
            throw FileError(.unsupported, "The server's listing cannot be read: \(line)")
        }
        return entries
    }

    private func listing(_ control: FTPControl, _ command: String) async throws -> [UInt8] {
        var data: [UInt8] = []
        do {
            try await receive(control, command, nil, begin: {}, sink: { bytes in
                data += bytes
                guard data.count < 64 << 20 else { throw FileError(.other, "The server's listing does not end.") }
            })
        } catch let refused as FTPRefused where command == "LIST" && [450, 550].contains(refused.reply.code) && refused.reply.problem == .notFound {
            return [] // "550 No files found." of an empty folder – it was entered, so it is there
        }
        return data
    }

    /// The entry at a path on the server, nil when there is none.
    private func find(_ control: FTPControl, _ remote: String, byName: Bool = false) async throws -> FTPListing.Entry? {
        try await look(control, remote, byName: byName).entry
    }

    /// The same; `isSure` false: nothing was found, but the server may only not say so (a folder that cannot be listed).
    private func look(_ control: FTPControl, _ remote: String, byName: Bool = false) async throws -> (entry: FTPListing.Entry?, isSure: Bool) {
        if remote == root || remote.isEmpty { return (FTPListing.Entry(name: "/", isFolder: true), true) }
        if features.facts && !byName {
            let reply = try await control.command("MLST", bytes(remote))
            if reply.isDone {
                for line in reply.lines.dropFirst().dropLast() {
                    if let entry = FTPListing.facts(Array(line.drop { $0 == " " }.utf8)[...], keepSelf: true) { return (entry, true) }
                }
                return (FTPListing.Entry(name: FilePath.name(remote)), true)
            }
            if !reply.isUnknownCommand {
                switch reply.problem {
                case .notFound: return (nil, true)
                case nil:
                    // Neither "not there" nor "not allowed": its folder knows.
                    do { return try await search(control, remote) } catch is FTPRefused { return (nil, false) }
                default: throw FTPRefused(command: "MLST", reply: reply)
                }
            }
        }
        return try await search(control, remote, byName: byName)
    }

    /// The same by the listing of its folder; where that is not allowed (a folder for dropping files), by SIZE and MDTM. A name that is not in the
    /// listing is asked for with SIZE too, unless `byName`: for Windows "report.pdf" is the "Report.pdf" that is there.
    private func search(_ control: FTPControl, _ remote: String, byName: Bool = false) async throws -> (entry: FTPListing.Entry?, isSure: Bool) {
        let name = FilePath.name(remote), folder = parent(remote)
        do {
            // The folder above the connection's root only serves to look: it may be forbidden.
            let reply = try await control.command("CWD", bytes(folder))
            if !reply.isDone {
                if reply.problem == .denied { throw FTPRefused(command: "CWD", reply: reply) }
                return (nil, reply.problem == .notFound)
            }
            let entries = keep(try await here(control), folder)
            if let entry = entries.first(where: { $0.name == name }) { return (entry, true) }
            if byName { return (nil, true) }
            let size = try await control.command("SIZE", bytes(remote))
            if size.code == 213 { return (sized(name, size), true) }
            // The name in other letters is there: it may be the same file, unless SIZE says "not there" in so many words.
            let hasTwin = entries.contains { $0.name.lowercased() == name.lowercased() }
            return (nil, hasTwin ? size.problem == .notFound : size.problem != .denied)
        } catch let refused as FTPRefused {
            let size = try await control.command("SIZE", bytes(remote))
            if size.code == 213 { return (sized(name, size), true) }
            let time = try await control.command("MDTM", bytes(remote))
            if time.code == 213 { return (FTPListing.Entry(name: name, modified: FTPListing.moment(time.text.trimmingCharacters(in: .whitespaces))), true) }
            if size.isUnknownCommand && time.isUnknownCommand { throw refused }
            return (nil, size.problem == .notFound || time.problem == .notFound)
        }
    }

    private func sized(_ name: String, _ reply: FTPReply) -> FTPListing.Entry {
        FTPListing.Entry(name: name, size: Int64(reply.text.trimmingCharacters(in: .whitespaces)))
    }

    /// Deletes a folder with its content, never through a link: a server may list a link as the folder it leads to (MLSD without a word for links).
    /// DELE comes first therefore – it takes a link away and is refused for a folder –, then RMD, which takes an empty one. A link the account may not
    /// delete has both refused: the folder is entered only when it can be told from one.
    private func deleteFolder(_ control: FTPControl, _ remote: String, depth: Int) async throws {
        guard depth < 200 else { throw FileError(.other, "The folders are nested too deep.") }
        if try await control.command("DELE", bytes(remote)).isDone { return }
        let reply = try await control.command("RMD", bytes(remote))
        if reply.isDone { return }
        if !reply.isNotEmpty {
            let refused = FTPRefused(command: "RMD", reply: reply)
            // What may not be deleted itself is not emptied either – nor where the server has no RMD at all.
            if reply.problem == .denied || reply.isUnknownCommand { throw refused }
            let isLink = reply.isNoFolder ? true : try await isHiddenLink(control, remote, refused)
            if isLink {
                throw FileError(.denied, "\(FilePath.name(remote)) is a link the server does not delete. \(refused.message)", reason: .link)
            }
        }
        for entry in try await entries(control, remote) {
            let path = remote + "/" + entry.name
            if entry.isFolder && !entry.isLink {
                try await deleteFolder(control, path, depth: depth + 1)
            } else {
                try await control.done("DELE", bytes(path))
            }
        }
        // Windows does not delete the folder somebody is in.
        try await enter(control, root)
        try await control.done("RMD", bytes(remote))
    }

    /// Whether MLSD kept to itself that this is a link: LIST has it as "l…". Thrown when it cannot be found out.
    private func isHiddenLink(_ control: FTPControl, _ remote: String, _ refused: FTPRefused) async throws -> Bool {
        guard features.facts else { return false } // it came from LIST
        try await enter(control, parent(remote))
        for command in ["LIST -a", "LIST"] {
            guard let data = try? await listing(control, command), let entries = FTPListing.list(data) else {
                guard control.isUsable, !Task.isCancelled else { throw FTPDropped(message: "The connection broke.") }
                continue
            }
            if let entry = keep(entries, parent(remote)).first(where: { $0.name == FilePath.name(remote) }) { return entry.isLink }
        }
        throw refused
    }

    // MARK: - Data connections

    /// Opens a passive data connection: EPSV, else PASV; always to the machine of the control connection.
    private func openData(_ control: FTPControl) async throws -> ByteStream {
        var failure: Error?
        if features.extendedPassive {
            let reply = try await control.command("EPSV")
            if reply.code == 229, let port = FTPControl.extendedPort(reply.text) {
                do {
                    return try await dial(control.address, port)
                } catch let error as ScreenError {
                    failure = error // a router that only reads PASV's answers
                }
            } else if !reply.isRefusal || reply.code >= 500 {
                features.extendedPassive = false
            } else {
                throw FTPRefused(command: "EPSV", reply: reply)
            }
        }
        let reply = try await control.command("PASV")
        guard reply.code == 227, let port = FTPControl.passivePort(reply.text) else {
            if let failure { throw noData(failure) }
            if reply.isRefusal { throw FTPRefused(command: "PASV", reply: reply) }
            throw FileError(.other, "PASV: \(reply.code) \(reply.text)")
        }
        do {
            let stream = try await dial(control.address, port)
            if failure != nil { features.extendedPassive = false }
            return stream
        } catch let error as ScreenError {
            throw noData(error)
        }
    }

    private func noData(_ error: Error) -> FileError {
        FileError(.network, "The data connection to the server's passive port could not be opened (a firewall?): \((error as? ScreenError)?.message ?? "\(error)")", reason: .dataConnection)
    }

    private func dial(_ host: String, _ port: Int) async throws -> ByteStream {
        let timeout = Duration.milliseconds(Int(timing.connect * 1000))
        return try await ftpRace(late: { $0.close() }) { try await NetworkTransport.connect(host: host, port: port, timeout: timeout) as ByteStream }
    }

    /// The data connection once the server said it uses it: inside TLS when the control connection is.
    private func secured(_ data: ByteStream, _ control: FTPControl) async throws -> ByteStream {
        guard control.isTLS else { return data }
        let secure = try FTPTLSStream(base: data, options: tlsOptions)
        try await secure.handshake(seconds: timing.answer) { try await self.check($0, mayAsk: nil) }
        return secure
    }

    /// Runs a command that sends data: `begin` once the server has begun, `sink` with every piece.
    private func receive(_ control: FTPControl, _ verb: String, _ argument: [UInt8]?, begin: () throws -> Void,
                         sink: ([UInt8]) throws -> Void) async throws {
        try await transfer(control, verb, argument) { data in
            try begin()
            let stream = try await self.secured(data, control)
            while true {
                let bytes: [UInt8]
                do {
                    bytes = try await ftpTimed(self.timing.answer, closing: data) { try await stream.read(max: 65536) }
                } catch is StreamClosed {
                    // vsftpd sends its "226" only after the goodbye of this side.
                    if let secure = stream as? FTPTLSStream { try? await ftpTimed(self.timing.answer, closing: data) { try await secure.finishWriting() } }
                    return
                }
                try sink(bytes)
            }
        }
    }

    /// Runs a command that takes data: `source` gives the pieces, nil at the end.
    private func send(_ control: FTPControl, _ verb: String, _ argument: [UInt8]?, begin: () -> Void, source: () throws -> [UInt8]?) async throws {
        try await transfer(control, verb, argument) { data in
            begin()
            let stream = try await self.secured(data, control)
            while let bytes = try source() {
                try await ftpTimed(self.timing.answer, closing: data) { try await stream.write(bytes) }
            }
            try await ftpTimed(self.timing.answer, closing: data) {
                if let secure = stream as? FTPTLSStream { try await secure.finishWriting() } else { try await (stream as? NetworkStream)?.finishWriting() }
            }
        }
    }

    private func transfer(_ control: FTPControl, _ verb: String, _ argument: [UInt8]?, _ body: (ByteStream) async throws -> Void) async throws {
        let data = try await openData(control)
        defer { data.close() }
        let reply = try await control.command(verb, argument)
        if reply.isDone { return } // done without data
        guard reply.isPreliminary else { throw FTPRefused(command: verb, reply: reply) }
        do {
            try await body(data)
        } catch {
            data.close()
            // Broken off by the server: its answer says why (the disk is full, the TLS session was not resumed).
            let broken = error is StreamClosed || error is ScreenError || error is FTPTLSError
            if broken, !Task.isCancelled, let last = try? await control.reply(within: 5), last.isRefusal { throw FTPRefused(command: verb, reply: last) }
            throw error
        }
        let last = try await control.reply(within: timing.finish)
        guard last.isDone else { throw FTPRefused(command: verb, reply: last) }
    }

    // MARK: - Opening the control connection

    private var tlsOptions: FTPTLSOptions {
        FTPTLSOptions(serverName: IPv4Address(target.host) != nil || IPv6Address(target.host) != nil ? "" : target.host, sessionID: sessionID)
    }

    /// Where the sign-in stands, over the connections it may take: a server closes the connection while the person types, or after a refusal.
    private struct SignIn {
        var user: String
        var password: String?
        var asked = 0
        var refused = false
        /// The person answered since the connection was opened, or it turned out to need TLS: a dead one is opened again.
        var again = false
    }

    /// A control connection, signed in and set up. `host`: the person may be asked (`connect`); nil: with what was given before.
    private func open(host: FileHost?) async throws -> FTPControl {
        var state = SignIn(user: signedIn?.userName ?? target.userName, password: signedIn?.password ?? (target.password.isEmpty ? nil : target.password))
        while true {
            let control = try await greeted()
            do {
                features = FTPFeatures(try await control.command("FEAT"))
                try await startTLS(control, state: &state)
                try await signIn(control, host: host, state: &state)
                try await setUp(control)
                return control
            } catch {
                control.close()
                let gone = error is FTPDropped || error is StreamClosed || error is ScreenError
                guard gone, state.again, !Task.isCancelled else { throw error }
                state.again = false
            }
        }
    }

    private func greeted() async throws -> FTPControl {
        let timeout = Duration.milliseconds(Int(timing.connect * 1000))
        let host = target.host, port = target.effectivePort
        let stream = try await ftpRace(late: { $0.close() }) { try await NetworkTransport.connect(host: host, port: port, timeout: timeout) }
        let control = FTPControl(stream: stream, address: (stream as? NetworkStream)?.remoteAddress ?? host, seconds: timing.answer)
        do {
            var greeting = try await control.reply(within: min(timing.answer, 30))
            while greeting.isPreliminary { greeting = try await control.reply() } // "120 ready in 2 minutes"
            guard greeting.isDone else { throw FileError(.network, "The server refused the connection: \(greeting.code) \(greeting.text)") }
        } catch {
            control.close()
            throw error
        }
        return control
    }

    /// TLS when the server offers it (or did before); a server that does not know FEAT is asked with AUTH itself.
    private func startTLS(_ control: FTPControl, state: inout SignIn) async throws {
        if target.ftpPlain { return }
        if features.offersTLS { needsTLS = true }
        guard needsTLS || features.lines == nil else { return }
        var reply = try await control.command("AUTH TLS")
        if reply.isRefusal && needsTLS { reply = try await control.command("AUTH SSL") }
        guard reply.code == 234 || reply.code == 334 else {
            if needsTLS { throw FileError(.unsupported, "The server offers TLS but does not start it: \(reply.code) \(reply.text)", reason: .tlsFailed) }
            return
        }
        needsTLS = true
        var asked = false
        do {
            try await control.startTLS(options: tlsOptions) { try await self.check($0, mayAsk: { asked = true }) }
        } catch {
            if asked { state.again = true }
            throw error
        }
        // A person who took their time over the certificate: the server may be gone meanwhile.
        if asked { state.again = true }
        try await control.command("PBSZ 0")
        let protection = try await control.command("PROT P")
        guard protection.isDone else {
            throw FileError(.unsupported, "The server encrypts only the commands, not the files: PROT P: \(protection.code) \(protection.text)", reason: .tlsFailed)
        }
    }

    /// The certificate of a connection: accepted before, trusted by the system, or by the person. `mayAsk` (called before asking) nil: a data
    /// connection – it shows the certificate of the control connection or is refused.
    private func check(_ trust: SecTrust, mayAsk: (() -> Void)?) async throws {
        guard let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else { throw FileError(.certificate, "The server showed no certificate.") }
        if target.ignoreCertificate { return }
        let der = [UInt8](SecCertificateCopyData(leaf) as Data)
        let sha256 = Certificate.sha256Hex(der)
        if accepted.contains(sha256) { return }
        SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, target.host as CFString))
        if SecTrustEvaluateWithError(trust, nil) {
            accepted.insert(sha256)
            return
        }
        guard let mayAsk else { throw FileError(.certificate, "The data connection showed another certificate.") }
        guard let host = lock.withLock({ self.host }) else { throw FileError(.cancelled, "The connection was closed.") }
        mayAsk()
        let info = Certificate.info(der: der, host: target.host, port: target.effectivePort, systemTrusted: false)
        guard try await ftpRace({ await host.trust(info) }) != .reject else { throw FileError(.certificate, "The server's certificate was refused.") }
        accepted.insert(sha256)
    }

    /// USER and PASS: the stored password once, then the person's, three times at most.
    private func signIn(_ control: FTPControl, host: FileHost?, state: inout SignIn) async throws {
        while true {
            if state.user.isEmpty || state.refused {
                try await ask(host, state.password == nil || state.refused ? [.username, .password] : [.username], &state)
            }
            var reply = try await control.command("USER", text: state.user)
            if reply.isRefusal && reply.wantsTLS && !control.isTLS {
                if target.ftpPlain { throw FileError(.unsupported, "The server demands TLS, which is switched off for this connection: \(reply.code) \(reply.text)", reason: .needsTLS) }
                // With TLS then, from the start: vsftpd closes the connection with these words.
                guard !needsTLS else { throw FTPRefused(command: "USER", reply: reply) }
                needsTLS = true
                state.again = true
                throw FTPDropped(message: "\(reply.code) \(reply.text)")
            }
            if reply.code == 331 {
                if state.password == nil { try await ask(host, [.password], &state) }
                reply = try await control.command("PASS", text: state.password ?? "")
            }
            if reply.isDone {
                signedIn = Credentials(userName: state.user, password: state.password ?? "")
                return
            }
            if reply.code == 332 { throw FileError(.unsupported, "The server wants an account (ACCT) besides the password.", reason: .signInMethod) }
            guard [430, 501, 530].contains(reply.code) else { throw FTPRefused(command: "Sign-in", reply: reply) }
            state.refused = true
            if host == nil || state.asked >= 3 { throw FileError(.signIn, "The sign-in was refused: \(reply.code) \(reply.text)") }
        }
    }

    private func ask(_ host: FileHost?, _ need: Set<CredentialField>, _ state: inout SignIn) async throws {
        guard let host else { throw FileError(.signIn, "The server wants a user name and a password.") }
        guard state.asked < 3 else { throw FileError(.signIn, "The sign-in was refused.") }
        state.asked += 1
        let request = CredentialRequest(need: need, userName: state.user, failed: state.refused)
        guard let answer = try await ftpRace({ await host.credentials(request) }) else { throw FileError(.cancelled, "The sign-in was cancelled.") }
        if !answer.userName.isEmpty { state.user = answer.userName }
        guard !state.user.isEmpty else { throw FileError(.cancelled, "The sign-in was cancelled.") }
        if need.contains(.password) { state.password = answer.password }
        state.refused = false
        state.again = true
    }

    /// After the sign-in: the features (a server may say more now), UTF-8, binary transfers, the root.
    private func setUp(_ control: FTPControl) async throws {
        if features.lines == nil { features = FTPFeatures(try await control.command("FEAT")) }
        if features.has("UTF8") { try await control.command("OPTS UTF8 ON") }
        if let facts = features.factsToAskFor { try await control.command("OPTS MLST \(facts)") }
        try await control.done("TYPE I")

        var path = target.rootPath.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\", with: "/")
        if !path.hasPrefix("/") {
            let reply = try await control.command("PWD")
            // A server without PWD, or with a home that is no such path ("C:\…"): its "/" is the home.
            var home = reply.code == 257 ? FTPControl.quotedPath(reply.text) ?? "/" : "/"
            if !home.hasPrefix("/") { home = "/" }
            path = home + "/" + path
        }
        let normal = try FilePath.normalized(path)
        root = normal == "/" ? "" : normal
        lock.withLock { found = FileCapabilities(unencrypted: !control.isTLS) }
    }
}
