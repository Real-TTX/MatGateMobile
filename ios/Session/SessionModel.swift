import Foundation
import MatRemoteCore
import MatgateScreen
import Observation

/// One session (docs/MATGATE.md › 6–8): makes its backend from the target, is its `ScreenHost` (the credentials sheet, trust on first use with the
/// known hosts, the events), runs it and reconnects by itself (`ReconnectPolicy`) when the network broke or changed; the app's going to the background
/// pauses it and, once iOS's time is up, suspends it until the app is back. The views only attach to it (a tab, a window of its own): the model is the
/// manager's and outlives them.
@MainActor
@Observable
final class SessionModel: Identifiable, ScreenHost {
    enum Phase: Equatable {
        /// Opened, waiting for the view to say its size.
        case waiting
        case connecting
        /// Asking for a user name or password.
        case authenticating
        /// Asking whether to trust a certificate.
        case certificate
        case live
        /// The connection broke: the next attempt (`attempt`, from 1) in `seconds` (0: now).
        case reconnecting(attempt: Int, seconds: Int)
        /// The app was in the background too long: connected again when it is back.
        case suspended
        /// Over (`SessionModel.endReason` says why); "Neu verbinden" starts it again.
        case ended
    }

    struct CredentialPrompt: Identifiable, Equatable {
        let id = UUID()
        let request: CredentialRequest
        /// "Passwort speichern": only for an own connection, never for a session on Matgate.
        let canRemember: Bool
        /// The password of a desk session (the one QuickDesk shows at the other computer).
        var isDesk = false
        /// What is typed goes over the line for everybody to read (a website over http).
        var isUnencrypted = false
        /// A database may have accounts without a password.
        var allowsEmptyPassword = false
        /// A website of this device asks.
        var website: Website?

        struct Website: Equatable {
            /// Who asks.
            let name: String
            /// The website that was opened, when another one asks.
            let opened: String?
        }
    }

    struct CertificatePrompt: Identifiable, Equatable {
        enum Kind: Equatable {
            case unknown
            /// Another certificate than the one trusted before: a blocking warning.
            case changed(previous: String)
        }

        let id = UUID()
        let certificate: CertificateInfo
        let kind: Kind
    }

    enum CertificateAnswer {
        /// "Vertrauen": kept in the known hosts.
        case trust
        /// "Nur diesmal": this session only.
        case once
        case cancel
    }

    let target: SessionTarget
    let opened = Date()
    var id: String { target.id }

    private(set) var phase = Phase.waiting
    private(set) var endReason: EndReason?
    /// The backend of the current connection (a new one after each reconnect); its framebuffer is what the view shows.
    private(set) var backend: ScreenBackend?
    /// + 1 with every new backend.
    private(set) var backendGeneration = 0
    private(set) var desktopSize = PixelSize.zero
    private(set) var capabilities: BackendCapabilities = []
    private(set) var cursor: CursorImage?
    private(set) var cursorHidden = false
    private(set) var stats = SessionStats()
    /// When the backend last sent its stats (only a session on Matgate does).
    @ObservationIgnored private(set) var statsAt: Date?
    /// The numbers of the last minute (the status line, the numbers in the picture).
    let meter = SessionMeter()
    /// A line of the backend worth showing ("clipfailed", Matgate's status …).
    private(set) var note: String?
    /// The monitors of a computer with an agent.
    private(set) var monitors = ScreenMonitors()
    /// What the agent says of its screen: the state, and nil when all is well.
    private(set) var agentState: String?
    /// A desk session (docs/MATGATE.md › 18): where the handshake is (`DeskPhase`'s raw value), the mode that counts ("view" / "control"), the reason
    /// of its last change and whether a request for control waits for the person at the other computer.
    private(set) var deskPhase: String?
    private(set) var deskMode: String?
    private(set) var deskModeReason: String?
    private(set) var controlRequested = false
    /// The clipboard of this session (docs/MATGATE.md › 7): what went to the computer and came from it, newest first, in memory only – it ends
    /// with the session.
    private(set) var clipboardHistory: [ClipboardItem] = []
    /// What was copied on the computer besides text: its last picture, and files – those only while nothing else was copied since, there or here.
    private(set) var remotePicture: RemotePicture?
    private(set) var remoteFiles: [RemoteClipFile] = []
    @ObservationIgnored private var remoteCopies = 0
    /// Where fetched files lie until the session closes.
    @ObservationIgnored private var fetchedFolders: [URL] = []
    private(set) var credentialPrompt: CredentialPrompt?
    private(set) var certificatePrompt: CertificatePrompt?

    /// The quality and resolution of this session (from the connection; changed in the toolbar).
    private(set) var quality: Quality
    private(set) var resolution: String
    /// The computer's sound comes out of this device (`Preferences.sound`: kept for the next session).
    private(set) var soundOn: Bool
    /// The scale of "fit to window" (`resolution` "auto"), as Matgate's page (`matgate.screen.scale.<id>`, 25–300 %): 100 = one pixel of the
    /// computer per point of this screen, 50 = a desktop twice as large shown smaller, 150 = a smaller one shown larger. Kept per connection on this
    /// device; the default 50 % on a phone, 100 % on a tablet (as Matgate's page).
    private(set) var scale: Int
    var pointerMode: PointerMode {
        didSet {
            if pointerMode != oldValue { context.savePointerMode(target, pointerMode) }
        }
    }

    // what the views of this session share
    /// The on-screen keyboard is wanted.
    var keyboardShown = false
    /// Where the keyboard begins in the session's window (points from its top) while it covers a part of it; nil: no keyboard there. Said by the
    /// input view from the keyboard's notifications: the session's views ignore SwiftUI's keyboard area and the bar lifts itself by this
    /// (`KeyboardLift`) - after the keyboard went, SwiftUI kept its height (the bar stayed half way up, the picture short by the keyboard;
    /// 21.12.2026).
    var keyboardTop: CGFloat?
    /// The home indicator's height at the lower edge of the session's window, with and without a keyboard (SwiftUI's own safe area loses it while one is up).
    var homeIndicator: CGFloat = 0
    /// The session bar is unfolded (folded it is always there).
    var controlsShown = true
    /// Modifiers pressed sticky on the bar's keys (Strg, Alt): down with the next key – of the bar or the keyboard –, then let go.
    private(set) var sticky: [KeyCode] = []
    /// The picture is zoomed in: "Ganzes Bild" has something to do (said by the input view).
    var zoomed = false
    /// + 1: the view resets its zoom.
    private(set) var zoomResetToken = 0
    /// + 1: the picture takes the keyboard back (a sheet or a text field of the session bar had it).
    private(set) var refocusToken = 0
    /// Which view shows the session (a tab or a window – one at a time: the framebuffer has one reader).
    private(set) var owner: UUID?
    /// The app is in the background: the view does not draw.
    private(set) var renderingPaused = false

    /// The server moved the pointer (the view's touchpad and cursor follow).
    @ObservationIgnored var onPointerMoved: ((Int, Int) -> Void)?

    @ObservationIgnored private let context: SessionContext
    @ObservationIgnored private var runner: Task<Void, Never>?
    @ObservationIgnored private var resizeTask: Task<Void, Never>?
    @ObservationIgnored private var startFallback: Task<Void, Never>?
    @ObservationIgnored private var credentialWaiter: CheckedContinuation<Credentials?, Never>?
    @ObservationIgnored private var pendingCertificate: CheckedContinuation<CertificateAnswer, Never>?
    /// What the person typed into the sheet this session: a reconnect uses it again (never written anywhere for a session on Matgate).
    @ObservationIgnored private var given: Credentials?
    /// Certificates trusted "Nur diesmal": a reconnect of this session does not ask again.
    @ObservationIgnored private var trustedOnce: Set<String> = []
    @ObservationIgnored private var viewSize: CGSize?
    @ObservationIgnored private var closing = false
    @ObservationIgnored private var suspending = false
    @ObservationIgnored private var restartRequested = false
    @ObservationIgnored private var askedSize: PixelSize?
    /// The host of the current backend. The RDP, VNC and demo engines hold their host weakly (only `MatgateScreenBackend` strongly): kept by
    /// nobody, it went with the end of `connect`, and everything such a backend said later was lost – the desktop's new size (a turned phone
    /// kept the old shape), the cursor, the PC's clipboard (21.12.2026).
    @ObservationIgnored private var backendHost: SessionHost?
    /// The loudspeaker, made with the first sound.
    @ObservationIgnored private var speaker: SoundOutput?

    init(target: SessionTarget, context: SessionContext) {
        self.target = target
        self.context = context
        var quality = Quality.auto
        var resolution = "auto"
        var mode: PointerMode?
        if target.kind == .local, let id = target.connectionID, let connection = context.connection(id) {
            quality = Quality(connection.quality)
            resolution = connection.resolution.isEmpty ? "auto" : connection.resolution
            mode = connection.pointerMode.flatMap(PointerMode.init(rawValue:))
        } else if target.kind == .matgate || target.kind == .desk {
            mode = context.defaults.string(forKey: "pointerMode." + target.id).flatMap(PointerMode.init(rawValue:))
            if target.kind == .matgate, let saved = context.defaults.string(forKey: Self.qualityKey(target)).flatMap(Quality.init(rawValue:)) { quality = saved }
            // A session on Matgate comes as H.264, which finds its own pace on mobile data, as in the browser; tiles (a desk session) are many times that.
            if target.kind == .desk, context.networkIsExpensive() { quality = .low }
        }
        if mode == nil {
            switch context.defaults.string(forKey: Preferences.pointerMode) {
            case "touchpad": mode = .touchpad
            case "direct": mode = .direct
            default: break
            }
        }
        // The computer of an agent keeps its size unless the person chose otherwise for it on this device, as in the browser.
        if target.agent != nil { resolution = context.defaults.string(forKey: Self.resolutionKey(target)) == "auto" ? "auto" : "native" }
        let screen = context.screenSize()
        self.quality = quality
        self.resolution = resolution
        self.soundOn = context.defaults.bool(forKey: Preferences.sound)
        let saved = context.defaults.integer(forKey: Self.scaleKey(target))
        self.scale = saved > 0 ? Self.clampScale(saved) : Self.defaultScale(screenWidth: screen.width, screenHeight: screen.height)
        self.pointerMode = mode ?? PointerMode.defaultMode(screenWidth: screen.width, screenHeight: screen.height)
    }

    // MARK: - what the views read

    var name: String { target.name }

    /// No input goes through: a connection of a Matgate the person may only watch.
    var isWatchOnly: Bool { target.watchOnly || capabilities.contains(.watchOnly) }

    var isLive: Bool { phase == .live }

    /// ⌘ of a hardware keyboard is Ctrl (else Win): the connection's choice, else the setting.
    var commandIsControl: Bool {
        if target.kind == .local, let id = target.connectionID, let key = context.connection(id)?.cmdKey {
            return key != "win"
        }
        return context.defaults.string(forKey: Preferences.cmdKey) != "win"
    }

    /// The view says which one shows the session (the last one to claim it); the other shows "in another window".
    func claim(_ view: UUID) {
        owner = view
    }

    func release(_ view: UUID) {
        if owner == view { owner = nil }
    }

    func refocusKeyboard() {
        refocusToken &+= 1
    }

    func resetZoom() {
        zoomResetToken += 1
    }

    /// One second of the meter (the view that shows the session calls it): the stats only while the backend still sends them; without them
    /// (a direct RDP or VNC connection) what the connection counted – the data rate from its bytes, the system's round trip.
    func measure(now: Date = Date()) async {
        let fresh = statsAt.map { now.timeIntervalSince($0) < 5 } ?? false
        var direct: SessionMeter.Direct?
        if !fresh, let backend {
            let generation = backendGeneration
            if let traffic = await backend.traffic() {
                direct = directNumbers(traffic, generation: generation, now: Date())
            } else {
                lastTraffic = nil
            }
        }
        meter.sample(stats: fresh ? stats : nil, direct: direct, now: now.timeIntervalSinceReferenceDate)
    }

    /// The bytes of the connection at the last second: a data rate needs two looks at the same connection (a reconnect, the TLS 1.2 retry or
    /// VeNCrypt's second connection start at zero again).
    @ObservationIgnored private var lastTraffic: (bytes: UInt64, at: Date, generation: Int)?

    func directNumbers(_ traffic: Traffic, generation: Int, now: Date) -> SessionMeter.Direct {
        let bytes = traffic.received + traffic.sent
        var kbps: Double?
        if let last = lastTraffic, last.generation == generation, bytes >= last.bytes, now > last.at {
            kbps = Double(bytes - last.bytes) * 8 / 1000 / now.timeIntervalSince(last.at)
        }
        lastTraffic = (bytes, now, generation)
        return SessionMeter.Direct(kbps: kbps, rttMs: traffic.rttMs)
    }

    // MARK: - starting

    /// The view's size in points (the first one starts the session; later ones resize an "auto" desktop, 400 ms after the last change).
    func viewSizeChanged(_ size: CGSize) {
        guard size.width >= 1, size.height >= 1 else { return }
        let first = viewSize == nil
        viewSize = size
        if first && phase == .waiting {
            start()
            return
        }

        guard resolution == "auto" else { return }
        resizeTask?.cancel()
        resizeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled, let self else { return }
            self.applyAutoSize()
        }
    }

    /// No view said its size within a moment (a session opened for a window that did not come): start with the screen's.
    func startSoon() {
        startFallback?.cancel()
        startFallback = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self, self.phase == .waiting else { return }
            self.start()
        }
    }

    /// The steps of the menu (any 25–300 % a connection kept is offered too).
    nonisolated static let scales = [50, 75, 100, 125, 150, 200]

    nonisolated static func scaleKey(_ target: SessionTarget) -> String { "screen.scale." + target.id }

    nonisolated static func clampScale(_ value: Int) -> Int { min(300, max(25, value)) }

    /// Matgate's page: 50 % on a phone, 100 % on a tablet (the shorter side of the screen 640 points or more).
    nonisolated static func defaultScale(screenWidth: Double, screenHeight: Double) -> Int {
        min(screenWidth, screenHeight) < 640 ? 50 : 100
    }

    /// The view at a scale: 50 % = twice the points as desktop pixels.
    nonisolated static func scaled(_ size: CGSize, by scale: Int) -> CGSize {
        let factor = 100 / CGFloat(clampScale(scale))
        return CGSize(width: size.width * factor, height: size.height * factor)
    }

    /// The view in desktop pixels as the engines want it: points, even, 320×200 … 4096×2304 (Matgate's `ScreenSession.WantedSize` since 0.21.1:
    /// a phone upright at 100 % gets its own shape, not a desktop wider than the phone).
    nonisolated static func fitSize(_ size: CGSize) -> PixelSize {
        func even(_ value: CGFloat, _ low: Int, _ high: Int) -> Int {
            let whole = value.isFinite ? Int(value.rounded(.down)) : low
            return min(high, max(low, whole - whole % 2))
        }
        return PixelSize(width: even(size.width, 320, 4096), height: even(size.height, 200, 2304))
    }

    /// "1920x1080" → its size; nil for "auto", "native" or anything else.
    nonisolated static func parseResolution(_ text: String) -> PixelSize? {
        let parts = text.lowercased().split(separator: "x")
        guard parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]), width > 0, height > 0 else { return nil }
        return PixelSize(width: min(4096, width), height: min(2304, height))
    }

    private var fit: PixelSize {
        Self.fitSize(Self.scaled(viewSize ?? context.screenSize(), by: scale))
    }

    func start() {
        guard runner == nil else { return }
        startFallback?.cancel()
        closing = false
        suspending = false
        runner = Task { [weak self] in
            await self?.run(resume: false)
        }
    }

    /// "Neu verbinden": a session that ended (or was suspended) starts again.
    func reconnect() {
        guard phase == .ended || phase == .suspended else { return }
        runner?.cancel()
        runner = nil
        endReason = nil
        let resume = phase == .suspended
        closing = false
        suspending = false
        runner = Task { [weak self] in
            await self?.run(resume: resume)
        }
    }

    /// "Trennen": the session ends for good (the manager forgets it).
    func close() {
        closing = true
        startFallback?.cancel()
        resizeTask?.cancel()
        runner?.cancel()
        runner = nil
        answerCredentials(nil)
        answerCertificate(.cancel)
        backend?.close()
        speaker?.stop()
        for folder in fetchedFolders { try? FileManager.default.removeItem(at: folder) }
        fetchedFolders = []
        if phase != .ended {
            endReason = .userClosed
            phase = .ended
        }
    }

    // MARK: - running

    private func run(resume: Bool) async {
        do {
            try await connect(resume: resume)
        } catch {
            if closing || suspending || Task.isCancelled { return }
            end(Self.reason(of: error))
            return
        }
        await runLive()
    }

    private func runLive() async {
        while let backend, !closing {
            var reason = await backend.run()
            if closing || Task.isCancelled { return }
            if suspending {
                phase = .suspended
                return
            }
            if restartRequested {
                restartRequested = false
                reason = .network(String(localized: "The network changed."))
            }
            guard ReconnectPolicy.mayRetry(reason) else {
                end(reason)
                return
            }

            // the last picture stays, frozen, under "Verbinde neu…"
            var policy = ReconnectPolicy()
            var decision = policy.sessionEnded(reason, at: context.clock.now)
            var reconnected = false
            while case .retry(let delay, let attempt) = decision {
                phase = .reconnecting(attempt: attempt, seconds: Int(delay.rounded(.up)))
                do {
                    try await context.clock.sleep(delay)
                } catch {
                    return
                }
                if closing || suspending || Task.isCancelled { return }
                phase = .reconnecting(attempt: attempt, seconds: 0)
                do {
                    try await connect(resume: true)
                    policy.connected()
                    reconnected = true
                    break
                } catch {
                    if closing || suspending || Task.isCancelled { return }
                    let failure = Self.reason(of: error)
                    if let screen = error as? ScreenError, screen.kind == .cancelled {
                        end(.userClosed)
                        return
                    }
                    decision = policy.attemptFailed(failure, at: context.clock.now)
                    if case .giveUp(.notRetryable(let why)) = decision {
                        end(why)
                        return
                    }
                }
            }
            if !reconnected {
                end(reason)
                return
            }
        }
    }

    /// One connection: a new backend, connected and signed in (asking through the sheets). `resume`: after a break or the background – the
    /// whole picture is asked for again (Matgate: a new socket and `screen.key`).
    private func connect(resume: Bool) async throws {
        phase = .connecting
        endReason = nil
        let request = try await makeRequest()
        // a runner cancelled meanwhile (suspended, then back: `reconnect` started a new one) must not make a second backend
        if closing || suspending || Task.isCancelled { throw CancellationError() }
        let backend = context.makeBackend(request)
        remoteFiles = []
        self.backend?.close()
        self.backend = backend
        backendGeneration += 1
        askedSize = nil
        do {
            // the backend gets a host of its own: it holds the model weakly (the model keeps the host and its backend – no cycle) and
            // drops what this backend still asks or says once a newer one replaced it or the session closed
            let host = SessionHost(model: self, generation: backendGeneration)
            backendHost = host
            try await backend.connect(host: host)
        } catch {
            backend.close()
            throw error
        }
        if closing || suspending || Task.isCancelled {
            backend.close()
            throw CancellationError()
        }
        capabilities = backend.capabilities
        phase = .live
        if soundOn { backend.setSound(true) }
        if resume {
            backend.requestFullUpdate()
        }
        applyAutoSize()
    }

    private func makeRequest() async throws -> BackendRequest {
        let size = fit
        if context.isDemo(target) {
            var request = BackendRequest(kind: .demo, size: size)
            request.agent = target.agent.map { _ in AgentOptions() }
            if request.agent != nil { request.resolution = resolution }
            return request
        }

        switch target.kind {
        case .local:
            guard let id = target.connectionID, let connection = context.connection(id) else {
                throw ScreenError(.other, String(localized: "The connection no longer exists."))
            }
            var request = BackendRequest(kind: connection.protocolKind == .vnc ? .vnc : .rdp, size: size)
            request.host = connection.host
            request.port = connection.effectivePort
            request.userName = given?.userName ?? connection.userName
            request.password = given?.password ?? context.vault.password(for: id) ?? ""
            request.domain = given?.domain ?? connection.domain
            request.keyboardLayout = connection.keyboardLayout
            request.quality = quality
            request.resolution = resolution
            request.ignoreCertificate = connection.ignoreCertificate
            request.sound = soundOn
            return request
        case .matgate:
            guard let account = target.matgateAccountID, let connection = target.matgateConnectionID else {
                throw ScreenError(.other, String(localized: "The connection no longer exists."))
            }
            guard let signIn = await context.matgate(account) else {
                throw ScreenError(.signedOut, String(localized: "The MatGate signed this device out."))
            }
            var request = BackendRequest(kind: .matgate, size: size)
            request.agent = target.agent.map { AgentOptions(secureAttention: $0.platform == "windows") }
            request.server = signIn.server
            request.connection = connection.uuidString.lowercased()
            request.token = signIn.token
            request.quality = quality
            request.resolution = target.agent != nil || resolution == "auto" || Self.parseResolution(resolution) != nil ? resolution : "auto"
            return request
        case .desk:
            guard let account = target.deskAccountID, let deskId = target.deskId else {
                throw ScreenError(.other, String(localized: "The connection no longer exists."))
            }
            guard let signIn = await context.desk(account) else {
                throw ScreenError(.signedOut, String(localized: "The desk server signed this device out."))
            }
            var request = BackendRequest(kind: .desk, size: size)
            request.server = signIn.server
            request.token = signIn.token
            request.deskId = deskId
            request.deskMode = target.deskMode ?? DeskModes.control
            request.deskModeAware = signIn.modeAware
            if deskMode == nil { deskMode = signIn.modeAware ? request.deskMode : DeskModes.control }
            return request
        }
    }

    private func end(_ reason: EndReason) {
        speaker?.stop()
        endReason = reason
        phase = .ended
        runner = nil
        if reason == .signedOut, let account = target.matgateAccountID {
            context.signedOut(account)
        }
        if reason == .signedOut, let account = target.deskAccountID {
            context.deskSignedOut(account)
        }
    }

    nonisolated static func reason(of error: Error) -> EndReason {
        if let screen = error as? ScreenError {
            if screen.kind == .cancelled { return .userClosed }
            return ReconnectPolicy.endReason(of: screen)
        }
        if error is CancellationError { return .userClosed }
        return .error(String(describing: error))
    }

    /// The desktop follows the view ("auto"), where the engine can.
    private func applyAutoSize() {
        guard phase == .live, resolution == "auto", let backend, backend.capabilities.contains(.canResize) else { return }
        let wanted = fit
        // what was asked for last counts: turned and turned back before the desktop followed, it would stay turned
        guard wanted != askedSize ?? desktopSize else { return }
        askedSize = wanted
        backend.resize(to: wanted)
    }

    // MARK: - the toolbar

    /// Only Matgate can make the picture smaller before it is sent.
    var qualities: [Quality] {
        // an agent knows three
        if target.agent != nil { return [.auto, .medium, .low] }
        return target.kind == .matgate ? Quality.allCases : Quality.allCases.filter { $0 != .ultra }
    }

    /// Whoever only watches a computer with an agent does not change its size; all its monitors at once keep theirs.
    var choosesResolution: Bool { target.agent == nil || (!isWatchOnly && monitors.shown != ScreenMonitors.all) }

    /// What the panel offers: a computer with an agent keeps its size ("native", the picture is fitted) or takes that of the view.
    var resolutions: [String] {
        if target.agent != nil { return ["native", "auto"] }
        let all = ConnectionForm.resolutions
        return all.contains(resolution) ? all : all + [resolution]
    }

    static func resolutionKey(_ target: SessionTarget) -> String { "resolution." + target.id }

    func showMonitor(_ index: Int) {
        guard index != monitors.shown else { return }
        monitors.shown = index
        backend?.showMonitor(index)
    }

    /// The choice for a connection of a Matgate is kept on this device, as in the browser (the library the apps share has no name for `ultra`).
    static func qualityKey(_ target: SessionTarget) -> String { "quality." + target.id }

    func setQuality(_ value: Quality) {
        guard value != quality else { return }
        quality = value
        if target.kind == .matgate { context.defaults.set(value.rawValue, forKey: Self.qualityKey(target)) }
        guard let backend, phase == .live else { return }
        if backend.capabilities.contains(.liveQuality) {
            backend.setQuality(value)
        } else {
            restart()
        }
    }

    /// "Ton": at once where the connection carries it, else with a new connection (RDP asks for the sound when it connects).
    func setSound(_ on: Bool) {
        guard on != soundOn else { return }
        soundOn = on
        context.defaults.set(on, forKey: Preferences.sound)
        if !on { speaker?.stop() }
        guard let backend, phase == .live else { return }
        if !backend.setSound(on) { restart() }
    }

    /// Another scale of "fit to window": the desktop gets the size of the view at that scale (a new connection where the engine cannot resize).
    func setScale(_ value: Int) {
        let value = Self.clampScale(value)
        guard value != scale else { return }
        scale = value
        context.defaults.set(value, forKey: Self.scaleKey(target))
        resetZoom()
        guard resolution == "auto", let backend, phase == .live else { return }
        if backend.capabilities.contains(.canResize) {
            askedSize = nil
            applyAutoSize()
        } else {
            restart()
        }
    }

    func setResolution(_ value: String) {
        guard value != resolution else { return }
        resolution = value
        if target.agent != nil { context.defaults.set(value, forKey: Self.resolutionKey(target)) }
        guard let backend, phase == .live else { return }
        if value == "auto" {
            askedSize = nil
            applyAutoSize()
        } else if target.agent != nil {
            resetZoom()
            askedSize = nil
            backend.keepOwnSize()
        } else if let size = Self.parseResolution(value), backend.capabilities.contains(.canResize), target.kind != .matgate {
            backend.resize(to: size)
        } else {
            restart()
        }
    }

    /// Connects again now (a setting that needs a new connection, the network changed).
    func restart() {
        guard phase == .live, let backend else { return }
        restartRequested = true
        backend.close()
    }

    // MARK: - input (never while watching only)

    func send(_ input: RemoteInput) {
        guard !isWatchOnly, phase == .live else { return }
        backend?.send(input)
    }

    #if DEBUG
    /// How often Ctrl+Alt+Del went out (the probe of the UI tests).
    @ObservationIgnored private(set) var probedAttention = 0
    /// How often a key of the bar was pressed.
    @ObservationIgnored private(set) var probedKeys = 0
    #endif

    func secureAttention() {
        guard !isWatchOnly, phase == .live else { return }
        #if DEBUG
        probedAttention += 1
        #endif
        backend?.secureAttention()
    }

    /// Text of this device onto the remote clipboard and Ctrl+V – only after the person pasted (the paste control, ⌘V).
    func paste(_ text: String) {
        sendClipboard(text, paste: true)
    }

    /// The clipboard works in this session (the backend carries text, and the person may type).
    var canUseClipboard: Bool { !isWatchOnly && capabilities.contains(.clipboardText) }

    /// "Zum PC": text of this device onto the remote clipboard; `paste`: and Ctrl+V there.
    func sendClipboard(_ text: String, paste: Bool) {
        guard !isWatchOnly, phase == .live, !text.isEmpty else { return }
        remoteFiles = []
        backend?.setClipboard(text, paste: paste)
        remember(ClipboardItem(text: text, toComputer: true))
    }

    /// Files and pictures of this device can go onto the computer's clipboard.
    var canSendFiles: Bool { !isWatchOnly && capabilities.contains(.clipboardFiles) }
    var canSendPictures: Bool { !isWatchOnly && capabilities.contains(.clipboardPictures) }

    func sendClipboard(files: [ClipboardFile], paste: Bool) {
        guard canSendFiles, phase == .live, !files.isEmpty else { return }
        remoteFiles = []
        backend?.setClipboard(files: files, paste: paste)
    }

    func sendClipboard(picture: ClipboardPicture, paste: Bool) {
        guard canSendPictures, phase == .live else { return }
        remoteFiles = []
        backend?.setClipboard(picture: picture, paste: paste)
    }

    /// The bar's paste button: this device's text onto the computer's clipboard and Strg+V there; a session without a clipboard gets it typed.
    func pasteOrType(_ text: String) {
        if canUseClipboard {
            sendClipboard(text, paste: true)
        } else {
            typeText(text)
        }
    }

    /// A copied picture can be pasted: as a picture, or as a file where only files go.
    var canPastePictures: Bool { canSendPictures || canSendFiles }

    /// What this device's clipboard handed over (the bar's paste button, ⌘V) onto the computer's and Strg+V there. The word for the person: a picture shows
    /// nothing by itself while it is on its way.
    func paste(_ providers: [NSItemProvider]) async -> String? {
        let found = await ClipboardSource.pasted(providers, pictures: canPastePictures, textFirst: true)
        if let text = found.text {
            pasteOrType(text)
            return nil
        }
        guard let image = found.image else { return providers.isEmpty ? nil : String(localized: "This cannot be pasted here.") }
        // beside the picture of the session: a photo takes a moment
        guard let picture = await Task.detached(priority: .userInitiated, operation: { ClipboardSource.picture(image) }).value else {
            return String(localized: "This cannot be pasted here.")
        }
        guard phase == .live, canPastePictures else { return String(localized: "The session is not connected. Paste again.") }
        if canSendPictures {
            sendClipboard(picture: picture, paste: true)
        } else {
            sendClipboard(files: [ClipboardSource.file(picture: picture)], paste: true)
        }
        return String(localized: "Pasting the picture …")
    }

    /// "Als Tastendrücke eintippen": the text as typing, for a place where pasting does not work (a sign-in screen): a line break is Enter, a tab
    /// is Tab, everything else goes as text, which every engine turns into keys.
    func typeText(_ text: String) {
        guard !isWatchOnly, phase == .live, !text.isEmpty else { return }
        for piece in Self.keystrokes(text) {
            switch piece {
            case .text(let chunk): backend?.send(.text(chunk))
            case .key(let code):
                backend?.send(code.input(down: true))
                backend?.send(code.input(down: false))
            }
        }
        remember(ClipboardItem(text: text, toComputer: true, typed: true))
    }

    enum Keystroke: Equatable {
        case text(String)
        case key(KeyCode)
    }

    /// A text cut into what is typed and what is a key: CR LF, CR and LF are Enter, a tab is Tab.
    nonisolated static func keystrokes(_ text: String) -> [Keystroke] {
        var result: [Keystroke] = []
        var run = ""
        let enter = KeyBar.namedKey("Enter")!.code
        let tab = KeyBar.namedKey("Tab")!.code
        var previousCR = false
        for scalar in text.unicodeScalars {
            if scalar == "\n" && previousCR { previousCR = false; continue }
            previousCR = scalar == "\r"
            if scalar == "\n" || scalar == "\r" || scalar == "\t" {
                if !run.isEmpty { result.append(.text(run)); run = "" }
                result.append(.key(scalar == "\t" ? tab : enter))
            } else {
                run.unicodeScalars.append(scalar)
            }
        }
        if !run.isEmpty { result.append(.text(run)) }
        return result
    }

    // MARK: - the keys of the session bar

    /// A key of the session bar: a sticky modifier waits for the next key; anything else is pressed with the sticky ones around it.
    func press(_ button: KeyBar.ScreenButton) {
        #if DEBUG
        probedKeys += 1
        #endif
        if button.action == KeyBar.actionSecureAttention {
            secureAttention()
            clearSticky()
            return
        }
        if button.sticky {
            if button.mods.allSatisfy(sticky.contains) {
                sticky.removeAll { button.mods.contains($0) }
            } else {
                for mod in button.mods where !sticky.contains(mod) { sticky.append(mod) }
            }
            return
        }

        var mods = sticky
        for mod in button.mods where !mods.contains(mod) { mods.append(mod) }
        for mod in mods { send(mod.input(down: true)) }
        if let key = button.key {
            send(key.input(down: true))
            send(key.input(down: false))
        } else if let text = button.text {
            if text.count == 1, let code = Self.layoutKey(Character(text)) {
                send(code.input(down: true))
                send(code.input(down: false))
            } else {
                send(.text(text))
            }
        }
        for mod in mods.reversed() { send(mod.input(down: false)) }
        clearSticky()
    }

    /// Whether the sticky modifiers of a button are down (its key shows pressed).
    func isDown(_ button: KeyBar.ScreenButton) -> Bool {
        button.sticky && !button.mods.isEmpty && button.mods.allSatisfy(sticky.contains)
    }

    /// A key tapped with the sticky modifiers around it (then they let go).
    func tap(_ code: KeyCode) {
        let mods = sticky
        for mod in mods { send(mod.input(down: true)) }
        send(code.input(down: true))
        send(code.input(down: false))
        for mod in mods.reversed() { send(mod.input(down: false)) }
        clearSticky()
    }

    func clearSticky() {
        if !sticky.isEmpty { sticky = [] }
    }

    /// A letter, a digit or the space as the key that types it on a US layout (the sticky modifiers' keys).
    nonisolated static func layoutKey(_ character: Character) -> KeyCode? {
        let text = String(character).uppercased()
        guard text.count == 1, let scalar = text.unicodeScalars.first, scalar.isASCII else { return nil }
        switch scalar {
        case "A"..."Z": return KeyTables.key(domCode: "Key" + text)
        case "0"..."9": return KeyTables.key(domCode: "Digit" + text)
        case " ": return KeyTables.key(domCode: "Space")
        default: return nil
        }
    }

    /// The text that last came from the computer's clipboard (nil: none this session).
    var lastRemoteText: String? { clipboardHistory.first { !$0.toComputer }?.text }

    /// "Aufs iPhone": the computer's last text onto this device's clipboard (again – it went there when it was copied).
    func copyRemoteToDevice(_ text: String? = nil) {
        guard let text = text ?? lastRemoteText, !text.isEmpty else { return }
        context.copyToDevice(text, context.defaults.bool(forKey: Preferences.universalClipboard))
    }

    func copyRemoteToDevice(_ picture: RemotePicture) {
        context.copyPictureToDevice(picture.png, context.defaults.bool(forKey: Preferences.universalClipboard))
    }

    /// What "Aufs iPhone" brings: what was copied on the computer last. Several files, or a folder, are fetched one by one from the card's list.
    enum Newest: Equatable {
        case text(String)
        case picture(RemotePicture)
        case file(RemoteClipFile)
    }

    var newestFromComputer: Newest? {
        if let file = remoteFiles.first { return remoteFiles.count == 1 && !file.isDirectory ? .file(file) : nil }
        let text = clipboardHistory.first { !$0.toComputer }
        if let picture = remotePicture, picture.date >= text?.date ?? .distantPast { return .picture(picture) }
        return text.map { .text($0.text) }
    }

    /// Brings a file from the computer's clipboard to this device, into a folder of its own that goes with the session.
    func fetch(_ file: RemoteClipFile) async throws -> URL {
        guard let backend, phase == .live else { throw ScreenError.fileGone }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("from-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        fetchedFolders.append(folder)
        let url = folder.appendingPathComponent(file.fileName)
        do {
            try await backend.fetchFile(file, to: url)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return url
    }

    /// A picture was copied there: decoded beside the picture of the session, then onto this device's clipboard as text goes – unless something newer came.
    private func receive(picture data: [UInt8]) {
        let copy = remoteCopies
        Task { [weak self] in
            let picture = await Task.detached(priority: .userInitiated) { ClipboardSource.picture(from: Data(data)) }.value
            guard let self, let picture, self.remoteCopies == copy, !self.closing else { return }
            self.remotePicture = picture
            self.copyRemoteToDevice(picture)
        }
    }

    private func remember(_ item: ClipboardItem) {
        clipboardHistory.removeAll { $0.text == item.text && $0.toComputer == item.toComputer }
        clipboardHistory.insert(item, at: 0)
        if clipboardHistory.count > Self.historyLimit { clipboardHistory.removeLast(clipboardHistory.count - Self.historyLimit) }
    }

    static let historyLimit = 12

    /// "Steuerung anfordern" in a desk session that only watches.
    func requestControl() {
        guard let desk = backend as? MatgateScreenBackend, desk.requestControl() else { return }
        controlRequested = true
    }

    /// The desk session watches and may ask for control.
    var canRequestControl: Bool {
        target.kind == .desk && deskMode == DeskModes.view && !controlRequested && (backend as? MatgateScreenBackend)?.canRequestControl == true
    }

    // MARK: - the app's life

    /// The app went to the background: keys and buttons let go, nothing drawn.
    func enterBackground() {
        backend?.send(.releaseAll)
        speaker?.stop()
        renderingPaused = true
    }

    /// iOS's time in the background is up: the session closes and connects again when the app is back.
    func backgroundExpired() {
        guard phase != .ended, phase != .suspended, phase != .waiting else { return }
        suspending = true
        answerCredentials(nil)
        answerCertificate(.cancel)
        backend?.close()
        runner?.cancel()
        runner = nil
        phase = .suspended
    }

    func enterForeground() {
        renderingPaused = false
        if phase == .suspended {
            reconnect()
        } else if phase == .live {
            backend?.requestFullUpdate()
        }
    }

    /// The device's network changed (another Wi-Fi, mobile data): a live session connects again at once.
    func networkChanged() {
        restart()
    }

    // MARK: - ScreenHost

    // The model as the host of its CURRENT backend (the tests call these); a backend itself is given a `SessionHost` bound to its generation.

    nonisolated func credentials(_ request: CredentialRequest) async -> Credentials? {
        await askCredentials(request, generation: nil)
    }

    nonisolated func trust(_ certificate: CertificateInfo) async -> TrustDecision {
        await decideTrust(certificate, generation: nil)
    }

    nonisolated func event(_ event: BackendEvent) {
        // in the order the backend said them
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.handle(event, generation: nil)
            }
        }
    }

    /// Whether a backend of this generation (nil: the current one) may still ask or tell: not after the session closed, not once a reconnect
    /// replaced it.
    private func isCurrent(_ generation: Int?) -> Bool {
        !closing && (generation == nil || generation == backendGeneration)
    }

    fileprivate func askCredentials(_ request: CredentialRequest, generation: Int?) async -> Credentials? {
        if suspending || !isCurrent(generation) { return nil }
        // a reconnect: what was typed into the sheet this session, once (a refusal asks again)
        if !request.failed, let given {
            return given
        }

        let before = phase
        phase = .authenticating
        let answer: Credentials? = await withCheckedContinuation { continuation in
            credentialWaiter?.resume(returning: nil)
            credentialWaiter = continuation
            credentialPrompt = CredentialPrompt(request: request, canRemember: target.kind == .local && target.quick != true, isDesk: target.kind == .desk)
        }
        if phase == .authenticating {
            phase = before == .authenticating ? .connecting : before
        }
        return answer
    }

    /// The sheet's answer (nil: Abbrechen).
    func answerCredentials(_ answer: Credentials?) {
        credentialPrompt = nil
        guard let waiter = credentialWaiter else { return }
        credentialWaiter = nil
        var answer = answer
        if target.kind != .local {
            // Matgate's login goes to Matgate and nowhere else, a desk session's password to the other computer
            answer?.remember = false
        }
        if let answer {
            given = answer
            if answer.remember, target.kind == .local, let id = target.connectionID, !answer.password.isEmpty {
                context.vault.setPassword(answer.password, for: id)
            }
        }
        waiter.resume(returning: answer)
    }

    fileprivate func decideTrust(_ certificate: CertificateInfo, generation: Int?) async -> TrustDecision {
        if suspending || !isCurrent(generation) { return .reject }
        let fingerprint = KnownHosts.normalized(certificate.sha256)
        let verdict = context.knownHosts.verdict(host: certificate.host, port: certificate.port, sha256: certificate.sha256)
        let kind: CertificatePrompt.Kind
        switch verdict {
        case .known:
            return .trustAndRemember
        case .unknown:
            if trustedOnce.contains(fingerprint) { return .trustOnce }
            kind = .unknown
        case .changed(let previous):
            kind = .changed(previous: previous)
        }

        let before = phase
        phase = .certificate
        let answer: CertificateAnswer = await withCheckedContinuation { continuation in
            pendingCertificate?.resume(returning: .cancel)
            pendingCertificate = continuation
            certificatePrompt = CertificatePrompt(certificate: certificate, kind: kind)
        }
        if phase == .certificate {
            phase = before == .certificate ? .connecting : before
        }
        switch answer {
        case .trust:
            context.knownHosts.trust(host: certificate.host, port: certificate.port, sha256: certificate.sha256, subject: certificate.subject)
            return .trustAndRemember
        case .once:
            trustedOnce.insert(fingerprint)
            return .trustOnce
        case .cancel:
            return .reject
        }
    }

    /// The certificate sheet's answer.
    func answerCertificate(_ answer: CertificateAnswer) {
        certificatePrompt = nil
        guard let pending = pendingCertificate else { return }
        pendingCertificate = nil
        pending.resume(returning: answer)
    }

    fileprivate func handle(_ event: BackendEvent, generation: Int?) {
        // a backend replaced by a reconnect, or the one of a closed session: nothing of it reaches the views or the clipboard any more
        guard isCurrent(generation) else { return }
        switch event {
        case .resized(let size):
            desktopSize = size
        case .cursor(let image):
            cursor = image
            cursorHidden = false
        case .cursorHidden(let hidden):
            cursorHidden = hidden
        case .pointerMoved(let x, let y):
            onPointerMoved?(x, y)
        case .clipboardText(let text):
            guard !text.isEmpty else { return }
            remoteCopies += 1
            remoteFiles = []
            context.copyToDevice(text, context.defaults.bool(forKey: Preferences.universalClipboard))
            remember(ClipboardItem(text: text, toComputer: false))
        case .clipboardPicture(let data):
            remoteCopies += 1
            remoteFiles = []
            receive(picture: data)
        case .clipboardFiles(let files):
            remoteCopies += 1
            remoteFiles = files
        case .capabilities(let value):
            capabilities = value
            applyAutoSize()
        case .status(let state, let message):
            if state == "demo" { return }
            if state == DeskScreen.phaseEvent {
                deskPhase = message
                return
            }
            if state == DeskScreen.modeEvent, let message {
                let parts = message.split(separator: ":", maxSplits: 1).map(String.init)
                deskMode = parts.first
                deskModeReason = parts.count > 1 ? parts[1] : nil
                controlRequested = false
                return
            }
            note = message ?? state
            if target.agent != nil { agentState = state == "ok" ? nil : state }
        case .monitors(let value):
            monitors = value
        case .stats(let value):
            stats = value
            statsAt = Date()
        case .audio(let pcm, let rate, let channels):
            guard soundOn, phase == .live, !renderingPaused else { return }
            let speaker = speaker ?? context.makeSound()
            self.speaker = speaker
            speaker.play(pcm: pcm, rate: rate, channels: channels)
        case .log:
            break
        }
    }
}

/// The `ScreenHost` one backend is given: the model while that backend is its current one. The model keeps the current backend and its host
/// (`backendHost`: the RDP, VNC and demo engines hold their host weakly, `MatgateScreenBackend` strongly), so the model is held weakly here – a
/// closed session is freed with its framebuffer.
/// What an older backend (replaced by a reconnect) or the backend of a closed session still asks or says is dropped: no sheet, no clipboard, no size.
final class SessionHost: ScreenHost, @unchecked Sendable {
    // set once in init, then only read; a weak reference is safe to read from any thread
    private weak var model: SessionModel?
    let generation: Int

    @MainActor
    init(model: SessionModel, generation: Int) {
        self.model = model
        self.generation = generation
    }

    func credentials(_ request: CredentialRequest) async -> Credentials? {
        guard let model else { return nil }
        return await model.askCredentials(request, generation: generation)
    }

    func trust(_ certificate: CertificateInfo) async -> TrustDecision {
        guard let model else { return .reject }
        return await model.decideTrust(certificate, generation: generation)
    }

    func event(_ event: BackendEvent) {
        let generation = generation
        // in the order the backend said them
        DispatchQueue.main.async { [weak model = self.model] in
            MainActor.assumeIsolated {
                model?.handle(event, generation: generation)
            }
        }
    }
}

extension Quality {
    /// A connection's quality (ThixGate's names).
    init(_ quality: SessionQuality) {
        switch quality {
        case .auto: self = .auto
        case .medium: self = .medium
        case .low: self = .low
        case .fast: self = .fast
        }
    }
}

/// One text of the session's clipboard: to the computer (pasted or typed) or from it. In memory only.
struct ClipboardItem: Identifiable, Equatable {
    let id = UUID()
    let text: String
    /// This device → the computer; false: the computer → this device.
    let toComputer: Bool
    /// Typed as keys ("Als Tastendrücke eintippen") rather than put on the clipboard.
    var typed = false
    let date = Date()
}
