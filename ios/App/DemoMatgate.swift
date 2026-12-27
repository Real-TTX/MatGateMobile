#if DEBUG
import Foundation

/// The invented Matgate takes changes too (`MATGATE_DEMO`): in memory, by the rules of Matgate's `AppLibrary` as far as the form meets them. Of a password or
/// key it only remembers that there is one.
enum DemoMatgate {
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
        if item.host.isEmpty { throw refuse("required", "host") }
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
