import Foundation

/// The files of a connection open in the app (`FilesWindow`, docs/MATGATE.md › 19): an own SFTP, FTP, SMB or WebDAV connection, which this device
/// opens itself, or one of a Matgate, whose files come through Matgate (its login stays there).
struct FilesTarget: Identifiable, Hashable, Sendable {
    enum Source: Hashable, Sendable {
        /// An own connection, or one opened by its address alone (`AppModel.connection(_:)`).
        case local(UUID)
        case matgate(account: UUID, connection: UUID)
    }

    var source: Source
    var name: String
    var protocolKind: RemoteProtocol

    var id: Source { source }

    /// The computer with an agent whose files these are.
    @MainActor
    func agent(in app: AppModel?) -> AgentAccess? {
        guard protocolKind.isAgent, case .matgate(let account, let connection) = source else { return nil }
        return app?.agents[AgentAccess.id(account, connection)]
    }
}
