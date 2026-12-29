import Foundation
import MatFiles
import MatKit
import Observation
import UIKit

/// The library, the Matgate accounts with the copies of their libraries, the trusted certificates and the sessions – one for the app, shared by every
/// window. Every change goes through the stores (`LibraryStore`, `MatgateAccounts`), then into what the views show.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel.live()

    let library: LibraryStore
    let accountStore: MatgateAccounts
    /// The desk servers (docs/MATGATE.md › 18).
    let deskStore: DeskAccounts
    let knownHosts: KnownHosts
    let vault: Vault
    let sessions = SessionManager()
    /// Cookies and stored data of the own websites, a store for each (docs/MATGATE.md › 17).
    let websiteData: WebsiteData
    /// Files and secrets of a test run that are thrown away (`MATGATE_RESET`, `MATGATE_DEMO`): nothing is kept in the defaults.
    let temporary: Bool

    private(set) var data = LibraryData()
    private(set) var accounts: [MatgateAccount] = []
    private(set) var matgateLibraries: [UUID: MatgateLibrary] = [:]
    /// The Matgates whose library is being read.
    private(set) var refreshing: Set<UUID> = []
    /// Why the library of a Matgate could not be read (shown in its section and its page).
    private(set) var problems: [UUID: String] = [:]
    private(set) var deskAccounts: [DeskAccount] = []
    /// The hosts each desk server lists (the queue: QuickDesk hosts waiting, and the installed devices), as last read.
    private(set) var deskSessions: [UUID: [DeskSessionEntry]] = [:]
    /// Why a desk server's lists could not be read.
    private(set) var deskProblems: [UUID: String] = [:]
    /// The first start is over ("Auf diesem Gerät loslegen", or a Matgate signed in).
    private(set) var started: Bool
    /// A message for the person (a Matgate signed this device out).
    var notice: String?
    /// The agents as they answered last, by the id of their entry; the one that is asked just now.
    var agents: [String: AgentAccess] = [:]
    var askingAgent: String?
    @ObservationIgnored var agentTask: Task<Void, Never>?
    /// A website or a database open in the web view or the database browser (full screen over the library; docs/MATGATE.md › 17).
    var browsing: BrowseTarget? {
        didSet {
            guard browsing?.id != oldValue?.id else { return }
            databaseBrowser?.own?.close()
            databaseBrowser = nil
        }
    }
    /// What the open database browser knows. Here, not in its view: a page of the system over it, or another layout of the window, makes the view go and come
    /// back, and neither ends a connection or a statement.
    @ObservationIgnored private var databaseBrowser: DatabaseBrowserModel?
    /// A statement runs in the own database that is open: closing it asks first.
    var runsStatement: Bool { databaseBrowser?.own?.statements.isEmpty == false }

    /// Connections opened by their address alone (Home's field): in no list, as long as the app runs.
    private var quick: [UUID: RemoteConnection] = [:]
    /// When a Matgate's connection was opened here last – its own list is the server's; an own connection knows it itself (`lastUsed`).
    private(set) var usedHere: [String: Date] = [:]
    private static let usedHereKey = "usedHere"

    private var lastRefresh: Date?
    private var loop: Task<Void, Never>?

    init(folder: URL, accountSecrets: SecretStore, vaultSecrets: SecretStore, temporary: Bool, started: Bool? = nil) {
        library = LibraryStore(folder: folder)
        accountStore = MatgateAccounts(folder: folder, secrets: accountSecrets)
        deskStore = DeskAccounts(folder: folder, secrets: accountSecrets)
        knownHosts = KnownHosts(folder: folder)
        vault = Vault(secrets: vaultSecrets)
        self.temporary = temporary
        websiteData = WebsiteData(defaults: temporary ? nil : AppGroup.defaults)
        self.started = started ?? AppGroup.defaults.bool(forKey: "started")
        if !temporary {
            usedHere = (AppGroup.defaults.dictionary(forKey: Self.usedHereKey) as? [String: Double] ?? [:]).mapValues(Date.init(timeIntervalSince1970:))
        }
        sessions.context = SessionContext.live(self)
    }

    var tree: LibraryTree {
        LibraryTree(library: data, accounts: accounts, matgate: matgateLibraries)
    }

    func tree(search: String) -> LibraryTree {
        LibraryTree(library: data, accounts: accounts, matgate: matgateLibraries, search: search)
    }

    /// What the stores have, into the views.
    func load() async {
        websiteData.finish()
        data = await library.read()
        accounts = await accountStore.all()
        matgateLibraries = await accountStore.libraries(of: accounts.map(\.id))
        deskAccounts = await deskStore.all()
        // the queues' counts at once (the badge), not only with the next refresh
        Task { [weak self] in
            guard let self else { return }
            for account in self.deskAccounts where account.isSignedIn { await self.refreshDesk(account.id) }
        }
        if !started && (!data.connections.isEmpty || accounts.contains(where: \.isSignedIn)) {
            markStarted()
        }
        shareWithWidgets()
    }

    /// "Auf diesem Gerät loslegen": an empty library, no account.
    func startLocal() {
        markStarted()
    }

    private func markStarted() {
        started = true
        if !temporary {
            AppGroup.defaults.set(true, forKey: "started")
        }
    }

    // MARK: - the own library

    /// Saves a connection; the password goes into the keychain only with "Im Schlüsselbund speichern" (off: a saved one is forgotten). A key of SSH
    /// or SFTP (`key`): `.set` keeps the text of the file in the keychain, `.remove` forgets it and its passphrase.
    @discardableResult
    func save(_ connection: RemoteConnection, password: String, keepPassword: Bool, key: KeyChange = .keep) async throws -> RemoteConnection {
        // ThixGate checks that a connection "über Matgate" names one of its accounts; a connection of ThixGate's library names ThixGate's accounts,
        // which this device does not have – MatGate keeps such fields as they are (it opens the connection directly)
        let before = data.connection(connection.id)
        let saved = try await library.save(connection, accounts: nil)
        if before?.protocolKind.isWebsite == true, !saved.protocolKind.isWebsite { websiteData.remove(saved.id) }
        if keepPassword {
            if !password.isEmpty {
                vault.setPassword(password, for: saved.id)
            }
        } else {
            vault.forgetPassword(saved.id)
        }
        switch key {
        case .keep: break
        case .set(let text): vault.setPrivateKey(text, for: saved.id)
        case .remove: vault.setPrivateKey(nil, for: saved.id)
        }
        data = await library.read()
        markStarted()
        return saved
    }

    /// The pointer mode a session chose for an own connection (MatGate's field; ThixGate leaves it alone).
    func setPointerMode(_ mode: String, of id: UUID) async {
        guard var connection = data.connection(id), connection.pointerMode != mode else { return }
        connection.pointerMode = mode
        _ = try? await library.save(connection, accounts: nil)
        data = await library.read()
    }

    func delete(connection id: UUID) async {
        let isWebsite = data.connection(id)?.protocolKind.isWebsite == true
        // (an iPad may show it in another window)
        if browsing?.connectionID == id { browsing = nil }
        try? await library.delete(connection: id)
        vault.forget(id)
        data = await library.read()
        if isWebsite { websiteData.remove(id) }
    }

    /// "Passwort speichern" in the sign-in of a website or a database: also the user name, which many of them do not have in the library yet.
    func rememberLogin(userName: String, password: String, domain: String? = nil, of id: UUID) async {
        guard var connection = data.connection(id) else { return }
        vault.setPassword(password, for: id)
        let before = connection
        if !userName.isEmpty { connection.userName = userName }
        if let domain, connection.protocolKind.hasDomain { connection.domain = domain }
        guard connection != before else { return }
        _ = try? await library.save(connection, accounts: nil)
        data = await library.read()
    }

    func toggleFavorite(_ id: UUID) async {
        guard let connection = data.connection(id) else { return }
        try? await library.setFavorite(id, !connection.isFavorite)
        data = await library.read()
    }

    @discardableResult
    func save(folder: RemoteFolder) async throws -> RemoteFolder {
        let saved = try await library.save(folder: folder)
        data = await library.read()
        return saved
    }

    func delete(folder id: UUID) async {
        try? await library.delete(folder: id)
        data = await library.read()
    }

    // MARK: - sessions

    /// Opens a session of a connection (or shows the one that runs), or its files in the window it was tapped in; `present: false` for a window of its own (a
    /// session only).
    func open(_ entry: ConnectionEntry, in files: FilesWindow, present: Bool = true) {
        stopAskingAgent()
        if case .matgate = entry, entry.isSupported { markUsedHere(entry.id) }
        if entry.protocolKind.isAgent {
            if case .matgate(let account, let item) = entry { openAgent(account, item, in: files) }
            return
        }
        if entry.opensInApp, case .matgate(let account, let item) = entry {
            browsing = BrowseTarget(account: account, item: item)
            return
        }
        if entry.opensInApp, case .local(let connection) = entry {
            browsing = BrowseTarget(connection)
        } else if entry.opensFiles {
            switch entry {
            case .local(let connection):
                files.open(FilesTarget(source: .local(connection.id), name: entry.name, protocolKind: entry.protocolKind), app: self)
            case .matgate(let account, let item):
                files.open(FilesTarget(source: .matgate(account: account, connection: item.id), name: entry.name, protocolKind: entry.protocolKind), app: self)
            }
        } else {
            guard let target = SessionTarget(entry) else { return }
            sessions.open(target, present: present)
        }
        if case .local(let connection) = entry {
            Task {
                try? await library.markUsed(connection.id)
                data = await library.read()
            }
        }
    }

    /// Connects to an address that is in no list; the same one again shows the session that runs.
    func connect(to address: QuickAddress, as kind: RemoteProtocol, in files: FilesWindow) {
        stopAskingAgent()
        var connection = address.connection(as: kind)
        if let known = quick.values.first(where: {
            $0.protocolKind == kind && $0.port == connection.port && $0.userName == connection.userName && $0.host.lowercased() == connection.host.lowercased()
                && $0.rootPath == connection.rootPath && $0.url == connection.url
        }) {
            connection = known
        }
        quick[connection.id] = connection
        if kind.isWebsite {
            browsing = BrowseTarget(connection)
            return
        }
        if kind.isFiles {
            files.open(FilesTarget(source: .local(connection.id), name: connection.name, protocolKind: kind), app: self)
            return
        }
        guard var target = SessionTarget(.local(connection)) else { return }
        target.quick = true
        sessions.open(target)
    }

    /// An own connection, or one opened by its address alone.
    func connection(_ id: UUID) -> RemoteConnection? {
        data.connection(id) ?? quick[id]
    }

    /// Where the files of an own connection are, with what the keychain has of its sign-in ("" = asked for when the server wants it).
    func fileTarget(for connection: RemoteConnection) -> FileTarget {
        let kind: FileTarget.Kind
        switch connection.protocolKind {
        case .ftp: kind = .ftp
        case .smb: kind = .smb
        case .webdav: kind = .webdav
        default: kind = .sftp
        }
        let hasKey = connection.protocolKind.hasKey
        return FileTarget(kind: kind, host: connection.host, port: connection.port, userName: connection.userName,
                          password: vault.password(for: connection.id) ?? "", domain: connection.protocolKind.hasDomain ? connection.domain : "",
                          rootPath: connection.rootPath, privateKey: hasKey ? vault.privateKey(for: connection.id) : nil,
                          passphrase: hasKey ? vault.passphrase(for: connection.id) : nil,
                          knownHostKey: kind == .sftp ? knownHosts.subject(host: connection.host, port: connection.effectivePort, scheme: TerminalModel.knownHostsScheme) : nil,
                          ignoreCertificate: connection.ignoreCertificate, ftpPlain: connection.ftpPlain == true)
    }

    /// When a connection was opened last, nil: never here.
    func lastUsed(_ entry: ConnectionEntry) -> Date? {
        entry.local?.lastUsed?.date ?? usedHere[entry.id]
    }

    /// The connections used last, the newest first; Home leaves out the favourites, they stand above already.
    func recent(_ tree: LibraryTree, limit: Int, favorites: Bool) -> [ConnectionEntry] {
        let used = tree.allConnections.map(\.entry).filter { favorites || !$0.isFavorite }.compactMap { entry in lastUsed(entry).map { (entry, $0) } }
        return used.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    /// The name one is greeted by: the first name of "Anna Beispiel" and of "Beispiel, Anna", as a server knows the person; empty: no server, or only an
    /// address.
    var firstName: String {
        let names = accounts.filter(\.isSignedIn).flatMap { [$0.displayName, $0.userName] } + deskAccounts.filter(\.isSignedIn).flatMap { [$0.displayName, $0.userName] }
        guard var name = names.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return "" }
        if let comma = name.firstIndex(of: ","), name.index(after: comma) < name.endIndex { name = String(name[name.index(after: comma)...]) }
        let first = name.split(separator: " ").first.map(String.init) ?? ""
        return first.contains("@") ? "" : first
    }

    private func markUsedHere(_ id: String) {
        usedHere[id] = Date()
        // what was opened long ago is no longer "last used"
        if usedHere.count > 50, let oldest = usedHere.min(by: { $0.value < $1.value })?.key { usedHere[oldest] = nil }
        if !temporary { AppGroup.defaults.set(usedHere.mapValues(\.timeIntervalSince1970), forKey: Self.usedHereKey) }
    }

    /// The database browser of what is open, the same one until it is left; nil: signed out, gone, or left meanwhile.
    func databaseBrowser(for target: BrowseTarget) async -> DatabaseBrowserModel? {
        if let databaseBrowser, databaseBrowser.target.id == target.id { return databaseBrowser }
        let source = await dataSource(for: target)
        if let databaseBrowser, databaseBrowser.target.id == target.id { return databaseBrowser }
        guard let source, browsing?.id == target.id else { return nil }
        let model = DatabaseBrowserModel(target: target, source: source) { [weak self] in self?.dataSignedOut(target) }
        databaseBrowser = model
        return model
    }

    /// The data API of a Matgate's connection: its server and the device token (nil: signed out) – or the engine of an own database (nil: gone). The demo's
    /// invented Matgate has its own invented answers.
    func dataSource(for target: BrowseTarget) async -> MatgateDataSource? {
        guard case .matgate(let accountID, let item) = target.source else { return target.connectionID.flatMap(ownDatabase) }
        #if DEBUG
        if accountID == DebugHooks.demoAccountID { return DemoData(connection: item.id) }
        #endif
        guard let account = await accountStore.account(accountID), let server = account.server,
              let token = await accountStore.token(accountID) else { return nil }
        return MatgateDataAPI(server: server, token: token, connection: item.id)
    }

    /// The database browser or the web view met a 401 without `needsLogin`: Matgate signed this device out – the library says so.
    func dataSignedOut(_ target: BrowseTarget) {
        guard browsing?.id == target.id else { return }
        browsing = nil
        if case .matgate(let account, _) = target.source { Task { await refresh(account) } }
    }

    // MARK: - Matgate

    /// A sign-in finished: a new account (or the same one with the new token), its library read at once. The token is kept even when `me` cannot
    /// be read right now (`MatgateAccounts.signIn`): the device is listed in Matgate from this moment.
    func signedIn(server: URL, token: String, accountName: String? = nil, version: String) async throws {
        let account = try await accountStore.signIn(server: server, token: token, accountName: accountName, version: version)
        markStarted()
        accounts = await accountStore.all()
        await refresh(account.id)
    }

    func rename(account id: UUID, to name: String) async {
        try? await accountStore.rename(id, to: name)
        accounts = await accountStore.all()
    }

    func signOut(_ id: UUID) async {
        await accountStore.signOut(id)
        await reloadAccounts()
    }

    func remove(account id: UUID) async {
        await accountStore.remove(id)
        await reloadAccounts()
    }

    private func reloadAccounts() async {
        accounts = await accountStore.all()
        matgateLibraries = await accountStore.libraries(of: accounts.map(\.id))
    }

    /// Reads the library of one Matgate (304 keeps the copy; 401 signs the account out here).
    func refresh(_ id: UUID) async {
        #if DEBUG
        // the invented Matgate of the screenshots has no server to ask
        if id == DebugHooks.demoAccountID { return }
        #endif
        guard !refreshing.contains(id) else { return }
        refreshing.insert(id)
        defer { refreshing.remove(id) }
        do {
            let fresh = try await accountStore.refresh(id)
            matgateLibraries[id] = fresh
            problems[id] = nil
        } catch MatgateError.signedOut {
            let name = accounts.first { $0.id == id }?.name ?? "MatGate"
            notice = String(localized: "“\(name)” signed this device out. Sign in again to see its connections.")
            problems[id] = nil
        } catch {
            problems[id] = error.localizedDescription
        }
        await reloadAccounts()
    }

    // MARK: - the connections of a Matgate (docs/MATGATE.md › 20)

    /// Whether the person may keep a new connection on this Matgate.
    func canCreate(on account: UUID) -> Bool {
        accounts.first { $0.id == account }?.isSignedIn == true && matgateLibraries[account]?.user.canCreate == true
    }

    /// The Matgates a new connection may be kept on, by name.
    var creatable: [MatgateAccount] {
        accounts.filter { canCreate(on: $0.id) }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Makes (`id` nil) or changes a connection of a Matgate. Every list has it when this returns; the library is read again behind it.
    func save(_ change: MatgateConnectionChange, as id: UUID?, on account: UUID) async throws {
        try await changing(account) {
            #if DEBUG
            if account == DebugHooks.demoAccountID {
                if DebugHooks.flag("EDIT_SLOW") { try await Task.sleep(nanoseconds: 8_000_000_000) }
                return await accountStore.put(try DemoMatgate.save(change, as: id, in: matgateLibraries[account] ?? MatgateLibrary()), on: account)
            }
            #endif
            try await accountStore.save(change, as: id, on: account)
        }
    }

    /// Deletes a connection of a Matgate – for everybody who uses it.
    func delete(_ item: MatgateConnectionItem, on account: UUID) async throws {
        try await changing(account) {
            #if DEBUG
            if account == DebugHooks.demoAccountID { return await accountStore.drop(item.id, on: account) }
            #endif
            try await accountStore.delete(item.id, on: account)
        }
    }

    private func changing(_ account: UUID, _ change: () async throws -> Void) async throws {
        // also refused or broken off: only the library says what the server has now
        defer {
            Task {
                while refreshing.contains(account) { try? await Task.sleep(nanoseconds: 100_000_000) }
                if accounts.first(where: { $0.id == account })?.isSignedIn == true { await refresh(account) }
            }
        }
        do {
            try await change()
        } catch {
            await reloadAccounts()
            throw error
        }
        await reloadAccounts()
    }

    /// The libraries of every signed-in Matgate: at the start, on returning to the app (at most once a minute), pulled to refresh (`force`) and
    /// every 5 minutes while the app is in front.
    func refreshAll(force: Bool = false) async {
        if !force, let lastRefresh, Date().timeIntervalSince(lastRefresh) < 60 {
            return
        }

        lastRefresh = Date()
        for account in accounts where account.isSignedIn {
            await refresh(account.id)
        }
        for account in deskAccounts where account.isSignedIn {
            await refreshDesk(account.id)
        }
    }

    // MARK: - servers (Settings › Server: a MatGate and a desk server with the same address are one)

    var servers: [ServerEntry] { ServerEntry.all(matgates: accounts, desks: deskAccounts) }

    func rename(_ server: ServerEntry, to name: String) async {
        if let matgate = server.matgate { await rename(account: matgate.id, to: name) }
        if let desk = server.desk { await renameDesk(desk.id, to: name) }
    }

    func signOut(_ server: ServerEntry) async {
        if let matgate = server.matgate, matgate.isSignedIn { await signOut(matgate.id) }
        if let desk = server.desk, desk.isSignedIn { await signOutDesk(desk.id) }
    }

    func remove(_ server: ServerEntry) async {
        if let matgate = server.matgate { await remove(account: matgate.id) }
        if let desk = server.desk { await removeDesk(desk.id) }
    }

    /// The sign-in for the remote support of a server, in the browser. A server without its desk part gets it now – and loses it again when nobody signed in.
    func signInDesk(_ server: ServerEntry) async throws {
        var account = server.desk
        if account == nil { account = try await addDesk(address: server.serverUrl, name: server.name) }
        guard let account, let url = account.server else { return }
        #if DEBUG
        // the tests have nobody who would answer the browser
        if DebugHooks.flag("NO_BROWSER") { return }
        #endif
        do {
            let answer = try await DeskSignIn.run(server: url, deviceName: UIDevice.current.name)
            try await deskSignedIn(account.id, answer: answer)
        } catch {
            if server.desk == nil { await removeDesk(account.id) }
            throw error
        }
    }

    // MARK: - desk servers (docs/MATGATE.md › 18)

    /// Adds a desk server (its address asked now); the sign-in follows.
    @discardableResult
    func addDesk(address: String, name: String) async throws -> DeskAccount {
        let account = try await deskStore.add(address: address, name: name)
        deskAccounts = await deskStore.all()
        markStarted()
        return account
    }

    /// The sign-in in the browser (`DeskSignIn`) ended with a token.
    func deskSignedIn(_ id: UUID, answer: DeskTokenAnswer) async throws {
        try await deskStore.signedIn(id, answer: answer)
        deskAccounts = await deskStore.all()
        await refreshDesk(id)
    }

    func signOutDesk(_ id: UUID) async {
        await deskStore.signOut(id)
        deskSessions[id] = nil
        deskAccounts = await deskStore.all()
    }

    func removeDesk(_ id: UUID) async {
        await deskStore.remove(id)
        deskSessions[id] = nil
        deskProblems[id] = nil
        deskAccounts = await deskStore.all()
    }

    func renameDesk(_ id: UUID, to name: String) async {
        try? await deskStore.rename(id, to: name)
        deskAccounts = await deskStore.all()
    }

    /// A desk server said 401 (a list or a session): the token goes, the account stays and asks to sign in again.
    func deskSignedOut(_ id: UUID) async {
        await deskStore.markSignedOut(id)
        deskSessions[id] = nil
        deskAccounts = await deskStore.all()
        let name = deskAccounts.first { $0.id == id }?.name ?? "MatDesk"
        notice = String(localized: "“\(name)” signed this device out. Sign in again to see its computers.")
    }

    /// The API of a signed-in desk server (nil: signed out or gone).
    func deskAPI(_ id: UUID) async -> DeskAPI? {
        #if DEBUG
        if id == DebugHooks.demoDeskID { return nil }
        #endif
        guard await deskStore.token(id) != nil else { return nil }
        return await deskStore.api(id)
    }

    /// Reads the hosts a desk server lists (the queue's badge).
    func refreshDesk(_ id: UUID) async {
        #if DEBUG
        if id == DebugHooks.demoDeskID {
            deskSessions[id] = DemoLibrary.deskSessions()
            return
        }
        #endif
        guard let api = await deskAPI(id) else { return }
        do {
            deskSessions[id] = try await api.sessions()
            deskProblems[id] = nil
        } catch DeskError.signedOut {
            await deskSignedOut(id)
        } catch is CancellationError {
        } catch {
            deskProblems[id] = error.localizedDescription
        }
    }

    /// The hosts waiting in a desk server's queue (QuickDesk, nobody connected yet).
    func deskQueue(_ id: UUID) -> [DeskSessionEntry] {
        (deskSessions[id] ?? []).filter { $0.isWaiting }
    }

    /// Opens a session with a computer of a desk server (or shows the one that runs).
    func openDesk(_ account: DeskAccount, deskId: String, name: String, mode: String = "control", present: Bool = true) {
        let title = name.trimmingCharacters(in: .whitespaces).isEmpty ? DeskAPI.formatId(deskId) : name
        let wanted = account.canViewOnly ? mode : "control"
        stopAskingAgent()
        sessions.open(SessionTarget(deskAccount: account.id, deskId: deskId, name: title, mode: wanted), present: present)
    }


    func becameActive() {
        sessions.enterForeground()
        loop?.cancel()
        loop = Task { [weak self] in
            await self?.refreshAll()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 300 * 1_000_000_000)
                guard !Task.isCancelled else { return }
                await self?.refreshAll(force: true)
            }
        }
    }

    func wentToBackground() {
        sessions.enterBackground()
        shareWithWidgets()
        loop?.cancel()
        loop = nil
    }
}

extension AppModel {
    /// The model of the app as it runs: the app group and the keychain – or, in DEBUG, what the tests ask for (`MATGATE_RESET`, `MATGATE_DEMO`,
    /// `MATGATE_SERVER` + `MATGATE_TOKEN`, `MATGATE_KEEP`).
    static func live() -> AppModel {
        #if DEBUG
        if let model = DebugHooks.model() {
            return model
        }
        #endif
        return AppModel(folder: AppGroup.folder, accountSecrets: AppGroup.matgateKeychain, vaultSecrets: AppGroup.vaultKeychain, temporary: false)
    }
}

/// What saving a connection does with its SSH key in the keychain.
enum KeyChange: Equatable {
    case keep
    /// The text of a key file (imported or pasted).
    case set(String)
    case remove

    /// "Schlüssel entfernen": one just taken in the form goes first – the one kept before is still there and stays; without such a one, that one goes.
    var removed: KeyChange {
        if case .set = self { return .keep }
        return .remove
    }
}
