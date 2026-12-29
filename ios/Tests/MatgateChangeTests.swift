import MatKit
import XCTest
@testable import MatGate

/// Changing the connections of a Matgate: what is sent, what is kept, what a refusal says (docs/MATGATE.md › 20).
final class MatgateChangeTests: XCTestCase {
    private let server = URL(string: "https://gate.example.invalid")!
    private let id = UUID(uuidString: "22222222-0000-4000-8000-000000000001")!
    private var path: String { "/app/api/connections/" + id.uuidString.lowercased() }
    private let secret = "geheim-4711 "

    private func json(name: String = "Dateiserver", more: String = "") -> String {
        #"{"id":"\#(id.uuidString.lowercased())","name":"\#(name)","protocol":"rdp","host":"fs01.intern","port":3389,"userName":"anna","domain":"BUERO","folder":"Server","notes":"Keller","level":"Edit","keyboardLayout":"de-de-qwertz","ignoreCertificate":true,"hasStoredLogin":true,"hasPassword":true,"hasPrivateKey":false,"credentialName":"","isPrivate":false,"canDelete":true,"url":"","rootPath":"","database":""\#(more)}"#
    }

    private func library(_ revision: String, _ connections: String) -> String {
        #"{"revision":"\#(revision)","user":{"id":"9b2c1e7a-0000-4000-8000-000000000001","userName":"anna","displayName":"Anna","canCreatePrivate":true,"canCreateShared":false},"folders":[],"connections":[\#(connections)]}"#
    }

    private func item(_ text: String? = nil) throws -> MatgateConnectionItem {
        try JSONDecoder().decode(MatgateConnectionItem.self, from: Data((text ?? json()).utf8))
    }

    /// The keys of a body as they travel.
    private func body(_ change: MatgateConnectionChange) throws -> [String: JSONValue] {
        try JSONDecoder().decode([String: JSONValue].self, from: MatClient.encoder.encode(change))
    }

    override func setUp() {
        MatgateStub.reset()
        MatgateStub.answer("GET /health", .init(status: 200, body: #"{"status":"ok","app":"matgate","version":"0.103.0"}"#))
    }

    /// An account with its library read, in a folder of its own.
    private func accounts() async throws -> (MatgateAccounts, UUID, URL, MemorySecrets) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MatGateTests-" + UUID().uuidString, isDirectory: true)
        let secrets = MemorySecrets()
        let accounts = MatgateAccounts(folder: folder, secrets: secrets, session: MatgateStub.session())
        let me = MatgateMe(user: .init(id: "1", userName: "anna", displayName: "Anna"), deviceId: "d")
        let account = try await accounts.signedIn(server: server, token: "mgd_test", me: me, version: "0.103.0")
        MatgateStub.answer("GET /app/api/library", .init(status: 200, body: library("r1", json())))
        try await accounts.refresh(account.id)
        return (accounts, account.id, folder, secrets)
    }

    // MARK: - what is sent

    func testOnlyWhatWasChangedIsSent() throws {
        let item = try item()
        XCTAssertTrue(item.canEdit)
        var draft = MatgateDraft(item)
        XCTAssertEqual(draft.port, "", "the default of the kind is an empty field")
        XCTAssertTrue(draft.change(from: item, login: true).isEmpty)

        draft.name = " Dateiserver 2 "
        XCTAssertEqual(try body(draft.change(from: item, login: true)), ["name": .string("Dateiserver 2")])

        draft = MatgateDraft(item)
        draft.folder = "Server / Keller/"
        draft.notes = ""
        draft.port = "3390"
        draft.ignoreCertificate = false
        let sent = try body(draft.change(from: item, login: true))
        XCTAssertEqual(Set(sent.keys), ["folder", "notes", "port", "ignoreCertificate"])
        XCTAssertEqual(sent["folder"], .string("Server/Keller"))
        XCTAssertEqual(sent["notes"], .string(""), "emptied, not left out")

        draft = MatgateDraft(item)
        draft.port = "3389"
        XCTAssertTrue(draft.change(from: item, login: true).isEmpty, "the port it has, typed")
        let other = try self.item(json().replacingOccurrences(of: "3389", with: "3390"))
        draft = MatgateDraft(other)
        XCTAssertEqual(draft.port, "3390")
        draft.port = ""
        XCTAssertEqual(draft.change(from: other, login: true).port, 0, "back to the default")
    }

    func testAPasswordIsKeptSetOrRemoved() throws {
        let item = try item()
        var draft = MatgateDraft(item)
        XCTAssertNil(draft.change(from: item, login: true).password)
        draft.password = secret
        XCTAssertEqual(try body(draft.change(from: item, login: true)), ["password": .string(secret)], "as typed, not trimmed")
        XCTAssertTrue(draft.change(from: item, login: false).isEmpty, "an older server is not sent one")
        draft.password = ""
        draft.removesPassword = true
        XCTAssertEqual(draft.change(from: item, login: true).password, "")

        // a key only for SSH and SFTP
        draft = MatgateDraft(item)
        draft.key = .set("KEY")
        XCTAssertNil(draft.change(from: item, login: true).privateKey)
        let ssh = try self.item(json().replacingOccurrences(of: #""rdp""#, with: #""ssh""#))
        draft = MatgateDraft(ssh)
        draft.key = .set("KEY")
        XCTAssertEqual(draft.change(from: ssh, login: true).privateKey, "KEY")
        // taken back: the one on the server stays; a second time it goes
        draft.key = draft.key.removed
        XCTAssertTrue(draft.change(from: ssh, login: true).isEmpty)
        draft.key = draft.key.removed
        XCTAssertEqual(draft.change(from: ssh, login: true).privateKey, "")
        XCTAssertEqual(draft.key.removed, .remove)
    }

    func testStoredCredentialsAreLeftAlone() throws {
        let item = try item(json().replacingOccurrences(of: #""credentialName":"""#, with: #""credentialName":"Admin""#))
        var draft = MatgateDraft(item)
        draft.userName = "ben"
        draft.domain = "X"
        draft.password = secret
        draft.name = "Neu"
        XCTAssertEqual(try body(draft.change(from: item, login: true)), ["name": .string("Neu")])
    }

    func testANewConnectionSendsWhatItsKindHas() throws {
        var draft = MatgateDraft()
        draft.name = "Router"
        draft.kind = .website
        draft.url = "http://router/"
        draft.host = "left over"
        draft.port = "8080"
        draft.ignoreCertificate = false
        XCTAssertEqual(try body(draft.change(from: nil, login: true)),
                       ["name": .string("Router"), "protocol": .string("website"), "url": .string("http://router/"), "ignoreCertificate": .bool(false), "shared": .bool(false)])
        draft.kind = .other("Postgres")
        draft.host = "db"
        draft.database = "shop"
        draft.shared = true
        let database = try body(draft.change(from: nil, login: true))
        XCTAssertEqual(Set(database.keys), ["name", "protocol", "host", "port", "database", "ignoreCertificate", "shared"])
        XCTAssertEqual(database["protocol"], .string("postgres"))
        XCTAssertEqual(database["shared"], .bool(true))
        // a WebDAV URL has its own port; VNC has no user
        draft.kind = .webdav
        draft.host = "https://cloud/dav"
        XCTAssertNil(draft.change(from: nil, login: true).port)
        draft.kind = .vnc
        draft.userName = "anna"
        XCTAssertNil(draft.change(from: nil, login: true).userName)

        for name in ["rdp", "vnc", "ssh", "sftp", "ftp", "smb", "webdav", "website", "mssql", "mysql", "postgres"] {
            XCTAssertEqual(RemoteProtocol(matgateName: name).matgateName, name)
        }
    }

    func testWhatIsSeenHere() {
        var draft = MatgateDraft()
        for port in ["abc", "0", "70000", "-1"] {
            draft.port = port
            XCTAssertEqual(draft.problem?.field, "port", port)
        }
        draft.port = ""
        XCTAssertNil(draft.problem)
        draft.folder = String(repeating: "x", count: 81)
        XCTAssertEqual(draft.problem?.field, "folder", "Matgate would cut it off")
        draft.folder = ""
        draft.kind = .website
        XCTAssertEqual(draft.problem?.field, "url", "Matgate would keep the address it has")
    }

    /// Somebody else changed it while the form is open: what was typed stays, the rest follows, and neither is sent back.
    func testAFormFollowsTheServer() throws {
        let old = try item()
        var new = old
        new.name = "Umbenannt"
        new.notes = "Dachboden"
        var draft = MatgateDraft(old)
        draft.notes = "Meine Notiz"
        draft.password = secret
        draft.follow(old, new)
        XCTAssertEqual(draft.name, "Umbenannt")
        XCTAssertEqual(try body(draft.change(from: new, login: true)), ["notes": .string("Meine Notiz"), "password": .string(secret)])
    }

    /// A key this device takes (Ed25519 of a fixed seed, as `openssl genpkey` writes it).
    private var deviceKey: String {
        let der = [0x30, 0x2E, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2B, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20] + [UInt8](repeating: 7, count: 32)
        return "-----BEGIN PRIVATE KEY-----\n" + Data(der).base64EncodedString() + "\n-----END PRIVATE KEY-----"
    }

    /// From this device to a server, to another one and back: nothing typed is lost, also what the other place does not have.
    func testAnotherPlaceKeepsWhatWasTyped() {
        let (one, two, folder) = (UUID(), UUID(), UUID())
        var new = NewConnection(folderID: folder)
        var device = new.device
        XCTAssertFalse(device.connection.ignoreCertificate)
        device.connection.name = "NAS"
        device.connection.protocolKind = .ssh
        device.connection.host = "nas"
        device.connection.userName = "anna"
        device.connection.keyFile = "id_ed25519"
        device.connection.isFavorite = true
        device.connection.keyboardLayout = 0x807
        device.port = "2222"
        device.password = secret
        device.keepPassword = true
        device.key = .set(deviceKey)
        new.leave(device)

        var draft = new.draft(for: one)
        let change = draft.change(from: nil, login: true)
        XCTAssertEqual([change.name, change.protocolName, change.host, change.userName, change.password, change.privateKey], ["NAS", "ssh", "nas", "anna", secret, deviceKey])
        XCTAssertEqual(change.port, 2222)
        XCTAssertEqual(draft.keyName, "id_ed25519")
        XCTAssertEqual(draft.keyboardLayout, "de-ch-qwertz")

        // a folder is one of its server
        draft.folder = "Neu/Hier"
        draft.typesFolder = true
        draft.shared = true
        new.leave(draft, of: one)
        XCTAssertEqual(new.draft(for: two).folder, "")
        XCTAssertFalse(new.draft(for: two).typesFolder)
        new.leave(new.draft(for: two), of: two)
        new.leave(new.device)
        XCTAssertEqual(new.draft(for: one), draft)

        XCTAssertEqual(new.device.connection, device.connection, "also what only this device has: its folder, the favourite")
        XCTAssertEqual(new.device.key, device.key)
        XCTAssertEqual(new.device.password, secret)

        // changed there: it comes along, and what is taken back too
        draft.keyboardLayout = "en-us-qwerty"
        draft.key = .keep
        draft.keyName = ""
        draft.userName = ""
        new.leave(draft, of: one)
        XCTAssertEqual(new.device.connection.keyboardLayout, 0x409)
        XCTAssertEqual(new.device.key, .keep)
        XCTAssertEqual(new.device.connection.keyFile, "")
        XCTAssertEqual(new.device.connection.userName, "")
    }

    /// A website goes along in both directions, with its address and the switch of its certificate when it was set by hand.
    func testAWebsiteGoesAlong() {
        let account = UUID()
        var new = NewConnection()
        var draft = new.draft(for: account)
        draft.kind = .website
        draft.url = "https://nas/admin"
        draft.userName = "anna"
        draft.password = secret
        draft.ignoreCertificate = true
        new.leave(draft, of: account)
        var device = new.device
        XCTAssertEqual(device.connection.protocolKind, .website)
        XCTAssertEqual(device.connection.url, "https://nas/admin")
        XCTAssertEqual(device.connection.userName, "anna")
        XCTAssertEqual(device.password, secret)
        XCTAssertTrue(device.connection.ignoreCertificate, "set by hand")

        device.connection.url = "nas:8443"
        device.connection.ignoreCertificate = false
        new.leave(device)
        let change = new.draft(for: account).change(from: nil, login: true)
        XCTAssertEqual([change.protocolName, change.url, change.userName, change.password], ["website", "nas:8443", "anna", secret])
        XCTAssertNil(change.host)
        XCTAssertNil(change.port)
        XCTAssertFalse(new.draft(for: account).ignoreCertificate)
    }

    /// A database goes along in both directions, with its name and the switch of its certificate.
    func testADatabaseGoesAlong() {
        let account = UUID()
        var new = NewConnection(account: account, path: "Server")
        var draft = new.draft(for: account)
        XCTAssertEqual(draft.folder, "Server")
        draft.kind = RemoteProtocol.databases[0]
        draft.host = "nas"
        draft.database = "shop"
        draft.ignoreCertificate = true
        new.leave(draft, of: account)
        XCTAssertEqual(new.device.connection.protocolKind, .sqlServer)
        XCTAssertEqual(new.device.connection.host, "nas")
        XCTAssertEqual(new.device.connection.database, "shop")
        XCTAssertTrue(new.device.connection.ignoreCertificate, "set by hand")
        var device = new.device
        device.connection.name = "NAS"
        new.leave(device)
        draft.name = "NAS"
        XCTAssertEqual(new.draft(for: account), draft)
        // as the form changes the kind
        device.connection.protocolKind = .ssh
        device.connection.ignoreCertificate = false
        new.leave(device)
        XCTAssertEqual(new.draft(for: account).kind, .ssh)
        XCTAssertFalse(new.draft(for: account).ignoreCertificate)
    }

    /// "Do not save it in the keychain" stands, whatever is typed on the way.
    func testTheKeychainIsAsItWasChosen() {
        let account = UUID()
        var new = NewConnection()
        var device = new.device
        device.password = secret
        device.keepPassword = false
        device.keepPasswordChosen = true
        new.leave(device)
        var draft = new.draft(for: account)
        draft.password = "anders"
        new.leave(draft, of: account)
        XCTAssertEqual(new.device.password, "anders")
        XCTAssertFalse(new.device.keepPassword)
        XCTAssertTrue(new.device.keepPasswordChosen)

        // not chosen: a password typed on the way is meant to be used, as one typed here
        new = NewConnection()
        draft = new.draft(for: account)
        draft.password = secret
        new.leave(draft, of: account)
        XCTAssertTrue(new.device.keepPassword)
    }

    /// The switch goes along when it was set by hand; what a server does by itself never makes this device stop checking.
    func testTheCertificateGoesAlongWhenItWasChosen() {
        let account = UUID()
        func onServer(_ new: NewConnection) -> Bool { new.draft(for: account).ignoreCertificate }
        var new = NewConnection()
        new.leave(new.device)
        XCTAssertTrue(onServer(new), "RDP on a server, as its own form has it")
        var draft = new.draft(for: account)
        new.leave(draft, of: account)
        XCTAssertFalse(new.device.connection.ignoreCertificate)

        // switched off on the device, on again on the server
        var device = new.device
        device.connection.ignoreCertificate = true
        new.leave(device)
        XCTAssertTrue(onServer(new))
        draft = new.draft(for: account)
        draft.ignoreCertificate = false
        new.leave(draft, of: account)
        XCTAssertFalse(new.device.connection.ignoreCertificate)
        new.leave(new.device)
        XCTAssertFalse(onServer(new), "untouched on the device")

        // WebDAV is checked everywhere, unless somebody says no
        draft = new.draft(for: account)
        draft.kind = .webdav
        draft.ignoreCertificate = true
        new.leave(draft, of: account)
        XCTAssertTrue(new.device.connection.ignoreCertificate)
        draft.kind = .rdp
        draft.ignoreCertificate = true
        new.leave(draft, of: account)
        XCTAssertFalse(new.device.connection.ignoreCertificate, "another kind: its usual state here")
    }

    /// A server uses keys this device cannot: the form of the device says so, the server's still has it.
    func testAKeyOnlyAServerTakes() {
        let account = UUID()
        var new = NewConnection()
        var draft = new.draft(for: account)
        draft.kind = .ssh
        draft.key = .set("PuTTY-User-Key-File-3: ssh-ed25519")
        draft.keyName = "nas.ppk"
        new.leave(draft, of: account)
        XCTAssertEqual(new.device.key, .keep)
        XCTAssertNotNil(new.device.keyProblem)
        XCTAssertEqual(new.device.connection.keyFile, "")
        new.leave(new.device)
        XCTAssertEqual(new.draft(for: account), draft)
    }

    /// The same folder in two spellings: a connection stays in its own, and its case can be corrected.
    func testAFolderNobodyTouchedIsNotSent() throws {
        let item = try item(json().replacingOccurrences(of: #""Server""#, with: #""lab""#))
        let library = MatgateLibrary(folders: [MatgateFolderItem(path: "Lab")], connections: [MatgateConnectionItem(name: "a", protocolName: "rdp", host: "a", folder: "Lab"), item])
        var draft = MatgateDraft(item)
        draft.notes = "neu"
        draft.folder = library.path(for: draft.folder, of: item)
        XCTAssertEqual(try body(draft.change(from: item, login: true)), ["notes": .string("neu")])
        draft.folder = library.path(for: " LAB ", of: item)
        XCTAssertEqual(draft.change(from: item, login: true).folder, "LAB")
        // another one there is, and a new connection
        let other = try self.item()
        XCTAssertEqual(library.path(for: "LAB", of: other), "Lab")
        XCTAssertEqual(library.path(for: "LAB", of: nil), "Lab")
        XCTAssertEqual(library.path(for: "Neu", of: item), "Neu")
    }

    func testTheFoldersOfAServer() {
        let library = MatgateLibrary(folders: [MatgateFolderItem(path: "Server")], connections: [MatgateConnectionItem(name: "a", protocolName: "rdp", host: "a", folder: "Labor/Linux")])
        XCTAssertEqual(library.folderPaths(), ["Labor", "Labor/Linux", "Server"])
        XCTAssertEqual(library.folderPaths(with: "server"), ["Labor", "Labor/Linux", "server"], "its own spelling stands in the picker")
        XCTAssertEqual(library.existingPath(" labor / linux"), "Labor/Linux")
        XCTAssertEqual(library.existingPath("Neu/Hier"), "Neu/Hier")
    }

    func testTheFeatureComesWithItsVersion() {
        var account = MatgateAccount(name: "a", serverUrl: "")
        account.lastVersion = "0.102.0"
        XCTAssertFalse(account.hasConnectionLogin)
        account.lastVersion = "0.103.0-ci.7"
        XCTAssertTrue(account.hasConnectionLogin)
    }

    // MARK: - the requests

    /// The change goes with the token, the copy has the answer at once, the next read asks for the whole library – and the password is nowhere.
    func testASavedChangeIsThereAtOnceAndItsPasswordNowhere() async throws {
        let (accounts, account, folder, secrets) = try await accounts()
        MatgateStub.answer("PUT " + path, .init(status: 200, body: json(name: "Neu")))
        var change = MatgateConnectionChange()
        change.name = "Neu"
        change.password = secret
        try await accounts.save(change, as: id, on: account)
        let request = try XCTUnwrap(MatgateStub.requests.last)
        XCTAssertEqual(request.httpMethod, "PUT")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer mgd_test")
        XCTAssertEqual(try JSONDecoder().decode([String: JSONValue].self, from: XCTUnwrap(request.httpBody)), ["name": .string("Neu"), "password": .string(secret)])
        let names = await accounts.library(account)?.connections.map(\.name)
        XCTAssertEqual(names, ["Neu"])

        try await accounts.refresh(account)
        XCTAssertNil(MatgateStub.requests.last?.value(forHTTPHeaderField: "If-None-Match"), "the copy is not the one of its revision any more")

        let files = try XCTUnwrap(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
        XCTAssertGreaterThan(files.count, 1)
        for file in files where !file.hasDirectoryPath {
            XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("geheim"), file.lastPathComponent)
        }
        XCTAssertEqual(secrets.read(account.uuidString.lowercased()), "mgd_test", "the token and nothing else")
        XCTAssertNil(secrets.read("conn:" + id.uuidString.lowercased()))
    }

    func testAConnectionIsMadeAndDeleted() async throws {
        let (accounts, account, _, _) = try await accounts()
        let new = UUID()
        MatgateStub.answer("POST /app/api/connections", .init(status: 201, body: json(name: "Zweite").replacingOccurrences(of: id.uuidString.lowercased(), with: new.uuidString.lowercased())))
        try await accounts.save(MatgateConnectionChange(name: "Zweite"), as: nil, on: account)
        var names = await accounts.library(account)?.connections.map(\.name)
        XCTAssertEqual(names, ["Dateiserver", "Zweite"])

        MatgateStub.answer("DELETE " + path, .init(status: 204))
        try await accounts.delete(id, on: account)
        XCTAssertNil(MatgateStub.requests.last?.httpBody.flatMap { $0.isEmpty ? nil : $0 })
        names = await accounts.library(account)?.connections.map(\.name)
        XCTAssertEqual(names, ["Zweite"])

        // gone already: what was wanted
        MatgateStub.answer("DELETE /app/api/connections/" + new.uuidString.lowercased(), .init(status: 404, body: #"{"error":"not_found","field":null}"#))
        try await accounts.delete(new, on: account)
        names = await accounts.library(account)?.connections.map(\.name)
        XCTAssertEqual(names, [])
    }

    func testEveryRefusalSaysItsFieldInWords() async throws {
        let (accounts, account, _, _) = try await accounts()
        var words = Set<String>()
        let refusals: [(Int, String, String?)] = [
            (400, "required", "name"), (400, "required", "host"), (400, "required", "url"), (400, "too_long", "name"), (400, "too_long", "notes"), (400, "too_long", "password"),
            (400, "invalid", "host"), (400, "invalid", "port"), (400, "invalid", "privateKey"), (400, "credential", "password"), (400, "protocol", "protocol"),
            (400, "protocol_fixed", "protocol"), (400, "invalid_request", nil), (403, "forbidden", nil), (404, "not_found", nil),
        ]
        for (status, code, field) in refusals {
            MatgateStub.reset()
            MatgateStub.answer("GET /health", .init(status: 200, body: #"{"app":"matgate","version":"0.103.0"}"#))
            MatgateStub.answer("PUT " + path, .init(status: status, body: #"{"error":"\#(code)","field":\#(field.map { "\"\($0)\"" } ?? "null")}"#))
            do {
                try await accounts.save(MatgateConnectionChange(password: secret), as: id, on: account)
                XCTFail(code)
            } catch let refusal as MatgateRefusal {
                XCTAssertEqual(refusal, MatgateRefusal(status: status, code: code, field: field))
                XCTAssertFalse(refusal.localizedDescription.isEmpty)
                XCTAssertFalse(refusal.localizedDescription.contains("geheim"))
                words.insert(refusal.localizedDescription)
            }
        }
        XCTAssertEqual(words.count, refusals.count, "each its own words")
        // an older server without the address
        XCTAssertEqual(MatgateRefusal(status: 404, data: Data("<html>".utf8)).localizedDescription, String(localized: "This MatGate server needs an update"))
        let names = await accounts.library(account)?.connections.map(\.name)
        XCTAssertEqual(names, ["Dateiserver"], "the copy stays")
    }

    /// No answer keeps everything; a 401 signs the account out; what is no Matgate gets neither token nor password.
    func testWithoutAServerAndSignedOut() async throws {
        let (accounts, account, _, secrets) = try await accounts()
        do {
            try await accounts.save(MatgateConnectionChange(password: secret), as: id, on: account)
            XCTFail("nothing answers")
        } catch let error as MatgateError {
            XCTAssertEqual(error, .unreachable)
        }

        MatgateStub.reset()
        MatgateStub.answer("GET /health", .init(status: 200, body: #"{"app":"other"}"#))
        do {
            try await accounts.save(MatgateConnectionChange(password: secret), as: id, on: account)
            XCTFail("no Matgate")
        } catch let error as MatgateError {
            XCTAssertEqual(error, .notMatgate)
        }
        XCTAssertEqual(MatgateStub.requests.map { $0.url?.path }, ["/health"])
        XCTAssertNotNil(secrets.read(account.uuidString.lowercased()))

        MatgateStub.reset()
        MatgateStub.answer("GET /health", .init(status: 200, body: #"{"app":"matgate"}"#))
        MatgateStub.answer("PUT " + path, .init(status: 401))
        do {
            try await accounts.save(MatgateConnectionChange(name: "x"), as: id, on: account)
            XCTFail("401")
        } catch let error as MatgateError {
            XCTAssertEqual(error, .signedOut)
        }
        XCTAssertNil(secrets.read(account.uuidString.lowercased()))
        let signedIn = await accounts.account(account)?.isSignedIn
        XCTAssertEqual(signedIn, false)
    }

    #if DEBUG
    /// The invented Matgate takes changes in memory, and every list has them.
    @MainActor
    func testTheDemoTakesChanges() async throws {
        let model = AppModel(folder: FileManager.default.temporaryDirectory.appendingPathComponent("MatGateTests-" + UUID().uuidString), accountSecrets: MemorySecrets(),
                             vaultSecrets: MemorySecrets(), temporary: true, started: true)
        try await model.accountStore.seed(DemoLibrary.account(), library: DemoLibrary.matgateLibrary())
        await model.load()
        let account = DebugHooks.demoAccountID
        XCTAssertEqual(model.creatable.map(\.id), [account])
        try await model.save(MatgateConnectionChange(name: "Neu", protocolName: "ssh", host: "neu", folder: "Labor/Linux", shared: false, password: secret), as: nil, on: account)
        let hit = try XCTUnwrap(model.tree.allConnections.first { $0.entry.name == "Neu" })
        XCTAssertEqual(hit.path, "Labor / Linux")
        guard case .matgate(_, let item) = hit.entry else { return XCTFail("on the server") }
        XCTAssertTrue(item.hasPassword && item.isPrivate && item.canEdit && item.canDelete)
        do {
            try await model.save(MatgateConnectionChange(host: ""), as: item.id, on: account)
            XCTFail("no address")
        } catch let refusal as MatgateRefusal {
            XCTAssertEqual(refusal.field, "host")
        }
        try await model.delete(item, on: account)
        XCTAssertFalse(model.tree.allConnections.contains { $0.entry.name == "Neu" })
        XCTAssertTrue(model.data.connections.isEmpty, "nothing of it is on this device")
    }
    #endif
}
