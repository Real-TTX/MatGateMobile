import Foundation
import MatFiles

// TEMPORARY: the lane "library" brings `AppModel.fileTarget(for:)` with exactly this signature; this file goes when both are merged.
extension AppModel {
    func fileTarget(for connection: RemoteConnection) -> FileTarget {
        let kind = FileTarget.Kind(rawValue: connection.protocolKind.name.lowercased()) ?? .sftp
        return FileTarget(kind: kind, host: kind == .webdav && !connection.url.isEmpty ? connection.url : connection.host, port: connection.port,
                          userName: connection.userName, password: vault.password(for: connection.id) ?? "", domain: connection.domain,
                          rootPath: connection.rootPath, privateKey: vault.privateKey(for: connection.id), passphrase: vault.passphrase(for: connection.id),
                          ignoreCertificate: connection.ignoreCertificate)
    }
}
