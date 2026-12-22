import XCTest
@testable import MatGate

/// Desk (docs/MATGATE.md › 18): the address, the Desk-ID, the API's answers as a desk server writes them (System.Text.Json, web defaults), the store of
/// the servers with its tokens in the keychain, the loopback answer of the sign-in – and the session bar's layout (docs/MATGATE.md › 7).
final class DeskTests: XCTestCase {
    private let server = URL(string: "https://desk.example.invalid")!

    override func setUp() {
        super.setUp()
        MatgateStub.reset()
    }

    private func folder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DeskTests-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    // MARK: - addresses and ids

    func testAnAddressBecomesHttpsWithoutItsSlashAndPlainHttpOnlyForThisDevice() throws {
        XCTAssertEqual(try DeskAPI.normalize("Desk.Example.com/").absoluteString, "https://desk.example.com")
        XCTAssertEqual(try DeskAPI.normalize(" https://desk.example.com/base/ ").absoluteString, "https://desk.example.com/base")
        XCTAssertEqual(try DeskAPI.normalize("http://localhost:8080").absoluteString, "http://localhost:8080")
        XCTAssertThrowsError(try DeskAPI.normalize("http://desk.example.com")) { XCTAssertEqual($0 as? DeskError, .httpOnlyLocal) }
        XCTAssertThrowsError(try DeskAPI.normalize("")) { XCTAssertEqual($0 as? DeskError, .invalidAddress) }
        XCTAssertThrowsError(try DeskAPI.normalize("ftp://x")) { XCTAssertEqual($0 as? DeskError, .invalidAddress) }
    }

    func testADeskIdIsNineDigitsReadAloudInThrees() {
        XCTAssertEqual(DeskAPI.parseId("123 456 789"), "123456789")
        XCTAssertEqual(DeskAPI.parseId("123-456-789"), "123456789")
        XCTAssertNil(DeskAPI.parseId("12345678"))
        XCTAssertNil(DeskAPI.parseId("12345678x"))
        XCTAssertNil(DeskAPI.parseId("١٢٣٤٥٦٧٨٩"), "ASCII digits only")
        XCTAssertEqual(DeskAPI.formatId("123456789"), "123 456 789")
        XCTAssertEqual(DeskAPI.formatId("12"), "12")
    }

    // MARK: - the API

    func testTheInfoOfADeskServerAndOneThatIsNone() async throws {
        MatgateStub.answer("GET /app/api/desk/info", .init(status: 200, body: #"{"api":1,"kind":"matdesk","name":"Support","version":"0.9.0","quickDesk":true,"features":["screen","viewmode","computers"],"quickDeskMode":"on"}"#))
        let info = try await DeskAPI(server: server, session: MatgateStub.session()).info()
        XCTAssertEqual(info.kind, "matdesk")
        XCTAssertEqual(info.features, ["screen", "viewmode", "computers"])

        MatgateStub.reset()
        MatgateStub.answer("GET /app/api/desk/info", .init(status: 200, body: "<html>"))
        do {
            _ = try await DeskAPI(server: server, session: MatgateStub.session()).info()
            XCTFail("a web page is no desk server")
        } catch {
            XCTAssertEqual(error as? DeskError, .notDesk("https://desk.example.invalid"))
        }

        MatgateStub.reset()
        MatgateStub.answer("GET /app/api/desk/info", .init(status: 200, body: #"{"api":0,"kind":"matgate","name":"x","version":"0.60.0"}"#))
        do {
            _ = try await DeskAPI(server: server, session: MatgateStub.session()).info()
            XCTFail("too old")
        } catch {
            XCTAssertEqual(error as? DeskError, .tooOld(0))
        }
    }

    func testTheQueueTheComputersAndTheInvitationsAsTheServerWritesThem() async throws {
        MatgateStub.answer("GET /app/api/desk/sessions", .init(status: 200, body: #"""
        [{"deskId":"482913570","name":"Empfang","os":"Windows 11","kind":"quick","since":"2026-12-20T09:15:02.1234567+00:00","invite":"Drucker","busy":false,"viewMode":true},
         {"deskId":"905118244","name":"Kasse 2","os":"Windows 11","kind":"device","since":"2026-12-19T08:00:00Z","busy":true,"activeMode":"control","takenBy":"Ben"}]
        """#))
        MatgateStub.answer("GET /app/api/desk/computers", .init(status: 200, body: #"""
        {"computers":[{"id":"7c1d0000-0000-4000-8000-000000000001","deskId":"120554398","name":"Lager-PC","note":null,"groupId":null,"settings":{"mode":"view"},"usbRules":[]}],
         "groups":[{"id":"7c1d0000-0000-4000-8000-0000000000aa","name":"Filialen","order":0}],"profiles":[]}
        """#))
        MatgateStub.answer("POST /app/api/desk/invites", .init(status: 200, body: #"{"code":"K7PX","note":"Praxis","expires":"2026-12-27T10:00:00+00:00","downloads":{"windows":"/desk/quick/K7PX/windows"}}"#))
        MatgateStub.answer("DELETE /app/api/desk/invites/K7PX", .init(status: 204))
        let api = DeskAPI(server: server, token: "mgd_t", session: MatgateStub.session())

        let sessions = try await api.sessions()
        XCTAssertEqual(sessions.map(\.deskId), ["482913570", "905118244"])
        XCTAssertTrue(sessions[0].isWaiting)
        XCTAssertFalse(sessions[1].isWaiting)
        XCTAssertNotNil(sessions[0].since, "seven digits of a second")
        XCTAssertEqual(sessions[0].invite, "Drucker")
        XCTAssertEqual(sessions[1].takenBy, "Ben")
        XCTAssertEqual(MatgateStub.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer mgd_t")

        let list = try await api.computers()
        XCTAssertEqual(list.computers.first?.mode, "view")
        XCTAssertEqual(list.groups.first?.name, "Filialen")

        let invite = try await api.createInvite(note: "  Praxis ")
        XCTAssertEqual(invite.code, "K7PX")
        XCTAssertNotNil(invite.expires)
        let body = try XCTUnwrap(MatgateStub.requests.last?.httpBody)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: body) as? [String: String], ["note": "Praxis"])
        try await api.deleteInvite("K7PX")
        XCTAssertEqual(api.inviteLink("K7PX").absoluteString, "https://desk.example.invalid/desk/quick/K7PX")
    }

    func testA401IsSignedOut() async {
        MatgateStub.answer("GET /app/api/desk/sessions", .init(status: 401))
        do {
            _ = try await DeskAPI(server: server, token: "old", session: MatgateStub.session()).sessions()
            XCTFail("401")
        } catch {
            XCTAssertEqual(error as? DeskError, .signedOut)
        }
    }

    // MARK: - the store

    func testAServerIsAddedSignedInSignedOutAndTheTokenStaysInTheKeychain() async throws {
        MatgateStub.answer("GET /app/api/desk/info", .init(status: 200, body: #"{"api":1,"kind":"matgate","name":"MatGate","version":"0.90.0","quickDesk":true,"features":["viewmode"]}"#))
        let secrets = MemorySecrets()
        let folder = folder()
        let store = DeskAccounts(folder: folder, secrets: secrets, session: MatgateStub.session())
        let account = try await store.add(address: "desk.example.invalid", name: "")
        XCTAssertEqual(account.name, "MatGate", "the server's own name")
        XCTAssertEqual(account.kindName, String(localized: "MatGate server"))
        XCTAssertTrue(account.canViewOnly)
        XCTAssertFalse(account.isSignedIn)
        do {
            _ = try await store.add(address: "https://desk.example.invalid/", name: "again")
            XCTFail("twice")
        } catch {
            XCTAssertEqual(error as? DeskError, .alreadySetUp)
        }

        let answer = DeskTokenAnswer(token: "mgd_secret", deviceId: "d-1", user: .init(userName: "anna", displayName: "Anna"))
        try await store.signedIn(account.id, answer: answer)
        let token = await store.token(account.id)
        XCTAssertEqual(token, "mgd_secret")
        let file = try String(contentsOf: folder.appendingPathComponent("desk-accounts.json"), encoding: .utf8)
        XCTAssertFalse(file.contains("mgd_secret"), "never in the file")

        // read again from the file
        let again = DeskAccounts(folder: folder, secrets: secrets, session: MatgateStub.session())
        let read = await again.account(account.id)
        XCTAssertEqual(read?.displayName, "Anna")
        XCTAssertTrue(read?.isSignedIn == true)

        await again.markSignedOut(account.id)
        let signedOutToken = await again.token(account.id)
        XCTAssertNil(signedOutToken)
        XCTAssertNil(secrets.read(DeskAccount.tokenAccount(account.id)))
        await again.remove(account.id)
        let all = await again.all()
        XCTAssertTrue(all.isEmpty)
    }

    func testTheLoopbackAnswerOfTheSignInIsRead() {
        let query = LoopbackListener.query(ofRequest: "GET /?code=abc&state=x%2By HTTP/1.1\r\nHost: 127.0.0.1:5000\r\n\r\n")
        XCTAssertEqual(query["code"], "abc")
        XCTAssertEqual(query["state"], "x+y")
        XCTAssertEqual(LoopbackListener.query(ofRequest: "GET /?error=access_denied&state=s HTTP/1.1\r\n")["error"], "access_denied")
        XCTAssertTrue(LoopbackListener.query(ofRequest: "nonsense").isEmpty)
        XCTAssertEqual(DeskSignIn.base64URL(Data([0xFB, 0xFF])), "-_8")
    }

    // MARK: - the session bar's layout

    func testTheBarsLayoutIsKeptAndOnlyKnownKeysCount() {
        let defaults = UserDefaults(suiteName: "DeskTests-" + UUID().uuidString)!
        let fresh = SessionBarLayout.load(defaults)
        XCTAssertEqual(fresh.left, .keyboard)
        XCTAssertEqual(fresh.right, .paste)
        XCTAssertEqual(fresh.keys, SessionBarLayout.defaultKeys)
        XCTAssertEqual(fresh.edge, .top)
        XCTAssertEqual(fresh.others, [.keys, .clipboard, .pointer, .wholePicture, .secureAttention], "the unfolded bar has the rest")
        XCTAssertEqual(BarPlacement.resolve("", pad: false), .over)
        XCTAssertEqual(BarPlacement.resolve("", pad: true), .beside)
        XCTAssertEqual(BarPlacement.resolve("beside", pad: false), .beside)
        XCTAssertTrue(fresh.shownKeys(de: true).contains { $0.label == "Strg+Alt+Entf" })

        var layout = fresh
        layout.left = .pointer
        layout.right = .none
        layout.keys = ["f5", "esc", "unknown", "esc"]
        layout.edge = .trailing
        layout.position = 1.7
        layout.save(defaults)
        let read = SessionBarLayout.load(defaults)
        XCTAssertEqual(read.left, .pointer)
        XCTAssertEqual(read.right, BarSlot.none)
        XCTAssertEqual(read.keys, ["f5", "esc"])
        XCTAssertEqual(read.edge, .trailing)
        XCTAssertEqual(read.position, 1)
        XCTAssertEqual(read.shownKeys(de: false).map(\.label), ["F5", "Esc"])
        XCTAssertTrue(read.hiddenKeys.contains("tab"))
        XCTAssertFalse(read.hiddenKeys.contains("f5"))
    }

    func testTheBarSnapsToTheNearestEdgeAndStaysOffTheCorners() {
        let size = CGSize(width: 400, height: 800)
        XCTAssertEqual(SessionBarLayout.snap(CGPoint(x: 200, y: 790), in: size).edge, .bottom)
        XCTAssertEqual(SessionBarLayout.snap(CGPoint(x: 200, y: 5), in: size).edge, .top)
        let left = SessionBarLayout.snap(CGPoint(x: 10, y: 600), in: size)
        XCTAssertEqual(left.edge, .leading)
        XCTAssertEqual(left.position, 0.75, accuracy: 0.001)
        XCTAssertEqual(SessionBarLayout.snap(CGPoint(x: 395, y: 400), in: size).edge, .trailing)

        let bar = CGSize(width: 180, height: 50)
        XCTAssertEqual(SessionBarLayout.centre(edge: .bottom, position: 0.5, barSize: bar, in: size), CGPoint(x: 200, y: 765))
        XCTAssertEqual(SessionBarLayout.centre(edge: .bottom, position: 0, barSize: bar, in: size).x, 100, "never over the corner")
        XCTAssertEqual(SessionBarLayout.centre(edge: .trailing, position: 1, barSize: CGSize(width: 50, height: 150), in: size),
                       CGPoint(x: 365, y: 715))
    }
}
