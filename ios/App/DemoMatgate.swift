#if DEBUG
import Foundation

/// The invented Matgate takes changes too (`MATGATE_DEMO`): in memory, by the rules of Matgate's `AppLibrary` as far as the form meets them. Of a password or
/// key it only remembers that there is one.
enum DemoMatgate {
    static let workshop = UUID(uuidString: "22222222-0000-4000-8000-000000000009")!
    static let till = UUID(uuidString: "22222222-0000-4000-8000-000000000010")!

    /// Its two computers with an agent: one offers everything, the other one is off.
    static func agent(_ id: UUID) async throws -> MatgateAgent {
        try await Task.sleep(nanoseconds: 400_000_000)
        guard id == workshop else { return MatgateAgent(online: false, offline: .notConnected) }
        return MatgateAgent(online: true, platform: "windows", services: [
            AgentService(kind: .screen, service: "screen"), AgentService(kind: .files, service: "files"),
            AgentService(kind: .terminal, service: "powershell", title: "PowerShell"),
            AgentService(kind: .terminal, service: "cmd", title: DemoLibrary.text("Eingabeaufforderung", "Command prompt")),
        ])
    }

    static func save(_ change: MatgateConnectionChange, as id: UUID?, in library: MatgateLibrary) throws -> MatgateConnectionItem {
        func refuse(_ code: String, _ field: String? = nil, status: Int = 400) -> MatgateRefusal { MatgateRefusal(status: status, code: code, field: field) }
        var item: MatgateConnectionItem
        if let id {
            guard let known = library.connections.first(where: { $0.id == id }) else { throw refuse("not_found", status: 404) }
            guard known.canEdit else { throw refuse("forbidden", status: 403) }
            item = known
        } else {
            guard change.shared == true ? library.user.canCreateShared : library.user.canCreatePrivate else { throw refuse("forbidden", status: 403) }
            item = MatgateConnectionItem(name: "", protocolName: change.protocolName ?? "", host: "", level: "Manage")
            item.canDelete = true
            item.isPrivate = change.shared != true
        }
        guard let kind = item.protocolKind else { throw refuse("protocol", "protocol") }

        func trimmed(_ text: String?, _ before: String) -> String { text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? before }
        item.name = trimmed(change.name, item.name)
        item.host = trimmed(change.host, item.host)
        item.url = trimmed(change.url, item.url)
        if kind.isWebsite {
            if !item.url.contains("://") { item.url = "https://" + item.url }
            guard let host = URL(string: item.url)?.host else { throw refuse("invalid", "url") }
            item.host = host
        }
        if item.name.isEmpty { throw refuse("required", "name") }
        if item.host.isEmpty && !kind.isAgent { throw refuse("required", "host") }
        if item.host.contains(where: \.isWhitespace) { throw refuse("invalid", "host") }
        if let port = change.port, !(0...65535).contains(port) { throw refuse("invalid", "port") }
        if !item.credentialName.isEmpty {
            if change.password != nil { throw refuse("credential", "password") }
            if change.privateKey != nil { throw refuse("credential", "privateKey") }
        }

        if let port = change.port { item.port = port }
        item.userName = trimmed(change.userName, item.userName)
        item.domain = trimmed(change.domain, item.domain)
        item.folder = change.folder ?? item.folder
        item.notes = trimmed(change.notes, item.notes)
        item.rootPath = trimmed(change.rootPath, item.rootPath)
        item.database = trimmed(change.database, item.database)
        item.keyboardLayout = change.keyboardLayout ?? item.keyboardLayout
        item.ignoreCertificate = change.ignoreCertificate ?? item.ignoreCertificate
        if let password = change.password { item.hasPassword = !password.isEmpty }
        if let key = change.privateKey { item.hasPrivateKey = !key.isEmpty }
        item.hasStoredLogin = item.hasPassword || item.hasPrivateKey
        return item
    }
}
#endif
