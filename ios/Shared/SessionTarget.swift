import Foundation

/// What a session opens (docs/MATGATE.md › 8): an own connection (`local:<uuid>`, MatGate's engines connect directly) or a connection of a Matgate
/// (`matgate:<account>:<connection>`, the session runs on Matgate through its screen socket – the credentials stay there). One session per target;
/// opening it again shows the one that runs.
struct SessionTarget: Identifiable, Hashable, Codable, Sendable {
    enum Kind: String, Hashable, Codable, Sendable {
        case local
        case matgate
        /// A computer by its Desk-ID on a desk server (docs/MATGATE.md › 18): `desk:<account>:<deskId>`.
        case desk
    }

    /// The SessionID: `local:<uuid>` or `matgate:<account>:<connection>`.
    let id: String
    let kind: Kind
    /// The name shown (the window, the tab, the sidebar).
    var name: String
    var protocolKind: RemoteProtocol
    /// The own connection (kind local).
    var connectionID: UUID?
    /// The Matgate and its connection (kind matgate).
    var matgateAccountID: UUID?
    var matgateConnectionID: UUID?
    /// A connection of a Matgate the person may only watch: no input.
    var watchOnly = false
    /// The desk server, the computer's nine digits and the mode wished for ("view" / "control").
    var deskAccountID: UUID?
    var deskId: String?
    var deskMode: String?
    /// Opened by its address alone: in no list, so nothing of it (a password) is kept. Optional: a target kept by an older version has no such field.
    var quick: Bool?
    /// The screen or a terminal of a computer with a MatGate agent. Optional for the same reason.
    var agent: Agent?

    struct Agent: Hashable, Codable, Sendable {
        var service: AgentService
        /// "windows", "macos", "linux".
        var platform: String
    }

    /// A shell, not a desktop.
    var isTerminal: Bool { agent.map { $0.service.kind == .terminal } ?? protocolKind.isTerminal }

    /// The connection in the library (`ConnectionEntry.id`): a terminal of an agent has an id of its own beside its screen's.
    var entryID: String { agent == nil ? id : String(id.prefix { $0 != "#" }) }

    /// A service of an agent; nil: its files, they are no session.
    init?(_ access: AgentAccess, _ service: AgentService) {
        switch service.kind {
        case .files: return nil
        case .screen: (id, name) = (access.id, access.name)
        case .terminal: (id, name) = (access.id + "#" + service.service, access.name + " · " + service.name)
        }
        kind = .matgate
        protocolKind = .agent
        matgateAccountID = access.account
        matgateConnectionID = access.connection
        watchOnly = service.watchOnly
        agent = Agent(service: service, platform: access.agent.platform)
    }

    /// A computer of a desk server.
    init(deskAccount: UUID, deskId: String, name: String, mode: String) {
        id = "desk:" + deskAccount.uuidString.lowercased() + ":" + deskId
        kind = .desk
        self.name = name
        protocolKind = .other("Desk")
        deskAccountID = deskAccount
        self.deskId = deskId
        deskMode = mode
    }

    init?(_ entry: ConnectionEntry) {
        // databases, websites and files open in the app, they are no sessions; an agent is asked first what it offers
        guard !entry.protocolKind.isAgent, entry.isSupported, !entry.opensInApp, !entry.opensFiles else { return nil }
        id = entry.id
        name = entry.name
        protocolKind = entry.protocolKind
        switch entry {
        case .local(let connection):
            kind = .local
            connectionID = connection.id
        case .matgate(let account, let item):
            kind = .matgate
            matgateAccountID = account
            matgateConnectionID = item.id
            watchOnly = item.isWatchOnly
        }
    }
}
