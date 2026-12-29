import MatFiles
import MatKit
import XCTest
@testable import MatGate

/// The file connections (SFTP, FTP, SMB, WebDAV) in the library: how they are written, their rules, and how they open.
final class FileConnectionTests: XCTestCase {
    private func connection(_ kind: RemoteProtocol, _ host: String = "nas.local") -> RemoteConnection {
        var c = RemoteConnection()
        c.name = "Ablage"
        c.protocolKind = kind
        c.host = host
        c.ignoreCertificate = false
        return c
    }

    @MainActor
    private func model() -> AppModel {
        AppModel(folder: FileManager.default.temporaryDirectory.appendingPathComponent("MatGateTests-" + UUID().uuidString), accountSecrets: MemorySecrets(),
                 vaultSecrets: MemorySecrets(), temporary: true, started: true)
    }

    func testTheKinds() throws {
        for (kind, name, matgate, label, port) in [(RemoteProtocol.sftp, "Sftp", "sftp", "SFTP", 22), (.ftp, "Ftp", "ftp", "FTP", 21),
                                                   (.smb, "Smb", "smb", "SMB", 445), (.webdav, "WebDav", "webdav", "WebDAV", 443)] {
            XCTAssertEqual(RemoteProtocol(name: name), kind)
            XCTAssertEqual(RemoteProtocol(name: name.uppercased()), kind)
            XCTAssertEqual(RemoteProtocol(matgateName: matgate), kind)
            XCTAssertEqual(kind.name, name)
            XCTAssertEqual(kind.label, label)
            XCTAssertEqual(kind.defaultPort, port)
            XCTAssertTrue(kind.isFiles && kind.isSupported)
            XCTAssertFalse(kind.isTerminal || kind.isScreen || kind.isDatabase || kind.isWebsite)
            XCTAssertEqual(try JSONDecoder().decode([RemoteProtocol].self, from: JSONEncoder().encode([kind])), [kind])
        }
        XCTAssertEqual(try JSONDecoder().decode([RemoteProtocol].self, from: Data("[3,4,5,6]".utf8)), [.sftp, .ftp, .smb, .webdav], "ThixGate's numbers")
        XCTAssertEqual(RemoteProtocol.files.filter(\.hasKey), [.sftp])
        XCTAssertEqual(RemoteProtocol.files.filter(\.hasDomain), [.smb])
        XCTAssertEqual(Set(QuickAddress.kinds), Set(RemoteProtocol.remoteAccess + RemoteProtocol.files), "every one of them has a quick connection")
    }

    /// ThixGate's file connections, read and written again, are the same bytes; `FtpPlain` only when set.
    func testAThixGateFileStaysAsItWas() throws {
        var text = ""
        for (index, kind) in ["Sftp", "Ftp", "Smb", "WebDav"].enumerated() {
            text += (index > 0 ? "," : "") + """
            {"Id":"a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5\(index)","Name":"Ablage","Protocol":"\(kind)","Host":"nas","Port":0,"FolderId":null,"CredentialId":null,\
            "UserName":"","Domain":"","Notes":"","Tags":"","IsFavorite":false,"Quality":"Auto","Resolution":"auto","IgnoreCertificate":true,"KeyboardLayout":1031,\
            "Monitors":"","Drives":"","PlaySound":true,"KeyFile":"","Url":"","RootPath":"Daten/Büro","Database":"","Via":"Direct","MatgateAccountId":null,\
            "MatgateConnectionId":null,"SessionOnMatgate":false,"LastUsed":null,"CreateDate":"2026-11-02T09:15:30.1234567+01:00",\
            "UpdateDate":"2026-12-10T18:04:12.7654321+01:00"}
            """
        }
        let read = try JSONDecoder().decode([RemoteConnection].self, from: Data("[\(text)]".utf8))
        XCTAssertEqual(read.map(\.protocolKind), RemoteProtocol.files.map { $0 })
        XCTAssertEqual(read[2].rootPath, "Daten/Büro")
        XCTAssertNil(read[1].ftpPlain)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let written = try JSONValue.parse(encoder.encode(read))
        XCTAssertEqual(written, try JSONValue.parse(Data("[\(text)]".utf8)))
        XCTAssertNil(written.array?[1]["FtpPlain"])

        var plain = read[1]
        plain.ftpPlain = true
        let again = try JSONEncoder().encode(plain)
        XCTAssertEqual(try JSONValue.parse(again)["FtpPlain"], .bool(true))
        XCTAssertEqual(try JSONDecoder().decode(RemoteConnection.self, from: again).ftpPlain, true)
    }

    /// Changing the kind leaves nothing of the one before.
    func testNormalizeKeepsOnlyWhatTheKindHas() {
        var c = connection(.rdp)
        c.domain = "BUERO"
        c.keyFile = "id_ed25519"
        c.rootPath = " Daten/Anna "
        c.monitors = "all"
        c.quality = .fast
        c.resolution = "1920x1080"
        c.pointerMode = "direct"
        c.gfxVideo = true
        c.ftpPlain = true
        c.sessionOnMatgate = true
        c.via = .matgate
        c.matgateAccountId = UUID()

        func normalized(_ kind: RemoteProtocol) -> RemoteConnection {
            var changed = c
            changed.protocolKind = kind
            return LibraryRules.normalize(changed)
        }
        for kind in RemoteProtocol.files {
            let n = normalized(kind)
            XCTAssertEqual(n.rootPath, "Daten/Anna", kind.label)
            XCTAssertEqual(n.domain, kind == .smb ? "BUERO" : "", kind.label)
            XCTAssertEqual(n.keyFile, kind == .sftp ? "id_ed25519" : "", kind.label)
            XCTAssertEqual(n.ftpPlain, kind == .ftp ? true : nil, kind.label)
            XCTAssertEqual(n.quality, .auto)
            XCTAssertEqual(n.resolution, "auto")
            XCTAssertEqual(n.monitors, "")
            XCTAssertNil(n.pointerMode)
            XCTAssertNil(n.gfxVideo)
            XCTAssertFalse(n.sessionOnMatgate, "files are no session on MatGate")
        }
        XCTAssertEqual(normalized(.rdp).rootPath, "")
        XCTAssertNil(normalized(.rdp).ftpPlain)
        XCTAssertEqual(normalized(.rdp).resolution, "1920x1080")
        XCTAssertEqual(normalized(.ssh).keyFile, "id_ed25519")

        var automatic = connection(.ftp)
        automatic.ftpPlain = false
        XCTAssertNil(LibraryRules.normalize(automatic).ftpPlain, "the default is not written")
        var cloud = connection(.webdav, "https://cloud.example/dav")
        cloud.port = 8080
        XCTAssertEqual(LibraryRules.normalize(cloud).port, 0, "the URL has its own port")
    }

    func testTheRules() {
        let data = LibraryData()
        func field(_ c: RemoteConnection) -> String? { LibraryRules.problem(c, in: data)?.field }
        for address in ["cloud.example", "10.0.0.5", "fe80::1", "https://cloud.example", "http://nas:8080/dav", "HTTPS://cloud.example/remote.php/dav/files/anna/",
                        "https://[fe80::1]:8443/dav", "https://cloud.example/B%C3%BCro"] {
            XCTAssertNil(field(connection(.webdav, address)), address)
        }
        for address in ["ftp://cloud.example", "https://", "https:///dav", "https://anna@cloud.example/dav", "https://anna:pw@cloud.example", "https://cloud.example/?a=b",
                        "https://cloud.example/#a", "https://cloud.example/zwei worte", "https://cloud.example:99999/", "cloud.example/dav", "cloud.example:8080"] {
            XCTAssertEqual(field(connection(.webdav, address)), "Host", address)
        }
        for kind in [RemoteProtocol.sftp, .ftp, .smb, .rdp] {
            XCTAssertEqual(field(connection(kind, "https://cloud.example")), "Host", "a URL is WebDAV's alone")
        }

        var c = connection(.smb)
        for folder in ["", "Daten", "Zweite Freigabe/Büro", #"\\nas\Daten"#, "/a..b/.config"] {
            c.rootPath = folder
            XCTAssertNil(field(c), folder)
        }
        for folder in ["Daten/../C$", "..", #"Daten\.."#, "a\nDELE b", String(repeating: "x", count: 501)] {
            c.rootPath = folder
            XCTAssertEqual(field(c), "RootPath", folder)
        }
    }

    func testWhatIsUnencryptedAndWhoseCertificateIsNotChecked() {
        XCTAssertTrue(connection(.vnc).isUnencrypted)
        XCTAssertFalse(connection(.sftp).isUnencrypted)
        XCTAssertFalse(connection(.smb).isUnencrypted)
        var ftp = connection(.ftp)
        XCTAssertFalse(ftp.isUnencrypted, "TLS when the server offers it")
        ftp.ignoreCertificate = true
        XCTAssertTrue(ftp.skipsCertificate)
        ftp.ftpPlain = true
        XCTAssertTrue(ftp.isUnencrypted)
        XCTAssertFalse(ftp.skipsCertificate, "without TLS there is no certificate")

        var dav = connection(.webdav)
        XCTAssertFalse(dav.isUnencrypted, "443")
        dav.port = 8080
        XCTAssertTrue(dav.isUnencrypted, "a name with another port is http, as in Matgate")
        XCTAssertEqual(dav.address, "nas.local:8080")
        dav = connection(.webdav, "HTTPS://nas.local:8443/dav")
        XCTAssertFalse(dav.isUnencrypted)
        XCTAssertEqual(dav.address, "HTTPS://nas.local:8443/dav")
        XCTAssertTrue(connection(.webdav, "http://nas.local").isUnencrypted)
        var sftp = connection(.sftp)
        sftp.ignoreCertificate = true
        XCTAssertFalse(sftp.skipsCertificate, "ThixGate's default says nothing about a kind without certificates")
    }

    // MARK: - opening

    @MainActor
    func testAnOwnFileConnectionOpensItsFiles() async throws {
        let model = model()
        let saved = try await model.save(connection(.sftp), password: "", keepPassword: false)
        let entry = ConnectionEntry.local(saved)
        XCTAssertTrue(entry.isSupported)
        XCTAssertTrue(entry.opensFiles)
        XCTAssertFalse(entry.opensInApp)
        XCTAssertNil(SessionTarget(entry), "never a session")
        let files = FilesWindow(), other = FilesWindow()
        defer { files.close() }
        model.open(entry, in: files)
        XCTAssertNil(other.target, "in the window it was tapped in, in no other")
        XCTAssertEqual(files.target, FilesTarget(source: .local(saved.id), name: "Ablage", protocolKind: .sftp))
        XCTAssertTrue(model.sessions.sessions.isEmpty)
        for _ in 0..<100 where model.data.connection(saved.id)?.lastUsed == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertNotNil(model.data.connection(saved.id)?.lastUsed, "used last")
    }

    @MainActor
    func testAMatgatesFileConnectionOpensThroughIt() {
        let model = model()
        let account = UUID()
        var item = MatgateConnectionItem(name: "Projekte", protocolName: "smb", host: "fs01")
        let files = FilesWindow()
        defer { files.close() }
        model.open(.matgate(account: account, item: item), in: files)
        XCTAssertNil(files.target, "an older MatGate has no files for the app")
        XCTAssertNil(model.lastUsed(.matgate(account: account, item: item)))
        item.opensFiles = true
        model.open(.matgate(account: account, item: item), in: files)
        XCTAssertEqual(files.target, FilesTarget(source: .matgate(account: account, connection: item.id), name: "Projekte", protocolKind: .smb))
        XCTAssertNotNil(model.lastUsed(.matgate(account: account, item: item)))
        XCTAssertNil(model.browsing)
    }

    @MainActor
    func testTheTargetOfTheFiles() async throws {
        let model = model()
        var c = connection(.sftp)
        c.port = 2222
        c.userName = "anna"
        c.rootPath = "/data"
        let sftp = try await model.save(c, password: "pw", keepPassword: true, key: .set("KEY"))
        model.vault.setPassphrase("phrase", for: sftp.id)
        XCTAssertEqual(model.fileTarget(for: sftp), FileTarget(kind: .sftp, host: "nas.local", port: 2222, userName: "anna", password: "pw", rootPath: "/data",
                                                               privateKey: "KEY", passphrase: "phrase"))
        model.knownHosts.trust(host: "nas.local", port: 2222, sha256: String(repeating: "ab", count: 32), subject: "ssh-rsa", scheme: TerminalModel.knownHostsScheme)
        XCTAssertEqual(model.fileTarget(for: sftp).knownHostKey, "ssh-rsa")
        XCTAssertNil(model.fileTarget(for: connection(.sftp)).knownHostKey, "another port")

        var share = connection(.smb)
        share.domain = "BUERO"
        XCTAssertEqual(model.fileTarget(for: share), FileTarget(kind: .smb, host: "nas.local", domain: "BUERO"), "nothing saved: asked for")
        var ftp = connection(.ftp)
        ftp.ftpPlain = true
        XCTAssertEqual(model.fileTarget(for: ftp), FileTarget(kind: .ftp, host: "nas.local", ftpPlain: true))
        var dav = connection(.webdav, "https://cloud.example/dav")
        dav.ignoreCertificate = true
        XCTAssertEqual(model.fileTarget(for: dav), FileTarget(kind: .webdav, host: "https://cloud.example/dav", ignoreCertificate: true))
    }

    #if DEBUG
    /// The invented library has files on this device and in its Matgate, which opens them whatever its version is.
    func testTheDemoHasFiles() throws {
        let account = DemoLibrary.account()
        let tree = LibraryTree(library: DemoLibrary.library(), accounts: [account], matgate: [account.id: DemoLibrary.matgateLibrary()])
        let files = tree.allConnections.map(\.entry).filter(\.opensFiles)
        XCTAssertEqual(files.map(\.protocolKind), [.smb, .sftp, .webdav])
        XCTAssertEqual(files.filter { $0.local == nil }.count, 1)
    }
    #endif
}
