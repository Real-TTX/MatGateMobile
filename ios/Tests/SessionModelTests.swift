import AVFoundation
import MatRemoteCore
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import MatGate

/// The session model with a fake backend (docs/MATGATE.md › 8): what it asks for (the password from the vault, the Matgate token), the credentials
/// sheet (saved only for an own connection, never for Matgate), trust on first use with the known hosts, reconnecting with a fake clock, the
/// background, the soft caps.
@MainActor
final class SessionModelTests: XCTestCase {
    private let fingerprint = String(repeating: "ab", count: 32)
    private let other = String(repeating: "cd", count: 32)

    // MARK: - the fakes

    /// A backend whose `connect` runs a script (asking the host as an engine would) and whose `run` ends when the test says.
    final class FakeBackend: ScreenBackend, @unchecked Sendable {
        let name = "fake"
        let framebuffer = Framebuffer()
        let request: BackendRequest
        var capabilities: BackendCapabilities = [.canResize, .clipboardText]
        private let script: @Sendable (FakeBackend, ScreenHost) async throws -> Void
        private let lock = NSLock()
        private var waiter: CheckedContinuation<EndReason, Never>?
        private var ended: EndReason?
        private(set) var sent: [RemoteInput] = []
        private(set) var resized: [PixelSize] = []
        private(set) var fullUpdates = 0
        private(set) var closed = false
        private(set) var asked: Credentials?
        private(set) var decision: TrustDecision?
        /// Kept strongly for the backend's life, as MatgateScreenBackend keeps its host - or weakly, as the RDP, VNC and demo engines do
        /// (`holdsHostWeakly`): then only the model keeps it.
        var host: ScreenHost? { lock.withLock { strongHost ?? weakHost } }
        private var strongHost: ScreenHost?
        private weak var weakHost: ScreenHost?
        let holdsHostWeakly: Bool

        init(request: BackendRequest, holdsHostWeakly: Bool = false, script: @escaping @Sendable (FakeBackend, ScreenHost) async throws -> Void) {
            self.request = request
            self.holdsHostWeakly = holdsHostWeakly
            self.script = script
        }

        func connect(host: ScreenHost) async throws {
            lock.withLock {
                weakHost = host
                if !holdsHostWeakly { strongHost = host }
            }
            try await script(self, host)
            framebuffer.resize(PixelSize(width: 64, height: 48))
            host.event(.resized(PixelSize(width: 64, height: 48)))
        }

        /// The files that can be fetched, by name.
        var lying: [String: Data] = [:]
        func fetchFile(_ file: RemoteClipFile, to url: URL) async throws {
            guard let data = lying[file.name] else { throw ScreenError.fileGone }
            try data.write(to: url)
        }

        func remember(_ credentials: Credentials?) { lock.withLock { asked = credentials } }
        func remember(_ decision: TrustDecision) { lock.withLock { self.decision = decision } }

        func run() async -> EndReason {
            await withCheckedContinuation { continuation in
                let done: EndReason? = lock.withLock {
                    if let ended { return ended }
                    waiter = continuation
                    return nil
                }
                if let done { continuation.resume(returning: done) }
            }
        }

        /// The session ends (the network broke, the server hung up …).
        func end(_ reason: EndReason) {
            let waiting: CheckedContinuation<EndReason, Never>? = lock.withLock {
                if ended != nil { return nil }
                ended = reason
                defer { waiter = nil }
                return waiter
            }
            waiting?.resume(returning: reason)
        }

        func send(_ input: RemoteInput) { lock.withLock { sent.append(input) } }
        func resize(to size: PixelSize) { lock.withLock { resized.append(size) } }
        func setClipboard(_ text: String, paste: Bool) { lock.withLock { sent.append(.text("clip:" + text)) } }
        func setClipboard(files: [ClipboardFile], paste: Bool) { lock.withLock { sent.append(.text("files:" + files.map(\.name).joined(separator: ","))) } }
        func setClipboard(picture: ClipboardPicture, paste: Bool) { lock.withLock { sent.append(.text("picture:\(picture.width)x\(picture.height)" + (paste ? "+paste" : ""))) } }
        /// As RDP: a connection that asked for the sound can switch it, another cannot switch it on.
        private(set) var sound: [Bool] = []
        func setSound(_ on: Bool) -> Bool {
            lock.withLock { sound.append(on) }
            return request.kind != .rdp || request.sound || !on
        }
        func secureAttention() {}
        func requestFullUpdate() { lock.withLock { fullUpdates += 1 } }

        func close() {
            lock.withLock { closed = true }
            end(.userClosed)
        }
    }

    final class FakeSpeaker: SoundOutput, @unchecked Sendable {
        private(set) var heard = 0
        private(set) var stopped = 0
        func play(pcm: [UInt8], rate: Int, channels: Int) { heard += pcm.count }
        func stop() { stopped += 1 }
    }

    /// Time that passes only when the model waits.
    final class FakeClock: SessionClock, @unchecked Sendable {
        private let lock = NSLock()
        private var time: TimeInterval = 1000
        private(set) var waits: [TimeInterval] = []

        var now: TimeInterval { lock.withLock { time } }

        func sleep(_ seconds: TimeInterval) async throws {
            lock.withLock {
                time += seconds
                waits.append(seconds)
            }
            await Task.yield()
            try Task.checkCancellation()
        }
    }

    final class Made: @unchecked Sendable {
        var backends: [FakeBackend] = []
        /// The backends made from now on hold their host weakly, as the RDP, VNC and demo engines do.
        var weakHosts = false
        var copied: [(String, Bool)] = []
        var signedOut: [UUID] = []
    }

    private func folder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MatGateTests-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private struct Setup {
        let context: SessionContext
        let made: Made
        let vault: Vault
        let hosts: KnownHosts
        let clock: FakeClock
        let defaults: UserDefaults
    }

    private func setup(connections: [RemoteConnection] = [], matgate: (URL, String)? = nil, demo: Bool = false, vault: [String: String] = [:],
                       script: @escaping @Sendable (Int, FakeBackend, ScreenHost) async throws -> Void = { _, _, _ in }) -> Setup {
        let made = Made()
        let secrets = Vault(secrets: MemorySecrets(vault))
        let hosts = KnownHosts(folder: folder())
        let clock = FakeClock()
        let defaults = UserDefaults(suiteName: "SessionModelTests-" + UUID().uuidString)!
        let context = SessionContext(
            connection: { id in connections.first { $0.id == id } },
            matgate: { _ in matgate.map { (server: $0.0, token: $0.1) } },
            vault: secrets,
            knownHosts: hosts,
            defaults: defaults,
            clock: clock,
            makeBackend: { request in
                let number = made.backends.count + 1
                let backend = FakeBackend(request: request, holdsHostWeakly: made.weakHosts) { backend, host in try await script(number, backend, host) }
                made.backends.append(backend)
                return backend
            },
            copyToDevice: { text, universal in made.copied.append((text, universal)) },
            isDemo: { _ in demo },
            savePointerMode: { _, _ in },
            signedOut: { made.signedOut.append($0) },
            screenSize: { CGSize(width: 430, height: 932) },
            networkIsExpensive: { false })
        return Setup(context: context, made: made, vault: secrets, hosts: hosts, clock: clock, defaults: defaults)
    }

    private func connection(_ kind: RemoteProtocol = .vnc, user: String = "anna") -> RemoteConnection {
        var c = RemoteConnection()
        c.name = "Werkstatt"
        c.protocolKind = kind
        c.host = "pc.local"
        c.port = 0
        c.userName = user
        c.ignoreCertificate = false
        return c
    }

    private func target(_ c: RemoteConnection) -> SessionTarget {
        SessionTarget(.local(c))!
    }

    private func matgateTarget(account: UUID, item: UUID) -> SessionTarget {
        SessionTarget(.matgate(account: account, item: MatgateConnectionItem(id: item, name: "Test RDP", protocolName: "rdp", host: "10.0.0.1")))!
    }

    private func certificate(_ sha: String) -> CertificateInfo {
        CertificateInfo(host: "pc.local", port: 3389, sha256: sha, subject: "CN=pc", issuer: "CN=pc", systemTrusted: false, der: [])
    }

    /// Waits until the condition holds (the model works through tasks on the main actor).
    private func eventually(_ what: String, timeout: TimeInterval = 5, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > end {
                XCTFail("timed out: \(what)")
                return
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    // MARK: - what a session asks for

    func testAnOwnConnectionTakesItsPasswordFromTheVaultAndTheViewsSize() async {
        let c = connection(.rdp)
        let s = setup(connections: [c], vault: [Vault.account(c.id): "geheim"])
        let model = SessionModel(target: target(c), context: s.context)
        XCTAssertEqual(model.phase, .waiting)
        model.viewSizeChanged(CGSize(width: 1001, height: 300))
        await eventually("live") { model.phase == .live }
        let request = s.made.backends[0].request
        XCTAssertEqual(request.kind, .rdp)
        XCTAssertEqual(request.host, "pc.local")
        XCTAssertEqual(request.port, 3389, "the default port of RDP")
        XCTAssertEqual(request.userName, "anna")
        XCTAssertEqual(request.password, "geheim")
        XCTAssertEqual(request.size, PixelSize(width: 2002, height: 600), "a phone: 50 % – twice the points, even")
        await eventually("the desktop's size") { model.desktopSize == PixelSize(width: 64, height: 48) }
        model.close()
        XCTAssertEqual(model.phase, .ended)
        XCTAssertEqual(model.endReason, .userClosed)
        XCTAssertTrue(s.made.backends[0].closed)
    }

    /// A keyboard over the view does not count: the desktop keeps the room it has without one (27.12.2026).
    @MainActor
    func testTheKeyboardTakesNothingFromTheDesktop() {
        let pad = CGSize(width: 1376, height: 1032)
        // 20 points short (iPadOS at the home indicator), and as short as "An Tastatur anpassen" makes it
        for height in [968.0, 948, 500] {
            XCTAssertEqual(SessionInputView.desktopArea(view: CGRect(x: 0, y: 64, width: 1376, height: height), window: pad, homeIndicator: 0),
                           CGSize(width: 1376, height: 968))
        }
        XCTAssertEqual(SessionInputView.desktopArea(view: CGRect(x: 0, y: 62, width: 402, height: 400), window: CGSize(width: 402, height: 874), homeIndicator: 34),
                       CGSize(width: 402, height: 778), "a phone's picture ends above the home indicator")
    }

    /// Matgate's "fit to window" with a scale: 50 % on a phone, 100 % on a tablet, kept per connection; a change resizes the live desktop.
    func testTheScaleOfFitToWindowSetsTheDesktopsSizeAndIsKeptPerConnection() async {
        XCTAssertEqual(SessionModel.defaultScale(screenWidth: 430, screenHeight: 932), 50)
        XCTAssertEqual(SessionModel.defaultScale(screenWidth: 1194, screenHeight: 834), 100)
        XCTAssertEqual(SessionModel.scaled(CGSize(width: 400, height: 300), by: 50), CGSize(width: 800, height: 600))
        XCTAssertEqual(SessionModel.scaled(CGSize(width: 1500, height: 900), by: 150), CGSize(width: 1000, height: 600))
        XCTAssertEqual(SessionModel.clampScale(10), 25)
        XCTAssertEqual(SessionModel.clampScale(900), 300)

        let c = connection(.rdp)
        let s = setup(connections: [c], vault: [Vault.account(c.id): "geheim"])
        let model = SessionModel(target: target(c), context: s.context)
        XCTAssertEqual(model.scale, 50, "the test's screen is a phone")
        model.viewSizeChanged(CGSize(width: 1000, height: 700))
        await eventually("live") { model.phase == .live }
        XCTAssertEqual(s.made.backends[0].request.size, PixelSize(width: 2000, height: 1400))

        model.setScale(100)
        XCTAssertEqual(s.defaults.integer(forKey: SessionModel.scaleKey(target(c))), 100, "kept for this connection")
        // the live desktop follows where the engine can resize (the fake one can't: a new connection with the new size)
        await eventually("the new size") {
            s.made.backends.last?.resized.last == PixelSize(width: 1000, height: 700) || s.made.backends.last?.request.size == PixelSize(width: 1000, height: 700)
        }
        model.close()

        let again = SessionModel(target: target(c), context: s.context)
        XCTAssertEqual(again.scale, 100, "the connection keeps its scale")
    }

    func testTheSizeOfTheViewIsEvenAndClamped() {
        XCTAssertEqual(SessionModel.fitSize(CGSize(width: 430, height: 932)), PixelSize(width: 430, height: 932))
        XCTAssertEqual(SessionModel.fitSize(CGSize(width: 101, height: 99)), PixelSize(width: 320, height: 200))
        XCTAssertEqual(SessionModel.fitSize(CGSize(width: 1367, height: 1025)), PixelSize(width: 1366, height: 1024))
        XCTAssertEqual(SessionModel.fitSize(CGSize(width: 9000, height: 9000)), PixelSize(width: 4096, height: 2304))
        XCTAssertEqual(SessionModel.parseResolution("1920x1080"), PixelSize(width: 1920, height: 1080))
        XCTAssertNil(SessionModel.parseResolution("auto"))
    }

    /// A direct RDP or VNC connection: the data rate from the bytes counted between two looks at the same connection, the system's round trip;
    /// a new connection (a reconnect, the TLS 1.2 retry) starts counting anew – never a rate across two connections.
    func testADirectConnectionsBytesGiveTheDataRateAndItsRoundTripTheLatency() {
        let c = connection()
        let model = SessionModel(target: target(c), context: setup(connections: [c]).context)
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        XCTAssertEqual(model.directNumbers(Traffic(received: 4000, sent: 1000), generation: 1, now: start), SessionMeter.Direct(kbps: nil, rttMs: nil))
        XCTAssertEqual(model.directNumbers(Traffic(received: 104_000, sent: 26_000, rttMs: 12), generation: 1, now: start.addingTimeInterval(1)),
                       SessionMeter.Direct(kbps: 1000, rttMs: 12), "125,000 bytes in a second = 1 Mbit/s")
        XCTAssertEqual(model.directNumbers(Traffic(received: 10, sent: 0), generation: 1, now: start.addingTimeInterval(2)).kbps, nil,
                       "fewer bytes: another connection")
        XCTAssertEqual(model.directNumbers(Traffic(received: 50_000, sent: 0), generation: 2, now: start.addingTimeInterval(3)).kbps, nil,
                       "a new backend")

        let meter = SessionMeter()
        meter.sample(stats: nil, now: 0)
        meter.sample(stats: nil, direct: SessionMeter.Direct(kbps: 640, rttMs: 18), now: 1)
        XCTAssertEqual(meter.latest?.kbps, 640)
        XCTAssertEqual(meter.latest?.rttMs, 18)
        XCTAssertNil(meter.latest?.sent, "no frames sent are invented for a direct connection")
        XCTAssertNil(meter.latest?.hostRttMs)
        meter.sample(stats: nil, direct: SessionMeter.Direct(kbps: nil, rttMs: 0), now: 2)
        XCTAssertNil(meter.latest?.rttMs, "a round trip of 0 is no measurement")
    }

    func testTheDemoOpensTheInventedDesktop() async {
        let c = connection()
        let s = setup(connections: [c], demo: true)
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        XCTAssertEqual(s.made.backends[0].request.kind, .demo)
        XCTAssertTrue(SessionBackends.make(BackendRequest(kind: .demo, size: PixelSize(width: 800, height: 600))) is DemoBackend)
        model.close()
    }

    // MARK: - credentials

    func testAPasswordTypedIntoTheSheetIsSavedOnlyWhenWantedAndUsedAgainOnAReconnect() async {
        let c = connection()
        let s = setup(connections: [c]) { number, backend, host in
            if number == 1 {
                let answer = await host.credentials(CredentialRequest(need: [.password], userName: "anna"))
                backend.remember(answer)
                guard answer != nil else { throw ScreenError(.cancelled, "cancelled") }
            }
        }
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("the sheet") { model.credentialPrompt != nil }
        XCTAssertEqual(model.phase, .authenticating)
        XCTAssertEqual(model.credentialPrompt?.canRemember, true, "an own connection may keep its password")
        XCTAssertEqual(model.credentialPrompt?.request.userName, "anna")
        model.answerCredentials(Credentials(userName: "anna", password: "pw1", remember: true))
        await eventually("live") { model.phase == .live }
        XCTAssertEqual(s.made.backends[0].asked?.password, "pw1")
        XCTAssertEqual(s.vault.password(for: c.id), "pw1", "saved in the vault")

        // the connection breaks: the reconnect uses what was typed (the second backend asks nothing)
        s.made.backends[0].end(.network("gone"))
        await eventually("reconnected") { s.made.backends.count == 2 && model.phase == .live }
        XCTAssertEqual(s.made.backends[1].request.password, "pw1")
        model.close()
    }

    func testAPasswordNotToBeSavedStaysOutOfTheVault() async {
        let c = connection()
        let s = setup(connections: [c]) { _, backend, host in
            backend.remember(await host.credentials(CredentialRequest(need: [.password])))
        }
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("the sheet") { model.credentialPrompt != nil }
        model.answerCredentials(Credentials(userName: "", password: "pw1", remember: false))
        await eventually("live") { model.phase == .live }
        XCTAssertNil(s.vault.password(for: c.id))
        model.close()
    }

    func testCancellingTheSheetEndsTheSession() async {
        let c = connection()
        let s = setup(connections: [c]) { _, _, host in
            guard await host.credentials(CredentialRequest(need: [.password])) != nil else { throw ScreenError(.cancelled, "cancelled") }
        }
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("the sheet") { model.credentialPrompt != nil }
        model.answerCredentials(nil)
        await eventually("ended") { model.phase == .ended }
        XCTAssertEqual(model.endReason, .userClosed)
    }

    func testMatgatesLoginIsNeverKeptAndTheTokenGoesToTheBackend() async {
        let account = UUID(), item = UUID()
        let s = setup(matgate: (URL(string: "https://gate.example.invalid")!, "mgd_token")) { _, backend, host in
            backend.remember(await host.credentials(CredentialRequest(need: [.username, .password])))
        }
        let model = SessionModel(target: matgateTarget(account: account, item: item), context: s.context)
        model.viewSizeChanged(CGSize(width: 1200, height: 800))
        await eventually("the sheet") { model.credentialPrompt != nil }
        XCTAssertEqual(model.credentialPrompt?.canRemember, false, "never for a session on MatGate")
        model.answerCredentials(Credentials(userName: "admin", password: "pw", remember: true))
        await eventually("live") { model.phase == .live }
        let request = s.made.backends[0].request
        XCTAssertEqual(request.kind, .matgate)
        XCTAssertEqual(request.token, "mgd_token")
        XCTAssertEqual(request.connection, item.uuidString.lowercased())
        XCTAssertEqual(request.size, PixelSize(width: 2400, height: 1600), "a phone: 50 %")
        XCTAssertEqual(s.made.backends[0].asked?.remember, false, "MatGate's login is passed on, not kept")
        XCTAssertEqual(s.made.backends[0].asked?.password, "pw")
        model.close()
    }

    func testUltraLowIsOnlyOfferedOnMatgateAndKeptForItsConnection() async {
        let c = connection(.rdp)
        let s = setup(connections: [c], matgate: (URL(string: "https://gate.example.invalid")!, "mgd_token"))
        XCTAssertFalse(SessionModel(target: target(c), context: s.context).qualities.contains(.ultra), "nobody makes the picture smaller there")

        let there = matgateTarget(account: UUID(), item: UUID())
        let model = SessionModel(target: there, context: s.context)
        XCTAssertEqual(model.quality, .auto)
        XCTAssertEqual(model.qualities.last, .ultra)
        model.setQuality(.ultra)

        let again = SessionModel(target: there, context: s.context)
        XCTAssertEqual(again.quality, .ultra, "the connection keeps its quality on this device")
        again.viewSizeChanged(CGSize(width: 1200, height: 800))
        await eventually("live") { again.phase == .live }
        XCTAssertEqual(s.made.backends.last?.request.quality, .ultra)
        again.close()
        XCTAssertEqual(SessionModel(target: matgateTarget(account: UUID(), item: UUID()), context: s.context).quality, .auto, "and no other one")
    }

    func testASignedOutMatgateEndsTheSessionAndSaysSo() async {
        let account = UUID()
        let s = setup(matgate: nil)
        let model = SessionModel(target: matgateTarget(account: account, item: UUID()), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("ended") { model.phase == .ended }
        XCTAssertEqual(model.endReason, .signedOut)
        XCTAssertEqual(s.made.signedOut, [account])
        XCTAssertTrue(s.made.backends.isEmpty)
    }

    // MARK: - certificates

    func testAKnownCertificateIsAcceptedWithoutAQuestion() async {
        let c = connection(.rdp)
        let sha = fingerprint
        let s = setup(connections: [c]) { _, backend, host in
            backend.remember(await host.trust(CertificateInfo(host: "pc.local", port: 3389, sha256: sha, subject: "", issuer: "", systemTrusted: false,
                                                              der: [])))
        }
        s.hosts.trust(host: "pc.local", port: 3389, sha256: fingerprint)
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        XCTAssertNil(model.certificatePrompt)
        XCTAssertEqual(s.made.backends[0].decision, .trustAndRemember)
        model.close()
    }

    func testAnUnknownCertificateIsAskedForAndTrustingItKeepsIt() async {
        let c = connection(.rdp)
        let info = certificate(fingerprint)
        let s = setup(connections: [c]) { _, backend, host in
            let decision = await host.trust(info)
            backend.remember(decision)
            if decision == .reject { throw ScreenError(.certificate, "refused") }
        }
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("the sheet") { model.certificatePrompt != nil }
        XCTAssertEqual(model.phase, .certificate)
        XCTAssertEqual(model.certificatePrompt?.kind, .unknown)
        model.answerCertificate(.trust)
        await eventually("live") { model.phase == .live }
        XCTAssertEqual(s.made.backends[0].decision, .trustAndRemember)
        XCTAssertEqual(s.hosts.verdict(host: "pc.local", port: 3389, sha256: fingerprint), .known)
        model.close()
    }

    func testOnlyThisTimeIsNotKeptButNotAskedAgainOnAReconnect() async {
        let c = connection(.rdp)
        let info = certificate(fingerprint)
        let s = setup(connections: [c]) { _, backend, host in
            backend.remember(await host.trust(info))
        }
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("the sheet") { model.certificatePrompt != nil }
        model.answerCertificate(.once)
        await eventually("live") { model.phase == .live }
        XCTAssertEqual(s.made.backends[0].decision, .trustOnce)
        XCTAssertEqual(s.hosts.verdict(host: "pc.local", port: 3389, sha256: fingerprint), .unknown, "not kept")

        s.made.backends[0].end(.network("gone"))
        await eventually("reconnected") { s.made.backends.count == 2 && model.phase == .live }
        XCTAssertNil(model.certificatePrompt)
        XCTAssertEqual(s.made.backends[1].decision, .trustOnce)
        model.close()
    }

    func testAChangedCertificateIsABlockingWarningAndCancellingRefusesIt() async {
        let c = connection(.rdp)
        let info = certificate(other)
        let s = setup(connections: [c]) { _, backend, host in
            let decision = await host.trust(info)
            backend.remember(decision)
            if decision == .reject { throw ScreenError(.certificate, "refused") }
        }
        s.hosts.trust(host: "pc.local", port: 3389, sha256: fingerprint)
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("the warning") { model.certificatePrompt != nil }
        XCTAssertEqual(model.certificatePrompt?.kind, .changed(previous: fingerprint))
        model.answerCertificate(.cancel)
        await eventually("ended") { model.phase == .ended }
        XCTAssertEqual(s.made.backends[0].decision, .reject)
        XCTAssertEqual(model.endReason, .certificateRejected)
        XCTAssertEqual(s.hosts.verdict(host: "pc.local", port: 3389, sha256: other), .changed(previous: fingerprint), "the old one stays trusted")
        XCTAssertEqual(s.made.backends.count, 1, "a refused certificate is never retried")
    }

    // MARK: - reconnecting

    func testABrokenConnectionReconnectsAfterTheFirstDelayAndAsksForTheWholePicture() async {
        let c = connection()
        let s = setup(connections: [c])
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        XCTAssertEqual(s.made.backends[0].fullUpdates, 0)
        s.made.backends[0].end(.network("reset"))
        await eventually("reconnected") { s.made.backends.count == 2 && model.phase == .live }
        XCTAssertEqual(s.clock.waits, [1], "1 s first")
        XCTAssertEqual(s.made.backends[1].fullUpdates, 1, "the picture again after the break")
        model.close()
    }

    func testReconnectingGivesUpAfterAMinute() async {
        let c = connection()
        let s = setup(connections: [c]) { number, _, _ in
            if number > 1 { throw ScreenError(.network, "unreachable") }
        }
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        s.made.backends[0].end(.network("reset"))
        await eventually("gave up") { model.phase == .ended }
        XCTAssertEqual(s.clock.waits, [1, 2, 4, 8, 15, 15, 15], "1, 2, 4, 8, 15 … – no attempt starts later than 60 s after the break")
        XCTAssertEqual(model.endReason, .network("reset"))
        XCTAssertEqual(s.made.backends.count, 8)
    }

    func testARefusedSignInOrASessionTakenElsewhereIsNotRetried() async {
        let c = connection()
        let s = setup(connections: [c])
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        s.made.backends[0].end(.taken)
        await eventually("ended") { model.phase == .ended }
        XCTAssertEqual(model.endReason, .taken)
        XCTAssertTrue(s.clock.waits.isEmpty)

        // "Neu verbinden"
        model.reconnect()
        await eventually("live again") { model.phase == .live && s.made.backends.count == 2 }
        model.close()
    }

    func testANetworkChangeReconnectsALiveSession() async {
        let c = connection()
        let s = setup(connections: [c])
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        model.networkChanged()
        await eventually("reconnected") { s.made.backends.count == 2 && model.phase == .live }
        XCTAssertTrue(s.made.backends[0].closed)
        model.close()
    }

    func testTheBackgroundSuspendsAndTheForegroundConnectsAgain() async {
        let c = connection()
        let s = setup(connections: [c])
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        model.enterBackground()
        XCTAssertTrue(model.renderingPaused)
        XCTAssertEqual(s.made.backends[0].sent.last, .releaseAll)
        model.backgroundExpired()
        XCTAssertEqual(model.phase, .suspended)
        XCTAssertTrue(s.made.backends[0].closed)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(model.phase, .suspended, "stays suspended while in the background")
        model.enterForeground()
        XCTAssertFalse(model.renderingPaused)
        await eventually("live again") { model.phase == .live && s.made.backends.count == 2 }
        XCTAssertEqual(s.made.backends[1].fullUpdates, 1)
        model.close()
    }

    // MARK: - events and input

    func testTheRemoteClipboardStaysOnThisDeviceUnlessAllowed() async {
        let c = connection()
        let s = setup(connections: [c])
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        model.event(.clipboardText("hallo"))
        await eventually("copied") { s.made.copied.count == 1 }
        XCTAssertEqual(s.made.copied.first?.0, "hallo")
        XCTAssertEqual(s.made.copied.first?.1, false, "this device only")
        s.defaults.set(true, forKey: Preferences.universalClipboard)
        model.event(.clipboardText("welt"))
        await eventually("copied") { s.made.copied.count == 2 }
        XCTAssertEqual(s.made.copied.last?.1, true)

        model.paste("text")
        XCTAssertEqual(s.made.backends[0].sent.last, .text("clip:text"))
        model.close()
    }

    func testAWatchOnlySessionSendsNothing() async {
        let account = UUID()
        var item = MatgateConnectionItem(id: UUID(), name: "Empfang", protocolName: "rdp", host: "x", level: "ReadOnly")
        item.hasStoredLogin = true
        let s = setup(matgate: (URL(string: "https://gate.example.invalid")!, "t"))
        let target = SessionTarget(.matgate(account: account, item: item))!
        XCTAssertTrue(target.watchOnly)
        let model = SessionModel(target: target, context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        model.send(.move(x: 1, y: 1))
        model.paste("x")
        XCTAssertTrue(s.made.backends[0].sent.isEmpty)
        model.close()
    }

    func testAnAutoDesktopFollowsTheViewAfterItSettles() async {
        let c = connection()
        let s = setup(connections: [c])
        s.defaults.set(100, forKey: SessionModel.scaleKey(target(c)))
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        await eventually("asked for the view's size") { s.made.backends[0].resized == [PixelSize(width: 800, height: 600)] }
        model.viewSizeChanged(CGSize(width: 700, height: 900))
        model.viewSizeChanged(CGSize(width: 1000, height: 700))
        await eventually("resized once, after 400 ms") { s.made.backends[0].resized.count == 2 }
        XCTAssertEqual(s.made.backends[0].resized.last, PixelSize(width: 1000, height: 700))
        model.close()
    }

    // MARK: - a backend's host

    func testWhatAReplacedBackendStillSaysIsDroppedAndItsQuestionsAreNotAsked() async {
        let c = connection()
        let s = setup(connections: [c])
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        let old = s.made.backends[0]
        old.end(.network("reset"))
        await eventually("reconnected") { s.made.backends.count == 2 && model.phase == .live }

        // the old backend's reader still had something on its way
        old.host?.event(.clipboardText("alt"))
        old.host?.event(.resized(PixelSize(width: 9, height: 9)))
        s.made.backends[1].host?.event(.clipboardText("neu"))
        await eventually("the new one's text") { !s.made.copied.isEmpty }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(s.made.copied.map { $0.0 }, ["neu"], "nothing of the replaced backend reaches the clipboard")
        XCTAssertEqual(model.desktopSize, PixelSize(width: 64, height: 48))
        let asked = await old.host?.credentials(CredentialRequest(need: [.password]))
        XCTAssertNil(asked)
        XCTAssertNil(model.credentialPrompt, "no sheet for a backend that is gone")
        let trusted = await old.host?.trust(certificate(fingerprint))
        XCTAssertEqual(trusted, .reject)
        XCTAssertNil(model.certificatePrompt)

        // closed: the current backend is silenced too
        model.close()
        s.made.backends[1].host?.event(.clipboardText("danach"))
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(s.made.copied.map { $0.0 }, ["neu"])
    }

    /// 21.12.2026: the RDP, VNC and demo engines hold their host weakly, and nobody else kept it - after `connect` it was gone, and the
    /// desktop's new size (a phone turned back kept the shape of across), the cursor and the PC's clipboard never reached the session.
    func testWhatABackendThatHoldsItsHostWeaklySaysLaterStillArrives() async {
        let c = connection()
        let s = setup(connections: [c])
        s.made.weakHosts = true
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        await eventually("the desktop's size") { model.desktopSize == PixelSize(width: 64, height: 48) }
        let backend = s.made.backends[0]
        XCTAssertNotNil(backend.host, "the model keeps the host of its backend")

        backend.host?.event(.resized(PixelSize(width: 1664, height: 840)))
        backend.host?.event(.clipboardText("vom PC"))
        await eventually("the new size") { model.desktopSize == PixelSize(width: 1664, height: 840) }
        await eventually("the PC's text") { s.made.copied.map { $0.0 } == ["vom PC"] }
        model.close()
    }

    func testAClosedSessionIsFreedWithItsBackend() async {
        let c = connection()
        let s = setup(connections: [c])
        weak var weakModel: SessionModel?
        do {
            let model = SessionModel(target: target(c), context: s.context)
            weakModel = model
            model.viewSizeChanged(CGSize(width: 800, height: 600))
            await eventually("live") { model.phase == .live }
            model.close()
        }
        // the backend (still kept by the test, as an engine keeps its host) must not keep the model: no cycle model → backend → model
        XCTAssertNotNil(s.made.backends[0].host)
        await eventually("freed") { weakModel == nil }
    }

    // MARK: - the manager

    func testOneSessionPerTargetAndAWarningAboveTheSoftCap() {
        let connections = (0..<5).map { index -> RemoteConnection in
            var c = connection()
            c.name = "PC \(index)"
            return c
        }
        let s = setup(connections: connections)
        let manager = SessionManager(context: s.context)
        manager.softCap = SessionManager.softCapPhone
        for c in connections.prefix(4) {
            manager.open(target(c))
        }
        XCTAssertNil(manager.capWarning, "4 are fine on a phone")
        manager.open(target(connections[0]))
        XCTAssertEqual(manager.sessions.count, 4, "opening one again shows it")
        XCTAssertEqual(manager.presented, target(connections[0]).id)
        manager.open(target(connections[4]), present: false)
        XCTAssertEqual(manager.sessions.count, 5)
        XCTAssertNotNil(manager.capWarning, "a warning above the cap – nothing refused")
        XCTAssertEqual(manager.presented, target(connections[0]).id, "present: false leaves the one shown")
        XCTAssertNotNil(manager.model(target(connections[4]).id))

        manager.close(target(connections[0]).id)
        XCTAssertNil(manager.presented)
        XCTAssertNil(manager.model(target(connections[0]).id))
        XCTAssertEqual(manager.sessions.count, 4)
        for session in manager.sessions { manager.close(session.id) }
        XCTAssertEqual(SessionManager.softCapPad, 8)
    }

    // MARK: - the session bar and the clipboard card (docs/MATGATE.md › 7)

    func testTheBarsKeysHoldStickyModifiersForTheNextKey() async {
        let c = connection(.rdp)
        let s = setup(connections: [c])
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        let keys = SessionBarLayout().shownKeys(de: true)
        let ctrl = keys.first { $0.id == "ctrl" }!
        let left = keys.first { $0.id == "left" }!
        XCTAssertEqual(ctrl.label, "Strg")
        model.press(ctrl)
        XCTAssertTrue(model.isDown(ctrl))
        XCTAssertTrue(s.made.backends[0].sent.isEmpty, "a sticky key waits")
        model.press(left)
        XCTAssertFalse(model.isDown(ctrl), "and lets go after the next key")
        let control = KeyBar.modifier("Ctrl")!.code, arrow = KeyBar.namedKey("Left")!.code
        XCTAssertEqual(s.made.backends[0].sent, [control.input(down: true), arrow.input(down: true), arrow.input(down: false), control.input(down: false)])
        // the keyboard's key with a sticky Strg: the key of the layout (Strg+C, not a "c")
        model.press(ctrl)
        model.tap(SessionModel.layoutKey("c")!)
        XCTAssertTrue(model.sticky.isEmpty)
        XCTAssertEqual(s.made.backends[0].sent.count, 8)
        model.close()
    }

    func testTheClipboardCardKeepsTheTextsOfTheSessionAndTypesKeystrokes() async {
        let c = connection(.rdp)
        let s = setup(connections: [c])
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        XCTAssertTrue(model.canUseClipboard)
        XCTAssertNil(model.lastRemoteText)

        model.sendClipboard("hallo", paste: false)
        XCTAssertEqual(s.made.backends[0].sent.last, .text("clip:hallo"))
        model.event(.clipboardText("vom PC"))
        await eventually("from the computer") { model.lastRemoteText == "vom PC" }
        XCTAssertEqual(model.clipboardHistory.map(\.text), ["vom PC", "hallo"])
        XCTAssertEqual(model.clipboardHistory.map(\.toComputer), [false, true])
        model.copyRemoteToDevice()
        XCTAssertEqual(s.made.copied.last?.0, "vom PC")
        model.sendClipboard("hallo", paste: true)
        XCTAssertEqual(model.clipboardHistory.map(\.text), ["hallo", "vom PC"], "the same text once, newest first")

        let before = s.made.backends[0].sent.count
        model.typeText("anna\tgeheim\r\n")
        let enter = KeyBar.namedKey("Enter")!.code, tab = KeyBar.namedKey("Tab")!.code
        XCTAssertEqual(Array(s.made.backends[0].sent[before...]), [.text("anna"), tab.input(down: true), tab.input(down: false), .text("geheim"),
                                                                     enter.input(down: true), enter.input(down: false)])
        XCTAssertEqual(SessionModel.keystrokes("a\nb\rc\r\n"), [.text("a"), .key(enter), .text("b"), .key(enter), .text("c"), .key(enter)])
        for _ in 0..<20 { model.sendClipboard(UUID().uuidString, paste: false) }
        XCTAssertEqual(model.clipboardHistory.count, SessionModel.historyLimit)
        model.close()
    }

    func testADeskComputerTakesTheDeskServersTokenAndItsMode() async {
        let s = setup()
        let account = UUID()
        var context = s.context
        let signedOut = Made()
        context.desk = { _ in (URL(string: "https://desk.example.invalid")!, "mgd_x", true) }
        context.deskSignedOut = { signedOut.signedOut.append($0) }
        let target = SessionTarget(deskAccount: account, deskId: "123456789", name: "Empfang", mode: "view")
        XCTAssertEqual(target.id, "desk:" + account.uuidString.lowercased() + ":123456789")
        let model = SessionModel(target: target, context: context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        let request = s.made.backends[0].request
        XCTAssertEqual(request.kind, .desk)
        XCTAssertEqual(request.deskId, "123456789")
        XCTAssertEqual(request.token, "mgd_x")
        XCTAssertEqual(request.deskMode, "view")
        XCTAssertTrue(request.deskModeAware)

        model.event(.status("desk.mode", message: "view:start"))
        await eventually("the mode") { model.deskMode == "view" }
        model.event(.status("desk.mode", message: "control:granted"))
        await eventually("granted") { model.deskMode == "control" && model.deskModeReason == "granted" }
        XCTAssertNotNil(SessionScreen.deskModeText(model.deskModeReason))
        XCTAssertEqual(SessionScreen.deskText("desk.denied.declined"), String(localized: "The access was declined at the other computer."))
        s.made.backends[0].end(.signedOut)
        await eventually("ended") { model.phase == .ended }
        XCTAssertEqual(signedOut.signedOut, [account])
    }

    // MARK: - sound, files and pictures

    /// "Ton": kept on this device; RDP asks for it when it connects – switched on it connects again, switched off it stays as it is.
    func testSoundNeedsANewRdpConnectionOnlyToComeOn() async throws {
        let c = connection(.rdp)
        let s = setup(connections: [c])
        let speaker = FakeSpeaker()
        var context = s.context
        context.makeSound = { speaker }
        let model = SessionModel(target: target(c), context: context)
        model.start()
        await eventually("live") { model.phase == .live }
        XCTAssertFalse(model.soundOn)
        XCTAssertFalse(s.made.backends[0].request.sound)
        s.made.backends[0].host?.event(.audio(pcm: [1, 0, 1, 0], rate: 48000, channels: 2))
        // what a connection says reaches the model through the main queue
        try await Task.sleep(nanoseconds: 50_000_000)

        model.setSound(true)
        await eventually("connected again") { s.made.backends.count == 2 && model.phase == .live }
        XCTAssertTrue(s.made.backends[1].request.sound)
        XCTAssertTrue(s.defaults.bool(forKey: Preferences.sound))
        XCTAssertEqual(speaker.heard, 0, "nothing of the connection that was not asked for sound")
        s.made.backends[1].host?.event(.audio(pcm: [1, 0, 1, 0], rate: 48000, channels: 2))
        await eventually("heard") { speaker.heard == 4 }

        model.setSound(false)
        XCTAssertEqual(speaker.stopped, 1)
        XCTAssertEqual(s.made.backends.count, 2)
        XCTAssertEqual(s.made.backends[1].sound, [true, false])
        model.close()
    }

    /// A session on Matgate switches it while it runs, and a new session begins as the last one was left.
    func testSoundOfASessionOnMatgateIsSwitchedAtOnce() async throws {
        let (account, item) = (UUID(), UUID())
        let s = setup(matgate: (URL(string: "https://gate.test")!, "mgd_x"))
        s.defaults.set(true, forKey: Preferences.sound)
        let model = SessionModel(target: matgateTarget(account: account, item: item), context: s.context)
        model.start()
        await eventually("live") { model.phase == .live }
        XCTAssertTrue(model.soundOn)
        model.setSound(false)
        model.setSound(true)
        XCTAssertEqual(s.made.backends.count, 1)
        XCTAssertEqual(s.made.backends[0].sound, [true, false, true])
        model.close()
    }

    /// Files go only where the session takes them, never while watching.
    func testFilesGoWhereTheSessionTakesThem() async throws {
        let c = connection(.rdp)
        let s = setup(connections: [c])
        let model = SessionModel(target: target(c), context: s.context)
        model.start()
        await eventually("live") { model.phase == .live }
        let file = ClipboardFile(name: "a.txt", data: Data("x".utf8))
        XCTAssertFalse(model.canSendFiles)
        model.sendClipboard(files: [file], paste: true)
        XCTAssertEqual(s.made.backends[0].sent, [])
        s.made.backends[0].host?.event(.capabilities([.clipboardText, .clipboardFiles]))
        await eventually("takes files") { model.canSendFiles }
        XCTAssertFalse(model.canSendPictures)
        model.sendClipboard(files: [file], paste: true)
        XCTAssertEqual(s.made.backends[0].sent, [.text("files:a.txt")])
        s.made.backends[0].host?.event(.capabilities([.clipboardText, .clipboardFiles, .watchOnly]))
        await eventually("watches only") { !model.canSendFiles }
        model.close()
    }

    /// The bar's paste button and ⌘V (27.12.2026: a picture copied in WhatsApp did nothing): the text, else the picture; an address beside a picture is only
    /// where it came from; where no picture goes it goes as a file, and else the button does not take it.
    func testOnePasteTakesAPictureToo() async throws {
        let c = connection(.rdp)
        let s = setup(connections: [c])
        let model = SessionModel(target: target(c), context: s.context)
        model.start()
        await eventually("live") { model.phase == .live }
        let there = s.made.backends[0]
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let jpeg = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 64, height: 40), format: format).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 40))
        }.jpegData(compressionQuality: 0.9))
        // as another app copies it: only the bytes of a JPEG, no text
        func copied(_ type: UTType = .jpeg, _ data: Data? = nil) -> NSItemProvider {
            let provider = NSItemProvider()
            provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { done in done(data ?? jpeg, nil); return nil }
            return provider
        }
        func text(_ text: String) -> NSItemProvider { NSItemProvider(object: text as NSString) }

        let button = BarPasteView(surface: .systemBackground)
        XCTAssertFalse(model.canPastePictures)
        XCTAssertFalse(button.canPaste([copied()]), "grey where no picture goes")
        XCTAssertTrue(button.canPaste([text("x")]))
        _ = await model.paste([copied()])
        XCTAssertEqual(there.sent, [])

        there.host?.event(.capabilities([.clipboardText, .clipboardFiles, .clipboardPictures]))
        await eventually("takes pictures") { model.canPastePictures }
        button.pictures = true
        XCTAssertTrue(button.canPaste([copied()]))
        XCTAssertTrue(button.canPaste([copied(.png)]))
        XCTAssertTrue(button.canPaste([text("x")]))
        let word = await model.paste([copied()])
        XCTAssertNotNil(word, "said: the picture is on its way")
        _ = await model.paste([copied(), text("Unterschrift")])
        _ = await model.paste([copied(), text("https://example.com/a.jpg")])
        _ = await model.paste([text("https://example.com/")])
        XCTAssertEqual(there.sent, [.text("picture:64x40+paste"), .text("clip:Unterschrift"), .text("picture:64x40+paste"), .text("clip:https://example.com/")])
        let broken = await model.paste([copied(.jpeg, Data("no picture".utf8))])
        XCTAssertNotNil(broken, "said, not silent")
        XCTAssertEqual(there.sent.count, 4)

        there.host?.event(.capabilities([.clipboardText, .clipboardFiles]))
        await eventually("files only") { !model.canSendPictures }
        _ = await model.paste([copied()])
        guard case .text(let file)? = there.sent.last else { return XCTFail("nothing went") }
        XCTAssertTrue(file.hasPrefix("files:Bild-") && file.hasSuffix(".png"), file)
        model.close()
    }

    /// What was copied on the computer: a picture goes onto this device's clipboard at once, files are fetched when asked for – while they lie there.
    func testPicturesAndFilesComeFromTheComputer() async throws {
        let c = connection(.rdp)
        let s = setup(connections: [c])
        final class Pictures { var copied: [Data] = [] }
        let pictures = Pictures()
        var context = s.context
        context.copyPictureToDevice = { png, _ in pictures.copied.append(png) }
        let model = SessionModel(target: target(c), context: context)
        model.start()
        await eventually("live") { model.phase == .live }
        XCTAssertNil(model.newestFromComputer)
        let there = s.made.backends[0]
        there.host?.event(.clipboardText("Rechnung"))
        await eventually("the text") { model.newestFromComputer == .text("Rechnung") }

        there.host?.event(.clipboardPicture(Self.bitmap(alpha: 0)))
        await eventually("the picture") { model.remotePicture != nil }
        let picture = try XCTUnwrap(model.remotePicture)
        XCTAssertEqual(model.newestFromComputer, .picture(picture))
        XCTAssertEqual(pictures.copied, [picture.png])
        XCTAssertEqual(UIImage(data: picture.png)?.size, CGSize(width: 2, height: 1))
        there.host?.event(.clipboardPicture([1, 2, 3]))

        let photo = RemoteClipFile(token: "1", index: 0, name: "Fotos/IMG 1.png", size: 4)
        there.lying = [photo.name: Data("Foto".utf8)]
        there.host?.event(.clipboardFiles([photo]))
        await eventually("a file") { model.newestFromComputer == .file(photo) }
        let url = try await model.fetch(photo)
        XCTAssertEqual(url.lastPathComponent, "IMG 1.png")
        XCTAssertEqual(try Data(contentsOf: url), Data("Foto".utf8))
        there.lying = [:]
        do {
            _ = try await model.fetch(photo)
            XCTFail("no longer there")
        } catch {
            XCTAssertEqual(error as? ScreenError, .fileGone)
        }
        there.host?.event(.clipboardFiles([photo, RemoteClipFile(token: "1", index: 1, name: "b", size: 1)]))
        await eventually("several: from the list") { model.newestFromComputer == nil && model.remoteFiles.count == 2 }
        model.sendClipboard("von hier", paste: false)
        XCTAssertEqual(model.remoteFiles, [], "this device's text lies there now")
        XCTAssertEqual(model.newestFromComputer, .picture(picture))
        XCTAssertEqual(pictures.copied.count, 1)
        model.close()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    /// A bitmap as Windows' clipboard has it: a red and a blue point, 32 bits, the fourth byte unused (0) or 255.
    private static func bitmap(alpha: UInt8) -> [UInt8] {
        func four(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
        let head = four(40) + four(2) + four(1) + [1, 0, 32, 0] + four(0) + four(8) + four(0) + four(0) + four(0) + four(0)
        return [0x42, 0x4D] + four(14 + 40 + 8) + four(0) + four(54) + head + [0, 0, 255, alpha, 255, 0, 0, alpha]
    }

    /// Windows leaves the fourth byte of a pixel empty: the picture is opaque all the same.
    func testABitmapOfWindowsIsOpaque() throws {
        for alpha in [UInt8(0), 255] {
            let picture = try XCTUnwrap(ClipboardSource.picture(from: Data(Self.bitmap(alpha: alpha))))
            let pixels = try XCTUnwrap(ClipboardSource.picture(try XCTUnwrap(UIImage(data: picture.png))))
            XCTAssertEqual(pixels.rgba, [255, 0, 0, 255, 0, 0, 255, 255], "alpha \(alpha)")
        }
        XCTAssertNil(ClipboardSource.picture(from: Data([1, 2, 3])))
    }

    /// A copied picture: upright, on white, never larger than the longest side allowed.
    func testACopiedPictureBecomesPixels() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        // the upper half red, the lower half empty
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 20), format: format).image { context in
            UIColor(red: 1, green: 0, blue: 0, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 10))
        }
        let picture = try XCTUnwrap(ClipboardSource.picture(image))
        XCTAssertEqual([picture.width, picture.height], [40, 20])
        XCTAssertEqual(Array(picture.rgba[0..<3]), [255, 0, 0])
        XCTAssertEqual(Array(picture.rgba[(40 * 19 * 4)..<(40 * 19 * 4 + 3)]), [255, 255, 255])
        XCTAssertEqual(UIImage(data: picture.png)?.size, CGSize(width: 40, height: 20))
        let small = try XCTUnwrap(ClipboardSource.picture(image, longest: 10))
        XCTAssertEqual([small.width, small.height], [10, 5])
    }

    func testAPickedFileIsReadFromACopy() throws {
        let folder = folder()
        let original = folder.appendingPathComponent("Bericht.txt")
        try Data("Hallo".utf8).write(to: original)
        let file = try ClipboardSource.file(at: original)
        try FileManager.default.removeItem(at: original)
        XCTAssertEqual(file.name, "Bericht.txt")
        XCTAssertEqual(file.data, Data("Hallo".utf8))
        XCTAssertThrowsError(try ClipboardSource.file(at: original))
        let date = Date(timeIntervalSince1970: 0)
        XCTAssertTrue(ClipboardSource.file(text: "x", now: date).name.hasPrefix("Text-19"))
    }

    func testSamplesBecomeRowsOfNumbers() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        // two frames, left and right in turn, and half a sample too much
        let buffer = try XCTUnwrap(SoundPlayer.buffer([0, 0x40, 0, 0xC0, 0xFF, 0x7F, 0, 0x80, 1], format: format))
        XCTAssertEqual(buffer.frameLength, 2)
        XCTAssertEqual(buffer.floatChannelData![0][0], 0.5)
        XCTAssertEqual(buffer.floatChannelData![1][0], -0.5)
        XCTAssertEqual(buffer.floatChannelData![0][1], 1, accuracy: 0.0001)
        XCTAssertEqual(buffer.floatChannelData![1][1], -1)
        XCTAssertNil(SoundPlayer.buffer([1, 2, 3], format: format))
    }

}
