import Foundation

// Desk (docs/MATGATE.md › 18; MatGate Desktop `DeskServers.cs`, `Models/DeskAccount.cs`, Matgate's Mat.Remote.Contracts/Desk): a computer reached by its
// Desk-ID on a desk server – a MatGate server from 0.66 on or a MatDesk – that speaks the Desk-API v1. The server is found by `GET /app/api/desk/info`,
// this device signs in there in the browser (PKCE, `client_id=thixdesk`: the Desk-API takes the token of no other app; `DeskSignIn`), the token lives
// in the keychain. The waiting hosts, the saved computers and the invitations are the API's lists; the session is MatgateScreen's desk mode.

/// `GET /app/api/desk/info` (anonymous).
struct DeskInfo: Codable, Equatable, Sendable {
    var api: Int
    var kind: String
    var name: String
    var version: String
    var quickDesk: Bool
    var features: [String]
    var quickDeskMode: String?

    init(api: Int = 1, kind: String, name: String, version: String, quickDesk: Bool = true, features: [String] = [], quickDeskMode: String? = nil) {
        self.api = api; self.kind = kind; self.name = name; self.version = version; self.quickDesk = quickDesk; self.features = features
        self.quickDeskMode = quickDeskMode
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decodeIfPresent(Int.self, forKey: .api) ?? 0
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? ""
        quickDesk = try c.decodeIfPresent(Bool.self, forKey: .quickDesk) ?? false
        features = try c.decodeIfPresent([String].self, forKey: .features) ?? []
        quickDeskMode = try c.decodeIfPresent(String.self, forKey: .quickDeskMode)
    }
}

/// A host the person may see (`GET /app/api/desk/sessions`): a QuickDesk waiting ("quick") or an installed device ("device").
struct DeskSessionEntry: Codable, Equatable, Sendable, Identifiable {
    var deskId: String
    var name: String
    var os: String
    var kind: String
    var since: Date?
    /// The note of the invitation it came with.
    var invite: String?
    var busy: Bool
    var viewMode: Bool
    var activeMode: String?
    /// Who is connected or asking right now (step 16).
    var takenBy: String?
    var designId: String?
    var link: String?

    var id: String { deskId }

    init(deskId: String, name: String, os: String = "", kind: String = "quick", since: Date? = nil, invite: String? = nil, busy: Bool = false,
         viewMode: Bool = false, activeMode: String? = nil, takenBy: String? = nil, designId: String? = nil, link: String? = nil) {
        self.deskId = deskId; self.name = name; self.os = os; self.kind = kind; self.since = since; self.invite = invite; self.busy = busy
        self.viewMode = viewMode; self.activeMode = activeMode; self.takenBy = takenBy; self.designId = designId; self.link = link
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deskId = try c.decodeIfPresent(String.self, forKey: .deskId) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        os = try c.decodeIfPresent(String.self, forKey: .os) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        since = DeskJSON.date(try c.decodeIfPresent(String.self, forKey: .since))
        invite = try c.decodeIfPresent(String.self, forKey: .invite)
        busy = try c.decodeIfPresent(Bool.self, forKey: .busy) ?? false
        viewMode = try c.decodeIfPresent(Bool.self, forKey: .viewMode) ?? false
        activeMode = try c.decodeIfPresent(String.self, forKey: .activeMode)
        takenBy = try c.decodeIfPresent(String.self, forKey: .takenBy)
        designId = try c.decodeIfPresent(String.self, forKey: .designId)
        link = try c.decodeIfPresent(String.self, forKey: .link)
    }

    /// A QuickDesk host waiting for a supporter (the queue): not an installed device.
    var isWaiting: Bool { kind != "device" }
}

/// A saved computer of the account (`GET /app/api/desk/computers`, feature "computers"): only what the list shows; the rest of the record stays on
/// the server.
struct DeskSavedComputer: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var deskId: String
    var name: String
    var note: String?
    var groupId: String?
    /// The wish "view" / "control" of its own settings (nil: the levels below).
    var mode: String?

    init(id: String, deskId: String, name: String, note: String? = nil, groupId: String? = nil, mode: String? = nil) {
        self.id = id; self.deskId = deskId; self.name = name; self.note = note; self.groupId = groupId; self.mode = mode
    }

    private enum CodingKeys: String, CodingKey { case id, deskId, name, note, groupId, settings }
    private struct Settings: Codable { var mode: String? }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString.lowercased()
        deskId = try c.decodeIfPresent(String.self, forKey: .deskId) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        note = try c.decodeIfPresent(String.self, forKey: .note)
        groupId = try c.decodeIfPresent(String.self, forKey: .groupId)
        mode = (try? c.decodeIfPresent(Settings.self, forKey: .settings))??.mode
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(deskId, forKey: .deskId)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(note, forKey: .note)
        try c.encodeIfPresent(groupId, forKey: .groupId)
        try c.encode(Settings(mode: mode), forKey: .settings)
    }
}

struct DeskComputerGroup: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var name: String
}

/// `GET /app/api/desk/computers`.
struct DeskComputerList: Codable, Equatable, Sendable {
    var computers: [DeskSavedComputer]
    var groups: [DeskComputerGroup]

    init(computers: [DeskSavedComputer] = [], groups: [DeskComputerGroup] = []) {
        self.computers = computers
        self.groups = groups
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        computers = try c.decodeIfPresent([DeskSavedComputer].self, forKey: .computers) ?? []
        groups = try c.decodeIfPresent([DeskComputerGroup].self, forKey: .groups) ?? []
    }
}

/// An invitation (`POST /app/api/desk/invites`; `GET` lists the ones that still count – feature "invites").
struct DeskInvite: Codable, Equatable, Sendable, Identifiable {
    var code: String
    var note: String?
    var expires: Date?
    var created: Date?
    /// Where the renamed QuickDesk comes from, per system ("windows", "mac" …): addresses of the server.
    var downloads: [String: String]

    var id: String { code }

    init(code: String, note: String? = nil, expires: Date? = nil, created: Date? = nil, downloads: [String: String] = [:]) {
        self.code = code; self.note = note; self.expires = expires; self.created = created; self.downloads = downloads
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.decodeIfPresent(String.self, forKey: .code) ?? ""
        note = try c.decodeIfPresent(String.self, forKey: .note)
        expires = DeskJSON.date(try c.decodeIfPresent(String.self, forKey: .expires))
        created = DeskJSON.date(try c.decodeIfPresent(String.self, forKey: .created))
        downloads = try c.decodeIfPresent([String: String].self, forKey: .downloads) ?? [:]
    }
}

/// `POST /app/api/token`: the device token, the device and the person.
struct DeskTokenAnswer: Decodable, Equatable, Sendable {
    struct User: Decodable, Equatable, Sendable {
        var userName: String?
        var displayName: String?
    }

    var token: String?
    var deviceId: String?
    var user: User?
}

enum DeskJSON {
    /// .NET writes moments with up to seven digits of a second and an offset; ISO 8601 with and without the fraction.
    static func date(_ text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: text) { return date }
        // more than three digits of a second: cut to three
        if let dot = text.firstIndex(of: "."), let end = text[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) {
            let digits = text[text.index(after: dot)..<end].prefix(3)
            return withFraction.date(from: String(text[..<dot]) + "." + digits + String(text[end...]))
        }
        return nil
    }
}

/// Why a desk server could not be used; the texts in the app's language.
enum DeskError: LocalizedError, Equatable {
    case invalidAddress
    case httpOnlyLocal
    case notDesk(String)
    case tooOld(Int)
    case unreachable
    case signedOut
    case forbidden
    case notFound
    case alreadySetUp
    case signInDeclined
    case signInFailed
    case server(Int)

    var errorDescription: String? {
        switch self {
        case .invalidAddress: return String(localized: "That is not an address (for example https://desk.example.com).")
        case .httpOnlyLocal: return String(localized: "Unencrypted addresses (http) only work for this device – please use https.")
        case .notDesk(let url): return String(localized: "No desk server answers at \(url) (MatGate server 0.66 or later, or MatDesk).")
        case .tooOld(let api): return String(localized: "This server speaks the Desk API \(api); MatGate needs at least version 1. Please update the server.")
        case .unreachable: return String(localized: "The desk server cannot be reached.")
        case .signedOut: return String(localized: "This device is no longer signed in at this desk server – please sign in again.")
        case .forbidden: return String(localized: "You may not do this on this desk server.")
        case .notFound: return String(localized: "The desk server does not know this (any more).")
        case .alreadySetUp: return String(localized: "This desk server is already set up.")
        case .signInDeclined: return String(localized: "The sign-in was canceled.")
        case .signInFailed: return String(localized: "The desk server did not accept the sign-in. Please sign in again.")
        case .server(let status): return String(localized: "The desk server answered with an error (\(status)).")
        }
    }
}

/// The Desk-API v1 of one server (Matgate `DeskApi`): the info, the token, the lists, the invitations.
struct DeskAPI: Sendable {
    /// The app the servers know (MatGate Desktop, MatDesk Desktop and QuickDesk register it): the Desk-API takes no other app's token.
    static let clientId = "thixdesk"
    static let infoPath = "/app/api/desk/info"
    static let sessionsPath = "/app/api/desk/sessions"
    static let invitesPath = "/app/api/desk/invites"
    static let computersPath = "/app/api/desk/computers"

    static let featureViewMode = "viewmode"
    static let featureComputers = "computers"
    static let featureInvites = "invites"

    let server: URL
    let token: String?
    let session: URLSession

    init(server: URL, token: String? = nil, session: URLSession = MatgateAPI.session) {
        self.server = server
        self.token = token
        self.session = session
    }

    /// "desk.example.com" or "https://desk.example.com/" → `https://desk.example.com` (MatGate Desktop `NormalizeServerUrl`): https only – plain http
    /// only for this device.
    static func normalize(_ text: String) throws -> URL {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw DeskError.invalidAddress }
        if !value.contains("://") { value = "https://" + value }
        guard var components = URLComponents(string: value), let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else {
            throw DeskError.invalidAddress
        }
        if scheme == "http" && !(host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".localhost")) {
            throw DeskError.httpOnlyLocal
        }
        components.scheme = scheme
        components.host = host.lowercased()
        components.query = nil
        components.fragment = nil
        while components.path.hasSuffix("/") { components.path.removeLast() }
        guard let url = components.url else { throw DeskError.invalidAddress }
        return url
    }

    /// "123 456 789" / "123-456-789" → "123456789"; nil when it is not nine digits.
    static func parseId(_ text: String) -> String? {
        let digits = text.filter { !$0.isWhitespace && $0 != "-" }
        return digits.count == 9 && digits.allSatisfy(\.isASCII) && digits.allSatisfy(\.isNumber) ? digits : nil
    }

    /// "123456789" → "123 456 789".
    static func formatId(_ id: String) -> String {
        guard id.count == 9 else { return id }
        let chars = Array(id)
        return String(chars[0..<3]) + " " + String(chars[3..<6]) + " " + String(chars[6..<9])
    }

    private func url(_ path: String) -> URL {
        var base = server.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        return URL(string: base + path)!
    }

    private func request(_ path: String, method: String = "GET", body: Data? = nil) -> URLRequest {
        var request = URLRequest(url: url(path))
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func send(_ request: URLRequest) async throws -> (Data, Int) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw DeskError.unreachable }
            return (data, http.statusCode)
        } catch let error as DeskError {
            throw error
        } catch {
            if (error as? URLError)?.code == .cancelled || error is CancellationError { throw CancellationError() }
            throw DeskError.unreachable
        }
    }

    private func check(_ status: Int) throws {
        switch status {
        case 200..<300: return
        case 401: throw DeskError.signedOut
        case 403: throw DeskError.forbidden
        case 404: throw DeskError.notFound
        default: throw DeskError.server(status)
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw DeskError.server(200)
        }
    }

    /// What the server is; refuses one that is no desk server or speaks less than the Desk-API v1.
    func info() async throws -> DeskInfo {
        var request = request(Self.infoPath)
        request.timeoutInterval = 10
        let (data, status) = try await send(request)
        guard (200..<300).contains(status), let info = try? JSONDecoder().decode(DeskInfo.self, from: data),
              !info.kind.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw DeskError.notDesk(server.absoluteString)
        }
        guard info.api >= 1 else { throw DeskError.tooOld(info.api) }
        return info
    }

    /// The end of the sign-in in the browser: the one-time code, with the PKCE verifier only this app knows, for the device token.
    func token(code: String, verifier: String, redirectUri: String) async throws -> DeskTokenAnswer {
        let body = try JSONSerialization.data(withJSONObject: ["code": code, "codeVerifier": verifier, "redirectUri": redirectUri])
        let (data, status) = try await send(request("/app/api/token", method: "POST", body: body))
        guard (200..<300).contains(status) else { throw status == 429 ? DeskError.server(429) : DeskError.signInFailed }
        let answer = try decode(DeskTokenAnswer.self, data)
        guard let token = answer.token, !token.isEmpty else { throw DeskError.signInFailed }
        return answer
    }

    func sessions() async throws -> [DeskSessionEntry] {
        let (data, status) = try await send(request(Self.sessionsPath))
        try check(status)
        return try decode([DeskSessionEntry].self, data)
    }

    func computers() async throws -> DeskComputerList {
        let (data, status) = try await send(request(Self.computersPath))
        try check(status)
        return try decode(DeskComputerList.self, data)
    }

    /// Saves a computer in the account's list (PUT with an id chosen here).
    func saveComputer(_ computer: DeskSavedComputer) async throws {
        let body = try JSONEncoder().encode(computer)
        let (_, status) = try await send(request(Self.computersPath + "/" + computer.id, method: "PUT", body: body))
        try check(status)
    }

    func deleteComputer(_ id: String) async throws {
        let (_, status) = try await send(request(Self.computersPath + "/" + id, method: "DELETE"))
        if status == 404 { return }
        try check(status)
    }

    func invites() async throws -> [DeskInvite] {
        let (data, status) = try await send(request(Self.invitesPath))
        try check(status)
        return try decode([DeskInvite].self, data)
    }

    func createInvite(note: String) async throws -> DeskInvite {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = try JSONSerialization.data(withJSONObject: trimmed.isEmpty ? [:] : ["note": trimmed])
        let (data, status) = try await send(request(Self.invitesPath, method: "POST", body: body))
        try check(status)
        return try decode(DeskInvite.self, data)
    }

    func deleteInvite(_ code: String) async throws {
        let (_, status) = try await send(request(Self.invitesPath + "/" + code, method: "DELETE"))
        if status == 404 { return }
        try check(status)
    }

    /// Signs the device out there (best effort).
    func logout() async {
        _ = try? await send(request("/app/api/logout", method: "POST"))
    }

    /// The address that opens an invitation for the person to be supported (the server's QuickDesk page with the code).
    func inviteLink(_ code: String) -> URL {
        url("/desk/quick/" + code)
    }
}
