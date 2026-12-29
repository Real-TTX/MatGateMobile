import SwiftUI
import UIKit

/// Opening a computer with a MatGate agent (docs/MATGATE.md › 22): Matgate is asked what it offers, then the first service opens, or the one wished for.
extension AppModel {
    /// The session of it that runs is shown again; else it is asked. While that takes, its sign in the lists turns (`askingAgent`).
    func openAgent(_ account: UUID, _ item: MatgateConnectionItem, _ kind: AgentService.Kind? = nil, in files: FilesWindow) {
        let id = AgentAccess.id(account, item.id)
        if kind == nil, let running = sessions.running(id) {
            sessions.open(running.target)
            return
        }
        askingAgent = id
        agentTask = Task { [weak self] in
            guard let self else { return }
            do {
                let agent = try await agentOffer(account, item.id)
                guard !Task.isCancelled else { return }
                askingAgent = nil
                let access = AgentAccess(account: account, connection: item.id, name: item.name, agent: agent)
                agents[id] = access
                if let refusal = access.refusal(kind) {
                    notice = refusal
                } else if let service = kind.flatMap(agent.first) ?? agent.services.first {
                    open(service, of: access, in: files)
                }
            } catch {
                guard !Task.isCancelled else { return }
                askingAgent = nil
                notice = Self.agentProblem(error)
                if error as? MatgateError == .signedOut { await refresh(account) }
            }
        }
    }

    static func agentProblem(_ error: Error) -> String {
        if case .server(status: 404, _) = error as? MatgateError { return String(localized: "This connection no longer exists, or you may not open it.") }
        return error.localizedDescription
    }

    /// Something else was opened meanwhile.
    func stopAskingAgent() {
        agentTask?.cancel()
        agentTask = nil
        askingAgent = nil
    }

    private func agentOffer(_ account: UUID, _ connection: UUID) async throws -> MatgateAgent {
        #if DEBUG
        if account == DebugHooks.demoAccountID { return try await DemoMatgate.agent(connection) }
        #endif
        return try await accountStore.agent(connection, on: account)
    }

    /// One service of an agent, also from another one of it: the page that lies over the library goes first, a session goes on behind it.
    func open(_ service: AgentService, of access: AgentAccess, in files: FilesWindow?) {
        stopAskingAgent()
        if let target = SessionTarget(access, service) {
            guard files?.model != nil else {
                sessions.open(target)
                return
            }
            files?.close()
            agentTask = Task {
                await Covers.gone()
                if !Task.isCancelled { sessions.open(target) }
            }
        } else if let files {
            let target = FilesTarget(source: .matgate(account: access.account, connection: access.connection), name: access.name, protocolKind: .agent)
            // the iPad shows its sessions in the page, only the phone has one over it
            guard sessions.presented != nil, Covers.any else {
                files.open(target, app: self)
                return
            }
            sessions.presented = nil
            agentTask = Task {
                await Covers.gone()
                if !Task.isCancelled { files.open(target, app: self) }
            }
        }
    }
}

/// What lies over the pages of the app: iOS shows no second page over them while the first one still goes.
@MainActor
private enum Covers {
    static var any: Bool {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.filter { $0.activationState == .foregroundActive }
            .flatMap(\.windows).contains { $0.rootViewController?.presentedViewController != nil }
    }

    /// Waits until nothing does, three seconds at most (another window may show a sheet).
    static func gone() async {
        for _ in 0..<30 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if Task.isCancelled || !any { return }
        }
    }
}

/// The other services of the agent whose session is shown.
struct AgentServices: View {
    enum Look {
        /// A line of its own with words: the phone's unfolded bar.
        case line
        /// Symbols in the iPad's line.
        case symbols
        /// One symbol with a menu, where the iPad's line is narrow.
        case menu
    }

    @Environment(AppModel.self) private var app: AppModel?
    @Environment(FilesWindow.self) private var files: FilesWindow?
    let target: SessionTarget
    let look: Look
    var used: () -> Void = {}

    /// What a session of an agent has room for: none, or its line.
    @MainActor
    static func others(_ target: SessionTarget, in app: AppModel?) -> [AgentService] {
        guard let shown = target.agent else { return [] }
        return app?.agents[target.entryID]?.agent.services.filter { $0.id != shown.service.id } ?? []
    }

    var body: some View {
        let others = Self.others(target, in: app)
        if let access = app?.agents[target.entryID], !others.isEmpty, files != nil {
            switch look {
            case .line:
                HStack(spacing: 8) {
                    AgentServiceButtons(services: others, open: { open($0, access) }) { name, symbol in
                        // a name that has no room (three of them, large letters) leaves its symbol, never half a word
                        ViewThatFits(in: .horizontal) {
                            Label { Text(verbatim: name) } icon: { Image(systemName: symbol) }.lineLimit(1)
                            VStack(spacing: 1) {
                                Image(systemName: symbol)
                                Text(verbatim: name).font(.system(size: 11, weight: .medium)).lineLimit(1)
                            }
                            Image(systemName: symbol)
                        }
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 6)
                            .frame(maxWidth: .infinity, minHeight: 38)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                            .frame(minHeight: BarCell.size)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 4)
            case .symbols:
                AgentServiceButtons(services: others, open: { open($0, access) }) { _, symbol in
                    Image(systemName: symbol).font(BarStyle.symbol).modifier(BarCell(width: 38))
                }
                .buttonStyle(BarButtonStyle())
            case .menu:
                Menu {
                    ForEach(others) { service in
                        Button(service.name, systemImage: service.symbol) { open(service, access) }
                            .accessibilityIdentifier("agent." + service.kind.rawValue)
                    }
                } label: {
                    Image(systemName: "square.grid.2x2").font(BarStyle.symbol).modifier(BarCell(width: 38))
                }
                .buttonStyle(BarButtonStyle())
                .accessibilityLabel(Text("More of this computer"))
                .accessibilityIdentifier("agent.more")
            }
        }
    }

    private func open(_ service: AgentService, _ access: AgentAccess) {
        used()
        app?.open(service, of: access, in: files)
    }
}

/// A button for each kind of service; several terminals are the menu of one.
struct AgentServiceButtons<Face: View>: View {
    let services: [AgentService]
    let open: (AgentService) -> Void
    @ViewBuilder let face: (_ name: String, _ symbol: String) -> Face

    var body: some View {
        ForEach(AgentService.Kind.allCases, id: \.self) { kind in
            let some = services.filter { $0.kind == kind }
            if let service = some.first {
                if some.count == 1 {
                    Button { open(service) } label: { face(service.name, service.symbol) }
                        .accessibilityLabel(Text(verbatim: service.name))
                        .accessibilityIdentifier("agent." + kind.rawValue)
                } else {
                    Menu {
                        ForEach(some) { service in
                            Button(service.name) { open(service) }
                        }
                    } label: {
                        face(String(localized: "Terminal"), service.symbol)
                    }
                    .accessibilityLabel(Text("Terminal"))
                    .accessibilityIdentifier("agent." + kind.rawValue)
                }
            }
        }
    }
}
