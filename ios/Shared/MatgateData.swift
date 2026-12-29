import Foundation

/// A value of a database's answer: Matgate sends text or null (`DatabaseGateway` formats every value); a number or a truth value is read as text too.
struct DatabaseValue: Decodable, Hashable, Sendable {
    var text: String?

    init(_ text: String?) {
        self.text = text
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            text = nil
        } else if let string = try? container.decode(String.self) {
            text = string
        } else if let number = try? container.decode(Double.self) {
            text = number.rounded() == number && abs(number) < 1e15 ? String(Int64(number)) : String(number)
        } else if let flag = try? container.decode(Bool.self) {
            text = flag ? "true" : "false"
        } else {
            text = nil
        }
    }
}

/// A table or a view of a database (`GET objects`).
struct DatabaseObject: Decodable, Hashable, Identifiable, Sendable {
    var schema = ""
    var name = ""
    /// "table" or "view".
    var kind = ""

    var id: String { schema + "." + name }
    var isView: Bool { kind.lowercased() == "view" }

    init(schema: String, name: String, kind: String) {
        self.schema = schema
        self.name = name
        self.kind = kind
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decodeIfPresent(String.self, forKey: .schema) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
    }

    enum CodingKeys: String, CodingKey { case schema, name, kind }
}

/// One result: columns and rows (`rows` of a table, or one statement of a query).
struct DatabaseResult: Decodable, Hashable, Sendable {
    var columns: [String] = []
    var rows: [[DatabaseValue]] = []
    /// Rows changed by a statement that returns none.
    var affected: Int?
    /// Matgate stopped reading at its limit.
    var truncated = false
    var elapsedMs: Int?
    /// All rows of the table (only `rows`).
    var total: Int?

    init(columns: [String] = [], rows: [[DatabaseValue]] = [], affected: Int? = nil, truncated: Bool = false, elapsedMs: Int? = nil, total: Int? = nil) {
        self.columns = columns
        self.rows = rows
        self.affected = affected
        self.truncated = truncated
        self.elapsedMs = elapsedMs
        self.total = total
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        columns = try c.decodeIfPresent([String].self, forKey: .columns) ?? []
        rows = try c.decodeIfPresent([[DatabaseValue]].self, forKey: .rows) ?? []
        affected = try? c.decodeIfPresent(Int.self, forKey: .affected)
        truncated = (try? c.decodeIfPresent(Bool.self, forKey: .truncated)) ?? false
        elapsedMs = try? c.decodeIfPresent(Int.self, forKey: .elapsedMs)
        total = try? c.decodeIfPresent(Int.self, forKey: .total)
    }

    enum CodingKeys: String, CodingKey { case columns, rows, affected, truncated, elapsedMs, total }
}

/// The answer to a statement typed in (`POST query`): every result, and whether the person may only read.
struct DatabaseBatch: Decodable, Hashable, Sendable {
    var results: [DatabaseResult] = []
    var affected: Int?
    var elapsedMs: Int?
    var readOnly = false
    /// What the server said beside its results (a NOTICE, a PRINT, a warning), and whether there were more results than are kept: own databases only.
    var messages: [String] = []
    var truncated = false

    init(results: [DatabaseResult] = [], affected: Int? = nil, elapsedMs: Int? = nil, readOnly: Bool = false) {
        self.results = results
        self.affected = affected
        self.elapsedMs = elapsedMs
        self.readOnly = readOnly
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        results = try c.decodeIfPresent([DatabaseResult].self, forKey: .results) ?? []
        affected = try? c.decodeIfPresent(Int.self, forKey: .affected)
        elapsedMs = try? c.decodeIfPresent(Int.self, forKey: .elapsedMs)
        readOnly = (try? c.decodeIfPresent(Bool.self, forKey: .readOnly)) ?? false
    }

    enum CodingKeys: String, CodingKey { case results, affected, elapsedMs, readOnly }
}

/// The login of a database that Matgate has none stored for: asked here, sent with every request, kept only while the browser is open.
struct DatabaseLogin: Hashable, Sendable {
    var user: String
    var password: String
}

/// Where the app's web view goes for a website of Matgate (`POST website/{id}/open`).
enum WebsiteOpening: Equatable, Sendable {
    /// The address with Matgate's ticket (one use) and the website's own address (shown).
    case open(url: URL, address: String)
    /// Matgate shows this website in a remote browser (its browser farm) – not in the app.
    case remoteBrowser
    /// The connection has no address.
    case noAddress
}

/// Why a database or website of Matgate could not be read.
enum MatgateDataError: LocalizedError, Equatable {
    /// The database wants a login Matgate has none stored for (or the one sent was refused): ask, with the user name it knows.
    case needsLogin(user: String, message: String)
    case matgate(MatgateError)

    var errorDescription: String? {
        switch self {
        case .needsLogin(_, let message): return message
        case .matgate(let error): return error.errorDescription
        }
    }
}

/// Databases and websites of a Matgate for the app (Matgate `Web/EndpointMapping.AppData.cs`, Matgate 0.80.0): the database browser's own endpoints
/// under `/app/api/db/{id}/…` with the device token – Matgate signs in to the database with its stored login, so no password comes here – and a
/// ticket for a website (`/app/api/website/{id}/open`). A 401 with `needsLogin` is the database asking for a login; any other 401 signs the
/// account out (`MatgateError.signedOut`).
struct MatgateDataAPI: Sendable {
    let server: URL
    let token: String
    let connection: UUID
    var session: URLSession = MatgateAPI.session

    private var base: URL { MatgateAPI.apiBase(server) }

    func databases(login: DatabaseLogin?) async throws -> (databases: [String], current: String) {
        struct Answer: Decodable {
            var databases: [String]?
            var current: String?
        }
        let answer: Answer = try await send(request(["db", connection.uuidString.lowercased(), "databases"], login: login))
        return (answer.databases ?? [], answer.current ?? "")
    }

    func objects(database: String, login: DatabaseLogin?) async throws -> [DatabaseObject] {
        struct Answer: Decodable { var objects: [DatabaseObject]? }
        let answer: Answer = try await send(request(["db", connection.uuidString.lowercased(), "objects"], query: ["db": database], login: login))
        return answer.objects ?? []
    }

    /// A page of a table's rows (`limit` at most what Matgate allows), sorted by `order` when given.
    func rows(database: String, object: DatabaseObject, offset: Int, limit: Int, order: String? = nil, descending: Bool = false,
              login: DatabaseLogin?) async throws -> DatabaseResult {
        var query = ["db": database, "schema": object.schema, "table": object.name, "offset": String(offset), "limit": String(limit)]
        if let order, !order.isEmpty {
            query["order"] = order
            query["desc"] = descending ? "1" : "0"
        }
        return try await send(request(["db", connection.uuidString.lowercased(), "rows"], query: query, login: login))
    }

    /// A statement (or several) typed in; `queryId` lets `cancel` stop it.
    func query(_ sql: String, database: String, queryId: String, login: DatabaseLogin?) async throws -> DatabaseBatch {
        var request = request(["db", connection.uuidString.lowercased(), "query"], method: "POST", login: login)
        request.timeoutInterval = 300
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.form(["sql": sql, "db": database, "queryId": queryId]).data(using: .utf8)
        return try await send(request)
    }

    func cancel(queryId: String, login: DatabaseLogin?) async {
        var request = request(["db", connection.uuidString.lowercased(), "cancel"], method: "POST", login: login)
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.form(["queryId": queryId]).data(using: .utf8)
        _ = try? await session.data(for: request)
    }

    func openWebsite() async throws -> WebsiteOpening {
        struct Answer: Decodable {
            var available: Bool?
            var url: String?
            var address: String?
            var reason: String?
        }
        let answer: Answer = try await send(request(["website", connection.uuidString.lowercased(), "open"], method: "POST", login: nil))
        if answer.available == true, let text = answer.url, let url = URL(string: text) {
            return .open(url: url, address: answer.address ?? "")
        }
        return answer.reason == "remoteBrowser" ? .remoteBrowser : .noAddress
    }

    // MARK: -

    private func request(_ path: [String], method: String = "GET", query: [String: String] = [:], login: DatabaseLogin?) -> URLRequest {
        var url = base
        for part in path { url.appendPathComponent(part) }
        if !query.isEmpty, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            url = components.url ?? url
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let login {
            // headers, never the address – as Matgate's page sends them
            request.setValue(login.user, forHTTPHeaderField: "X-Matgate-Db-User")
            request.setValue(login.password, forHTTPHeaderField: "X-Matgate-Db-Password")
        }
        return request
    }

    private func send<T: Decodable>(_ request: URLRequest) async throws -> T {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw MatgateDataError.matgate(.unreachable)
        }

        guard let http = response as? HTTPURLResponse else {
            throw MatgateDataError.matgate(.unreachable)
        }

        let problem = try? JSONDecoder().decode(Problem.self, from: data)
        switch http.statusCode {
        case 200..<300:
            do {
                return try JSONDecoder().decode(T.self, from: data)
            } catch {
                throw MatgateDataError.matgate(.server(status: http.statusCode, message: String(localized: "MatGate sent an answer the app cannot read.")))
            }
        case 401 where problem?.needsLogin == true:
            throw MatgateDataError.needsLogin(user: problem?.user ?? "", message: problem?.error ?? String(localized: "Sign in to the database."))
        case 401:
            throw MatgateDataError.matgate(.signedOut)
        case 404:
            throw MatgateDataError.matgate(.server(status: 404, message: String(localized: "This connection is no longer shared with you.")))
        default:
            let message = problem?.error ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw MatgateDataError.matgate(.server(status: http.statusCode, message: message))
        }
    }

    /// Matgate's answer to a failed request: its message, and whether the database asks for a login.
    private struct Problem: Decodable {
        var error: String?
        var needsLogin: Bool?
        var user: String?
    }

    static func form(_ fields: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return fields.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&")
    }
}

/// A website or a database open in the app (`AppModel.browsing`).
struct BrowseTarget: Identifiable, Hashable, Sendable {
    enum Source: Hashable, Sendable {
        case matgate(account: UUID, item: MatgateConnectionItem)
        /// A website or a database of this device (`AppModel.connection`).
        case local(UUID)
    }

    let source: Source
    let id: String
    let name: String
    let protocolKind: RemoteProtocol
    /// "ReadOnly" in Matgate: the database refuses what writes (Matgate checks it, the app says it).
    var readOnly = false
    /// Suggested where a database asks for its login.
    var userName = ""

    init(account: UUID, item: MatgateConnectionItem) {
        source = .matgate(account: account, item: item)
        id = ConnectionEntry.matgate(account: account, item: item).id
        name = item.name
        protocolKind = item.protocolKind ?? .other(item.protocolName)
        readOnly = item.isWatchOnly
        userName = item.userName
    }

    init(_ connection: RemoteConnection) {
        source = .local(connection.id)
        id = ConnectionEntry.local(connection).id
        name = connection.name
        protocolKind = connection.protocolKind
    }

    /// The website or database of this device.
    var connectionID: UUID? {
        if case .local(let id) = source { return id }
        return nil
    }
}

/// What the database browser and the web view read through: Matgate's data API, the engine of an own database (`OwnDatabase`), or the invented answers of the demo.
protocol MatgateDataSource: Sendable {
    func databases(login: DatabaseLogin?) async throws -> (databases: [String], current: String)
    func objects(database: String, login: DatabaseLogin?) async throws -> [DatabaseObject]
    func rows(database: String, object: DatabaseObject, offset: Int, limit: Int, order: String?, descending: Bool,
              login: DatabaseLogin?) async throws -> DatabaseResult
    func query(_ sql: String, database: String, queryId: String, login: DatabaseLogin?) async throws -> DatabaseBatch
    func cancel(queryId: String, login: DatabaseLogin?) async
    func openWebsite() async throws -> WebsiteOpening
}

extension MatgateDataAPI: MatgateDataSource {}
