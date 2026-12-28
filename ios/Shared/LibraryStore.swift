import Foundation
import MatKit

/// A change the library refuses (ThixGate's `BusinessException` of `LibraryService`): the message for people and the field it is about.
struct LibraryError: LocalizedError, Equatable {
    let message: String
    var field: String?

    var errorDescription: String? { message }
}

/// The rules of the library – ThixGate's `LibraryService.Normalize` and `Validate` (the same limits, the messages in the app's language).
enum LibraryRules {
    /// The limits count UTF-16 units, as C#'s `string.Length` does (an emoji is two).
    static let maxNameLength = 120

    /// What a connection keeps: trimmed, the tags cleaned, the fields that do not apply to its protocol emptied (ThixGate's `Normalize`).
    static func normalize(_ connection: RemoteConnection) -> RemoteConnection {
        var c = connection
        let tags = connection.tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var seen = Set<String>()
        c.tags = tags.filter { seen.insert($0.lowercased()).inserted }.joined(separator: ", ")
        c.name = c.name.trimmingCharacters(in: .whitespacesAndNewlines)
        c.host = c.host.trimmingCharacters(in: .whitespacesAndNewlines)
        c.userName = c.userName.trimmingCharacters(in: .whitespacesAndNewlines)
        c.domain = c.domain.trimmingCharacters(in: .whitespacesAndNewlines)
        c.notes = c.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolution = c.resolution.trimmingCharacters(in: .whitespaces).lowercased()
        c.resolution = resolution.isEmpty ? "auto" : resolution

        // fields that do not apply to the protocol are not kept (of the ones MatGate edits; the others are kept as they came)
        if c.protocolKind.isSupported {
            if !c.protocolKind.hasDomain {
                c.domain = ""
            }
            if c.protocolKind != .rdp {
                c.monitors = ""
                c.drives = ""
            }
            if !c.protocolKind.isScreen {
                c.quality = .auto
                c.resolution = "auto"
                c.pointerMode = nil
                c.gfxVideo = nil
            }
            if !c.protocolKind.hasKey {
                c.keyFile = ""
            }
            c.rootPath = c.protocolKind.isFiles ? c.rootPath.trimmingCharacters(in: .whitespacesAndNewlines) : ""
            // only "never TLS" is a setting; nil is the default
            c.ftpPlain = c.protocolKind == .ftp && c.ftpPlain == true ? true : nil
            if c.protocolKind == .webdav && c.host.contains("://") {
                // the URL has its own port
                c.port = 0
            }
            c.url = c.protocolKind.isWebsite ? webAddress(c.url) : ""
            if let origin = c.protocolKind.isWebsite ? websiteURL(c.url).flatMap(WebsiteOrigin.init) : nil {
                // the address of a website decides both
                c.host = origin.host
                c.port = origin.isDefaultPort ? 0 : origin.port
            }
            c.database = c.protocolKind.isDatabase ? c.database.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        }

        // a session on Matgate is for remote desktops über Matgate only
        if c.via == .direct || !c.protocolKind.isScreen {
            c.sessionOnMatgate = false
        }
        if c.via == .direct {
            c.matgateAccountId = nil
            c.matgateConnectionId = nil
        }

        return c
    }

    /// ThixGate's `Validate` for what MatGate edits; nil when the connection may be saved.
    static func problem(_ c: RemoteConnection, in data: LibraryData, accounts: Set<UUID>? = nil) -> LibraryError? {
        if c.name.isEmpty {
            return LibraryError(message: String(localized: "Please give the connection a name."), field: "Name")
        }
        if c.name.utf16.count > maxNameLength {
            return LibraryError(message: String(localized: "The name may be at most \(maxNameLength) characters long."), field: "Name")
        }
        if c.protocolKind.isWebsite {
            if c.url.isEmpty {
                return LibraryError(message: String(localized: "Please enter the address of the website."), field: "Url")
            }
            if URLComponents(string: c.url).map({ $0.user != nil || $0.password != nil }) == true {
                return LibraryError(message: String(localized: "Enter the user name and password below, not in the address."), field: "Url")
            }
            if c.url.utf16.count > 2000 || websiteURL(c.url) == nil {
                return LibraryError(message: String(localized: "The address is not a website (https://…)."), field: "Url")
            }
        } else if c.host.isEmpty {
            return LibraryError(message: String(localized: "Please enter the address (computer name or IP)."), field: "Host")
        }
        if c.protocolKind == .webdav && c.host.contains("://") {
            if !isWebAddress(c.host) {
                return LibraryError(message: String(localized: "The address is not valid (https://server/path, without a user name and without “?”)."), field: "Host")
            }
        } else if c.protocolKind == .sqlServer && c.host.contains("\\") {
            // the Desktop's library knows no such address either
            return LibraryError(message: String(localized: "Please enter the computer name and the port of the instance."), field: "Host")
        } else if c.host.utf16.count > 253 || !isHost(c.host) {
            return LibraryError(message: String(localized: "The address is not valid (a computer name, IPv4 or IPv6, without spaces and without a port)."), field: "Host")
        }
        if c.port < 0 || c.port > 65535 {
            return LibraryError(message: String(localized: "The port must be between 1 and 65535 (empty: the default)."), field: "Port")
        }
        if c.userName.utf16.count > 256 || c.domain.utf16.count > 256 {
            return LibraryError(message: String(localized: "User name and domain may be at most 256 characters long."), field: "UserName")
        }
        if c.protocolKind.isFiles && !isStartFolder(c.rootPath) {
            return LibraryError(message: String(localized: "The start folder is not valid (at most 500 characters, without “..”)."), field: "RootPath")
        }
        if c.database.utf16.count > 128 || c.database.unicodeScalars.contains(where: { $0.value < 0x20 }) {
            return LibraryError(message: String(localized: "The name of the database is not valid (at most 128 characters)."), field: "Database")
        }
        if c.notes.utf16.count > 4000 {
            return LibraryError(message: String(localized: "The note may be at most 4000 characters long."), field: "Notes")
        }
        if c.resolution != "auto" && c.resolution != "native" && c.resolution.range(of: #"^\d{3,5}x\d{3,5}$"#, options: .regularExpression) == nil {
            return LibraryError(message: String(localized: "Resolution: “auto”, “native” or width x height (e.g. 1920x1080)."), field: "Resolution")
        }
        if let folder = c.folderId, !data.folders.contains(where: { $0.id == folder }) {
            return LibraryError(message: String(localized: "This folder no longer exists."), field: "FolderId")
        }
        if c.via == .matgate {
            if let accounts, c.matgateAccountId.map(accounts.contains) != true {
                return LibraryError(message: String(localized: "Please choose the MatGate to connect through."), field: "MatgateAccountId")
            }
            if c.matgateConnectionId == nil {
                return LibraryError(message: String(localized: "Please choose the connection in MatGate to connect through."), field: "MatgateConnectionId")
            }
        }

        return nil
    }

    /// A host name (letters, digits, '-', '.', '_'), an IPv4 or an IPv6 address (with ':' – no brackets, no port): ThixGate's `HostRegex`
    /// (`^([A-Za-z0-9_]([A-Za-z0-9_\-]*[A-Za-z0-9_])?\.?)+$|^[0-9A-Fa-f:.%]+$`) written without its nested repetition, which backtracks
    /// exponentially in ICU: a long computer name typed with ":3389" froze the app. The same language – labels of letters, digits and '_' joined
    /// by runs of '-', separated by single dots, a dot at the end allowed (compared with ThixGate's pattern over every string of up to six
    /// characters of `ab1_-.:%!x`; `LibraryTests.testTheHostPatternIsThixGatesWithoutBacktracking`).
    static func isHost(_ text: String) -> Bool {
        text.range(of: #"^[A-Za-z0-9_]+(?:-+[A-Za-z0-9_]+)*(?:\.[A-Za-z0-9_]+(?:-+[A-Za-z0-9_]+)*)*\.?$|^[0-9A-Fa-f:.%]+$"#,
                   options: .regularExpression) != nil
    }

    /// The address of a website as it is kept – ThixGate's `WebAddress`: https:// in front where it has no scheme, and written as .NET writes it (the host
    /// in lowercase, an IP address as browsers write it, "/" when there is no path, no port that is the scheme's own). What is no address stays as it was typed.
    static func webAddress(_ text: String) -> String {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty { return "" }
        if cleaned.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) == nil { cleaned = "https://" + cleaned }
        guard var parts = URLComponents(string: cleaned), let scheme = parts.scheme?.lowercased(), let host = parts.encodedHost, !host.isEmpty else { return cleaned }
        parts.scheme = scheme
        let name = WebsiteOrigin.canonical(host)
        parts.encodedHost = name.contains(":") ? "[\(name)]" : name
        if parts.port == WebsiteOrigin.defaultPort(scheme) { parts.port = nil }
        if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
        return parts.url?.absoluteString ?? cleaned
    }

    /// ThixGate's check of a website: http or https and a host; and no user name or password in it, which would stand in a file.
    static func websiteURL(_ text: String) -> URL? {
        guard let url = URL(string: text), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.user == nil, parts.password == nil,
              let origin = WebsiteOrigin(url), isHost(origin.host), (1...65535).contains(origin.port) else { return nil }
        return url
    }

    /// The whole URL of a WebDAV server: http or https, a host as above, a path – no user, no query, no blanks (at most 2000 characters, as ThixGate's URL).
    static func isWebAddress(_ text: String) -> Bool {
        guard text.utf16.count <= 2000, !text.contains(where: \.isWhitespace), let url = URLComponents(string: text),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return false }
        return isHost(host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))) && (url.port.map { (1...65535).contains($0) } ?? true)
    }

    /// The root of a file connection: any path of the server, but none that leads up, and no line breaks (in FTP a second command).
    static func isStartFolder(_ text: String) -> Bool {
        text.utf16.count <= 500 && !text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
            && !text.split(whereSeparator: { $0 == "/" || $0 == "\\" }).contains { $0 == ".." || $0 == "." }
    }

    /// ThixGate's `SaveFolder` checks.
    static func problem(_ folder: RemoteFolder, in data: LibraryData) -> LibraryError? {
        let name = folder.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            return LibraryError(message: String(localized: "Please give the folder a name."), field: "Name")
        }
        if name.utf16.count > maxNameLength {
            return LibraryError(message: String(localized: "The name may be at most \(maxNameLength) characters long."), field: "Name")
        }
        if let parent = folder.parentId {
            if !data.folders.contains(where: { $0.id == parent }) {
                return LibraryError(message: String(localized: "The parent folder no longer exists."), field: "ParentId")
            }
            if data.folderAndChildren(folder.id).contains(parent) {
                return LibraryError(message: String(localized: "A folder cannot lie in itself."), field: "ParentId")
            }
        }
        if data.folders.contains(where: { $0.id != folder.id && $0.parentId == folder.parentId && $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            return LibraryError(message: String(localized: "The folder “\(name)” already exists here."), field: "Name")
        }

        return nil
    }
}

/// Reads and writes library.json (ThixGate's `LibraryStore` + the changes of its `LibraryService`). One actor; every write goes to a temporary file
/// first and replaces the old one, so a crash never leaves half a file. A file that cannot be read is kept beside it (`.broken-<time>`) and the
/// library starts empty – never silently overwritten.
actor LibraryStore {
    let file: URL
    private var cache: LibraryData?

    init(folder: URL) {
        file = folder.appendingPathComponent("library.json")
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        return encoder
    }()

    func read() -> LibraryData {
        if let cache {
            return cache
        }

        let data = load()
        cache = data
        return data
    }

    /// Changes the library in one step and saves it.
    @discardableResult
    func update(_ change: (inout LibraryData) throws -> Void) throws -> LibraryData {
        var data = read()
        try change(&data)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.encoder.encode(data).write(to: file, options: [.atomic])
        cache = data
        return data
    }

    /// Replaces everything (the demo of the screenshots).
    func replace(_ data: LibraryData) throws {
        try update { $0 = data }
    }

    // MARK: connections

    /// Creates or updates a connection (by its id) after every check; returns what was saved.
    @discardableResult
    func save(_ connection: RemoteConnection, accounts: Set<UUID>? = nil, now: Date = Date()) throws -> RemoteConnection {
        let data = read()
        var saved = LibraryRules.normalize(connection)
        if let problem = LibraryRules.problem(saved, in: data, accounts: accounts) {
            throw problem
        }

        let existing = data.connection(saved.id)
        saved.createDate = existing?.createDate ?? NetDate(now)
        saved.updateDate = NetDate.next(after: existing?.updateDate, now: now)
        saved.lastUsed = existing?.lastUsed ?? saved.lastUsed
        try update { library in
            if let index = library.connections.firstIndex(where: { $0.id == saved.id }) {
                library.connections[index] = saved
            } else {
                library.connections.append(saved)
            }
        }
        return saved
    }

    /// Deletes a connection (a tombstone for ThixCloud's sync, as ThixGate).
    func delete(connection id: UUID, now: Date = Date()) throws {
        guard read().connection(id) != nil else {
            throw LibraryError(message: String(localized: "This connection no longer exists."))
        }

        try update { library in
            library.connections.removeAll { $0.id == id }
            library.tombstones.append(Self.tombstone("connections", id, now))
        }
    }

    func setFavorite(_ id: UUID, _ isFavorite: Bool) throws {
        guard var connection = read().connection(id) else {
            throw LibraryError(message: String(localized: "This connection no longer exists."))
        }

        connection.isFavorite = isFavorite
        try save(connection)
    }

    /// Remembers that a connection was opened now (stays on this device; not a change of the connection).
    func markUsed(_ id: UUID, now: Date = Date()) throws {
        try update { library in
            if let index = library.connections.firstIndex(where: { $0.id == id }) {
                library.connections[index].lastUsed = NetDate(now)
            }
        }
    }

    // MARK: folders

    @discardableResult
    func save(folder: RemoteFolder, now: Date = Date()) throws -> RemoteFolder {
        let data = read()
        if let problem = LibraryRules.problem(folder, in: data) {
            throw problem
        }

        var saved = folder
        saved.name = folder.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = data.folder(folder.id)
        saved.createDate = existing?.createDate ?? NetDate(now)
        saved.updateDate = NetDate.next(after: existing?.updateDate, now: now)
        try update { library in
            if let index = library.folders.firstIndex(where: { $0.id == saved.id }) {
                library.folders[index] = saved
            } else {
                library.folders.append(saved)
            }
        }
        return saved
    }

    /// Deletes a folder. Its connections and sub folders move to the folder above it (nothing is lost).
    func delete(folder id: UUID, now: Date = Date()) throws {
        guard let folder = read().folder(id) else {
            throw LibraryError(message: String(localized: "This folder no longer exists."))
        }

        try update { library in
            library.folders.removeAll { $0.id == id }
            library.tombstones.append(Self.tombstone("folders", id, now))
            for index in library.folders.indices where library.folders[index].parentId == id {
                library.folders[index].parentId = folder.parentId
                library.folders[index].updateDate = NetDate.next(after: library.folders[index].updateDate, now: now)
            }
            for index in library.connections.indices where library.connections[index].folderId == id {
                library.connections[index].folderId = folder.parentId
                library.connections[index].updateDate = NetDate.next(after: library.connections[index].updateDate, now: now)
            }
        }
    }

    // MARK: -

    /// ThixGate's `Tombstone(Collection, Id, DeletedAt)`.
    static func tombstone(_ collection: String, _ id: UUID, _ now: Date) -> JSONValue {
        .object(["Collection": .string(collection), "Id": .string(id.uuidString.lowercased()), "DeletedAt": .string(ISODate.format(now))])
    }

    private func load() -> LibraryData {
        guard FileManager.default.fileExists(atPath: file.path) else {
            return LibraryData()
        }

        do {
            return try JSONDecoder().decode(LibraryData.self, from: Data(contentsOf: file))
        } catch {
            // keep the broken file for the person instead of overwriting it
            let stamp = ISODate.format(Date()).replacingOccurrences(of: ":", with: "")
            try? FileManager.default.copyItem(at: file, to: file.appendingPathExtension("broken-\(stamp)"))
            return LibraryData()
        }
    }
}
