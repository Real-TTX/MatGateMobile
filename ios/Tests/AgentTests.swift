import MatgateScreen
import MatRemoteCore
import MatSSH
import XCTest
@testable import MatGate

/// Computers with a MatGate agent on a Matgate (docs/MATGATE.md › 22): what the server is asked, what opens, and what is said when nothing does.
@MainActor
final class AgentTests: XCTestCase {
    private let server = URL(string: "https://gate.example.invalid")!
    private let account = UUID(), connection = UUID()

    override func setUp() async throws { MatgateStub.reset() }

    private func access(_ agent: MatgateAgent) -> AgentAccess { AgentAccess(account: account, connection: connection, name: "Werkstatt-PC", agent: agent) }

    private var everything: MatgateAgent {
        MatgateAgent(online: true, platform: "windows", services: [
            AgentService(kind: .screen, service: "screen"), AgentService(kind: .files, service: "files"),
            AgentService(kind: .terminal, service: "powershell", title: "PowerShell"), AgentService(kind: .terminal, service: "cmd", title: "cmd"),
        ])
    }

    func testTheLibraryIsAskedForAgents() async throws {
        MatgateStub.answer("GET /app/api/library", .init(status: 200, body: """
            {"revision":"r1","folders":[],"connections":[{"id":"\(connection.uuidString)","name":"Werkstatt-PC","protocol":"agent","host":"","port":0,"level":"Connect"}]}
            """))
        let answer = try await MatgateAPI(server: server, token: "t", session: MatgateStub.session()).library(revision: "r0")
        guard case .changed(let library, _) = answer else { return XCTFail("\(answer)") }
        let request = try XCTUnwrap(MatgateStub.requests.last)
        XCTAssertEqual(request.url?.query(), "agents=1")
        XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), "\"r0\"")

        let item = try XCTUnwrap(library.connections.first)
        XCTAssertEqual(item.protocolKind, .agent)
        var server = MatgateAccount(id: account, name: "Büro", serverUrl: "https://gate.example.invalid")
        server.deviceId = "d"
        let tree = LibraryTree(library: LibraryData(), accounts: [server], matgate: [account: library])
        let entry = try XCTUnwrap(tree.allConnections.first?.entry)
        XCTAssertTrue(entry.isSupported)
        XCTAssertFalse(entry.opensFiles || entry.opensInApp || entry.needsNewerMatgate)
        XCTAssertEqual(entry.address, "", "no address, not a lone port")
        XCTAssertEqual(entry.protocolKind.label, "Agent")
        XCTAssertNil(SessionTarget(entry), "asked first what it offers")
    }

    func testAnOwnConnectionIsNeverAnAgent() {
        var c = RemoteConnection()
        c.protocolKind = .agent
        XCTAssertFalse(ConnectionEntry.local(c).isSupported)
        XCTAssertFalse(QuickAddress.kinds.contains(.agent))
    }

    func testWhatItOffers() async throws {
        let path = "GET /app/api/agent/" + connection.uuidString.lowercased()
        MatgateStub.answer(path, .init(status: 200, body: """
            {"online":true,"name":"Werkstatt-PC","machine":"WS1","os":"Windows 11","platform":"win-x64","version":"0.28.0","services":[
             {"kind":"screen","id":"screen","title":"Bildschirm","watchOnly":true},{"kind":"camera","id":"c"},{"kind":"files","id":"files"},
             {"kind":"terminal","id":"powershell","title":"PowerShell"}]}
            """))
        let api = MatgateAPI(server: server, token: "t", session: MatgateStub.session())
        let agent = try await api.agent(connection)
        XCTAssertEqual(agent.platform, "windows")
        XCTAssertEqual(agent.services.map(\.kind), [.screen, .files, .terminal], "a kind it does not know is left out")
        XCTAssertEqual(agent.services.map(\.watchOnly), [true, false, false])
        XCTAssertEqual(agent.services.last?.name, "PowerShell")
        XCTAssertEqual(MatgateStub.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer t")

        MatgateStub.reset()
        MatgateStub.answer(path, .init(status: 200, body: #"{"online":false,"offline":"unreachable","services":[]}"#))
        let away = try await api.agent(connection)
        XCTAssertEqual(away, MatgateAgent(online: false, offline: .unreachable))

        MatgateStub.reset()
        MatgateStub.answer(path, .init(status: 401))
        do {
            _ = try await api.agent(connection)
            XCTFail("a 401 is no answer")
        } catch { XCTAssertEqual(error as? MatgateError, .signedOut) }
        MatgateStub.reset()
        MatgateStub.answer(path, .init(status: 404))
        do {
            _ = try await api.agent(connection)
            XCTFail("a 404 is no answer")
        } catch { XCTAssertFalse(AppModel.agentProblem(error).contains("404")) }
    }

    func testWhyNothingOpens() {
        XCTAssertNil(access(everything).refusal())
        XCTAssertNil(access(everything).refusal(.terminal))
        let texts = [access(MatgateAgent(online: false, offline: .notConnected)).refusal(), access(MatgateAgent(online: false, offline: .unreachable)).refusal(.files),
                     access(MatgateAgent(online: true)).refusal()]
            + AgentService.Kind.allCases.map { missing in
                access(MatgateAgent(online: true, services: everything.services.filter { $0.kind != missing })).refusal(missing)
            }
        XCTAssertEqual(Set(texts.compactMap { $0 }).count, 6, "each has its own sentence: \(texts)")
        XCTAssertTrue(texts.allSatisfy { $0?.contains("Werkstatt-PC") == true })
    }

    func testItsSessionsStandBesideEachOther() throws {
        let access = access(everything), services = everything.services
        let screen = try XCTUnwrap(SessionTarget(access, services[0])), shell = try XCTUnwrap(SessionTarget(access, services[2]))
        XCTAssertEqual(screen.id, ConnectionEntry.matgate(account: account, item: MatgateConnectionItem(id: connection, name: "", protocolName: "agent", host: "")).id)
        XCTAssertNil(SessionTarget(access, services[1]), "files are no session")
        XCTAssertEqual(shell.name, "Werkstatt-PC · PowerShell")
        XCTAssertEqual(shell.entryID, screen.id)
        XCTAssertNotEqual(shell.id, SessionTarget(access, services[3])?.id)
        XCTAssertFalse(screen.isTerminal)
        XCTAssertTrue(shell.isTerminal)
        XCTAssertEqual(try JSONDecoder().decode(SessionTarget.self, from: JSONEncoder().encode(shell)), shell)

        let manager = SessionManager(context: context { _ in FakeAgentScreen() })
        manager.open(shell)
        XCTAssertNotNil(manager.terminal(shell.id))
        XCTAssertEqual(manager.running(screen.id)?.id, shell.id, "its terminal is what runs")
        manager.open(screen)
        XCTAssertNotNil(manager.model(screen.id))
        XCTAssertEqual(manager.running(screen.id)?.id, screen.id)
        manager.close(shell.id)
        manager.close(screen.id)
    }

    // MARK: - the sessions

    private final class FakeAgentScreen: ScreenBackend, @unchecked Sendable {
        let name = "fake"
        let framebuffer = Framebuffer()
        let capabilities: BackendCapabilities
        var host: ScreenHost?
        var shown: [Int] = []
        var sizes: [PixelSize?] = []

        init(_ capabilities: BackendCapabilities = [.canResize, .liveQuality]) { self.capabilities = capabilities }

        func connect(host: ScreenHost) async throws { self.host = host }
        func run() async -> EndReason {
            while !Task.isCancelled { try? await Task.sleep(nanoseconds: 20_000_000) }
            return .userClosed
        }
        func send(_ input: RemoteInput) {}
        func resize(to size: PixelSize) { sizes.append(size) }
        func keepOwnSize() { sizes.append(nil) }
        func setClipboard(_ text: String, paste: Bool) {}
        func secureAttention() {}
        func requestFullUpdate() {}
        func setQuality(_ quality: Quality) {}
        func showMonitor(_ index: Int) { shown.append(index) }
        func close() {}
    }

    private final class FakeShell: TerminalBackend, @unchecked Sendable {
        var onOutput: (@Sendable ([UInt8]) -> Void)?
        func connect(host: SSHHost, columns: Int, rows: Int) async throws {}
        func run() async -> EndReason { .userClosed }
        func send(_ bytes: [UInt8]) {}
        func resize(columns: Int, rows: Int) {}
        func close() {}
    }

    private func context(terminal: @escaping @MainActor (TerminalRequest) -> Void = { _ in }, _ make: @escaping @MainActor (BackendRequest) -> ScreenBackend) -> SessionContext {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AgentTests-" + UUID().uuidString, isDirectory: true)
        let server = server
        return SessionContext(connection: { _ in nil }, matgate: { _ in (server: server, token: "t") }, vault: Vault(secrets: MemorySecrets()),
                              knownHosts: KnownHosts(folder: folder), defaults: UserDefaults(suiteName: "AgentTests-" + UUID().uuidString)!, clock: SystemSessionClock(),
                              makeBackend: make, copyToDevice: { _, _ in }, isDemo: { _ in false }, savePointerMode: { _, _ in }, signedOut: { _ in },
                              screenSize: { CGSize(width: 430, height: 932) }, networkIsExpensive: { false },
                              makeTerminal: { terminal($0); return FakeShell() })
    }

    private func eventually(_ what: String, _ done: () -> Bool) async {
        for _ in 0..<250 where !done() { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(done(), what)
    }

    func testItsScreenAndItsMonitors() async throws {
        let backend = FakeAgentScreen()
        var asked: [BackendRequest] = []
        let model = SessionModel(target: try XCTUnwrap(SessionTarget(access(everything), everything.services[0])), context: context { asked.append($0); return backend })
        XCTAssertEqual(model.qualities, [.auto, .medium, .low])
        XCTAssertTrue(model.choosesResolution)
        XCTAssertEqual(model.resolutions, ["native", "auto"])
        XCTAssertEqual(model.resolution, "native", "it keeps its size")
        model.start()
        await eventually("live") { model.phase == .live }
        XCTAssertEqual(asked.first?.kind, .matgate)
        XCTAssertEqual(asked.first?.resolution, "native")
        XCTAssertEqual(asked.first?.agent, AgentOptions(secureAttention: true), "Windows")
        XCTAssertEqual(asked.first?.connection, connection.uuidString.lowercased())
        XCTAssertTrue(SessionBackends.make(asked[0]) is MatgateScreenBackend)

        backend.host?.event(.monitors(ScreenMonitors(list: [.init(index: 0, width: 4, height: 3), .init(index: 1, width: 4, height: 3)], shown: 0, offersAll: true)))
        backend.host?.event(.status(AgentScreen.inputBlocked, message: nil))
        await eventually("the monitors") { model.monitors.list.count == 2 && model.agentState != nil }
        XCTAssertNotNil(SessionScreen.agentText(model.agentState))
        model.showMonitor(0)
        model.showMonitor(1)
        XCTAssertEqual(backend.shown, [1], "the one shown already is not asked for")
        model.showMonitor(ScreenMonitors.all)
        XCTAssertFalse(model.choosesResolution, "all of them keep their sizes")
        XCTAssertEqual(backend.sizes, [])
        backend.host?.event(.status("ok", message: nil))
        await eventually("all is well") { model.agentState == nil }
        model.close()
    }

    /// Turned, the computer follows; the choice is this device's, for this computer.
    func testItsComputerTakesTheSizeOfThisDevice() async throws {
        let backend = FakeAgentScreen()
        var asked: [BackendRequest] = []
        let context = context { asked.append($0); return backend }
        let target = try XCTUnwrap(SessionTarget(access(everything), everything.services[0]))
        let model = SessionModel(target: target, context: context)
        let upright = CGSize(width: 430, height: 860), across = CGSize(width: 860, height: 430)
        model.viewSizeChanged(upright)
        await eventually("live") { model.phase == .live }
        backend.host?.event(.resized(PixelSize(width: 1920, height: 1080)))
        await eventually("its size") { model.desktopSize.width == 1920 }
        XCTAssertEqual(backend.sizes, [])

        model.setResolution("auto")
        XCTAssertEqual(backend.sizes, [PixelSize(width: 860, height: 1720)], "50 % on a phone")
        backend.host?.event(.resized(PixelSize(width: 860, height: 1720)))
        await eventually("fitted") { model.desktopSize.width == 860 }
        model.viewSizeChanged(across)
        await eventually("turned") { backend.sizes.count == 2 }
        XCTAssertEqual(backend.sizes.last, PixelSize(width: 1720, height: 860))
        model.viewSizeChanged(upright)
        await eventually("turned back before the computer followed") { backend.sizes.count == 3 }
        XCTAssertEqual(backend.sizes.last, PixelSize(width: 860, height: 1720))
        model.close()

        let next = SessionModel(target: target, context: context)
        XCTAssertEqual(next.resolution, "auto", "kept on this device")
        next.viewSizeChanged(upright)
        await eventually("asked again") { asked.count == 2 }
        XCTAssertEqual(asked.last?.resolution, "auto")
        XCTAssertEqual(asked.last?.size, PixelSize(width: 860, height: 1720))
        await eventually("live again") { next.phase == .live }
        next.setResolution("native")
        XCTAssertEqual(backend.sizes.last, .some(nil), "its own size again")
        next.close()
        XCTAssertEqual(SessionModel(target: target, context: context).resolution, "native")
    }

    func testWhoOnlyWatchesDoesNotChangeItsSize() async throws {
        let backend = FakeAgentScreen([.liveQuality, .watchOnly])
        let model = SessionModel(target: try XCTUnwrap(SessionTarget(access(everything), everything.services[0])), context: context { _ in backend })
        model.start()
        await eventually("live") { model.phase == .live }
        XCTAssertFalse(model.choosesResolution)
        model.close()
    }

    func testItsTerminal() async throws {
        var asked: [TerminalRequest] = []
        let target = try XCTUnwrap(SessionTarget(access(everything), everything.services[3]))
        let model = TerminalModel(target: target, context: context(terminal: { asked.append($0) }) { _ in FakeAgentScreen() })
        model.start()
        await eventually("asked") { !asked.isEmpty }
        XCTAssertEqual(asked.first?.matgate?.plugin, "cmd")
        XCTAssertEqual(asked.first?.matgate?.connection, connection.uuidString.lowercased())
        model.close()
    }

    // MARK: - changing it

    func testItsFormSendsNoSignIn() {
        let item = MatgateConnectionItem(id: connection, name: "Werkstatt-PC", protocolName: "agent", host: "", level: "Edit")
        var draft = MatgateDraft(item)
        XCTAssertFalse(draft.kind.hasLogin)
        XCTAssertNil(draft.problem)
        XCTAssertTrue(draft.change(from: item, login: true).isEmpty)
        draft.name = "Halle"
        draft.folder = "Werk"
        XCTAssertEqual(draft.change(from: item, login: true), MatgateConnectionChange(name: "Halle", folder: "Werk"))
    }
}
