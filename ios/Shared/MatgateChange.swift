import Foundation

// Changing the connections that live on a Matgate (docs/MATGATE.md › 20): what the app sends, what is typed in its form, and why a Matgate says no.

/// The body of `POST /app/api/connections` and `PUT /app/api/connections/{id}`: a field that is nil is not sent, and Matgate leaves it as it is. A password
/// or key only ever stands here, on its way to the server ("" removes it) – never in a file, the keychain or a log.
struct MatgateConnectionChange: Encodable, Equatable, Sendable {
    var name: String?
    var protocolName: String?
    var host: String?
    /// 0: the default of the kind.
    var port: Int?
    var userName: String?
    var domain: String?
    var folder: String?
    var notes: String?
    var keyboardLayout: String?
    var ignoreCertificate: Bool?
    /// Only for a new one: for everyone, not only for the person.
    var shared: Bool?
    var url: String?
    var rootPath: String?
    var database: String?
    var password: String?
    var privateKey: String?

    enum CodingKeys: String, CodingKey {
        case name, protocolName = "protocol", host, port, userName, domain, folder, notes, keyboardLayout, ignoreCertificate, shared, url, rootPath, database,
             password, privateKey
    }

    var isEmpty: Bool { self == MatgateConnectionChange() }
}

/// Why a Matgate did not take a change: `{"error": code, "field": name}` in the words of the app.
struct MatgateRefusal: LocalizedError, Equatable {
    let status: Int
    let code: String
    let field: String?

    init(status: Int, code: String, field: String? = nil) {
        self.status = status
        self.code = code
        self.field = field
    }

    init(status: Int, data: Data) {
        struct Body: Decodable {
            let error: String?
            let field: String?
        }
        let body = try? JSONDecoder().decode(Body.self, from: data)
        self.init(status: status, code: body?.error ?? "", field: body?.field)
    }

    var errorDescription: String? {
        switch (code, field ?? "") {
        case ("required", "name"): return String(localized: "Please give the connection a name.")
        case ("required", "url"): return String(localized: "Please enter the address of the website.")
        case ("required", "host"): return String(localized: "Please enter the address (computer name or IP).")
        case ("too_long", "name"): return String(localized: "The name may be at most \(200) characters long.")
        case ("too_long", "notes"): return String(localized: "The note may be at most 4000 characters long.")
        case ("too_long", _): return String(localized: "This is too long.")
        case ("invalid", "port"): return String(localized: "The port must be between 1 and 65535 (empty: the default).")
        case ("invalid", "privateKey"): return String(localized: "The file is no private key.")
        case ("invalid", "host"), ("invalid", "url"): return String(localized: "The address is not valid.")
        case ("credential", _): return String(localized: "The sign-in comes from the stored credentials.")
        case ("protocol", _): return String(localized: "This MatGate server does not know this kind of connection.")
        case ("protocol_fixed", _): return String(localized: "The kind of a connection cannot be changed.")
        case ("forbidden", _): return String(localized: "You may not do this on this MatGate server.")
        case ("not_found", _): return String(localized: "This connection no longer exists.")
        default:
            // an older Matgate has no such address
            if status == 404 || status == 405 { return String(localized: "This MatGate server needs an update") }
            return status == 403 ? String(localized: "You may not do this on this MatGate server.")
                : String(localized: "The MatGate server did not accept this (\(status)).")
        }
    }
}

extension RemoteProtocol {
    static let sqlServer = RemoteProtocol.other("MsSql")
    static let mySQL = RemoteProtocol.other("MySql")
    static let postgres = RemoteProtocol.other("Postgres")
    static let databases: [RemoteProtocol] = [.sqlServer, .mySQL, .postgres]
    static let website = RemoteProtocol.other("Web")

    /// The name in Matgate's app API ("rdp", "website", "mssql", …), as `init(matgateName:)` reads it.
    var matgateName: String { isWebsite ? "website" : name.lowercased() }

    /// VNC signs in with a password alone.
    var hasUser: Bool { self != .vnc }

    /// Matgate signs in to SQL Server with the server's own logins only.
    var hasDomainOnMatgate: Bool { hasDomain && !isDatabase }

    /// It has a certificate that is looked at, or not.
    var hasCertificate: Bool { self == .rdp || self == .webdav || isWebsite || isDatabase }
}

/// What stands in the form of a Matgate's connection. What is sent is only what differs from the connection as it was read (`change(from:login:)`), so a
/// stale copy never overwrites what somebody else changed.
struct MatgateDraft: Equatable, Sendable {
    static let defaultLayout = "de-de-qwertz"
    /// Matgate cuts a longer path off without a word.
    static let maxFolderLength = 80

    var name = ""
    var kind: RemoteProtocol = .rdp
    var host = ""
    /// As it is typed; empty: the default of the kind.
    var port = ""
    /// A website's address.
    var url = ""
    var rootPath = ""
    var database = ""
    var userName = ""
    var domain = ""
    /// "Labor/Linux"; empty: none.
    var folder = ""
    /// The folder is typed, not chosen: one there is not yet.
    var typesFolder = false
    var notes = ""
    var keyboardLayout = MatgateDraft.defaultLayout
    var ignoreCertificate = true
    var shared = false
    /// Typed here; empty: the one Matgate has stays.
    var password = ""
    var removesPassword = false
    var key = KeyChange.keep
    /// The file of a key taken here; empty: pasted.
    var keyName = ""

    init() {}

    init(_ item: MatgateConnectionItem) {
        name = item.name
        kind = item.protocolKind ?? .other(item.protocolName)
        host = item.host
        port = item.port > 0 && item.port != kind.defaultPort ? String(item.port) : ""
        url = item.url
        rootPath = item.rootPath
        database = item.database
        userName = item.userName
        domain = item.domain
        folder = MatgateLibrary.cleanPath(item.folder)
        notes = item.notes
        keyboardLayout = item.keyboardLayout.isEmpty ? Self.defaultLayout : item.keyboardLayout.lowercased()
        ignoreCertificate = item.ignoreCertificate
    }

    /// As Matgate's own form has it for a new connection: a Windows PC has a certificate of its own, everything else is checked.
    static func ignoresCertificate(_ kind: RemoteProtocol) -> Bool { kind == .rdp }

    /// The address is the whole URL of a WebDAV server: it has its own port.
    var hasWholeURL: Bool { kind == .webdav && host.contains("://") }

    private var portNumber: Int { Int(port.trimmingCharacters(in: .whitespaces)) ?? 0 }

    /// What is seen here already; everything else Matgate says.
    var problem: LibraryError? {
        let typed = port.trimmingCharacters(in: .whitespaces)
        if !kind.isWebsite && !hasWholeURL && !typed.isEmpty && Int(typed).map({ (1...65535).contains($0) }) != true {
            let refusal = MatgateRefusal(status: 400, code: "invalid", field: "port")
            return LibraryError(message: refusal.localizedDescription, field: refusal.field)
        }
        // Matgate keeps the address it has when it is sent an empty one
        if kind.isWebsite && url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let refusal = MatgateRefusal(status: 400, code: "required", field: "url")
            return LibraryError(message: refusal.localizedDescription, field: refusal.field)
        }
        if MatgateLibrary.cleanPath(folder).utf16.count > Self.maxFolderLength {
            return LibraryError(message: String(localized: "The folder may be at most \(Self.maxFolderLength) characters long."), field: "folder")
        }
        return nil
    }

    /// Only what the person changed; everything of a new connection (`item` nil). `login`: this Matgate takes a password and a key.
    func change(from item: MatgateConnectionItem?, login: Bool) -> MatgateConnectionChange {
        let before = item.map(MatgateDraft.init)
        func text(_ field: KeyPath<MatgateDraft, String>, where applies: Bool = true) -> String? {
            guard applies else { return nil }
            let value = self[keyPath: field].trimmingCharacters(in: .whitespacesAndNewlines)
            guard let before else { return value.isEmpty ? nil : value }
            return value == before[keyPath: field].trimmingCharacters(in: .whitespacesAndNewlines) ? nil : value
        }

        var change = MatgateConnectionChange()
        change.name = text(\.name)
        change.host = text(\.host, where: !kind.isWebsite)
        change.url = text(\.url, where: kind.isWebsite)
        change.rootPath = text(\.rootPath, where: kind.isFiles)
        change.database = text(\.database, where: kind.isDatabase)
        change.notes = text(\.notes)
        let path = MatgateLibrary.cleanPath(folder)
        if path != before?.folder ?? "" { change.folder = path }
        if !kind.isWebsite && !hasWholeURL {
            func effective(_ port: Int) -> Int { port > 0 ? port : kind.defaultPort }
            if effective(portNumber) != effective(item?.port ?? 0) { change.port = portNumber }
        }
        if kind == .rdp && keyboardLayout != before?.keyboardLayout { change.keyboardLayout = keyboardLayout }
        if kind.hasCertificate && ignoreCertificate != before?.ignoreCertificate { change.ignoreCertificate = ignoreCertificate }
        if item == nil {
            change.protocolName = kind.matgateName
            change.shared = shared
        }

        // the sign-in, unless it comes from stored credentials
        guard item?.credentialName.isEmpty ?? true else { return change }
        change.userName = text(\.userName, where: kind.hasUser)
        change.domain = text(\.domain, where: kind.hasDomainOnMatgate)
        guard login else { return change }
        if !password.isEmpty {
            change.password = password
        } else if removesPassword && item != nil {
            change.password = ""
        }
        if kind.hasKey {
            switch key {
            case .keep: break
            case .set(let text): change.privateKey = text
            case .remove: change.privateKey = item == nil ? nil : ""
            }
        }
        return change
    }

    /// The connection was read anew while the form is open: what the person has not touched follows it.
    mutating func follow(_ old: MatgateConnectionItem, _ new: MatgateConnectionItem) {
        let old = MatgateDraft(old), new = MatgateDraft(new)
        let texts: [WritableKeyPath<MatgateDraft, String>] = [\.name, \.host, \.port, \.url, \.rootPath, \.database, \.userName, \.domain, \.folder, \.notes, \.keyboardLayout]
        for field in texts where self[keyPath: field] == old[keyPath: field] {
            self[keyPath: field] = new[keyPath: field]
        }
        if ignoreCertificate == old.ignoreCertificate { ignoreCertificate = new.ignoreCertificate }
    }
}

extension MatgateLibrary {
    /// " Labor / / Linux " is "Labor/Linux", as Matgate cleans it.
    static func cleanPath(_ path: String) -> String {
        path.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "/")
    }

    /// Every folder there is, with those above it, by name; `own` comes along in its own spelling.
    func folderPaths(with own: String = "") -> [String] {
        var paths: [String: String] = [:]
        for source in [own] + folders.map(\.path) + connections.map(\.folder) {
            var path = Self.cleanPath(source)
            while !path.isEmpty, paths[path.lowercased()] == nil {
                paths[path.lowercased()] = path
                path = path.lastIndex(of: "/").map { String(path[..<$0]) } ?? ""
            }
        }
        return paths.values.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The folder to send: untouched, or only the case of its own changed, as it stands in the form – else as in `existingPath`.
    func path(for typed: String, of item: MatgateConnectionItem?) -> String {
        let path = Self.cleanPath(typed)
        if let item, Self.cleanPath(item.folder).caseInsensitiveCompare(path) == .orderedSame { return path }
        return existingPath(path)
    }

    /// A folder typed in another case is the one there is.
    func existingPath(_ typed: String) -> String {
        let path = Self.cleanPath(typed)
        return folderPaths().first { $0.caseInsensitiveCompare(path) == .orderedSame } ?? path
    }
}
