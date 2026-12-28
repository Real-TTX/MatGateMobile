import Foundation
import MatRemoteCore

/// The files of a server (docs/MATGATE.md › 19): one contract for SFTP (`MatSSH.SFTPFileSystem`), FTP and WebDAV (`FTPFileSystem`, `WebDAVFileSystem`),
/// SMB (`MatSMB.SMBFileSystem`) and the files of a Matgate (the app's `MatgateFiles`) – what Matgate's `Mat.Remote/Files/RemoteFiles.cs` is there.
///
/// **Paths** are virtual, as in Matgate: "/" is the root of the CONNECTION (`FileTarget.rootPath` on the server), "/folder/name" below it, always with a
/// leading and without a trailing slash, names as the server has them (never percent-encoded). No path leads out of the root: "..", "." and empty
/// parts are refused (`FilePath`).
///
/// **Errors** are `FileError` (and `CancellationError`, when the task was cancelled); nothing else leaves a file system.
///
/// **Threads**: every call may come from any task. A file system runs what its connection can do at one time and lets the rest wait (FTP: one after
/// another). A cancelled call ends soon and leaves the connection usable or closed-and-reopened by itself, never stuck.
///
/// **Reconnecting**: a server drops an idle connection. A call that meets a dead connection opens a new one once by itself – signed in with what the
/// person already gave, without asking again – and goes on, unless bytes of an upload already went.
public protocol RemoteFileSystem: AnyObject, Sendable {
    /// Connects and signs in, asking `host` for what is missing or refused (three tries, as a session). Returns once "/" can be listed.
    /// The file system keeps `host` strongly until `close`.
    func connect(host: FileHost) async throws
    /// The entries of a folder, unsorted, without "." and "..".
    func list(_ path: String) async throws -> [RemoteFile]
    /// Brings a file to `url` (which does not exist yet or is replaced), streamed – never the whole file in memory. `progress`: the bytes so far.
    func download(_ path: String, to url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws
    /// Puts the file at `url` on the server as `path`, streamed. A file that is there is replaced only with `overwrite`, else `.exists`.
    /// An upload that failed or was cancelled leaves no half file behind where the protocol allows it.
    func upload(_ url: URL, to path: String, overwrite: Bool, progress: @escaping @Sendable (Int64) -> Void) async throws
    /// A new folder; `.exists` when something of that name is there.
    func createFolder(_ path: String) async throws
    /// Deletes a file, or a folder with everything in it. A symbolic link is deleted itself, never what it points to.
    func delete(_ file: RemoteFile) async throws
    /// Renames or moves; never over something that is there (`.exists`).
    func move(_ path: String, to newPath: String) async throws
    /// What it can do and may do (after `connect`).
    var capabilities: FileCapabilities { get }
    /// Ends it; what runs throws `.cancelled`.
    func close()
}

public struct FileCapabilities: Sendable, Equatable {
    /// Nothing may be changed here (a Matgate's "Nur lesen").
    public var readOnly: Bool
    /// The connection is not encrypted (FTP without TLS, WebDAV over http).
    public var unencrypted: Bool
    /// "/" lists the shares of the server (SMB without a share): there nothing can be made, deleted or renamed.
    public var rootIsFixed: Bool
    public init(readOnly: Bool = false, unencrypted: Bool = false, rootIsFixed: Bool = false) {
        self.readOnly = readOnly; self.unencrypted = unencrypted; self.rootIsFixed = rootIsFixed
    }
}

/// An entry of a folder.
public struct RemoteFile: Sendable, Hashable, Identifiable {
    public var name: String
    /// The virtual path (see `RemoteFileSystem`).
    public var path: String
    public var isFolder: Bool
    /// A symbolic link (`isFolder` says what it leads to).
    public var isLink: Bool
    /// nil: a folder, or the server does not say.
    public var size: Int64?
    public var modified: Date?
    public var id: String { path }
    /// Hidden by its name (".profile") or by the server (SMB's hidden and system files, "C$").
    public var isHidden: Bool
    public init(name: String, path: String, isFolder: Bool, isLink: Bool = false, size: Int64? = nil, modified: Date? = nil, isHidden: Bool? = nil) {
        self.name = name; self.path = path; self.isFolder = isFolder; self.isLink = isLink; self.size = size; self.modified = modified
        self.isHidden = isHidden ?? name.hasPrefix(".")
    }
}

/// Where a file connection goes and how it signs in – Matgate's `Mat.Remote/Files/FileTarget.cs`.
public struct FileTarget: Sendable, Equatable {
    public enum Kind: String, Sendable, CaseIterable {
        case sftp, ftp, smb, webdav
        public var defaultPort: Int {
            switch self {
            case .sftp: return 22
            case .ftp: return 21
            case .smb: return 445
            case .webdav: return 443
            }
        }
    }

    public var kind: Kind
    /// A name or an address; WebDAV also a whole URL ("https://cloud.example/remote.php/dav").
    public var host: String
    /// 0: the default of the kind.
    public var port: Int
    public var userName: String
    /// The stored password ("" = none: asked for when the server wants one).
    public var password: String
    /// SMB: the Windows domain.
    public var domain: String
    /// The connection's root on the server ("/home/user", "share/folder"); "": the server's own (SFTP and FTP: the home folder; SMB: the shares).
    public var rootPath: String
    /// SFTP: the text of the key, and its stored passphrase.
    public var privateKey: String?
    public var passphrase: String?
    /// SFTP: the host key the server is known by, asked for first (its algorithm or that one's name); nil: not known yet.
    public var knownHostKey: String?
    /// WebDAV and FTP over TLS: accept any certificate without asking.
    public var ignoreCertificate: Bool
    /// FTP: never TLS, also when the server offers it (its TLS may be broken); false: TLS when the server offers it (explicit, AUTH TLS).
    public var ftpPlain: Bool

    public init(kind: Kind, host: String, port: Int = 0, userName: String = "", password: String = "", domain: String = "", rootPath: String = "",
                privateKey: String? = nil, passphrase: String? = nil, knownHostKey: String? = nil, ignoreCertificate: Bool = false,
                ftpPlain: Bool = false) {
        self.kind = kind; self.host = host; self.port = port; self.userName = userName; self.password = password; self.domain = domain
        self.rootPath = rootPath; self.privateKey = privateKey; self.passphrase = passphrase; self.knownHostKey = knownHostKey
        self.ignoreCertificate = ignoreCertificate; self.ftpPlain = ftpPlain
    }

    public var effectivePort: Int { port > 0 ? port : kind.defaultPort }
}

/// The key an SSH server showed, as the app shows and keeps it (`MatSSH.SSHHostKey` without its module).
public struct FileHostKey: Sendable, Equatable {
    public var host: String
    public var port: Int
    /// "ssh-ed25519", …
    public var algorithm: String
    /// SHA-256 of the key, lowercase hex, and as OpenSSH writes it ("SHA256:…").
    public var sha256: String
    public var fingerprint: String
    public init(host: String, port: Int, algorithm: String, sha256: String, fingerprint: String) {
        self.host = host; self.port = port; self.algorithm = algorithm; self.sha256 = sha256; self.fingerprint = fingerprint
    }
}

/// What a file system asks of the app while it connects. Each may take as long as the person needs (a sheet).
public protocol FileHost: AnyObject, Sendable {
    /// The user name and/or password (`request.need`; `failed`: the ones before were refused); nil = cancelled.
    func credentials(_ request: CredentialRequest) async -> Credentials?
    /// SFTP: the passphrase of the key (`failed`: the one before did not open it); nil = go on without the key.
    func passphrase(failed: Bool) async -> String?
    /// SFTP: the server's host key; asked at every connection (the app knows which it trusts).
    func trust(_ key: FileHostKey) async -> TrustDecision
    /// TLS: a certificate the system does not trust (never asked with `ignoreCertificate`).
    func trust(_ certificate: CertificateInfo) async -> TrustDecision
}

/// An error of the files of a server. `message` is English and for the log and the details; the app says it by `kind` in the person's language.
public struct FileError: Error, Sendable, Equatable, CustomStringConvertible {
    public enum Kind: Sendable, Equatable {
        /// The user name or password was refused (three times, or no way to sign in).
        case signIn
        /// The certificate or host key was not trusted.
        case certificate
        /// The server cannot be reached, or the connection broke.
        case network
        /// The file, folder or share is not there.
        case notFound
        /// The account may not do that.
        case denied
        /// Something of that name is there.
        case exists
        /// The server is full, or the account's space.
        case full
        /// The name has characters the server does not take, or leads out of the root.
        case invalidName
        /// Nothing may be changed here.
        case readOnly
        case cancelled
        /// The device was signed out of the Matgate.
        case signedOut
        /// The server wants something this app does not have (SMB 1 only, FTP's TLS session reuse …): `message` says what.
        case unsupported
        /// The other side does not speak the protocol as expected, or said something else: `message` has its words.
        case other
    }
    /// What an engine itself knows about the cause, for the app to say in the person's language; `message` stays English, for the log. Without a
    /// reason `message` of `.unsupported` and `.other` holds the server's own words and is shown as it is.
    public enum Reason: Sendable, Equatable {
        /// An overwrite stopped halfway: the old file and the new one lie in the folder under these names.
        case notReplaced(old: String, new: String)
        case folderNotEmpty
        case openElsewhere
        /// The file changed on the server while it was read.
        case changedWhileReading
        /// The transfer ended with fewer or more bytes than the file has.
        case incomplete
        case isFolder
        case notAFile
        case link
        case intoItself
        case betweenShares
        /// No version of SMB, or no encryption, that both sides have.
        case noCommonSMB
        /// An answer that was to be signed or encrypted was not, or was changed on its way.
        case notGenuine
        /// An answer that does not hold what the protocol says.
        case unreadable
        case onlySMB1
        case noFileServer
        case noSFTP
        case noWebDAV
        /// The server demands TLS, which is switched off for the connection.
        case needsTLS
        /// No TLS version or session handling in common.
        case tlsFailed
        case dataConnection
        case signInMethod
        /// iOS allows http only for an IP address, a bare name or *.local.
        case httpNotAllowed
        /// iOS takes an untrusted certificate only from an IP address, a bare name or *.local.
        case certificateNotAllowed
        case shareListDenied
        case localFile
    }
    public var kind: Kind
    public var message: String
    public var reason: Reason?
    public init(_ kind: Kind, _ message: String, reason: Reason? = nil) { self.kind = kind; self.message = message; self.reason = reason }
    public var description: String { message }
}

/// Virtual paths (`RemoteFileSystem`).
public enum FilePath {
    /// "/a/b" from "a/b/", "//a//b"; throws `.invalidName` for "." and ".." and for control characters.
    public static func normalized(_ path: String) throws -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        for part in parts { try check(part) }
        return "/" + parts.joined(separator: "/")
    }

    public static func parts(_ path: String) -> [String] { path.split(separator: "/", omittingEmptySubsequences: true).map(String.init) }
    public static func name(_ path: String) -> String { parts(path).last ?? "" }
    /// The folder of a path; "/" for "/".
    public static func parent(_ path: String) -> String { "/" + parts(path).dropLast().joined(separator: "/") }
    public static func join(_ folder: String, _ name: String) -> String { folder == "/" || folder.isEmpty ? "/" + name : folder + "/" + name }

    /// Whether `path` is `folder` or lies in it.
    public static func contains(_ folder: String, _ path: String) -> Bool { folder == "/" || path == folder || path.hasPrefix(folder + "/") }

    /// A name for a file or folder: not empty, no slash, not "." or "..", no control characters (a line break in an FTP path would be a second command).
    public static func check(_ name: String) throws {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            throw FileError(.invalidName, "Not a valid name: \(name.debugDescription)")
        }
    }
}
