import Foundation
import MatFiles
import Observation

/// Bytes counted on any thread, looked at by the queue.
final class ByteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var before: Int64 = 0
    private var now: Int64 = 0

    var bytes: Int64 { lock.withLock { before + now } }
    /// What the file that runs has done so far.
    func report(_ bytes: Int64) { lock.withLock { now = bytes } }
    /// The file is through.
    func next() { lock.withLock { before += now; now = 0 } }
    func reset() { lock.withLock { before = 0; now = 0 } }
}

/// Something on its way: a file or folder fetched, uploaded or copied.
@MainActor
@Observable
final class FileTransfer: Identifiable {
    enum Kind { case download, upload, copy }

    enum State: Equatable {
        case waiting, running
        case failed(FileError)
    }

    typealias Work = @MainActor (_ system: RemoteFileSystem, _ transfer: FileTransfer) async throws -> Void

    let id = UUID()
    let kind: Kind
    let name: String
    /// nil: not known (yet).
    var total: Int64?
    fileprivate(set) var bytes: Int64 = 0
    fileprivate(set) var state = State.waiting
    /// The file of the list it belongs to (its row shows a wheel).
    let path: String?
    @ObservationIgnored let counter = ByteCounter()
    @ObservationIgnored fileprivate let work: Work
    @ObservationIgnored fileprivate(set) var task: Task<Void, Error>?
    /// The folders it changes: read again when it ends, however it does.
    @ObservationIgnored fileprivate let changes: [String]
    /// A folder began to come into being: tried again, what is there of it is this transfer's own.
    @ObservationIgnored fileprivate var began = false
    /// A move by copy: the copy is there, only the original is still to go.
    @ObservationIgnored fileprivate var copied = false
    /// Back into the queue instead of away: iOS's time in the background was up.
    @ObservationIgnored fileprivate var goesBack = false
    /// Somebody waits for the file and has to hear that it does not come (once): then it does not stay in the list as failed.
    @ObservationIgnored fileprivate var givesUp: ((FileError) -> Void)?

    fileprivate init(kind: Kind, name: String, total: Int64?, path: String? = nil, changes: [String], work: @escaping Work) {
        self.changes = changes
        self.kind = kind
        self.name = name
        self.total = total
        self.path = path
        self.work = work
    }

    /// 0…1, nil while the size is not known.
    var fraction: Double? {
        guard let total, total > 0 else { return nil }
        return min(1, Double(bytes) / Double(total))
    }

    var hasFailed: Bool {
        if case .failed = state { return true }
        return false
    }
}

/// A file on this device, ready to be looked at.
struct PreviewFile: Identifiable, Equatable {
    let id = UUID()
    let file: RemoteFile
    let url: URL
}

// The queue: one after another per connection; what is through leaves the list, what failed stays with its reason until it is tried again or dismissed.
extension FilesModel {
    /// The one shown in the line at the bottom: what runs, else what failed.
    var currentTransfer: FileTransfer? {
        transfers.first { $0.state == .running } ?? transfers.first { $0.state == .waiting } ?? transfers.first(where: \.hasFailed)
    }

    var isTransferring: Bool { transfers.contains { !$0.hasFailed } }

    /// Closing would end something: files on their way, or picked and still being read.
    var isWorking: Bool { isTransferring || preparing > 0 }

    func isOnItsWay(_ path: String) -> Bool { transfers.contains { $0.path == path && !$0.hasFailed } }

    @discardableResult
    func enqueue(_ kind: FileTransfer.Kind, name: String, total: Int64?, path: String? = nil, changes: [String] = [],
                 work: @escaping FileTransfer.Work) -> FileTransfer {
        let transfer = FileTransfer(kind: kind, name: name, total: total, path: path, changes: changes, work: work)
        guard !closed else { return transfer }
        transfers.append(transfer)
        pump()
        return transfer
    }

    func pump() {
        guard worker == nil, !paused, !closed, phase == .live, let system else { return }
        guard let next = transfers.first(where: { $0.state == .waiting }) else { return context.busy(false) {} }
        context.busy(true) { [weak self] in self?.backgroundExpired() }
        next.state = .running
        next.bytes = 0
        next.counter.reset()
        let task = Task { try await next.work(system, next) }
        next.task = task
        worker = Task { [weak self] in
            let look = Task { @MainActor in
                while !Task.isCancelled {
                    next.bytes = next.counter.bytes
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
            }
            let result = await task.result
            look.cancel()
            guard let self, !self.closed else { return }
            self.finished(next, result)
            self.worker = nil
            self.pump()
        }
    }

    private func finished(_ transfer: FileTransfer, _ result: Result<Void, Error>) {
        transfer.task = nil
        transfer.bytes = transfer.counter.bytes
        if !transfer.changes.isEmpty, !transfer.goesBack { Task { await reload(transfer.changes) } }
        guard case .failure(let error) = result else { return remove(transfer) }
        if transfer.goesBack {
            transfer.goesBack = false
            transfer.state = .waiting
            return
        }
        let reason = Self.fileError(error)
        switch reason.kind {
        case .cancelled: remove(transfer)
        case .signedOut:
            remove(transfer, reason)
            context.signedOut()
        default:
            guard transfer.givesUp != nil else { return transfer.state = .failed(reason) }
            remove(transfer, reason)
            show(reason, title: String(localized: "“\(transfer.name)” was not fetched"))
        }
    }

    private func remove(_ transfer: FileTransfer, _ reason: FileError = FileError(.cancelled, "cancelled")) {
        transfers.removeAll { $0.id == transfer.id }
        let givesUp = transfer.givesUp
        transfer.givesUp = nil
        givesUp?(reason)
    }

    /// The browser closes.
    func dropTransfers() {
        for transfer in transfers {
            transfer.task?.cancel()
            remove(transfer)
        }
    }

    /// Stops it, or takes it from the list.
    func cancel(_ transfer: FileTransfer) {
        guard transfer.state == .running else { return remove(transfer) }
        // also when it was just going back into the queue
        transfer.goesBack = false
        dropQuestions(of: transfer.id)
        transfer.task?.cancel()
    }

    func retry(_ transfer: FileTransfer) {
        guard transfer.hasFailed else { return }
        transfer.state = .waiting
        pump()
    }

    func cancelAll() {
        // the running one last: nothing else starts meanwhile
        for transfer in transfers where transfer.state != .running { remove(transfer) }
        if let running = transfers.first { cancel(running) }
    }

    /// iOS's time is up: what runs goes back into the queue and starts again when the app is back.
    func backgroundExpired() {
        paused = true
        guard let running = transfers.first(where: { $0.state == .running }) else { return }
        running.goesBack = true
        // its question goes along and is asked anew: an answer to this run would be lost
        dropQuestions(of: running.id)
        running.task?.cancel()
    }

    func enterForeground() {
        guard paused else { return }
        paused = false
        pump()
    }

    // MARK: - from the server

    /// A tap on a file: fetched (once, while it stays the same) and shown. Another tap takes the place of the one before.
    func open(_ file: RemoteFile) {
        for transfer in transfers where transfer.path != nil {
            if transfer.path == file.path, !transfer.hasFailed { return }
            cancel(transfer)
        }
        fetch([file], path: file.path) { [weak self] urls in
            if let url = urls.first { self?.preview = PreviewFile(file: file, url: url) }
        }
    }

    /// Fetches files and folders as one transfer; `done` gets them on this device, in their order, with their names. `givesUp` instead, once, when they do
    /// not come (failed, stopped, the browser closed): for who cannot try again.
    @discardableResult
    func fetch(_ files: [RemoteFile], path: String? = nil, givesUp: (@MainActor (FileError) -> Void)? = nil, done: @escaping @MainActor ([URL]) -> Void) -> FileTransfer? {
        guard !closed, let first = files.first else {
            givesUp?(FileError(.cancelled, "closed"))
            return nil
        }
        if files.count == 1, let known = known(first) {
            done([known])
            return nil
        }
        let name = files.count == 1 ? first.name : String(localized: "\(files.count) items")
        let total: Int64? = files.contains { $0.isFolder || $0.size == nil } ? nil : files.reduce(0) { $0 + ($1.size ?? 0) }
        let transfer = enqueue(.download, name: name, total: total, path: path) { [weak self] system, transfer in
            guard let self else { return }
            let folder = FileTemp.folder(in: self.temp)
            var urls: [URL] = []
            for file in files {
                try FilePath.check(file.name)
                let url = folder.appendingPathComponent(file.name)
                if let known = self.known(file) {
                    try FileManager.default.copyItem(at: known, to: url)
                    transfer.counter.report(file.size ?? 0)
                    transfer.counter.next()
                } else {
                    try await Self.download(file, to: url, system: system, counter: transfer.counter)
                    if !file.isFolder, file.modified != nil { self.fetched[file.path] = (file, url) }
                }
                urls.append(url)
            }
            // stopped at the last moment: `givesUp` says so, not both
            try Task.checkCancellation()
            transfer.givesUp = nil
            done(urls)
        }
        transfer.givesUp = givesUp
        return transfer
    }

    private func known(_ file: RemoteFile) -> URL? {
        guard let known = fetched[file.path], known.file == file, FileManager.default.fileExists(atPath: known.url.path) else { return nil }
        return known.url
    }

    nonisolated private static func download(_ file: RemoteFile, to url: URL, system: RemoteFileSystem, counter: ByteCounter) async throws {
        guard file.isFolder else {
            try await system.download(file.path, to: url) { counter.report($0) }
            return counter.next()
        }
        let inside = try await walk(file, system: system)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for (entry, path) in inside {
            let target = url.appendingPathComponent(String(path.dropFirst()))
            if entry.isFolder {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            } else {
                try await system.download(entry.path, to: target) { counter.report($0) }
                counter.next()
            }
        }
    }

    /// Everything in a folder of the server, parents first, with its path from the folder on. Links to folders are left out, they may lead in a circle
    /// (`whole`: refused, because the folder is deleted afterwards).
    nonisolated static func walk(_ folder: RemoteFile, system: RemoteFileSystem, whole: Bool = false) async throws -> [(file: RemoteFile, path: String)] {
        var result: [(RemoteFile, String)] = []
        func add(_ path: String, _ prefix: String, _ depth: Int) async throws {
            for entry in try await system.list(path).sorted(by: { $0.name < $1.name }) {
                try Task.checkCancellation()
                try FilePath.check(entry.name)
                if entry.isFolder && entry.isLink {
                    if whole { throw FileError(.other, String(localized: "“\(entry.name)” in it is a link to a folder. Move the rest by itself.")) }
                    continue
                }
                result.append((entry, prefix + "/" + entry.name))
                guard result.count <= 20_000, depth < 64 else { throw FileError(.other, String(localized: "These are too many files at once.")) }
                if entry.isFolder { try await add(entry.path, prefix + "/" + entry.name, depth + 1) }
            }
        }
        try await add(folder.path, "", 0)
        return result
    }

    // MARK: - to the server

    /// Uploads files and folders that lie in `temp` (`FileTemp.stage`) and removes them there; names that are taken are asked about first.
    func upload(_ urls: [URL], to folder: String) async {
        guard let system else { return }
        do {
            func name(_ url: URL) -> String { url.lastPathComponent.precomposedStringWithCanonicalMapping }
            var plan = Plan(existing: try await system.list(folder), names: urls.map(name))
            for url in urls {
                let isFolder = FileTemp.isFolder(url)
                guard let (free, replaces) = try await decide(&plan, name: name(url), isFolder: isFolder) else {
                    discard(url)
                    continue
                }
                enqueueUpload(url, isFolder: isFolder, to: FilePath.join(folder, free), overwrite: replaces)
            }
        } catch {
            show(Self.fileError(error), title: String(localized: "Nothing was uploaded"))
        }
    }

    private func discard(_ url: URL) { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    private func enqueueUpload(_ url: URL, isFolder: Bool, to path: String, overwrite: Bool) {
        enqueue(.upload, name: FilePath.name(path), total: isFolder ? nil : FileTemp.size(url), changes: [FilePath.parent(path)]) { [weak self] system, transfer in
            if isFolder {
                try await Self.upload(folder: url, to: path, overwrite: overwrite, system: system, transfer: transfer)
            } else {
                try await self?.put(path, overwrite: overwrite, system: system, transfer: transfer) { path, overwrite in
                    try await system.upload(url, to: path, overwrite: overwrite) { [counter = transfer.counter] in counter.report($0) }
                }
            }
            self?.discard(url)
        }
    }

    /// Something of that name came only after the question: asked now.
    private func put(_ path: String, overwrite: Bool, system: RemoteFileSystem, transfer: FileTransfer, _ send: (String, Bool) async throws -> Void) async throws {
        do {
            try await send(path, overwrite)
        } catch let error as FileError where error.kind == .exists && !overwrite {
            let folder = FilePath.parent(path)
            // a server that does not tell "a" from "A": the name is taken without being in the list
            var there = try await system.list(folder)
            let name = FilePath.name(path)
            if !there.contains(where: { $0.name == name }), let twin = there.first(where: { $0.name.lowercased() == name.lowercased() }) {
                there.append(RemoteFile(name: name, path: path, isFolder: twin.isFolder, size: twin.size, modified: twin.modified))
            }
            var plan = Plan(existing: there, names: [name])
            guard plan.has(name) else { throw error }
            guard let (free, replaces) = try await decide(&plan, name: name, isFolder: false, transfer: transfer.id) else { return }
            try await send(FilePath.join(folder, free), replaces)
        }
    }

    /// A folder that is there already gets what is in this one.
    nonisolated private static func upload(folder: URL, to path: String, overwrite: Bool, system: RemoteFileSystem, transfer: FileTransfer) async throws {
        let inside = FileTemp.walk(folder)
        let total = inside.filter { !$0.isFolder }.reduce(Int64(0)) { $0 + FileTemp.size($1.url) }
        let overwrite = await begin(transfer, total: total, overwrite)
        let counter = transfer.counter
        try await makeFolder(path, mayExist: overwrite, system: system)
        await MainActor.run { transfer.began = true }
        for entry in inside {
            try Task.checkCancellation()
            if entry.isFolder {
                try await makeFolder(path + entry.path, mayExist: overwrite, system: system)
            } else {
                try await system.upload(entry.url, to: path + entry.path, overwrite: overwrite) { counter.report($0) }
                counter.next()
            }
        }
    }

    /// The size is known now; the answer: whether what is there already may be written over.
    private static func begin(_ transfer: FileTransfer, total: Int64, _ overwrite: Bool) -> Bool {
        transfer.total = total
        return overwrite || transfer.began
    }

    nonisolated private static func makeFolder(_ path: String, mayExist: Bool, system: RemoteFileSystem) async throws {
        do {
            try await system.createFolder(path)
        } catch let error as FileError where error.kind == .exists && mayExist {
        }
    }

    // MARK: - copying within the connection

    /// Copies into `folder`; where the files are already they get a second name.
    func copy(_ files: [RemoteFile], to folder: String) async {
        guard let system else { return }
        let files = files.filter { !($0.isFolder && FilePath.contains($0.path, folder)) }
        do {
            var plan = Plan(existing: try await system.list(folder), names: files.map(\.name))
            for file in files {
                if FilePath.parent(file.path) == folder { plan.setForAll(.keepBoth) }
                guard let (name, replaces) = try await decide(&plan, name: file.name, isFolder: file.isFolder) else { continue }
                let path = FilePath.join(folder, name)
                if !replaces, name == file.name, let server = system as? ServerCopying {
                    enqueue(.copy, name: name, total: nil, changes: [folder]) { _, _ in try await server.copy(file.path, to: path) }
                } else {
                    copyThroughDevice(file, to: path, overwrite: replaces, thenDelete: false)
                }
            }
        } catch {
            show(Self.fileError(error), title: String(localized: "Nothing was copied"))
        }
    }

    /// For servers that cannot copy themselves: every file comes here and goes back, one after another.
    func copyThroughDevice(_ file: RemoteFile, to path: String, overwrite: Bool, thenDelete: Bool) {
        enqueue(.copy, name: file.name, total: file.size.map { $0 * 2 }, changes: [FilePath.parent(path)] + (thenDelete ? [FilePath.parent(file.path)] : [])) { [temp] system, transfer in
            // tried again, a copy that is there is not made once more: it would meet itself – one that was taken away meanwhile is, before the original goes
            if transfer.copied {
                let name = FilePath.name(path).lowercased()
                transfer.copied = try await system.list(FilePath.parent(path)).contains { $0.name.lowercased() == name }
            }
            if !transfer.copied { try await Self.copy(file, to: path, overwrite: overwrite, whole: thenDelete, system: system, transfer: transfer, temp: temp) }
            guard thenDelete else { return }
            transfer.copied = true
            transfer.total = nil
            do {
                try await system.delete(file)
            } catch {
                let error = Self.fileError(error)
                if error.kind == .notFound { return }
                if [.cancelled, .signedOut].contains(error.kind) { throw error }
                throw FileError(.other, String(localized: "The copy is there, but the original was not deleted. \(error.words)"))
            }
        }
    }

    nonisolated private static func copy(_ file: RemoteFile, to path: String, overwrite: Bool, whole: Bool, system: RemoteFileSystem, transfer: FileTransfer, temp: URL) async throws {
        let counter = transfer.counter
        let folder = FileTemp.folder(in: temp)
        defer { try? FileManager.default.removeItem(at: folder) }
        let between = folder.appendingPathComponent("file")
        guard file.isFolder else {
            try await system.download(file.path, to: between) { counter.report($0) }
            counter.next()
            try await system.upload(between, to: path, overwrite: overwrite) { counter.report($0) }
            return counter.next()
        }
        let inside = try await walk(file, system: system, whole: whole)
        let total = inside.reduce(Int64(0)) { $0 + ($1.file.size ?? 0) } * 2
        let again = await begin(transfer, total: total, overwrite)
        try await makeFolder(path, mayExist: again, system: system)
        await MainActor.run { transfer.began = true }
        for (entry, rest) in inside {
            if entry.isFolder {
                try await makeFolder(path + rest, mayExist: again, system: system)
            } else {
                try await system.download(entry.path, to: between) { counter.report($0) }
                counter.next()
                try await system.upload(between, to: path + rest, overwrite: again) { counter.report($0) }
                counter.next()
            }
        }
    }
}
