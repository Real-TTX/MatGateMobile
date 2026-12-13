import XCTest
@testable import MatGate

/// Matgate's data API for the app (`MatgateDataAPI`, Matgate `EndpointMapping.AppData.cs`): the answers as Matgate 0.80.0 writes them (taken from the
/// throwaway test Matgate), the login of a database without one stored, a 401 that signs out, the website's ticket; and the tree that opens them.
final class MatgateDataTests: XCTestCase {
    private let server = URL(string: "https://gate.example.invalid")!
    private let connection = UUID(uuidString: "e2d10b3e-7236-4d0a-848c-8b4b0a18c935")!
    private var base: String { "/app/api/db/" + connection.uuidString.lowercased() }

    override func setUp() {
        MatgateStub.reset()
    }

    private func api() -> MatgateDataAPI {
        MatgateDataAPI(server: server, token: "mgd_test", connection: connection, session: MatgateStub.session())
    }

    func testDatabasesObjectsAndRows() async throws {
        MatgateStub.answer("GET \(base)/databases", .init(status: 200, body: #"{"databases":["postgres","shop"],"current":"shop"}"#))
        MatgateStub.answer("GET \(base)/objects", .init(status: 200, body: #"{"objects":[{"schema":"public","name":"kunden","kind":"table"},{"schema":"public","name":"umsatz","kind":"view"}]}"#))
        MatgateStub.answer("GET \(base)/rows", .init(status: 200, body: #"{"columns":["id","name","ort"],"rows":[["1","Kunde 1",null],["2","Kunde 2","Köln"]],"affected":null,"truncated":false,"elapsedMs":1,"total":240}"#))

        let databases = try await api().databases(login: nil)
        XCTAssertEqual(databases.databases, ["postgres", "shop"])
        XCTAssertEqual(databases.current, "shop")

        let objects = try await api().objects(database: "shop", login: nil)
        XCTAssertEqual(objects.map(\.name), ["kunden", "umsatz"])
        XCTAssertTrue(objects[1].isView)

        let rows = try await api().rows(database: "shop", object: objects[0], offset: 100, limit: 100, order: "name", descending: true, login: nil)
        XCTAssertEqual(rows.columns, ["id", "name", "ort"])
        XCTAssertEqual(rows.rows[0][2], DatabaseValue(nil))
        XCTAssertEqual(rows.rows[1][2].text, "Köln")
        XCTAssertEqual(rows.total, 240)

        let requests = MatgateStub.requests
        XCTAssertEqual(requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer mgd_test")
        XCTAssertNil(requests.first?.value(forHTTPHeaderField: "X-Matgate-Db-Password"))
        let query = URLComponents(url: requests[2].url!, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") }),
                       ["db": "shop", "schema": "public", "table": "kunden", "offset": "100", "limit": "100", "order": "name", "desc": "1"])
    }

    /// Matgate has no login stored: 401 with needsLogin asks; the login typed goes in headers (never the address) with every request.
    func testALoginIsAskedForAndSentInHeaders() async throws {
        MatgateStub.answer("GET \(base)/databases", .init(status: 401, body: #"{"needsLogin":true,"user":"","error":"Sign in to the database."}"#))
        MatgateStub.answer("GET \(base)/databases", .init(status: 200, body: #"{"databases":["shop"],"current":""}"#))
        do {
            _ = try await api().databases(login: nil)
            XCTFail("no login asked for")
        } catch MatgateDataError.needsLogin(let user, let message) {
            XCTAssertEqual(user, "")
            XCTAssertEqual(message, "Sign in to the database.")
        }

        _ = try await api().databases(login: DatabaseLogin(user: "demo", password: "pw ä"))
        let sent = MatgateStub.requests.last!
        XCTAssertEqual(sent.value(forHTTPHeaderField: "X-Matgate-Db-User"), "demo")
        XCTAssertEqual(sent.value(forHTTPHeaderField: "X-Matgate-Db-Password"), "pw ä")
        XCTAssertFalse(sent.url!.absoluteString.contains("pw"))
    }

    /// A 401 without needsLogin is the token: signed out.
    func testA401WithoutNeedsLoginSignsOut() async {
        MatgateStub.answer("GET \(base)/databases", .init(status: 401))
        do {
            _ = try await api().databases(login: nil)
            XCTFail("not signed out")
        } catch {
            XCTAssertEqual(error as? MatgateDataError, .matgate(.signedOut))
        }
    }

    func testAQueryIsAFormWithEveryResult() async throws {
        MatgateStub.answer("POST \(base)/query", .init(status: 200, body: #"""
        {"columns":["n"],"rows":[["240"]],"affected":null,"truncated":false,"elapsedMs":1,"results":[{"columns":["n"],"rows":[["240"]],"affected":null,"truncated":false,"elapsedMs":0,"total":null},{"columns":[],"rows":[],"affected":3,"truncated":false,"elapsedMs":0,"total":null}],"readOnly":true}
        """#))
        let batch = try await api().query("select count(*) as n from kunden; update x set y = 1 & 2", database: "shop", queryId: "q1", login: nil)
        XCTAssertEqual(batch.results.count, 2)
        XCTAssertEqual(batch.results[0].rows, [[DatabaseValue("240")]])
        XCTAssertEqual(batch.results[1].affected, 3)
        XCTAssertTrue(batch.readOnly)

        let body = String(data: MatgateStub.requests.last!.httpBody!, encoding: .utf8)!
        let form = Dictionary(uniqueKeysWithValues: body.split(separator: "&").map { pair -> (String, String) in
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            return (parts[0], parts[1].removingPercentEncoding!)
        })
        XCTAssertEqual(form, ["sql": "select count(*) as n from kunden; update x set y = 1 & 2", "db": "shop", "queryId": "q1"])
    }

    func testAnErrorOfTheDatabaseIsItsMessage() async {
        MatgateStub.answer("POST \(base)/query", .init(status: 400, body: #"{"error":"42P01: relation \"nix\" does not exist"}"#))
        do {
            _ = try await api().query("select * from nix", database: "shop", queryId: "q2", login: nil)
            XCTFail("no error")
        } catch {
            XCTAssertEqual(error.localizedDescription, #"42P01: relation "nix" does not exist"#)
        }
    }

    func testAWebsiteOpensWithItsTicketOrSaysWhyNot() async throws {
        let path = "/app/api/website/" + connection.uuidString.lowercased() + "/open"
        MatgateStub.answer("POST \(path)", .init(status: 200, body: #"{"available":true,"url":"https://gate.example.invalid/app/website/enter?t=AB12","address":"http://web/"}"#))
        MatgateStub.answer("POST \(path)", .init(status: 200, body: #"{"available":false,"reason":"remoteBrowser"}"#))
        let opened = try await api().openWebsite()
        XCTAssertEqual(opened, .open(url: URL(string: "https://gate.example.invalid/app/website/enter?t=AB12")!, address: "http://web/"))
        let remote = try await api().openWebsite()
        XCTAssertEqual(remote, .remoteBrowser)
    }

    /// Values that are not text are read as text (a Matgate or a driver that sends a number).
    func testValuesThatAreNotText() throws {
        let values = try JSONDecoder().decode([DatabaseValue].self, from: Data(#"["a",null,3,2.5,true]"#.utf8))
        XCTAssertEqual(values.map(\.text), ["a", nil, "3", "2.5", "true"])
    }

    /// From Matgate 0.80.0 on a Matgate's databases and websites open in the app – never as a session; the own library's and an older Matgate's
    /// stay dimmed.
    func testTheTreeOpensThemFrom080On() {
        var account = MatgateAccount(name: "MatGate", serverUrl: "https://gate.example.invalid")
        account.deviceId = "d"
        let items = [
            MatgateConnectionItem(name: "Shop", protocolName: "postgres", host: "pg"),
            MatgateConnectionItem(name: "Router", protocolName: "website", host: "web"),
            MatgateConnectionItem(name: "Ablage", protocolName: "sftp", host: "nas"),
        ]
        let library = MatgateLibrary(connections: items)
        for (version, opens) in [("0.79.1", false), ("0.80.0", true), ("0.81.0-ci.3", true)] {
            account.lastVersion = version
            let tree = LibraryTree(library: LibraryData(), accounts: [account], matgate: [account.id: library])
            let entries = tree.sections.filter { $0.account != nil }.flatMap(\.connections)
            let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })
            XCTAssertEqual(byName["Shop"]?.opensInApp, opens, version)
            XCTAssertEqual(byName["Shop"]?.isSupported, opens, version)
            XCTAssertEqual(byName["Router"]?.opensInApp, opens, version)
            XCTAssertEqual(byName["Ablage"]?.isSupported, false, version)
            XCTAssertNil(byName["Shop"].flatMap(SessionTarget.init), version)
        }
        XCTAssertTrue(RemoteProtocol(matgateName: "mssql").isDatabase)
        XCTAssertTrue(RemoteProtocol(matgateName: "mysql").isDatabase)
        XCTAssertTrue(RemoteProtocol(matgateName: "website").isWebsite)
        XCTAssertFalse(RemoteProtocol.ssh.isDatabase)
    }
}
