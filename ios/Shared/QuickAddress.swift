import Foundation

/// An address as people type it: "ts01", "rdp://ts01:3390", "ssh root@web01", "10.0.0.5:22" – read as Matgate's page reads it (`readAddress` in
/// HtmlViews.Home.cs), for the kinds this app opens by itself.
struct QuickAddress: Equatable, Sendable {
    /// The kinds one can connect to by an address alone, in the order of Matgate's page.
    static let kinds: [RemoteProtocol] = [.rdp, .ssh, .vnc]
    private static let ports: [Int: RemoteProtocol] = [22: .ssh, 3389: .rdp, 5900: .vnc, 5901: .vnc]

    /// The kind it names, or that its port or its user stands for; nil: any of them.
    var kind: RemoteProtocol?
    var host: String
    /// 0: the default port of the kind.
    var port = 0
    var user = ""

    init(host: String, kind: RemoteProtocol? = nil, port: Int = 0, user: String = "") {
        self.host = host
        self.kind = kind
        self.port = port
        self.user = user
    }

    /// Nil: nothing one could connect to (several words, a kind this app does not open, characters no host has).
    init?(_ text: String) {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var named: RemoteProtocol?
        if let scheme = rest.range(of: "://") {
            guard let kind = Self.kind(String(rest[..<scheme.lowerBound])) else { return nil }
            named = kind
            rest = String(rest[scheme.upperBound...])
        } else {
            let words = rest.split(whereSeparator: \.isWhitespace)
            if words.count == 2, let kind = Self.kind(String(words[0])) {
                named = kind
                rest = String(words[1])
            } else if words.count == 1, Self.kind(rest) != nil {
                // "ssh": the address still to come
                return nil
            }
        }

        var user = ""
        if let at = rest.lastIndex(of: "@") {
            user = String(rest[..<at])
            rest = String(rest[rest.index(after: at)...])
        }
        if let path = rest.firstIndex(of: "/") {
            rest = String(rest[..<path])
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
        guard !rest.isEmpty, rest.count <= 253, (0...65535).contains(port), LibraryRules.isHost(rest) else { return nil }

        kind = named ?? Self.ports[port] ?? (user.isEmpty ? nil : .ssh)
        host = rest
        self.port = port
        self.user = user
    }

    /// What was typed is an address and not a word to search for.
    static func looksLikeAddress(_ text: String) -> Bool {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = typed.split(whereSeparator: \.isWhitespace)
        if words.count == 2 { return kind(String(words[0])) != nil }
        return words.count == 1 && typed.contains { ".:@".contains($0) }
    }

    private static func kind(_ name: String) -> RemoteProtocol? {
        kinds.first { $0.label.lowercased() == name.lowercased() }
    }

    /// The connection of this address, in no list (`AppModel.connect(to:as:)`).
    func connection(as kind: RemoteProtocol) -> RemoteConnection {
        var connection = RemoteConnection()
        connection.name = host
        connection.protocolKind = kind
        connection.host = host
        connection.port = port == kind.defaultPort ? 0 : port
        connection.userName = user
        connection.ignoreCertificate = false
        return connection
    }
}
