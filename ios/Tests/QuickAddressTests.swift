import XCTest
@testable import MatGate

/// Home's field: an address as people type it, and what it finds.
final class QuickAddressTests: XCTestCase {
    private func read(_ text: String) -> QuickAddress? { QuickAddress(text) }

    func testAddresses() {
        XCTAssertEqual(read("ts01"), QuickAddress(host: "ts01"))
        XCTAssertEqual(read(" 10.0.0.5 "), QuickAddress(host: "10.0.0.5"))
        XCTAssertEqual(read("rdp://ts01:3390"), QuickAddress(host: "ts01", kind: .rdp, port: 3390))
        XCTAssertEqual(read("ssh root@web01"), QuickAddress(host: "web01", kind: .ssh, user: "root"))
        XCTAssertEqual(read("root@web01"), QuickAddress(host: "web01", kind: .ssh, user: "root"), "a user stands for SSH")
        XCTAssertEqual(read("10.0.0.5:22"), QuickAddress(host: "10.0.0.5", kind: .ssh, port: 22), "the port stands for the kind")
        XCTAssertEqual(read("10.0.0.5:5901"), QuickAddress(host: "10.0.0.5", kind: .vnc, port: 5901))
        XCTAssertEqual(read("10.0.0.5:3390"), QuickAddress(host: "10.0.0.5", port: 3390))
        XCTAssertEqual(read("[fe80::1]:5900"), QuickAddress(host: "fe80::1", kind: .vnc, port: 5900))
        XCTAssertEqual(read("fe80::1"), QuickAddress(host: "fe80::1"))
        XCTAssertEqual(read("vnc://pi.local/"), QuickAddress(host: "pi.local", kind: .vnc))
    }

    func testAddressesOfFiles() {
        XCTAssertEqual(read("sftp://anna@web01:2222/var/www/"), QuickAddress(host: "web01", kind: .sftp, port: 2222, user: "anna", path: "/var/www"))
        XCTAssertEqual(read("ftp://nas.local"), QuickAddress(host: "nas.local", kind: .ftp))
        XCTAssertEqual(read("smb nas.local"), QuickAddress(host: "nas.local", kind: .smb))
        XCTAssertEqual(read("smb nas.local/Zweite Freigabe"), QuickAddress(host: "nas.local", kind: .smb, path: "/Zweite Freigabe"))
        XCTAssertEqual(read("smb://nas/Zweite%20Freigabe/Büro"), QuickAddress(host: "nas", kind: .smb, path: "/Zweite Freigabe/Büro"))
        XCTAssertEqual(read("cifs://nas"), QuickAddress(host: "nas", kind: .smb))
        XCTAssertEqual(read(#"\\server\Zweite Freigabe\Ordner 1"#), QuickAddress(host: "server", kind: .smb, path: "/Zweite Freigabe/Ordner 1"))
        XCTAssertEqual(read("webdav cloud.example/remote.php/dav"), QuickAddress(host: "cloud.example", kind: .webdav, path: "/remote.php/dav"))
        XCTAssertEqual(read("davs://anna@cloud.example:8443/dav"),
                       QuickAddress(host: "cloud.example", kind: .webdav, port: 8443, user: "anna", path: "/dav", secure: true))
        XCTAssertEqual(read("webdav http://nas/dav"), QuickAddress(host: "nas", kind: .webdav, path: "/dav", secure: false))
        XCTAssertEqual(read("nas:21"), QuickAddress(host: "nas", kind: .ftp, port: 21))
        XCTAssertEqual(read("nas:445"), QuickAddress(host: "nas", kind: .smb, port: 445))
        XCTAssertEqual(read("sftp://anna%40firma:geheim@web01/a@b"), QuickAddress(host: "web01", kind: .sftp, user: "anna@firma", path: "/a@b"),
                       "a password in the address is not taken")
        XCTAssertNil(read("https://cloud.example/dav"), "a website, unless WebDAV was chosen")
        XCTAssertEqual(QuickAddress("https://cloud.example/dav?x=1", wanted: .webdav), QuickAddress(host: "cloud.example", kind: .webdav, path: "/dav", secure: true))
        XCTAssertEqual(QuickAddress.named("sftp://nas"), .sftp)
        XCTAssertEqual(QuickAddress.named(#"\\nas"#), .smb)
        XCTAssertNil(QuickAddress.named("root@nas:22"), "a port and a user only hint at it")
        XCTAssertNil(QuickAddress.named("sftp"))
        for text in ["smb nas", #"\\nas\daten"#, "smb://nas/Zweite Freigabe", "davs://nas"] { XCTAssertTrue(QuickAddress.looksLikeAddress(text), text) }
    }

    func testTheFolderBecomesTheStartFolder() {
        func connection(_ text: String, _ kind: RemoteProtocol) -> RemoteConnection { QuickAddress(text, wanted: kind)!.connection(as: kind) }
        XCTAssertEqual(connection("sftp://web01/var/www", .sftp).rootPath, "/var/www")
        XCTAssertEqual(connection(#"\\nas\Zweite Freigabe\x"#, .smb).rootPath, "Zweite Freigabe/x", "a share without a slash in front")
        XCTAssertEqual(connection("nas/x", .ssh).rootPath, "", "a terminal has none")
        XCTAssertEqual(connection("davs://cloud.example/dav", .webdav).host, "cloud.example", "https is what a name alone means")
        XCTAssertEqual(connection("davs://cloud.example:8443/dav", .webdav).host, "https://cloud.example:8443")
        XCTAssertEqual(connection("dav://[fe80::1]/dav", .webdav).host, "http://[fe80::1]")
        XCTAssertEqual(connection("http://nas:8080/dav", .webdav).address, "http://nas:8080")
        XCTAssertEqual(connection("http://nas:8080/dav", .webdav).rootPath, "/dav")
        XCTAssertEqual(connection("nas:8080", .webdav).port, 8080)
        for text in ["davs://cloud.example:8443/dav", "dav://[fe80::1]/dav"] {
            XCTAssertNil(LibraryRules.problem(connection(text, .webdav), in: LibraryData()), text)
        }
    }

    func testNoAddresses() {
        for text in ["", "  ", "two words", "https://nas.local/", "ts01:99999", "ts01:abc", "a b c", "ssh ", "rdp://", "hallo!", "ftps://nas", "sftp", "smb://", "\\\\",
                     "sftp://nas/../etc", "smb zwei worte"] {
            XCTAssertNil(read(text), text)
        }
        XCTAssertTrue(QuickAddress.looksLikeAddress("10.0.0.5"))
        XCTAssertTrue(QuickAddress.looksLikeAddress("rdp ts01"))
        XCTAssertFalse(QuickAddress.looksLikeAddress("Büro"))
        XCTAssertFalse(QuickAddress.looksLikeAddress("Kunde Müller"))
    }

    func testTheConnectionOfAnAddress() {
        let connection = QuickAddress(host: "ts01", port: 3389, user: "anna").connection(as: .rdp)
        XCTAssertEqual(connection.port, 0, "the default port is none")
        XCTAssertEqual(connection.userName, "anna")
        XCTAssertFalse(connection.ignoreCertificate, "the certificate is checked")
        XCTAssertEqual(QuickAddress(host: "ts01", port: 3390).connection(as: .rdp).port, 3390)
    }

    private func tree(_ term: String) -> LibraryTree {
        var data = LibraryData()
        for (name, host) in [("Terminalserver", "10.0.0.50"), ("Archiv", "archiv.local"), ("Server Archiv", "10.0.0.7")] {
            var connection = RemoteConnection()
            connection.name = name
            connection.host = host
            data.connections.append(connection)
        }
        return LibraryTree(library: data, accounts: [], matgate: [:], search: term)
    }

    private func hits(_ term: String) -> [String] { HomeHit.all(for: term, in: tree(term)).map { $0.isAddress ? $0.kind.label : $0.title } }

    func testWhatTheFieldFinds() {
        XCTAssertEqual(hits("archiv"), ["Archiv", "Server Archiv"], "the name itself comes first, and a word is no address")
        XCTAssertEqual(hits("10.0.0.5"), ["RDP", "Terminalserver", "SSH", "VNC", "SFTP", "SMB"], "“Return” must not open the 10.0.0.50 of the list")
        XCTAssertEqual(hits("10.0.0.50"), ["Terminalserver", "RDP", "SSH", "VNC", "SFTP", "SMB"], "the saved one is at exactly this address")
        XCTAssertEqual(hits("neuer-rechner"), ["RDP", "SSH", "VNC", "SFTP", "SMB"], "nothing saved: it may be a computer's name")
        XCTAssertEqual(hits("root@web01"), ["SSH"])
        XCTAssertEqual(hits("nas.local/daten"), ["SFTP", "SMB", "FTP", "WebDAV"], "only the files have a folder")
        XCTAssertEqual(hits(#"\\nas\daten"#), ["SMB"])
        XCTAssertEqual(hits("gibt es nicht"), [])
    }

    @MainActor
    func testTheSameAddressShowsTheSessionThatRuns() {
        let model = AppModel(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), accountSecrets: MemorySecrets(),
                             vaultSecrets: MemorySecrets(), temporary: true, started: true)
        let address = QuickAddress(host: "127.0.0.1", port: 1)
        model.connect(to: address, as: .vnc, in: FilesWindow())
        model.connect(to: address, as: .vnc, in: FilesWindow())
        XCTAssertEqual(model.sessions.sessions.count, 1)
        let target = model.sessions.sessions[0].target
        XCTAssertEqual(target.quick, true, "nothing of it is kept")
        XCTAssertEqual(target.connectionID.flatMap(model.connection)?.host, "127.0.0.1")
        XCTAssertTrue(model.data.connections.isEmpty, "it is in no list")
        model.sessions.close(target.id)
    }

    @MainActor
    func testAnAddressOfFilesOpensTheFilesAndNoSession() throws {
        let model = AppModel(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), accountSecrets: MemorySecrets(),
                             vaultSecrets: MemorySecrets(), temporary: true, started: true)
        let files = FilesWindow()
        defer { files.close() }
        model.connect(to: try XCTUnwrap(QuickAddress("smb://nas/daten")), as: .smb, in: files)
        let first = try XCTUnwrap(files.target)
        XCTAssertEqual(first.protocolKind, .smb)
        guard case .local(let id) = first.source else { return XCTFail("an own connection") }
        XCTAssertEqual(model.connection(id)?.rootPath, "daten")
        XCTAssertTrue(model.sessions.sessions.isEmpty)
        XCTAssertTrue(model.data.connections.isEmpty, "it is in no list")
        model.connect(to: try XCTUnwrap(QuickAddress("smb://NAS/daten")), as: .smb, in: files)
        XCTAssertEqual(files.target, first, "the same address is the same connection")
        model.connect(to: try XCTUnwrap(QuickAddress("smb://nas/anderes")), as: .smb, in: files)
        XCTAssertNotEqual(files.target?.source, first.source, "another folder is another one")
    }

    func testFoldedGroups() {
        let folded = Folded.toggled("b", in: Folded.toggled("a", in: ""))
        XCTAssertTrue(Folded.contains("a", in: folded))
        XCTAssertFalse(Folded.contains("", in: folded))
        XCTAssertFalse(Folded.contains("a", in: Folded.toggled("a", in: folded)))
    }
}
