import Foundation
import MatFiles
import MatRemoteCore
import MatSSH
import Observation
import UIKit

/// How a folder is sorted (kept for all folders and connections).
enum FileSort: String, CaseIterable, Sendable {
    case name, date, size

    static let key = "files.sort"
    static let reversedKey = "files.sort.reversed"
    static let hiddenKey = "files.hidden"

    /// Folders first, always by name when they are equal otherwise: names from A to Z, the newest and the largest first; `reversed` turns that round.
    func sorted(_ files: [RemoteFile], reversed: Bool) -> [RemoteFile] {
        func byName(_ a: RemoteFile, _ b: RemoteFile) -> Bool {
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.name < b.name : order == .orderedAscending
        }
        return files.sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            switch self {
            case .name: return reversed ? byName(b, a) : byName(a, b)
            case .date:
                let (x, y) = (a.modified ?? .distantPast, b.modified ?? .distantPast)
                return x == y ? byName(a, b) : (reversed ? x < y : x > y)
            case .size:
                let (x, y) = (a.size ?? -1, b.size ?? -1)
                return x == y ? byName(a, b) : (reversed ? x < y : x > y)
            }
        }
    }
}

/// What the browser needs from the app, injected (the unit tests give fakes).
struct FilesContext {
    var makeSystem: @MainActor () async throws -> RemoteFileSystem
    /// The own connection; nil for one of a Matgate.
    var connectionID: UUID?
    /// "Passwort speichern": an own connection that is in the library.
    var canRemember = false
    var keyName = ""
    var vault: Vault
    var knownHosts: KnownHosts
    var defaults: UserDefaults
    /// A Matgate said 401.
    var signedOut: @MainActor () -> Void = {}
    /// Files are on their way (true), or no more: the screen stays on and iOS gives time in the background; `expired` when that is up.
    var busy: @MainActor (_ on: Bool, _ expired: @escaping @MainActor () -> Void) -> Void = { _, _ in }

    /// `signedOut`: closes the browser this is for.
    @MainActor
    static func live(_ target: FilesTarget, app: AppModel, signedOut: @escaping @MainActor () -> Void) -> FilesContext {
        var context = FilesContext(makeSystem: { try await FileSystems.make(target, app: app) }, vault: app.vault, knownHosts: app.knownHosts, defaults: .standard)
        if case .local(let id) = target.source {
            context.connectionID = id
            context.canRemember = app.data.connection(id) != nil
            context.keyName = app.connection(id)?.keyFile ?? ""
        }
        context.signedOut = { [weak app] in
            signedOut()
            app?.filesSignedOut(target)
        }
        let activity = FilesActivity()
        context.busy = { on, expired in activity.set(on, expired) }
        return context
    }
}

/// The screen stays on and iOS gives time in the background while files are on their way, or a database is asked.
@MainActor
final class FilesActivity {
    private static var running = 0
    private let name: String
    private var on = false
    private var task: UIBackgroundTaskIdentifier = .invalid

    init(name: String = "MatGate files") { self.name = name }

    func set(_ on: Bool, _ expired: @escaping @MainActor () -> Void) {
        guard on != self.on else { return }
        self.on = on
        Self.running += on ? 1 : -1
        UIApplication.shared.isIdleTimerDisabled = Self.running > 0
        if on {
            task = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
                MainActor.assumeIsolated {
                    expired()
                    // off, so what starts when the app is back asks for time anew
                    self?.set(false) {}
                }
            }
        } else {
            end()
        }
    }

    private func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}

/// The files of one connection while the browser is open (docs/MATGATE.md › 19): the connection with its questions (the sheets, the keychain and the
/// known hosts of the sessions), the folders as last read, what changes them, and the queue of files on their way (`FileTransfers.swift`).
@MainActor
@Observable
final class FilesModel {
    enum Phase: Equatable {
        case waiting, connecting, live
        case failed(FileError)
    }

    struct Folder {
        /// Everything in it, and what is shown (sorted, without the hidden ones).
        fileprivate(set) var all: [RemoteFile] = []
        fileprivate(set) var shown: [RemoteFile] = []
        fileprivate(set) var readAt: Date?
        /// Why it cannot be shown.
        fileprivate(set) var problem: FileError?
        var onlyHidden: Bool { shown.isEmpty && !all.isEmpty }
    }

    struct Problem: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    /// Something of that name is there already.
    struct Conflict: Identifiable {
        let id = UUID()
        let name: String
        let existing: RemoteFile?
        let isFolder: Bool
        /// Only between two files, or two folders (then what is in it is added).
        let canReplace: Bool
        /// More of the same question may follow: "for all".
        let several: Bool
        /// The transfer that met it on its way; nil: asked before anything went.
        var transfer: UUID?
    }

    enum ConflictAnswer { case replace, keepBoth, skip, cancel }

    let target: FilesTarget
    let context: FilesContext
    var name: String { target.name }

    private(set) var phase = Phase.waiting
    private(set) var capabilities = FileCapabilities()
    private(set) var folders: [String: Folder] = [:]
    /// The entries something happens to just now (their rows are dimmed).
    private(set) var busy: Set<String> = []
    var problem: Problem?

    private(set) var credentialPrompt: SessionModel.CredentialPrompt?
    private(set) var passphrasePrompt: TerminalModel.PassphrasePrompt?
    private(set) var hostKeyPrompt: TerminalModel.HostKeyPrompt?
    private(set) var certificatePrompt: SessionModel.CertificatePrompt?
    /// The first of `questions`.
    private(set) var conflict: Conflict?

    /// In the order they were asked for; one runs at a time.
    var transfers: [FileTransfer] = []
    /// A file ready to be looked at.
    var preview: PreviewFile?
    /// Files picked are being copied into the app, and the names they get found.
    var preparing = 0

    private(set) var sort: FileSort
    private(set) var reversed: Bool
    private(set) var showsHidden: Bool

    @ObservationIgnored private(set) var system: RemoteFileSystem?
    @ObservationIgnored let temp: URL
    @ObservationIgnored private(set) var closed = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var reading: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var given: Credentials?
    @ObservationIgnored private var givenPassphrase: String?
    @ObservationIgnored private var trustedOnce: Set<String> = []
    @ObservationIgnored private var credentialWaiter: CheckedContinuation<Credentials?, Never>?
    @ObservationIgnored private var passphraseWaiter: CheckedContinuation<(String, Bool)?, Never>?
    @ObservationIgnored private var hostKeyWaiter: CheckedContinuation<SessionModel.CertificateAnswer, Never>?
    @ObservationIgnored private var certificateWaiter: CheckedContinuation<SessionModel.CertificateAnswer, Never>?
    /// Several may ask at once (what is picked, moved, on its way): one after another.
    @ObservationIgnored private var questions: [(conflict: Conflict, waiter: CheckedContinuation<(ConflictAnswer, Bool), Never>)] = []

    // the queue (FileTransfers.swift)
    @ObservationIgnored var worker: Task<Void, Never>?
    @ObservationIgnored var paused = false
    /// What was fetched already, for a second look.
    @ObservationIgnored var fetched: [String: (file: RemoteFile, url: URL)] = [:]

    init(target: FilesTarget, context: FilesContext) {
        self.target = target
        self.context = context
        temp = FileTemp.session()
        sort = FileSort(rawValue: context.defaults.string(forKey: FileSort.key) ?? "") ?? .name
        reversed = context.defaults.bool(forKey: FileSort.reversedKey)
        showsHidden = context.defaults.bool(forKey: FileSort.hiddenKey)
    }

    // MARK: - the connection

    /// Connects, or once more after a failure – with what was typed already.
    func connect() async {
        switch phase {
        case .connecting, .live: return
        case .waiting, .failed: break
        }
        guard !closed else { return }
        phase = .connecting
        generation += 1
        let generation = generation
        system?.close()
        var made: RemoteFileSystem?
        do {
            let system = try await context.makeSystem()
            made = system
            guard isCurrent(generation) else { return system.close() }
            self.system = system
            try await system.connect(host: FilesHost(model: self, generation: generation))
            guard isCurrent(generation) else { return system.close() }
            capabilities = system.capabilities
            phase = .live
            await load("/")
            pump()
        } catch {
            made?.close()
            guard isCurrent(generation) else { return }
            let error = Self.fileError(error)
            phase = .failed(error)
            if error.kind == .signedOut { context.signedOut() }
        }
    }

    /// "Schließen": everything on its way ends, the connection and the files on this device go.
    func close() {
        guard !closed else { return }
        closed = true
        generation += 1
        dropTransfers()
        worker?.cancel()
        answerAll()
        system?.close()
        system = nil
        context.busy(false) {}
        let temp = temp
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: temp) }
    }

    private func isCurrent(_ generation: Int) -> Bool { !closed && generation == self.generation }

    /// What a file system or this device threw, as the one kind of error there is here.
    static func fileError(_ error: Error) -> FileError {
        if let error = error as? FileError { return error }
        if error is CancellationError { return FileError(.cancelled, "cancelled") }
        if let error = error as? ScreenError { return FileError(.other, error.message) }
        return FileError(.other, error.localizedDescription)
    }

    // MARK: - folders

    /// Whether something may be changed in a folder.
    func canChange(_ folder: String) -> Bool {
        phase == .live && !capabilities.readOnly && !(capabilities.rootIsFixed && folder == "/")
    }

    /// Reads a folder. The page that asked may go meanwhile: the reading goes on and is kept. `fresh`: not the one that runs already (something
    /// changed after it began).
    func load(_ path: String, fresh: Bool = false) async {
        if let running = reading[path] {
            await running.value
            guard fresh else { return }
        }
        guard let system, phase == .live, !closed else { return }
        let task = Task { [weak self] in
            let answer: Result<[RemoteFile], Error>
            do { answer = .success(try await system.list(path)) } catch { answer = .failure(error) }
            self?.read(path, answer, of: system)
        }
        reading[path] = task
        await task.value
        if reading[path] == task { reading[path] = nil }
    }

    /// A page appears: what is known shows at once, and is read again when it is not of just now.
    func appear(_ path: String) async {
        if let at = folders[path]?.readAt, Date().timeIntervalSince(at) < 15 { return }
        await load(path)
    }

    private func read(_ path: String, _ answer: Result<[RemoteFile], Error>, of system: RemoteFileSystem) {
        guard !closed, system === self.system else { return }
        capabilities = system.capabilities
        switch answer {
        case .success(let files):
            var folder = Folder()
            folder.all = files
            folder.shown = arranged(files)
            folder.readAt = Date()
            folders[path] = folder
        case .failure(let error):
            let error = Self.fileError(error)
            if error.kind == .cancelled { return }
            if error.kind == .signedOut { return context.signedOut() }
            // an older list stays in sight, unless the folder is gone; what is done with it says what is wrong
            if folders[path]?.readAt != nil, error.kind != .notFound {
                folders[path]?.readAt = .distantPast
                show(error, title: String(localized: "The folder cannot be read"))
            } else {
                folders[path] = Folder(problem: error)
            }
        }
    }

    private func arranged(_ files: [RemoteFile]) -> [RemoteFile] {
        sort.sorted(showsHidden ? files : files.filter { !$0.isHidden }, reversed: reversed)
    }

    private func arrangeAgain() {
        folders = folders.mapValues { folder in
            var folder = folder
            folder.shown = arranged(folder.all)
            return folder
        }
    }

    /// The files of a folder as shown, those whose name has `search` in it.
    func files(in path: String, search: String = "") -> [RemoteFile] {
        let shown = folders[path]?.shown ?? []
        let search = search.trimmingCharacters(in: .whitespaces)
        return search.isEmpty ? shown : shown.filter { $0.name.localizedStandardContains(search) }
    }

    /// The same order once more turns it round.
    func sort(by order: FileSort) {
        reversed = order == sort ? !reversed : false
        sort = order
        context.defaults.set(order.rawValue, forKey: FileSort.key)
        context.defaults.set(reversed, forKey: FileSort.reversedKey)
        arrangeAgain()
    }

    func setShowsHidden(_ shows: Bool) {
        showsHidden = shows
        context.defaults.set(shows, forKey: FileSort.hiddenKey)
        arrangeAgain()
    }

    // MARK: - changing

    /// nil: done; else why not (the sheet that asked for the name says it).
    func createFolder(_ name: String, in folder: String) async -> FileError? {
        await change(folder) { system in
            try FilePath.check(name)
            try await system.createFolder(FilePath.join(folder, name))
        }
    }

    func rename(_ file: RemoteFile, to name: String) async -> FileError? {
        if name == file.name { return nil }
        busy.insert(file.path)
        defer { busy.remove(file.path) }
        let folder = FilePath.parent(file.path)
        return await change(folder) { system in
            try FilePath.check(name)
            try await system.move(file.path, to: FilePath.join(folder, name))
        }
    }

    private func change(_ folder: String, _ work: (RemoteFileSystem) async throws -> Void) async -> FileError? {
        guard let system else { return FileError(.network, "closed") }
        do {
            try await work(system)
            await load(folder, fresh: true)
            return nil
        } catch {
            let error = Self.fileError(error)
            if error.kind == .signedOut { context.signedOut() }
            return error
        }
    }

    func delete(_ files: [RemoteFile]) async {
        guard let system else { return }
        let paths = Set(files.map(\.path))
        busy.formUnion(paths)
        var refused: (RemoteFile, FileError)?
        for file in files {
            do {
                try await system.delete(file)
                forget(file.path)
            } catch {
                let error = Self.fileError(error)
                // gone already is what was wanted
                if error.kind == .notFound { continue }
                if refused == nil { refused = (file, error) }
                if [.signedOut, .network, .cancelled].contains(error.kind) { break }
            }
        }
        await reload(files.map { FilePath.parent($0.path) })
        busy.subtract(paths)
        if let (file, error) = refused { show(error, title: String(localized: "“\(file.name)” was not deleted")) }
    }

    /// Moves files into `folder`; a name that is taken there is asked about (keep both or skip: nothing is replaced by a move).
    func move(_ files: [RemoteFile], to folder: String) async {
        guard let system else { return }
        let files = files.filter { FilePath.parent($0.path) != folder && !FilePath.contains($0.path, folder) }
        let paths = Set(files.map(\.path))
        busy.formUnion(paths)
        defer { busy.subtract(paths) }
        var refused: FileError?
        do {
            var plan = Plan(existing: try await system.list(folder), names: files.map(\.name))
            for file in files {
                guard let (name, _) = try await decide(&plan, name: file.name, isFolder: file.isFolder, canReplace: false) else { continue }
                do {
                    try await system.move(file.path, to: FilePath.join(folder, name))
                    forget(file.path)
                } catch let error as FileError where error.kind == .unsupported && [nil, .betweenShares].contains(error.reason) {
                    // from one share of a server to another there is no renaming: copied, then deleted
                    copyThroughDevice(file, to: FilePath.join(folder, name), overwrite: false, thenDelete: true)
                } catch {
                    // the others go on, as when deleting
                    let error = Self.fileError(error)
                    if [.signedOut, .network, .cancelled].contains(error.kind) { throw error }
                    if refused == nil { refused = error }
                }
            }
        } catch {
            refused = refused ?? Self.fileError(error)
        }
        if let refused { show(refused, title: String(localized: "Not everything was moved")) }
        await reload(files.map { FilePath.parent($0.path) } + [folder])
    }

    /// The folders again of which something is known.
    func reload(_ paths: [String]) async {
        for path in Set(paths) where folders[path] != nil { await load(path, fresh: true) }
    }

    /// What was known below a path that is no more.
    private func forget(_ path: String) {
        for known in folders.keys where known != "/" && FilePath.contains(path, known) { folders[known] = nil }
    }

    func show(_ error: FileError, title: String) {
        if error.kind == .signedOut { return context.signedOut() }
        guard error.kind != .cancelled, !closed else { return }
        problem = Problem(title: title, message: error.words)
    }

    // MARK: - names that are taken

    /// The names of a folder while files go into it, and the answer given for all.
    struct Plan {
        fileprivate var existing: [String: RemoteFile]
        fileprivate var taken: Set<String>
        /// The names still to come.
        fileprivate var waiting: [String]
        fileprivate var forAll: ConflictAnswer?

        init(existing files: [RemoteFile], names: [String]) {
            existing = Dictionary(files.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
            taken = Set(files.map { $0.name.lowercased() })
            waiting = names
        }

        func has(_ name: String) -> Bool { existing[name] != nil }

        mutating func setForAll(_ answer: ConflictAnswer) { forAll = answer }
    }

    /// The name a file gets in a folder and whether it replaces what is there; nil: left out. Throws `.cancelled` when the person wants none of it.
    func decide(_ plan: inout Plan, name: String, isFolder: Bool, canReplace: Bool = true, transfer: UUID? = nil) async throws -> (name: String, replaces: Bool)? {
        try FilePath.check(name)
        if let index = plan.waiting.firstIndex(of: name) { plan.waiting.remove(at: index) }
        guard let there = plan.existing[name] else {
            // two of one name picked together: both, without a question
            let free = plan.taken.contains(name.lowercased()) ? Self.free(name, isFolder: isFolder, taken: plan.taken) : name
            plan.taken.insert(free.lowercased())
            return (free, false)
        }
        let replaceable = canReplace && there.isFolder == isFolder
        var answer = plan.forAll
        if answer == nil || (answer == .replace && !replaceable) {
            let several = plan.waiting.contains { plan.existing[$0] != nil }
            let (given, all) = await ask(Conflict(name: name, existing: there, isFolder: isFolder, canReplace: replaceable, several: several, transfer: transfer))
            if all { plan.forAll = given }
            answer = given
        }
        switch answer {
        case .replace:
            // from now on it is this one: another of its name does not go over it
            plan.existing[name] = nil
            return (name, true)
        case .keepBoth:
            let free = Self.free(name, isFolder: isFolder, taken: plan.taken)
            plan.taken.insert(free.lowercased())
            return (free, false)
        case .skip: return nil
        case .cancel, nil: throw FileError(.cancelled, "cancelled")
        }
    }

    /// "name 2.ext", "name 3.ext" … (a folder's name has no extension); `taken` in lowercase: some servers do not tell the case.
    static func free(_ name: String, isFolder: Bool, taken: Set<String>) -> String {
        var (stem, ending) = (name, "")
        if !isFolder, let dot = name.lastIndex(of: "."), dot != name.startIndex { (stem, ending) = (String(name[..<dot]), String(name[dot...])) }
        var number = 2
        while taken.contains("\(stem) \(number)\(ending)".lowercased()) { number += 1 }
        return "\(stem) \(number)\(ending)"
    }

    func ask(_ conflict: Conflict) async -> (ConflictAnswer, Bool) {
        if closed { return (.cancel, true) }
        return await withCheckedContinuation { continuation in
            questions.append((conflict, continuation))
            self.conflict = questions[0].conflict
        }
    }

    /// `id`: the question meant (nil: the one that is shown); one answered already is left alone.
    func answerConflict(_ answer: ConflictAnswer, forAll: Bool = false, to id: UUID? = nil) {
        let id = id ?? conflict?.id
        guard let index = questions.firstIndex(where: { $0.conflict.id == id }) else { return }
        let question = questions.remove(at: index)
        conflict = questions.first?.conflict
        question.waiter.resume(returning: (answer, forAll))
    }

    /// The transfer is stopped: nobody waits for its answer.
    func dropQuestions(of transfer: UUID) {
        for question in questions where question.conflict.transfer == transfer { answerConflict(.cancel, to: question.conflict.id) }
    }

    // MARK: - the sheets of the connection (as TerminalModel and SessionModel)

    private func answerAll() {
        answerCredentials(nil)
        answerPassphrase(nil)
        answerHostKey(.cancel)
        answerCertificate(.cancel)
        while !questions.isEmpty { answerConflict(.cancel, forAll: true) }
    }

    fileprivate func askCredentials(_ request: CredentialRequest, generation: Int) async -> Credentials? {
        guard isCurrent(generation) else { return nil }
        // once more after a failure: what was typed already, once (a refusal asks again)
        if !request.failed, let given, request.need.contains(.password) ? !given.password.isEmpty : !given.userName.isEmpty { return given }
        return await withCheckedContinuation { continuation in
            credentialWaiter?.resume(returning: nil)
            credentialWaiter = continuation
            credentialPrompt = SessionModel.CredentialPrompt(request: request, canRemember: context.canRemember)
        }
    }

    func answerCredentials(_ answer: Credentials?) {
        credentialPrompt = nil
        guard let waiter = credentialWaiter else { return }
        credentialWaiter = nil
        if let answer {
            var kept = given ?? Credentials(userName: "", password: "")
            if !answer.userName.isEmpty { kept.userName = answer.userName }
            if !answer.password.isEmpty { kept.password = answer.password }
            if !answer.domain.isEmpty { kept.domain = answer.domain }
            given = kept
            if answer.remember, context.canRemember, let id = context.connectionID, !answer.password.isEmpty {
                context.vault.setPassword(answer.password, for: id)
            }
        }
        waiter.resume(returning: answer)
    }

    fileprivate func askPassphrase(failed: Bool, generation: Int) async -> String? {
        guard isCurrent(generation) else { return nil }
        if !failed, let givenPassphrase { return givenPassphrase }
        let answer: (String, Bool)? = await withCheckedContinuation { continuation in
            passphraseWaiter?.resume(returning: nil)
            passphraseWaiter = continuation
            passphrasePrompt = TerminalModel.PassphrasePrompt(failed: failed, keyName: context.keyName)
        }
        guard let (passphrase, remember) = answer else { return nil }
        givenPassphrase = passphrase
        if remember, context.canRemember, let id = context.connectionID { context.vault.setPassphrase(passphrase, for: id) }
        return passphrase
    }

    /// nil: "Abbrechen" – without the key, the password may still do.
    func answerPassphrase(_ answer: (passphrase: String, remember: Bool)?) {
        passphrasePrompt = nil
        guard let waiter = passphraseWaiter else { return }
        passphraseWaiter = nil
        waiter.resume(returning: answer.map { ($0.passphrase, $0.remember) })
    }

    fileprivate func decide(_ key: FileHostKey, generation: Int) async -> TrustDecision {
        await decide(host: key.host, port: key.port, sha256: key.sha256, subject: key.algorithm, scheme: TerminalModel.knownHostsScheme, generation: generation) { kind in
            await withCheckedContinuation { continuation in
                hostKeyWaiter?.resume(returning: .cancel)
                hostKeyWaiter = continuation
                let key = SSHHostKey(host: key.host, port: key.port, algorithm: key.algorithm, sha256: key.sha256, fingerprint: key.fingerprint, publicKey: "")
                hostKeyPrompt = TerminalModel.HostKeyPrompt(key: key, kind: kind)
            }
        }
    }

    fileprivate func decide(_ certificate: CertificateInfo, generation: Int) async -> TrustDecision {
        await decide(host: certificate.host, port: certificate.port, sha256: certificate.sha256, subject: certificate.subject, scheme: "", generation: generation) { kind in
            await withCheckedContinuation { continuation in
                certificateWaiter?.resume(returning: .cancel)
                certificateWaiter = continuation
                certificatePrompt = SessionModel.CertificatePrompt(certificate: certificate, kind: kind)
            }
        }
    }

    /// Trust on first use: known silently, unknown asks, changed warns.
    private func decide(host: String, port: Int, sha256: String, subject: String, scheme: String, generation: Int,
                        ask: (SessionModel.CertificatePrompt.Kind) async -> SessionModel.CertificateAnswer) async -> TrustDecision {
        guard isCurrent(generation) else { return .reject }
        let fingerprint = KnownHosts.normalized(sha256)
        let kind: SessionModel.CertificatePrompt.Kind
        switch context.knownHosts.verdict(host: host, port: port, sha256: sha256, scheme: scheme) {
        case .known: return .trustAndRemember
        case .unknown:
            if trustedOnce.contains(fingerprint) { return .trustOnce }
            kind = .unknown
        case .changed(let previous): kind = .changed(previous: previous)
        }
        switch await ask(kind) {
        case .trust:
            context.knownHosts.trust(host: host, port: port, sha256: sha256, subject: subject, scheme: scheme)
            return .trustAndRemember
        case .once:
            trustedOnce.insert(fingerprint)
            return .trustOnce
        case .cancel: return .reject
        }
    }

    func answerHostKey(_ answer: SessionModel.CertificateAnswer) {
        hostKeyPrompt = nil
        guard let waiter = hostKeyWaiter else { return }
        hostKeyWaiter = nil
        waiter.resume(returning: answer)
    }

    func answerCertificate(_ answer: SessionModel.CertificateAnswer) {
        certificatePrompt = nil
        guard let waiter = certificateWaiter else { return }
        certificateWaiter = nil
        waiter.resume(returning: answer)
    }
}

/// What a file system asks, for one connection of the model (one replaced or closed gets no answer any more).
private final class FilesHost: FileHost, @unchecked Sendable {
    private weak var model: FilesModel?
    private let generation: Int

    @MainActor
    init(model: FilesModel, generation: Int) {
        self.model = model
        self.generation = generation
    }

    func credentials(_ request: CredentialRequest) async -> Credentials? { await model?.askCredentials(request, generation: generation) }
    func passphrase(failed: Bool) async -> String? { await model?.askPassphrase(failed: failed, generation: generation) }
    func trust(_ key: FileHostKey) async -> TrustDecision { await model?.decide(key, generation: generation) ?? .reject }
    func trust(_ certificate: CertificateInfo) async -> TrustDecision { await model?.decide(certificate, generation: generation) ?? .reject }
}

extension FileError {
    /// In the person's language: what is wrong; the server's own words where only they say it.
    var words: String {
        if let reason { return reason.words }
        switch kind {
        case .signIn: return String(localized: "The sign-in was refused. Check the user name and password.")
        case .certificate: return String(localized: "The server was not trusted.")
        case .network: return String(localized: "The server cannot be reached.")
        case .notFound: return String(localized: "This is no longer there.")
        case .denied: return String(localized: "You may not do that here.")
        case .exists: return String(localized: "Something of this name is already there.")
        case .full: return String(localized: "The server has no space left.")
        case .invalidName: return String(localized: "The server does not take this name.")
        case .readOnly: return String(localized: "Nothing may be changed here.")
        case .cancelled: return String(localized: "Canceled.")
        case .signedOut: return String(localized: "The MatGate signed this device out.")
        case .unsupported: return message.isEmpty ? String(localized: "This does not work with this server.") : String(localized: "This does not work with this server: \(message)")
        case .other: return message.isEmpty ? String(localized: "The server refused it.") : message
        }
    }
}
