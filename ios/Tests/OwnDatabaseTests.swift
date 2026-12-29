import MatDatabase
import MatRemoteCore
import SwiftUI
import XCTest
@testable import MatGate

/// The databases of this device (docs/MATGATE.md › 17): the library, the form's rules, the adapter over the engine, its questions and its errors.
@MainActor
final class OwnDatabaseTests: XCTestCase {
    private let secret = "geheim-1"

    private func connection(_ kind: RemoteProtocol = .postgres, _ change: (inout RemoteConnection) -> Void = { _ in }) -> RemoteConnection {
        var c = RemoteConnection()
        c.name = "Warenwirtschaft"
        c.protocolKind = kind
        c.host = "db.lan"
        c.userName = "anna"
        c.ignoreCertificate = false
        change(&c)
        return c
    }

    private func model() -> AppModel {
        AppModel(folder: FileManager.default.temporaryDirectory.appendingPathComponent("MatGateTests-" + UUID().uuidString), accountSecrets: MemorySecrets(),
                 vaultSecrets: MemorySecrets(), temporary: true, started: true)
    }

    private func knownHosts() -> KnownHosts {
        KnownHosts(folder: FileManager.default.temporaryDirectory.appendingPathComponent("MatGateTests-" + UUID().uuidString))
    }

    private func certificate(_ digit: Character = "a") -> CertificateInfo {
        CertificateInfo(host: "db.lan", port: 5432, sha256: String(repeating: digit, count: 64), subject: "db", issuer: "db", systemTrusted: false, der: [])
    }

    private func wait(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), what)
    }

    private func check(_ connection: RemoteConnection) -> (RemoteConnection, String?) {
        let c = LibraryRules.normalize(connection)
        return (c, LibraryRules.problem(c, in: LibraryData())?.field)
    }

    // MARK: - the library

    func testTheKindsOpenInTheApp() {
        XCTAssertEqual(RemoteProtocol.databases.map(\.defaultPort), [1433, 3306, 5432])
        for kind in RemoteProtocol.databases {
            let entry = ConnectionEntry.local(connection(kind))
            XCTAssertTrue(entry.isSupported && entry.opensInApp && !entry.opensFiles && !entry.needsNewerMatgate)
            XCTAssertNil(SessionTarget(entry))
            XCTAssertFalse(QuickAddress.kinds.contains(kind), "no quick connect, as on Matgate's page")
            XCTAssertNil(check(connection(kind)).1)
        }
        XCTAssertEqual(RemoteProtocol.databases.filter(\.hasDomain), [.sqlServer])
        XCTAssertTrue(RemoteProtocol.databases.allSatisfy { !$0.hasDomainOnMatgate })
    }

    func testTheFields() {
        var (c, problem) = check(connection { $0.database = "  shop "; $0.domain = "BUERO"; $0.rootPath = "/x"; $0.port = 5433 })
        XCTAssertNil(problem)
        XCTAssertEqual([c.database, c.domain, c.rootPath], ["shop", "", ""])
        XCTAssertEqual(c.port, 5433)
        (c, _) = check(connection(.sqlServer) { $0.domain = " BUERO " })
        XCTAssertEqual(c.domain, "BUERO")
        XCTAssertEqual(check(connection { $0.database = String(repeating: "x", count: 129) }).1, "Database")
        XCTAssertEqual(check(connection { $0.database = "a\nb" }).1, "Database")
        XCTAssertNil(check(connection { $0.database = String(repeating: "x", count: 128) }).1)
        XCTAssertEqual(check(connection { $0.host = "" }).1, "Host")
        let instance = LibraryRules.problem(connection(.sqlServer) { $0.host = "sql01\\SQLEXPRESS" }, in: LibraryData())
        XCTAssertEqual(instance?.field, "Host")
        XCTAssertEqual(instance?.message, String(localized: "Please enter the computer name and the port of the instance."))
        XCTAssertEqual(check(connection(.ssh) { $0.database = "shop" }).0.database, "", "another kind has none")
    }

    /// A database of the Desktop's library opens, and saved again its fields mean the same; what the app does not know stays.
    func testADatabaseOfTheDesktop() async throws {
        let text = #"{"Id":"a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d","Name":"ERP","Protocol":"MsSql","Host":"sql01","Port":0,"UserName":"sa","Database":"erp","IgnoreCertificate":true,"Farbe":"rot"}"#
        let read = try JSONDecoder().decode(RemoteConnection.self, from: Data(text.utf8))
        XCTAssertEqual(read.protocolKind, .sqlServer)
        let model = model()
        let saved = try await model.save(read, password: secret, keepPassword: true)
        XCTAssertEqual([saved.host, saved.database, saved.userName], ["sql01", "erp", "sa"])
        XCTAssertEqual(saved.others["Farbe"], .string("rot"))
        XCTAssertTrue(saved.skipsCertificate)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
        XCTAssertEqual(object["Protocol"] as? String, "MsSql")
        XCTAssertEqual(object["Database"] as? String, "erp")

        let target = try XCTUnwrap(DatabaseTarget(saved, password: secret))
        XCTAssertEqual(target, DatabaseTarget(kind: .sqlServer, host: "sql01", userName: "sa", password: secret, database: "erp", certificateRule: .ignore))
        XCTAssertFalse("\(target)".contains(secret))
        XCTAssertNil(DatabaseTarget(connection(.ssh), password: ""))
    }

    func testAnotherKindDoesNotTakeThePort() {
        XCTAssertEqual(ConnectionForm.port("5433", from: .postgres, to: .mySQL, original: nil), "")
        XCTAssertEqual(ConnectionForm.port("3390", from: .rdp, to: .sqlServer, original: nil), "")
        XCTAssertEqual(ConnectionForm.port("2222", from: .ssh, to: .sftp, original: nil), "2222", "the same server")
        let original = connection { $0.port = 5433 }
        XCTAssertEqual(ConnectionForm.port("", from: .mySQL, to: .postgres, original: original), "5433", "back to what it was")
        var c = connection()
        c.carryAddress(from: .postgres, to: .mySQL, port: 5433)
        XCTAssertEqual(c.host, "db.lan")
        c.carryAddress(from: .mySQL, to: .website, port: 0)
        XCTAssertTrue(c.url.contains("db.lan"), c.url)
    }

    // MARK: - the browser of the app

    /// The same browser as long as it is open, closed when it is left.
    func testTheBrowserLivesAsLongAsItIsOpen() async throws {
        let app = model()
        let saved = try await app.save(connection(), password: "", keepPassword: false)
        app.open(.local(saved), in: FilesWindow())
        let target = try XCTUnwrap(app.browsing)
        XCTAssertEqual(target.connectionID, saved.id)
        let first = await app.databaseBrowser(for: target), second = await app.databaseBrowser(for: target)
        XCTAssertNotNil(first?.own)
        XCTAssertTrue(first === second)
        app.browsing = nil
        do {
            _ = try await first?.source.databases(login: nil)
            XCTFail("closed")
        } catch let problem as DatabaseProblem { XCTAssertEqual(problem.error.kind, .cancelled) }
        let gone = await app.databaseBrowser(for: target)
        XCTAssertNil(gone, "left")
        app.browsing = target
        await app.delete(connection: saved.id)
        XCTAssertNil(app.browsing)
    }

    /// A page of the system over the browser makes its view go and come back: that is not leaving.
    func testAPageOfTheSystemOverItKeepsTheConnection() async throws {
        let app = model()
        let saved = try await app.save(connection { $0.host = "127.0.0.1"; $0.port = 14999 }, password: secret, keepPassword: true)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Color.clear.browsing().environment(app))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        func cover() -> UIViewController? { window.rootViewController?.presentedViewController }
        let target = BrowseTarget(saved)
        app.browsing = target
        try await wait("open") { cover()?.view.window != nil }
        try await Task.sleep(nanoseconds: 500_000_000)
        let opened = await app.databaseBrowser(for: target)
        let before = try XCTUnwrap(opened)

        let page = UIViewController()
        page.modalPresentationStyle = .fullScreen
        cover()?.present(page, animated: false)
        try await wait("covered") { cover()?.view.window == nil }
        try await Task.sleep(nanoseconds: 500_000_000)
        cover()?.dismiss(animated: false)
        try await wait("back") { cover()?.view.window != nil }
        let after = await app.databaseBrowser(for: target)
        XCTAssertTrue(after === before)
        do {
            _ = try await before.source.databases(login: nil)
            XCTFail("nobody is there")
        } catch let problem as DatabaseProblem { XCTAssertEqual(problem.error.kind, .network, "not closed") }
        app.browsing = nil
        try await wait("closed") { cover() == nil }
    }

    func testTheSavedLogin() async throws {
        let app = model()
        let saved = try await app.save(connection(.sqlServer) { $0.userName = ""; $0.domain = "ALT" }, password: "", keepPassword: false)
        await app.rememberLogin(userName: "berta", password: secret, domain: "NEU", of: saved.id)
        XCTAssertEqual(app.vault.password(for: saved.id), secret)
        XCTAssertEqual(app.connection(saved.id)?.userName, "berta")
        XCTAssertEqual(app.connection(saved.id)?.domain, "NEU")
        await app.rememberLogin(userName: "sa", password: secret, domain: "", of: saved.id)
        XCTAssertEqual(app.connection(saved.id)?.domain, "", "cleared")
    }

    // MARK: - the adapter

    private func database(_ server: FakeServer, _ connection: RemoteConnection? = nil, password: String = "", known: KnownHosts? = nil, remembered: ((Credentials) -> Void)? = nil, told: @escaping (String) -> Void = { _ in },
                          busy: @escaping (Bool) -> Void = { _ in }) -> OwnDatabase {
        var context = OwnDatabase.Context(knownHosts: known ?? knownHosts(), makeEngine: { server.engine($0) })
        if let remembered { context.remember = { remembered($0) } }
        context.tell = { told($0) }
        context.busy = { busy($0) }
        return OwnDatabase(DatabaseTarget(connection ?? self.connection(), password: password)!, context: context)
    }

    func testWhatTheBrowserReads() async throws {
        let server = FakeServer(password: secret)
        let database = database(server, password: secret)
        async let one = database.databases(login: nil)
        async let two = database.objects(database: "shop", login: nil)
        let (names, objects) = try await (one, two)
        XCTAssertEqual(names.databases, ["shop"])
        XCTAssertEqual(objects, [DatabaseObject(schema: "public", name: "kunden", kind: "table"), DatabaseObject(schema: "public", name: "offen", kind: "view")])
        XCTAssertEqual(server.engines.count, 1, "one connection for both")
        XCTAssertNil(database.prompt)

        let rows = try await database.rows(database: "shop", object: objects[1], offset: 100, limit: 50, order: "ort", descending: true, login: nil)
        XCTAssertEqual(server.engines[0].lastRows, "public.offen view shop ort desc 100+50")
        XCTAssertEqual(rows.columns, ["a", "b"])
        XCTAssertEqual(rows.rows, [[DatabaseValue("1"), DatabaseValue(nil)]])
        XCTAssertNil(rows.total)
        XCTAssertTrue(rows.truncated)

        let batch = try await database.query("x", database: "shop", queryId: "1", login: nil)
        XCTAssertEqual(batch.messages, ["fertig"])
        XCTAssertTrue(batch.truncated)
        XCTAssertEqual(batch.affected, 3)
        XCTAssertTrue(database.statements.isEmpty)
        database.close()
        XCTAssertTrue(server.engines[0].isClosed)
    }

    /// Asked once for two calls, kept only when the server took it.
    func testThePasswordIsAskedForAndKept() async throws {
        let server = FakeServer(password: secret)
        var kept: [Credentials] = []
        let database = database(server, remembered: { kept.append($0) })
        let read = Task { try await database.databases(login: nil) }
        try await wait("asked") { database.prompt != nil }
        guard case .credentials(let first) = database.prompt else { return XCTFail() }
        XCTAssertTrue(first.canRemember && first.allowsEmptyPassword && !first.request.failed)
        database.answer(.credentials(Credentials(userName: "", password: "falsch", remember: true)))
        try await wait("asked again") { database.prompt != nil }
        guard case .credentials(let second) = database.prompt else { return XCTFail() }
        XCTAssertTrue(second.request.failed)
        XCTAssertTrue(kept.isEmpty, "a refused one is not kept")
        database.answer(.credentials(Credentials(userName: "", password: secret, remember: true)))
        _ = try await read.value
        XCTAssertEqual(kept.map(\.password), [secret])
        XCTAssertEqual(kept.map(\.userName), ["anna"])
        _ = try await database.databases(login: nil)
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(server.tried, ["falsch", secret])
    }

    /// SQL Server: without the domain it is another kind of sign-in. One that was cleared is not filled in again, neither here nor in the library.
    func testTheDomainCanBeCleared() async throws {
        let server = FakeServer(password: secret)
        var kept: [Credentials] = []
        let database = database(server, connection(.sqlServer) { $0.domain = "BUERO" }, password: "alt", remembered: { kept.append($0) })
        let read = Task { try await database.databases(login: nil) }
        try await wait("asked") { database.prompt != nil }
        guard case .credentials(let prompt) = database.prompt else { return XCTFail() }
        XCTAssertEqual(prompt.request.domain, "BUERO")
        database.answer(.credentials(Credentials(userName: "sa", password: secret, domain: "", remember: true)))
        _ = try await read.value
        XCTAssertEqual(server.domains, ["BUERO", ""])
        XCTAssertEqual(kept.map(\.domain), [""])
    }

    /// A stored password the server refuses is sent once: afterwards the person is asked first.
    func testARefusedStoredPasswordIsNotSentAgain() async throws {
        let server = FakeServer(password: secret)
        let database = database(server, password: "alt")
        for turn in 0..<3 {
            let read = Task { try await database.databases(login: nil) }
            try await wait("asked") { database.prompt != nil }
            guard case .credentials(let prompt) = database.prompt else { return XCTFail() }
            XCTAssertEqual(prompt.request.failed, turn == 0)
            database.answer(.no)
            do {
                _ = try await read.value
                XCTFail()
            } catch let problem as DatabaseProblem { XCTAssertTrue(problem.isStop) }
        }
        XCTAssertEqual(server.tried, ["alt"])
    }

    /// The same when the login is refused later, while the browser is open – and a statement that runs is left alone.
    func testALoginRefusedLater() async throws {
        let server = FakeServer(password: secret)
        let database = database(server, password: secret)
        _ = try await database.databases(login: nil)
        let statement = Task { try await database.query("lang", database: "", queryId: "1", login: nil) }
        try await wait("runs") { server.engines[0].isRunning("1") }
        server.password = "neu"
        for _ in 0..<2 {
            let read = Task { try await database.databases(login: nil) }
            try await wait("asked") { database.prompt != nil }
            database.answer(.no)
            _ = await read.result
        }
        XCTAssertEqual(server.tried, [secret, secret], "once more by the engine, then no more")
        XCTAssertFalse(server.engines[0].isClosed)
        server.engines[0].finish("1")
        _ = try await statement.value
        XCTAssertTrue(server.engines[0].isClosed, "nobody needs it any more")
    }

    /// A typed login serves the next connection too, without a question.
    func testATypedLoginIsUsedAgain() async throws {
        let server = FakeServer(password: secret)
        server.fails = DatabaseError(.network, "weg")
        let database = database(server)
        let read = Task { try await database.databases(login: nil) }
        try await wait("asked") { database.prompt != nil }
        database.answer(.credentials(Credentials(userName: "", password: secret)))
        do {
            _ = try await read.value
            XCTFail()
        } catch let problem as DatabaseProblem {
            XCTAssertTrue(problem.isLost)
            XCTAssertFalse(problem.mayBeDone, "no statement")
        }
        server.fails = nil
        _ = try await database.databases(login: nil)
        XCTAssertNil(database.prompt)
        XCTAssertEqual(server.engines.count, 2)
        XCTAssertTrue(server.engines[0].isClosed)
    }

    // MARK: - the certificate and the unencrypted connection

    func testTheCertificate() async throws {
        let server = FakeServer(password: secret), known = knownHosts()
        server.certificate = certificate()
        func open(_ answer: SessionModel.CertificateAnswer?) async throws -> (Bool, SessionModel.CertificatePrompt.Kind?) {
            let database = database(server, password: secret, known: known)
            defer { database.close() }
            let read = Task { try await database.databases(login: nil) }
            var kind: SessionModel.CertificatePrompt.Kind?
            if let answer {
                try await wait("asked") { database.prompt != nil }
                if case .certificate(let prompt) = database.prompt { kind = prompt.kind }
                database.answer(.certificate(answer))
            }
            switch await read.result {
            case .success:
                _ = try await database.databases(login: nil)
                XCTAssertNil(database.prompt)
                return (true, kind)
            case .failure(let error):
                XCTAssertEqual((error as? DatabaseProblem)?.error.kind, .certificate)
                return (false, kind)
            }
        }
        var (isOpen, kind) = try await open(.cancel)
        XCTAssertFalse(isOpen)
        XCTAssertEqual(kind, .unknown)
        (isOpen, _) = try await open(.once)
        XCTAssertTrue(isOpen)
        (isOpen, kind) = try await open(.trust)
        XCTAssertTrue(isOpen)
        XCTAssertEqual(kind, .unknown, "once was once")
        (isOpen, _) = try await open(nil)
        XCTAssertTrue(isOpen, "known")
        server.certificate = certificate("b")
        (isOpen, kind) = try await open(.cancel)
        XCTAssertFalse(isOpen)
        XCTAssertEqual(kind, .changed(previous: certificate().sha256))
    }

    func testTheUnencryptedQuestion() async throws {
        let server = FakeServer(password: secret), known = knownHosts()
        server.exposure = .data
        let database = database(server, password: secret, known: known)
        var read = Task { try await database.databases(login: nil) }
        try await wait("asked") { database.prompt != nil }
        guard case .unencrypted(let prompt) = database.prompt else { return XCTFail() }
        XCTAssertEqual(prompt.request.exposure, .data)
        XCTAssertFalse(prompt.wasEncrypted)
        database.answer(.unencrypted(false))
        do {
            _ = try await read.value
            XCTFail()
        } catch let problem as DatabaseProblem { XCTAssertEqual(problem.words, DatabaseError(.unencrypted, "").words) }
        XCTAssertTrue(server.tried.isEmpty)
        read = Task { try await database.databases(login: nil) }
        try await wait("asked") { database.prompt != nil }
        database.answer(.unencrypted(true))
        _ = try await read.value
        XCTAssertEqual(database.security?.isEncrypted, false)

        // the password readable is another question, and this server had a certificate before
        server.exposure = .password
        known.trust(host: "db.lan", port: 5432, sha256: certificate().sha256, subject: "db")
        read = Task { try await database.databases(login: nil) }
        try await wait("asked") { database.prompt != nil }
        guard case .unencrypted(let more) = database.prompt else { return XCTFail() }
        XCTAssertEqual(more.request.exposure, .password)
        XCTAssertTrue(more.wasEncrypted)
        database.answer(.unencrypted(true))
        _ = try await read.value
    }

    /// Encrypted before is encrypted before, also when nobody was asked about the certificate: the system trusts it, or it is not checked.
    func testAServerThatWasEncryptedBefore() async throws {
        let server = FakeServer(password: secret), folder = FileManager.default.temporaryDirectory.appendingPathComponent("MatGateTests-" + UUID().uuidString)
        func asks() async throws -> Bool? {
            let database = database(server, password: secret, known: KnownHosts(folder: folder))
            defer { database.close() }
            let read = Task { try await database.databases(login: nil) }
            try await wait("asked") { database.prompt != nil }
            guard case .unencrypted(let prompt) = database.prompt else { return nil }
            database.answer(.unencrypted(false))
            _ = await read.result
            return prompt.wasEncrypted
        }
        server.exposure = .data
        let first = try await asks()
        XCTAssertEqual(first, false)
        server.exposure = nil
        let encrypted = database(server, password: secret, known: KnownHosts(folder: folder))
        _ = try await encrypted.databases(login: nil)
        XCTAssertNil(encrypted.prompt)
        XCTAssertTrue(KnownHosts(folder: folder).all().isEmpty, "nobody trusted anything")
        server.exposure = .data
        let later = try await asks()
        XCTAssertEqual(later, true)
        KnownHosts(folder: folder).forgetAll()
        let forgotten = try await asks()
        XCTAssertEqual(forgotten, false)
    }

    /// Several questions at once come one after the other, and leaving answers all of them.
    func testLeavingAnswersEverything() async throws {
        let server = FakeServer(password: secret)
        server.certificate = certificate()
        let database = database(server, password: secret)
        let reads = (0..<3).map { _ in Task { try await database.databases(login: nil) } }
        try await wait("asked") { database.prompt != nil }
        database.close()
        for read in reads {
            guard case .failure = await read.result else { return XCTFail() }
        }
        XCTAssertNil(database.prompt)
    }

    // MARK: - stopping

    func testStopping() async throws {
        let server = FakeServer(password: secret)
        var busy: [Bool] = []
        let database = database(server, password: secret, busy: { busy.append($0) })
        func stopped(_ id: String, unconfirmed: Bool) async throws -> DatabaseProblem? {
            server.unconfirmed = unconfirmed
            let statement = Task { try await database.query("lang", database: "", queryId: id, login: nil) }
            try await wait("runs") { server.engines.last?.isRunning(id) == true }
            XCTAssertEqual(database.statements, [id])
            await database.cancel(queryId: id, login: nil)
            guard case .failure(let error) = await statement.result else { return nil }
            return error as? DatabaseProblem
        }
        let sure = try await stopped("1", unconfirmed: false)
        XCTAssertEqual(sure?.isStop, true)
        let unsure = try await stopped("2", unconfirmed: true)
        XCTAssertEqual(unsure?.isStop, false, "it has to be said")
        XCTAssertEqual(unsure?.words, DatabaseError.Reason.stopUnconfirmed.words(.cancelled))
        XCTAssertEqual(busy.last, false)
        XCTAssertEqual(server.statements, 2, "none was sent twice")
    }

    /// Stopped before the connection stood: it never runs.
    func testStoppedBeforeItBegan() async throws {
        let server = FakeServer(password: secret)
        server.certificate = certificate()
        let database = database(server, password: secret)
        let statement = Task { try await database.query("x", database: "", queryId: "1", login: nil) }
        try await wait("asked") { database.prompt != nil }
        await database.cancel(queryId: "1", login: nil)
        database.answer(.certificate(.trust))
        guard case .failure(let error) = await statement.result else { return XCTFail("ran") }
        XCTAssertEqual((error as? DatabaseProblem)?.isStop, true)
        XCTAssertEqual(server.statements, 0)
    }

    /// Leaving stops what runs; when the server does not confirm it, the person hears of it all the same.
    func testLeavingWithAStatement() async throws {
        for unconfirmed in [true, false] {
            let server = FakeServer(password: secret)
            server.unconfirmed = unconfirmed
            var told: [String] = []
            let database = database(server, password: secret, told: { told.append($0) })
            let statement = Task { try await database.query("lang", database: "", queryId: "1", login: nil) }
            try await wait("runs") { server.engines.last?.isRunning("1") == true }
            database.close()
            _ = await statement.result
            XCTAssertEqual(told, unconfirmed ? [DatabaseError.Reason.stopUnconfirmed.words(.cancelled)] : [])
        }
    }

    /// The page of a database keeps its statement; a lost connection offers another one and sends nothing again.
    func testTheStatementOfAPage() async throws {
        let server = FakeServer(password: secret)
        let database = database(server, password: secret)
        let browser = DatabaseBrowserModel(target: BrowseTarget(connection()), source: database) {}
        XCTAssertTrue(browser.query("shop") === browser.query("shop"))
        XCTAssertFalse(browser.query("shop") === browser.query("lager"))
        let query = browser.query("shop")
        browser.sql = "x"
        await query.run(browser, database: "shop")
        XCTAssertEqual(query.batch?.messages, ["fertig"])
        server.fails = DatabaseError(.network, "weg")
        await query.run(browser, database: "shop")
        XCTAssertNil(query.batch)
        XCTAssertTrue(query.isLost)
        XCTAssertEqual(query.problem, String(localized: "The connection was lost. The statement may be carried out nevertheless."))
        await query.reconnect(browser)
        XCTAssertTrue(query.isLost)
        server.fails = nil
        let sent = server.statements
        await query.reconnect(browser)
        XCTAssertTrue(query.isEmpty)
        XCTAssertEqual(server.statements, sent)
        browser.sql = "lang"
        let run = Task { await query.run(browser, database: "shop") }
        try await wait("runs") { query.running != nil && server.engines.last?.isRunning(query.running!) == true }
        query.stop(browser)
        await run.value
        XCTAssertTrue(query.isStopped)
        XCTAssertEqual(query.problem, String(localized: "Stopped."))
    }

    /// Opened before the list was there, the page has no database's name: it is the same one afterwards, with what runs in it.
    func testTheStatementOfAPageThatHadNoNameYet() async throws {
        let server = FakeServer(password: secret)
        let browser = DatabaseBrowserModel(target: BrowseTarget(connection()), source: database(server, password: secret)) {}
        let query = browser.query("")
        browser.named("")
        browser.sql = "lang"
        let run = Task { await query.run(browser, database: "") }
        try await wait("runs") { query.running != nil && server.engines.last?.isRunning(query.running!) == true }
        browser.named("shop")
        XCTAssertTrue(browser.query("shop") === query)
        XCTAssertNotNil(browser.query("shop").running)
        XCTAssertFalse(browser.query("lager") === query)
        server.engines[0].finish(try XCTUnwrap(query.running))
        await run.value
        XCTAssertNotNil(browser.query("shop").batch)
        let other = browser.query("lager")
        browser.named("lager")
        XCTAssertTrue(browser.query("lager") === other, "one with a page of its own keeps it")
    }

    // MARK: - the rows

    /// A column the server cannot sort by: the rows and their order stay, and another column, the next page and "Neu laden" work.
    func testAColumnThatCannotBeSortedBy() async throws {
        let server = FakeServer(password: secret)
        server.pageSize = 100
        let browser = DatabaseBrowserModel(target: BrowseTarget(connection()), source: database(server, password: secret)) {}
        let rows = DatabaseRows(database: "shop", object: DatabaseObject(schema: "public", name: "kunden", kind: "table"))
        func last() -> String { String(server.engines.last?.lastRows.split(separator: " ").dropFirst(3).joined(separator: " ") ?? "") }
        await rows.load(browser)
        XCTAssertEqual(last(), "- asc 0+100")
        await rows.sort(by: "ort", browser)
        await rows.more(browser)
        XCTAssertEqual(last(), "ort asc 100+100")
        XCTAssertEqual(rows.result.rows.count, 200)

        server.unsortable = "inhalt"
        await rows.sort(by: "inhalt", browser)
        XCTAssertEqual(last(), "inhalt asc 0+100")
        XCTAssertNil(rows.problem)
        XCTAssertNotNil(rows.sortProblem)
        XCTAssertEqual(rows.order, .init(column: "ort"))
        XCTAssertEqual(rows.result.rows.count, 200)
        await rows.more(browser)
        XCTAssertEqual(last(), "ort asc 200+100")
        XCTAssertNil(rows.sortProblem)
        await rows.load(browser)
        XCTAssertEqual(last(), "ort asc 0+100")
        XCTAssertEqual(rows.result.rows.count, 100)
        await rows.sort(by: "ort", browser)
        XCTAssertEqual(rows.order, .init(column: "ort", descending: true))
        await rows.sort(by: "ort", browser)
        XCTAssertEqual(last(), "ort asc 0+100")

        // while the first page comes in another order, no next one of the old order is asked for
        server.holds = true
        let sorting = Task { await rows.sort(by: "name", browser) }
        try await wait("asked for the first page") { last() == "name asc 0+100" }
        let more = Task { await rows.more(browser) }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(last(), "name asc 0+100")
        server.holds = false
        await sorting.value
        await more.value
        XCTAssertEqual(rows.order, .init(column: "name"))
        XCTAssertEqual(rows.result.rows.count, 100)

        server.fails = DatabaseError(.network, "weg")
        await rows.load(browser)
        XCTAssertNotNil(rows.problem, "nothing to show for sure any more")
    }

    /// One pass however many schemas there are: it runs for every letter typed.
    func testSearchingManySchemas() {
        let objects = (0..<200).flatMap { schema in (0..<100).map { DatabaseObject(schema: "kunde\(schema)", name: "tabelle\($0)", kind: "table") } }
        let start = ContinuousClock.now
        let all = DatabaseObjectsPage.sections(objects, search: " ")
        XCTAssertEqual(all.count, 200)
        XCTAssertEqual(all.flatMap(\.objects), objects)
        let found = DatabaseObjectsPage.sections(objects, search: "BELLE42 ")
        XCTAssertEqual(found.map(\.schema), (0..<200).map { "kunde\($0)" })
        XCTAssertTrue(found.allSatisfy { $0.objects.map(\.name) == ["tabelle42"] })
        XCTAssertTrue(DatabaseObjectsPage.sections(objects, search: "x").isEmpty)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
    }

    // MARK: - errors

    /// Every kind and every reason has a sentence of its own in German, and none shows our English.
    func testEveryErrorHasWords() throws {
        let kinds: [DatabaseError.Kind] = [.signIn, .certificate, .unencrypted, .network, .timeout, .denied, .notFound, .statement, .cancelled, .unsupported, .other]
        let reasons: [DatabaseError.Reason] = [.passwordExpired, .accountLocked, .signInMethod("gss"), .tlsFailed, .encryptionGone, .unknownHost, .tooManyConnections, .notThisServer,
                                               .serverTooOld("9.6"), .tooLarge, .noStatement, .invalidName, .notConnected, .stopUnconfirmed, .notBuilt]
        var words = kinds.map { DatabaseError($0, "internal").words }
        XCTAssertEqual(Set(words).count, kinds.count)
        let ofReasons = reasons.map { DatabaseError(.other, "internal", reason: $0).words }
        XCTAssertEqual(Set(ofReasons).count, reasons.count)
        words += ofReasons + [DatabaseError(.timeout, "internal", reason: .stopUnconfirmed).words]
        XCTAssertFalse(words.contains { $0.contains("internal") || $0.isEmpty })
        XCTAssertTrue(DatabaseError(.other, "", reason: .signInMethod("gss")).words.contains("gss"))
        XCTAssertTrue(DatabaseError(.other, "", reason: .serverTooOld("9.6")).words.contains("9.6"))
    }

    func testTheServersOwnWords() {
        let problem = DatabaseProblem(error: DatabaseError(.statement, "internal", serverMessage: "relation \"x\" does not exist", code: "42P01", line: 2))
        let text = problem.localizedDescription
        XCTAssertTrue(text.contains("relation \"x\" does not exist") && text.contains("42P01") && text.contains("2"), text)
        XCTAssertFalse(text.contains("internal"))
        XCTAssertFalse("\(problem.error)".contains("relation"), "not for a log")
    }
}

/// A server that is not there: what the engines of it answer, and what they were asked.
private final class FakeServer: @unchecked Sendable {
    var password: String
    var certificate: CertificateInfo?
    var exposure: UnencryptedRequest.Exposure?
    /// Every call fails with it.
    var fails: DatabaseError?
    var unconfirmed = false
    private(set) var engines: [FakeEngine] = []
    var tried: [String] = []
    var domains: [String] = []
    /// As many rows as asked for, nil: one.
    var pageSize: Int?
    var unsortable: String?
    /// Rows are asked for but do not come yet.
    var holds = false
    var statements = 0

    init(password: String) { self.password = password }

    func engine(_ target: DatabaseTarget) -> DatabaseEngine {
        let engine = FakeEngine(self, target)
        engines.append(engine)
        return engine
    }
}

/// Keeps the contract as `DatabaseSession` does: asks for what is missing, three tries, the login kept that worked.
@MainActor
private final class FakeEngine: DatabaseEngine, @unchecked Sendable {
    nonisolated(unsafe) let server: FakeServer
    nonisolated(unsafe) let target: DatabaseTarget
    private var host: DatabaseHost?
    private var login: Credentials?
    private var trusted = false
    nonisolated(unsafe) private(set) var isClosed = false
    nonisolated(unsafe) private var waiting: [String: CheckedContinuation<Void, Error>] = [:]
    nonisolated(unsafe) var lastRows = ""

    nonisolated init(_ server: FakeServer, _ target: DatabaseTarget) { self.server = server; self.target = target }

    nonisolated var security: DatabaseSecurity {
        server.exposure == nil ? DatabaseSecurity(isEncrypted: true, certificateCheck: .person, certificate: server.certificate) : DatabaseSecurity()
    }

    func connect(host: DatabaseHost) async throws {
        self.host = host
        try await signIn()
    }

    private func signIn() async throws {
        guard !isClosed, let host else { throw DatabaseError(.cancelled, "closed") }
        if let certificate = server.certificate, !trusted {
            guard await host.trust(certificate) != .reject else { throw DatabaseError(.certificate, "no") }
            trusted = true
        }
        if let exposure = server.exposure {
            guard await host.allowUnencrypted(UnencryptedRequest(kind: target.kind, host: target.host, port: target.effectivePort, exposure: exposure)) else {
                throw DatabaseError(.unencrypted, "no")
            }
        }
        var login = login ?? Credentials(userName: target.userName, password: target.password, domain: target.domain)
        var asked = 0
        func ask(_ failed: Bool) async throws {
            guard let answer = await host.credentials(CredentialRequest(need: [.username, .password], userName: login.userName, domain: login.domain, failed: failed)) else {
                throw DatabaseError(.cancelled, "no")
            }
            asked += 1
            login = answer
        }
        if login.password.isEmpty { try await ask(false) }
        if let error = server.fails { throw error }
        while true {
            if self.login?.password != login.password || login.password != server.password {
                server.tried.append(login.password)
                server.domains.append(login.domain)
            }
            if login.password == server.password { break }
            guard asked < 3 else { throw DatabaseError(.signIn, "refused") }
            try await ask(true)
        }
        self.login = login
    }

    func databases() async throws -> DbDatabases {
        try await signIn()
        return DbDatabases(names: ["shop"], current: "")
    }

    func objects(database: String) async throws -> [DbObject] {
        try await signIn()
        return [DbObject(schema: "public", name: "kunden", kind: .table), DbObject(schema: "public", name: "offen", kind: .view)]
    }

    func rows(of object: DbObject, database: String, order: DbOrder?, offset: Int, limit: Int) async throws -> DbResult {
        try await signIn()
        lastRows = "\(object.id) \(object.kind.rawValue) \(database) \(order?.column ?? "-") \(order?.descending == true ? "desc" : "asc") \(offset)+\(limit)"
        while server.holds { try await Task.sleep(nanoseconds: 5_000_000) }
        if let column = order?.column, column == server.unsortable { throw DatabaseError(.statement, "no order", serverMessage: "could not identify an ordering operator") }
        if let size = server.pageSize { return DbResult(columns: ["ort"], rows: Array(repeating: ["Kiel"], count: size), elapsedMs: 1) }
        return DbResult(columns: ["a", "b"], rows: [["1", nil]], truncated: true, elapsedMs: 1)
    }

    func query(_ sql: String, database: String, id: String) async throws -> DbBatch {
        try Task.checkCancellation()
        server.statements += 1
        try await signIn()
        if sql == "lang" { try await withCheckedThrowingContinuation { waiting[id] = $0 } }
        return DbBatch(affected: 3, messages: [DbMessage("fertig")], truncated: true, elapsedMs: 1)
    }

    nonisolated func isRunning(_ id: String) -> Bool { waiting[id] != nil }
    nonisolated func finish(_ id: String) { waiting.removeValue(forKey: id)?.resume() }

    nonisolated func cancel(id: String) {
        waiting.removeValue(forKey: id)?.resume(throwing: DatabaseError(.cancelled, "stopped", reason: server.unconfirmed ? .stopUnconfirmed : nil))
    }

    nonisolated func close() {
        isClosed = true
        waiting.keys.forEach { cancel(id: $0) }
    }
}
