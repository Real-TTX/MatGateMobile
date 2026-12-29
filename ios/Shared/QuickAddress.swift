import Foundation

/// An address as people type it: "ts01", "rdp://ts01:3390", "ssh root@web01", "10.0.0.5:22", "smb://nas/Freigabe", "\\nas\Freigabe" – read as Matgate's
/// page reads it (`readAddress` in HtmlViews.Home.cs), for the kinds this app opens by itself.
struct QuickAddress: Equatable, Sendable {
    /// The kinds one can connect to by an address alone, in the order of Matgate's page (`SessionPreferences.QuickProtocolKeys`).
    static let kinds: [RemoteProtocol] = [.rdp, .ssh, .vnc, .sftp, .smb, .ftp, .webdav]
    private static let ports: [Int: RemoteProtocol] = [21: .ftp, 22: .ssh, 445: .smb, 3389: .rdp, 5900: .vnc, 5901: .vnc]
    private static let otherNames: [String: RemoteProtocol] = ["dav": .webdav, "davs": .webdav, "cifs": .smb]

    /// The kind it names, or that its port or its user stands for; nil: any of them.
    var kind: RemoteProtocol?
    var host: String
    /// 0: the default port of the kind.
    var port = 0
    var user = ""
    /// The folder on the server, "/data/web"; empty: none given. Only the files have one.
    var path = ""
    /// A website: its whole address.
    var url = ""
    /// WebDAV: "davs://" (true) or "dav://" (false) said whether it is encrypted; nil: the port says it.
    var secure: Bool?

    init(host: String, kind: RemoteProtocol? = nil, port: Int = 0, user: String = "", path: String = "", url: String = "", secure: Bool? = nil) {
        self.host = host
        self.kind = kind
        self.port = port
        self.user = user
        self.path = path
        self.url = url
        self.secure = secure
    }

    /// Nil: nothing one could connect to (several words, a kind this app does not open, characters no host has). `wanted`: the kind chosen beside the
    /// field – with WebDAV an "https://…" is the one copied from a cloud, else it is a website.
    init?(_ text: String, wanted: RemoteProtocol? = nil) {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var named: RemoteProtocol?
        var isURL = false
        if rest.hasPrefix("\\\\") {
            // a share as Windows writes it
            named = .smb
            rest = rest.dropFirst(2).replacingOccurrences(of: "\\", with: "/")
        } else if let first = Self.firstWord(of: rest) {
            named = first.kind
            rest = first.rest
            if rest.isEmpty {
                // "ssh": the address still to come
                return nil
            }
        }
        if named == nil, wanted != .webdav, wanted?.isWebsite == true && !rest.contains("://") || Self.isWebURL(rest) {
            guard let website = Self.website(rest) else { return nil }
            self = website
            return
        }
        if let scheme = rest.range(of: "://") {
            let name = rest[..<scheme.lowerBound].lowercased()
            if name == "http" || name == "https" {
                guard (named ?? wanted) == .webdav else { return nil }
                named = .webdav
                secure = name == "https"
            } else {
                guard named == nil, let kind = Self.kind(name) else { return nil }
                named = kind
                if name.hasPrefix("dav") { secure = name == "davs" }
            }
            rest = String(rest[scheme.upperBound...])
            isURL = true
        }

        if let slash = rest.firstIndex(of: "/") {
            // the part behind "?" or "#" of a URL is no folder
            let given = isURL && named == .webdav ? rest[slash...].prefix { $0 != "?" && $0 != "#" } : rest[slash...]
            let parts = given.split(separator: "/").map { isURL ? $0.removingPercentEncoding ?? String($0) : String($0) }
            if !parts.isEmpty { path = "/" + parts.joined(separator: "/") }
            rest = String(rest[..<slash])
        }
        var user = ""
        if let at = rest.lastIndex(of: "@") {
            user = String(rest[..<at])
            rest = String(rest[rest.index(after: at)...])
            if isURL {
                // a password in it is not taken: it is asked for
                user = String(user.prefix { $0 != ":" })
                user = user.removingPercentEncoding ?? user
            }
        }
        var port = 0
        if rest.hasPrefix("["), let end = rest.firstIndex(of: "]") {
            // an IPv6 address in brackets, with or without a port
            let after = rest[rest.index(after: end)...]
            if after.hasPrefix(":") { port = Int(after.dropFirst()) ?? -1 }
            rest = String(rest[rest.index(after: rest.startIndex)..<end])
        } else if let colon = rest.firstIndex(of: ":"), rest.lastIndex(of: ":") == colon {
            port = Int(rest[rest.index(after: colon)...]) ?? -1
            rest = String(rest[..<colon])
        }
        guard !rest.isEmpty, rest.count <= 253, (0...65535).contains(port), LibraryRules.isHost(rest), LibraryRules.isStartFolder(path) else { return nil }

        kind = named ?? Self.ports[port] ?? (user.isEmpty || !path.isEmpty ? nil : .ssh)
        host = rest
        self.port = port
        self.user = user
    }

    private static func isWebURL(_ text: String) -> Bool { ["http://", "https://"].contains { text.lowercased().hasPrefix($0) } }

    /// The address of a website; a user name in it goes into its own field, a password is not taken.
    private static func website(_ text: String) -> QuickAddress? {
        guard var parts = URLComponents(string: LibraryRules.webAddress(text)) else { return nil }
        let user = parts.user ?? ""
        parts.user = nil
        parts.password = nil
        guard let url = parts.url, LibraryRules.websiteURL(url.absoluteString) != nil, let origin = WebsiteOrigin(url) else { return nil }
        return QuickAddress(host: origin.host, kind: .website, port: origin.isDefaultPort ? 0 : origin.port, user: user, url: url.absoluteString)
    }

    /// The kinds it may mean: the one it says; with a folder one of the files; else the first of all, as many as Matgate's page offers.
    var ways: [RemoteProtocol] {
        if let kind { return [kind] }
        return path.isEmpty ? Array(Self.kinds.prefix(5)) : Self.kinds.filter(\.isFiles)
    }

    /// The kind a text names by itself ("sftp://nas", "smb nas", "\\nas"), not by its port or user.
    /// `beside`: the kind chosen beside the field ("https://…" may be WebDAV then).
    static func named(_ text: String, beside kind: RemoteProtocol? = nil) -> RemoteProtocol? {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isWebURL(typed) { return kind == .webdav ? nil : .website }
        if typed.hasPrefix("\\\\") { return .smb }
        if let scheme = typed.range(of: "://"), let kind = Self.kind(typed[..<scheme.lowerBound].lowercased()) { return kind }
        return firstWord(of: typed).flatMap { $0.rest.isEmpty ? nil : $0.kind }
    }

    /// What was typed is an address and not a word to search for.
    static func looksLikeAddress(_ text: String) -> Bool {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if named(typed) != nil { return true }
        return !typed.contains(where: \.isWhitespace) && typed.contains { ".:@\\".contains($0) }
    }

    /// "ssh root@web01": the kind in front and what follows it.
    private static func firstWord(of text: String) -> (kind: RemoteProtocol, rest: String)? {
        let words = text.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard let first = words.first, let kind = kind(first.lowercased()) else { return nil }
        return (kind, words.count == 2 ? words[1].trimmingCharacters(in: .whitespaces) : "")
    }

    private static func kind(_ name: String) -> RemoteProtocol? {
        otherNames[name] ?? kinds.first { $0.label.lowercased() == name }
    }

    /// The connection of this address, in no list (`AppModel.connect(to:as:)`).
    func connection(as kind: RemoteProtocol) -> RemoteConnection {
        var connection = RemoteConnection()
        connection.name = host
        connection.protocolKind = kind
        connection.host = host
        connection.port = port == kind.defaultPort ? 0 : port
        connection.userName = user
        connection.url = kind.isWebsite ? url : ""
        connection.ignoreCertificate = false
        if kind.isFiles {
            // a share is named without a slash in front of it
            connection.rootPath = kind == .smb ? String(path.dropFirst()) : path
        }
        if kind == .webdav, let secure, !(secure && connection.port == 0) {
            // a name alone would be https at 443 and http at any other port: the URL says what was typed
            let shownHost = host.contains(":") ? "[\(host)]" : host
            connection.host = (secure ? "https://" : "http://") + shownHost + (port > 0 ? ":\(port)" : "")
            connection.port = 0
        }
        return connection
    }
}
