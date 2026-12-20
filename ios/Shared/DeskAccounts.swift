import Foundation

/// A desk server as this device knows it (MatGate Desktop `DeskAccount`): found by its info, signed in through the browser; the device token lives
/// in the keychain (`info.schmoldt.matgate.matgate`, account `desk:<id>`), never in the file. Per device: it does not sync.
struct DeskAccount: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    /// A name for people ("Support Büro"); the server's own name when the person leaves it empty.
    var name: String
    /// https://desk.example.com
    var serverUrl: String
    /// "matgate" or "matdesk".
    var kind: String
    var version: String
    var features: [String]
    var userName: String
    var displayName: String
    /// This device on the server; nil: not signed in.
    var deviceId: String?

    init(id: UUID = UUID(), name: String, serverUrl: String, kind: String = "", version: String = "", features: [String] = [], userName: String = "",
         displayName: String = "", deviceId: String? = nil) {
        self.id = id; self.name = name; self.serverUrl = serverUrl; self.kind = kind; self.version = version; self.features = features
        self.userName = userName; self.displayName = displayName; self.deviceId = deviceId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        serverUrl = try c.decodeIfPresent(String.self, forKey: .serverUrl) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? ""
        features = try c.decodeIfPresent([String].self, forKey: .features) ?? []
        userName = try c.decodeIfPresent(String.self, forKey: .userName) ?? ""
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        deviceId = try c.decodeIfPresent(String.self, forKey: .deviceId)
    }

    var isSignedIn: Bool { deviceId != nil }
    var server: URL? { URL(string: serverUrl) }
    /// The server knows "Nur ansehen" and "Steuerung anfordern".
    var canViewOnly: Bool { features.contains(DeskAPI.featureViewMode) }
    var hasComputers: Bool { features.contains(DeskAPI.featureComputers) }
    var listsInvites: Bool { features.contains(DeskAPI.featureInvites) }
    /// "MatGate-Server" / "MatDesk".
    var kindName: String {
        switch kind {
        case "matgate": return String(localized: "MatGate server")
        case "matdesk": return "MatDesk"
        default: return String(localized: "Desk server")
        }
    }
    /// The host of the address, for the section's title ("MatDesk · desk.example.com").
    var host: String { server?.host ?? serverUrl }

    static func tokenAccount(_ id: UUID) -> String { "desk:" + id.uuidString.lowercased() }
}

/// The desk servers of this device: `desk-accounts.json` in the app group's folder, the tokens in the keychain. An actor: one writer.
actor DeskAccounts {
    private let file: URL
    private let secrets: SecretStore
    private let session: URLSession
    private var accounts: [DeskAccount] = []

    init(folder: URL, secrets: SecretStore, session: URLSession = MatgateAPI.session) {
        file = folder.appendingPathComponent("desk-accounts.json")
        self.secrets = secrets
        self.session = session
        if let data = try? Data(contentsOf: file), let read = try? JSONDecoder().decode([DeskAccount].self, from: data) {
            accounts = read
        }
    }

    func all() -> [DeskAccount] {
        accounts.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func account(_ id: UUID) -> DeskAccount? {
        accounts.first { $0.id == id }
    }

    func token(_ id: UUID) -> String? {
        guard account(id)?.isSignedIn == true else { return nil }
        return secrets.read(DeskAccount.tokenAccount(id))
    }

    func api(_ id: UUID) -> DeskAPI? {
        guard let account = account(id), let server = account.server else { return nil }
        return DeskAPI(server: server, token: token(id), session: session)
    }

    /// Adds a server (or changes the name): the address normalised and asked now; the name falls back to the server's own.
    func add(address: String, name: String) async throws -> DeskAccount {
        let url = try DeskAPI.normalize(address)
        if accounts.contains(where: { $0.serverUrl.caseInsensitiveCompare(url.absoluteString) == .orderedSame }) {
            throw DeskError.alreadySetUp
        }
        let info = try await DeskAPI(server: url, session: session).info()
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        let account = DeskAccount(name: trimmed.isEmpty ? (info.name.isEmpty ? url.host ?? url.absoluteString : info.name) : trimmed,
                                  serverUrl: url.absoluteString, kind: info.kind, version: info.version, features: info.features)
        // the actor was free while the server answered
        if accounts.contains(where: { $0.serverUrl.caseInsensitiveCompare(url.absoluteString) == .orderedSame }) {
            throw DeskError.alreadySetUp
        }
        accounts.append(account)
        try save()
        return account
    }

    /// Asks the server again what it is (kind, version and features follow it; the name stays).
    @discardableResult
    func recheck(_ id: UUID) async throws -> DeskAccount? {
        guard let account = account(id), let server = account.server else { return nil }
        let info = try await DeskAPI(server: server, session: session).info()
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { return nil }
        accounts[index].kind = info.kind
        accounts[index].version = info.version
        accounts[index].features = info.features
        try save()
        return accounts[index]
    }

    func rename(_ id: UUID, to name: String) throws {
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        guard !trimmed.isEmpty else { return }
        accounts[index].name = trimmed
        try save()
    }

    /// The end of the sign-in: the token into the keychain, the person and the device into the file.
    func signedIn(_ id: UUID, answer: DeskTokenAnswer) throws {
        guard let index = accounts.firstIndex(where: { $0.id == id }), let token = answer.token else { return }
        secrets.write(token, account: DeskAccount.tokenAccount(id))
        accounts[index].deviceId = answer.deviceId ?? UUID().uuidString.lowercased()
        accounts[index].userName = answer.user?.userName ?? ""
        accounts[index].displayName = answer.user?.displayName ?? ""
        try save()
    }

    /// The server said 401: the device was signed out over there. The token goes; the account stays, signed out.
    func markSignedOut(_ id: UUID) {
        secrets.delete(DeskAccount.tokenAccount(id))
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        accounts[index].deviceId = nil
        accounts[index].displayName = ""
        try? save()
    }

    /// Signs this device out there (best effort) and forgets the token.
    func signOut(_ id: UUID) async {
        if let api = api(id), api.token != nil {
            await api.logout()
        }
        markSignedOut(id)
    }

    func remove(_ id: UUID) async {
        await signOut(id)
        accounts.removeAll { $0.id == id }
        try? save()
    }

    /// DEBUG: an invented server of the screenshots (`MATGATE_DEMO`), signed in.
    func seed(_ account: DeskAccount, token: String) {
        accounts.removeAll { $0.id == account.id }
        accounts.append(account)
        secrets.write(token, account: DeskAccount.tokenAccount(account.id))
        try? save()
    }

    private func save() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(accounts).write(to: file, options: .atomic)
    }
}
