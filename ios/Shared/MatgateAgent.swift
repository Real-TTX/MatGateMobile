import Foundation

// A computer with a MatGate agent (docs/MATGATE.md › 22): what it offers – its screen, its files, terminals – is asked anew before it opens.

/// `GET /app/api/agent/{id}` (Matgate 0.107.0).
struct MatgateAgent: Decodable, Hashable, Sendable {
    enum Offline: String, Sendable {
        /// The computer is off, or its agent does not run.
        case notConnected
        /// Matgate finds no way to it.
        case unreachable
    }

    var online: Bool
    /// "windows", "macos" or "linux".
    var platform = ""
    var offline: Offline?
    /// In the order of Matgate: the first one opens with a tap. Kinds this app does not know are left out.
    var services: [AgentService] = []

    init(online: Bool, platform: String = "", offline: Offline? = nil, services: [AgentService] = []) {
        (self.online, self.platform, self.offline, self.services) = (online, platform, offline, services)
    }

    private enum CodingKeys: String, CodingKey { case online, platform, offline, services }

    private struct Service: Decodable {
        var kind: String
        var id: String?
        var title: String?
        var watchOnly: Bool?
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        online = try c.decodeIfPresent(Bool.self, forKey: .online) ?? false
        // the name of the agent's program: "win-x64", "osx-arm64", "linux-x64"
        let program = try c.decodeIfPresent(String.self, forKey: .platform)?.lowercased() ?? ""
        platform = [("win", "windows"), ("osx", "macos"), ("mac", "macos"), ("linux", "linux")].first { program.hasPrefix($0.0) }?.1 ?? program
        offline = try c.decodeIfPresent(String.self, forKey: .offline).map { Offline(rawValue: $0) ?? .notConnected }
        services = try (c.decodeIfPresent([Service].self, forKey: .services) ?? []).compactMap { service in
            guard let kind = AgentService.Kind(rawValue: service.kind) else { return nil }
            return AgentService(kind: kind, service: service.id ?? "", title: service.title ?? "", watchOnly: service.watchOnly ?? false)
        }
    }

    func first(_ kind: AgentService.Kind) -> AgentService? { services.first { $0.kind == kind } }
}

/// One thing an agent offers.
struct AgentService: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable, CaseIterable { case screen, files, terminal }

    var kind: Kind
    /// Matgate's id of it (a terminal: its plugin).
    var service = ""
    /// A terminal's own name ("PowerShell").
    var title = ""
    var watchOnly = false

    var id: String { kind.rawValue + ":" + service }

    var name: String {
        switch kind {
        case .screen: return String(localized: "Screen")
        case .files: return String(localized: "Files")
        case .terminal: return title.isEmpty ? String(localized: "Terminal") : title
        }
    }

    var symbol: String {
        switch kind {
        case .screen: return "display"
        case .files: return "folder"
        case .terminal: return "terminal"
        }
    }
}

/// An agent of a Matgate as it answered last: what its sessions and its files show of the other services.
struct AgentAccess: Hashable, Sendable {
    var account: UUID
    var connection: UUID
    var name: String
    var agent: MatgateAgent

    var id: String { Self.id(account, connection) }

    /// The id of its entry in the library, and of the session with its screen.
    static func id(_ account: UUID, _ connection: UUID) -> String {
        "matgate:" + account.uuidString.lowercased() + ":" + connection.uuidString.lowercased()
    }

    /// Why nothing (or not this) opens, in one sentence; nil: it does.
    func refusal(_ kind: AgentService.Kind? = nil) -> String? {
        if !agent.online {
            return agent.offline == .unreachable ? String(localized: "The MatGate server cannot reach “\(name)”.")
                : String(localized: "“\(name)” is not connected. Is the computer on?")
        }
        if agent.services.isEmpty { return String(localized: "“\(name)” offers nothing you may open.") }
        guard let kind, agent.first(kind) == nil else { return nil }
        switch kind {
        case .screen: return String(localized: "“\(name)” does not share its screen.")
        case .files: return String(localized: "“\(name)” shares no files.")
        case .terminal: return String(localized: "“\(name)” offers no terminal.")
        }
    }
}
