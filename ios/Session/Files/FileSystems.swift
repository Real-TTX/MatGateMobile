import Foundation
import MatFiles
import MatSMB
import MatSSH

/// Copies on the server itself, without the detour through this device (a Matgate can; `newPath` keeps the name of `path`).
protocol ServerCopying: RemoteFileSystem {
    func copy(_ path: String, to newPath: String) async throws
}

/// The file system of a target: an engine of MatRemote for an own connection, `MatgateFiles` for one of a Matgate, the invented files of the demo.
enum FileSystems {
    @MainActor
    static func make(_ target: FilesTarget, app: AppModel) async throws -> RemoteFileSystem {
        #if DEBUG
        if DemoFiles.opens(target, app: app) { return DemoFiles.make() }
        #endif
        switch target.source {
        case .local(let id):
            guard let connection = app.connection(id) else {
                throw FileError(.other, String(localized: "The connection no longer exists."))
            }
            return try engine(app.fileTarget(for: connection))
        case .matgate(let account, let connection):
            guard let known = await app.accountStore.account(account), let server = known.server, let token = await app.accountStore.token(account) else {
                throw FileError(.signedOut, "no token for this Matgate")
            }
            return MatgateFiles(server: server, token: token, connection: connection)
        }
    }

    private static func engine(_ target: FileTarget) throws -> RemoteFileSystem {
        #if FILES_ENGINES
        switch target.kind {
        case .sftp: return SFTPFileSystem(target: target)
        case .ftp: return FTPFileSystem(target: target)
        case .webdav: return WebDAVFileSystem(target: target)
        case .smb: return SMBFileSystem(target: target)
        }
        #elseif DEBUG
        return DemoFiles.make()
        #else
        throw FileError(.unsupported, "built without the file engines")
        #endif
    }
}

extension AppModel {
    /// The files of a Matgate met a 401: it signed this device out – the library says so (as `dataSignedOut`).
    func filesSignedOut(_ target: FilesTarget) {
        files = nil
        if case .matgate(let account, _) = target.source {
            Task { await refresh(account) }
        }
    }
}
