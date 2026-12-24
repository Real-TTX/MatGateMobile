import Foundation

/// A server as the settings show it: a MatGate and a desk server with the same address are ONE server (as in MatGate Desktop, `ServerSources`; owner, 24.12.2026:
/// "warum nicht wie bei Desktop … in den Einstellungen zusammengeführt?"). Underneath both parts stay what they were, each with a sign-in and a token of its
/// own – the Desk-API takes no other app's token –, so the list is put together from them each time.
struct ServerEntry: Identifiable, Equatable, Sendable {
    /// The first MatGate with remote support by Desk-ID.
    static let deskFrom = [0, 66, 0]

    var matgate: MatgateAccount?
    var desk: DeskAccount?
    /// The address of a server that is not set up yet ("Server hinzufügen").
    private let address: String

    init(matgate: MatgateAccount? = nil, desk: DeskAccount? = nil, address: String = "") {
        self.matgate = matgate
        self.desk = desk
        self.address = address
    }

    var id: String { serverUrl }
    var name: String { matgate?.name ?? desk?.name ?? "" }
    var serverUrl: String { matgate?.serverUrl ?? desk?.serverUrl ?? address }
    var url: URL? { URL(string: serverUrl) }

    /// It keeps connections ("Verbindungen").
    var isMatgate: Bool { matgate != nil || desk?.kind == "matgate" }
    /// It offers remote support by Desk-ID ("Fernwartung").
    var hasDesk: Bool { desk != nil || matgate.map { MatgateAccount.version($0.lastVersion, isAtLeast: Self.deskFrom) } == true }
    var isSignedIn: Bool { matgate?.isSignedIn == true || desk?.isSignedIn == true }

    /// "MatGate-Server 0.97.0" / "MatDesk 0.9.0".
    var kind: String {
        let version = [matgate?.lastVersion, desk?.version].compactMap { $0 }.first { !$0.isEmpty } ?? ""
        let kind = isMatgate ? String(localized: "MatGate server") : desk?.kindName ?? ""
        return [kind, version].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Who is signed in, the parts' names once: "Anna Beispiel"; empty: nobody.
    var people: String {
        var names: [String] = []
        for (signedIn, display, user) in [(matgate?.isSignedIn, matgate?.displayName, matgate?.userName), (desk?.isSignedIn, desk?.displayName, desk?.userName)] {
            guard signedIn == true else { continue }
            let name = [display, user].compactMap { $0 }.first { !$0.isEmpty } ?? ""
            if !name.isEmpty && !names.contains(name) { names.append(name) }
        }
        return names.joined(separator: ", ")
    }

    static func all(matgates: [MatgateAccount], desks: [DeskAccount]) -> [ServerEntry] {
        var left = desks
        var entries: [ServerEntry] = []
        for matgate in matgates {
            let index = left.firstIndex { sameAddress($0.serverUrl, matgate.serverUrl) }
            entries.append(ServerEntry(matgate: matgate, desk: index.map { left.remove(at: $0) }))
        }
        entries += left.map { ServerEntry(desk: $0) }
        return entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The same server: scheme and host in any case, a "/" at the end or not.
    static func sameAddress(_ a: String, _ b: String) -> Bool {
        func plain(_ text: String) -> String {
            var value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            while value.hasSuffix("/") { value.removeLast() }
            return value
        }
        return plain(a) == plain(b)
    }
}
