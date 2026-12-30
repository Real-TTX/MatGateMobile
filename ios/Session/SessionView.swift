import MatKit
import MatRemoteCore
import MatgateScreen
import SwiftUI

/// A session as the library shows it (docs/MATGATE.md › 8): the phone's full screen (`onLibrary`: back to the library while it keeps running), the
/// detail of the iPad's split view with a tab strip of the open sessions above it, or a window of its own (`inWindow`, Stage Manager). The model is
/// the manager's: the view only attaches to it.
struct SessionView: View {
    let session: SessionManager.Session
    let manager: SessionManager
    /// The iPhone: back to the library while the session keeps running.
    var onLibrary: (() -> Void)?
    /// A window of its own (no tab strip).
    var inWindow = false
    /// The iPad: back to Home, the first button of its line – the session has the whole screen, without the sidebar and the page's bar.
    var onHome: (() -> Void)?
    /// The cards of the open sessions lie over the session: here, so that they stay while the session below them changes.
    @State private var showSessions = false

    var body: some View {
        Group {
            if let terminal = manager.terminal(session.id) {
                TerminalScreen(model: terminal, manager: manager, showSessions: $showSessions, onLibrary: onLibrary, inWindow: inWindow, onHome: onHome)
                    .id(session.id)
            } else if let model = manager.model(session.id) {
                SessionScreen(model: model, manager: manager, showSessions: $showSessions, onLibrary: onLibrary, inWindow: inWindow, onHome: onHome)
                    .id(session.id)
            } else {
                ContentUnavailableView("The session has ended", systemImage: "rectangle.slash")
            }
        }
        .sheet(isPresented: $showSessions) {
            OpenSessionsSheet(manager: manager, selected: session.id, open: $showSessions)
        }
    }
}

struct SessionScreen: View {
    @Bindable var model: SessionModel
    let manager: SessionManager
    /// The cards of the open sessions are shown: the bar stays.
    @Binding var showSessions: Bool
    var onLibrary: (() -> Void)?
    var inWindow = false
    var onHome: (() -> Void)?

    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var multipleWindows
    @State private var token = UUID()
    @State private var hideTask: Task<Void, Never>?
    /// The display panel is open: the bar stays.
    @State private var showDisplay = false
    @State private var visible = false
    /// What a change of a desk session's mode means, for a few seconds.
    @State private var deskToast: String?
    /// The picture keeps to the safe area (Settings › Bildschirm, the display menu).
    @AppStorage(Preferences.safeArea) private var safeArea = true
    /// The numbers in the picture (Settings › Bildschirm, the display menu).
    @AppStorage(Preferences.perfSize) private var perfSize = PerfSize.off.rawValue
    @AppStorage(Preferences.perfCorner) private var perfCorner = PerfCorner.topLeft.rawValue

    /// The picture makes room for the on-screen keyboard.
    @AppStorage(Preferences.keyboardFit) private var keyboardFit = false
    /// The session bar over the picture or beside it.
    @AppStorage(Preferences.barPlacement) private var barPlacement = ""
    @State private var bar = SessionBarState()
    /// The phone's safe area without the keyboard: where the bar beside the picture goes.
    @State private var insets = EdgeInsets()
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// The iPad's bar has room for the tabs and every action.
    @State private var padWide = true

    private var placement: BarPlacement { .resolve(barPlacement, pad: UIDevice.current.userInterfaceIdiom == .pad) }
    private var strip: BarStrip { .of(insets) }

    /// The phone's full screen.
    private var phone: Bool { onLibrary != nil }

    var body: some View {
        Group {
            if phone {
                phoneBody
            } else {
                padBody
            }
        }
        .onAppear {
            visible = true
            model.claim(token)
            scheduleHide()
        }
        .onDisappear {
            visible = false
            model.release(token)
            hideTask?.cancel()
        }
        .onChange(of: model.owner) { _, owner in
            // the window that showed it closed: the tab still on screen shows the picture again (it would stay black)
            if owner == nil && visible { model.claim(token) }
        }
        .onChange(of: model.phase) { _, _ in scheduleHide() }
        .onChange(of: showSessions) { _, open in
            if !open { scheduleHide() }
        }
        .onChange(of: model.deskModeReason) { _, reason in
            guard let text = Self.deskModeText(reason) else { return }
            withAnimation { deskToast = text }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if deskToast == text { withAnimation { deskToast = nil } }
            }
        }
        .onChange(of: model.agentState, initial: true) { _, state in
            guard let text = Self.agentText(state) else { return }
            withAnimation { deskToast = text }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                if deskToast == text { withAnimation { deskToast = nil } }
            }
        }
        .overlay(alignment: .center) {
            if let deskToast {
                Text(verbatim: deskToast)
                    .font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(30)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                    .accessibilityIdentifier("deskToast")
            }
        }
        // the meter: a second at a time while this view shows the session live (one view at a time: the one that claimed it)
        .task(id: model.id) {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if model.owner == token && model.phase == .live && !model.renderingPaused {
                    await model.measure()
                } else {
                    model.meter.restart()
                }
            }
        }
        .onChange(of: model.controlsShown) { _, shown in
            if shown { scheduleHide() }
        }
        .sheet(item: Binding(get: { model.credentialPrompt }, set: { if $0 == nil { model.answerCredentials(nil) } })) { prompt in
            CredentialSheet(prompt: prompt, name: model.name) { model.answerCredentials($0) }
        }
        .sheet(item: Binding(get: { model.certificatePrompt }, set: { if $0 == nil { model.answerCertificate(.cancel) } })) { prompt in
            CertificateSheet(prompt: prompt) { model.answerCertificate($0) }
        }
        .alert(Text("Many sessions"), isPresented: Binding(get: { manager.capWarning != nil }, set: { if !$0 { manager.capWarning = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: manager.capWarning ?? "")
        }
    }

    // MARK: - the phone

    private var phoneBody: some View {
        ZStack(alignment: .top) {
            // the keyboard never shrinks the picture (the input view knows what it covers); the rest of the safe area as chosen – never the side
            // the bar beside the picture sits at
            screen
                .modifier(KeyboardLift(top: keyboardFit ? model.keyboardTop : nil))
                .padding(.top, placement == .beside && strip == .line ? BarStrip.lineHeight : 0)
                .ignoresSafeArea(.keyboard)
                .ignoresSafeArea(.container, edges: safeArea ? [] : placement == .beside ? strip.free : .all)
            // the numbers always inside the safe area, below the bar
            if let overlay = perfOverlay {
                overlay
                    .padding(8)
                    .padding(.top, perfTop)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: (PerfCorner(rawValue: perfCorner) ?? .topLeft).alignment)
                    .animation(.easeInOut(duration: 0.2), value: model.controlsShown)
            }
            if placement == .beside {
                SessionBarStrip(shown: $model.controlsShown, strip: strip, keyboard: model.keyboardTop != nil,
                                dot: Self.statusColor(model.phase, latency: model.meter.latest?.latency), word: latencyWord, sessions: sessionsButton) { width in
                    BarFoldedButtons(model: model, bar: bar, width: width, narrow: strip != .line, used: scheduleHide)
                } card: {
                    card(withFolded: false)
                }
            }
            // the one bar: never hidden, only folded (above the keyboard while it is up - lifted by itself, see below)
            SessionBarHost(model: model, bar: bar, placement: placement, topInset: barTop, sessions: sessionsButton, used: scheduleHide) { card(withFolded: true) }
                .modifier(KeyboardLift(top: model.keyboardTop))
                .ignoresSafeArea(.container, edges: safeArea ? [] : [.horizontal])
        }
        .modifier(SessionPage(insets: $insets))
        // beside the picture the page is the bar's surface: the edge below (or across at the other side) belongs to it, not to the picture
        .background(placement == .beside ? Color(BarStyle.surface) : Color.black)
        // SwiftUI's keyboard area is left out on the whole page: after the keyboard went it kept its height, the bar stayed half way up and
        // the picture short by the keyboard (an "auto" desktop resized to it; 21.12.2026). The bar lifts itself (`KeyboardLift`).
        .ignoresSafeArea(.keyboard)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: barEdges)
    }

    /// An iPhone with a home button held upright: the bar at the top lies where the notification centre is pulled down. A drag of it from 27 points
    /// below the edge opened that instead (22.12.2026) – from 39 on it is the bar's, also without `defersSystemGestures`; across, and below an
    /// island, there is no such trouble.
    private var crowdedTop: Bool {
        placement == .over && bar.layout.edge == .top && insets.top == 0 && verticalSizeClass == .regular
    }

    private var barTop: CGFloat { crowdedTop ? 18 : 6 }

    /// The edge of the phone the folded bar lies at. iOS waits at an edge whether a touch becomes one of its own gestures before it hands it on: a short tap on a
    /// button beside the island came late or not at all. The first pull there is the bar's, the second one iOS's. Not the lower edge: that is the way home.
    private var barEdges: Edge.Set {
        if placement == .beside {
            if case .earsLeading = strip { return .leading }
            return .top
        }
        switch bar.layout.edge {
        case .top: return .top
        case .leading: return .leading
        case .trailing: return .trailing
        case .bottom: return []
        }
    }

    /// The latency beside the folded bar's dot.
    private var latencyWord: String? {
        guard model.phase == .live, let latency = model.meter.latest?.latency else { return nil }
        return "\(Int(latency.rounded())) ms"
    }

    /// How far the numbers in an upper corner keep below the bar.
    private var perfTop: CGFloat {
        guard PerfCorner(rawValue: perfCorner)?.top == true else { return 0 }
        let line = placement == .beside && phone && strip == .line ? BarStrip.lineHeight : 0
        if model.controlsShown && (phone || placement == .over) { return line + (bar.layout.edge == .bottom && placement == .over ? 0 : 100) }
        return placement == .over && bar.layout.edge == .top ? 44 + barTop : line
    }

    /// What the unfolded bar holds in both places: the session – back to the library, its name and state –, below it every action over the whole
    /// width, the end of the session last and red. Over the picture the folded bar's own buttons are in its first line (beside it they stay where they are).
    private func card(withFolded: Bool) -> some View {
        VStack(spacing: 2) {
            HStack(spacing: 0) {
                if let onLibrary {
                    toolButton("To the library", systemImage: "chevron.backward", id: "toLibrary") {
                        model.keyboardShown = false
                        onLibrary()
                    }
                }
                if let onHome { HomeButton(action: onHome) }
                SessionNameLine(model: model)
                    .padding(.leading, onLibrary == nil && onHome == nil ? 10 : 2)
                DeskModeLabel(model: model)
                if withFolded {
                    if !inWindow { sessionsButton }
                    BarFoldedButtons(model: model, bar: bar, narrow: true, used: scheduleHide)
                    BarUnfoldButton(shown: $model.controlsShown, upwards: bar.layout.edge == .bottom)
                }
            }
            HStack(spacing: 0) {
                BarMoreButtons(model: model, bar: bar, used: scheduleHide)
                displayMenu(width: .infinity)
                if !phone { newWindowButton }
                toolButton("Disconnect", systemImage: "xmark", id: "disconnect", kind: .ends, width: .infinity) {
                    manager.close(model.id)
                }
            }
            if !inWindow { AgentServices(target: model.target, look: .line, used: scheduleHide) }
        }
    }

    @ViewBuilder
    private var newWindowButton: some View {
        if multipleWindows && !inWindow && UIDevice.current.userInterfaceIdiom == .pad {
            toolButton("Open in new window", systemImage: "macwindow.badge.plus", id: "newWindow") {
                openWindow(id: "session", value: model.id)
            }
        }
    }

    private var sessionsButton: SessionSwitchButton { SessionSwitchButton(manager: manager, open: $showSessions) }

    // MARK: - the iPad (and a window of its own)

    private var padBody: some View {
        VStack(spacing: 0) {
            if placement == .beside { padBar }
            // the picture reaches the lower edge, also below the home indicator, which goes by itself (25.12.2026: 20 points): the safe area setting is the
            // phone's. The keyboard takes nothing from it.
            ZStack {
                screen
                    .modifier(KeyboardLift(top: keyboardFit ? model.keyboardTop : nil))
                    .overlay(alignment: (PerfCorner(rawValue: perfCorner) ?? .topLeft).alignment) {
                        perfOverlay?.padding(8).padding(.top, perfTop)
                    }
                SessionBarHost(model: model, bar: bar, placement: placement, sessions: inWindow ? nil : sessionsButton, used: scheduleHide) { card(withFolded: true) }
                    .modifier(KeyboardLift(top: model.keyboardTop))
                    .padding(.bottom, model.homeIndicator)
            }
        }
        // black only behind the picture: painted into the safe areas it lay under the navigation bar and the floating sidebar of iPadOS 26, whose
        // glass then turned the whole window grey in the light appearance
        .background(Color.black, ignoresSafeAreaEdges: [])
        // as the phone: SwiftUI's keyboard area is left out (it kept the keyboard's height after it went), the bar lifts itself. Together with the home
        // indicator's: left out one after the other, the picture lost its 20 points whenever the keyboard was up (27.12.2026)
        .ignoresSafeArea(.all, edges: .bottom)
    }

    /// The iPad's one line above the picture, at the upper edge of the screen – the only thing that takes space from it (25.12.2026: the status bar, the page's
    /// bar and the sidebar are away while a session is shown; they took 82 points of the height; owner 21.12.2026: "nur die obere Leiste verkleinert das Bild … nur
    /// eine Leiste, die sich halt verändert"): wide enough, the tabs and every action; else it changes – folded the tabs, the keyboard and paste,
    /// unfolded the actions in their place. Its height never changes, so the picture does not either.
    private var padBar: some View {
        let actions = padWide || model.controlsShown
        return HStack(spacing: 4) {
            if let onHome { HomeButton(action: onHome) }
            if !actions || padWide {
                if inWindow { Spacer(minLength: 0) } else { SessionTabStrip(manager: manager, selected: model.id) }
            }
            statusLine
                .layoutPriority(1)
            if actions && !padWide { Spacer(minLength: 0) }
            DeskModeLabel(model: model)
            BarFoldedButtons(model: model, bar: bar, width: 38, narrow: true, used: scheduleHide)
            if actions {
                BarMoreButtons(model: model, bar: bar, width: 38, used: scheduleHide)
                Divider().frame(height: 22)
                if !inWindow { AgentServices(target: model.target, look: padWide ? .symbols : .menu, used: scheduleHide) }
                displayMenu()
                newWindowButton
                toolButton("Disconnect", systemImage: "xmark", id: "disconnect", kind: .ends) {
                    manager.close(model.id)
                }
            }
            if !padWide {
                BarUnfoldButton(shown: $model.controlsShown, symbols: ("chevron.left", "chevron.right"))
            }
        }
        .modifier(PadLine())
        .background(Color(BarStyle.line))
        .onGeometryChange(for: Bool.self) { $0.size.width >= 860 } action: { padWide = $0 }
        // turned upright the line has to change: unfolded it was only because there was room for everything
        .onChange(of: padWide) { _, _ in scheduleHide() }
        .animation(.spring(duration: 0.3), value: model.controlsShown)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sessionBar")
    }

    // MARK: - the parts

    /// The picture with what lies over it (connecting, reconnecting, the end).
    private var screen: some View {
        ZStack {
            Color.black
            if model.owner == token {
                SessionCanvasView(model: model, aboveHomeIndicator: phone && safeArea)
            } else if model.owner != nil {
                VStack(spacing: 14) {
                    Image(systemName: "macwindow.on.rectangle")
                        .font(.system(size: 44, weight: .light))
                    Text("This session is shown in another window.")
                        .multilineTextAlignment(.center)
                    Button("Show it here") { model.claim(token) }
                        .buttonStyle(.borderedProminent)
                        .tint(MatTheme.gate)
                        .accessibilityIdentifier("showHere")
                }
                .foregroundStyle(.white)
                .padding(30)
            }
            overlay
        }
        .clipped()
    }

    @ViewBuilder
    private var overlay: some View {
        switch model.phase {
        case .waiting, .connecting, .authenticating, .certificate:
            if model.backend?.framebuffer.size.isEmpty ?? true {
                card {
                    ProgressView()
                    Text(Self.status(of: model))
                }
            }
        case .reconnecting:
            card {
                ProgressView()
                Text("Reconnecting…")
                    .font(.headline)
                Text(Self.status(of: model))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("reconnecting")
        case .suspended:
            card {
                Image(systemName: "pause.circle")
                    .font(.largeTitle)
                Text("The session was paused while MatGate was in the background.")
                    .multilineTextAlignment(.center)
                Button("Reconnect") { model.reconnect() }
                    .buttonStyle(.borderedProminent)
                    .tint(MatTheme.gate)
                    .accessibilityIdentifier("reconnect")
            }
        case .ended:
            card {
                Image(systemName: "bolt.horizontal.circle")
                    .font(.largeTitle)
                Text(Self.endText(model.endReason))
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("endReason")
                HStack {
                    Button("Reconnect") { model.reconnect() }
                        .buttonStyle(.borderedProminent)
                        .tint(MatTheme.gate)
                        .accessibilityIdentifier("reconnect")
                    Button("Close") { manager.close(model.id) }
                        .buttonStyle(.bordered)
                }
            }
        case .live:
            EmptyView()
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 12, content: content)
            .padding(24)
            .frame(maxWidth: 360)
            .background(Color(BarStyle.surface), in: RoundedRectangle(cornerRadius: BarStyle.radius, style: .continuous))
            .padding(24)
    }

    /// The display: a small panel (`DisplayPanel`). A panel, not a menu: the bar stays while it is open (hiding the bar closed a menu under the finger).
    private func displayMenu(width: CGFloat = BarCell.size) -> some View {
        Button {
            showDisplay = true
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(BarStyle.symbol)
                .modifier(BarCell(width: width, shares: true))
        }
        .buttonStyle(BarButtonStyle())
        .accessibilityLabel(Text("Display"))
        .accessibilityIdentifier("display")
        .popover(isPresented: $showDisplay) {
            DisplayPanel(model: model, phone: phone, barPlacement: $barPlacement, safeArea: $safeArea, perfSize: $perfSize, perfCorner: $perfCorner,
                         keyboardFit: $keyboardFit) { showDisplay = false }
                .presentationCompactAdaptation(.popover)
                // on the glass alone the picture shone through the words
                .presentationBackground(.thickMaterial)
        }
        .onChange(of: showDisplay) { _, open in
            if !open { scheduleHide() }
        }
    }

    private func toolButton(_ title: LocalizedStringKey, systemImage: String, id: String, kind: BarButtonStyle.Kind = .plain, width: CGFloat = BarCell.size,
                            action: @escaping () -> Void) -> some View {
        Button {
            action()
            scheduleHide()
        } label: {
            Image(systemName: systemImage)
                .font(BarStyle.symbol)
                .modifier(BarCell(width: width, shares: true))
        }
        .buttonStyle(BarButtonStyle(kind: kind))
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier(id)
    }

    /// The numbers in the picture while the session is live and they are switched on.
    private var perfOverlay: PerformanceOverlay? {
        guard let size = PerfSize(rawValue: perfSize), size != .off, model.phase == .live, model.owner == token else { return nil }
        return PerformanceOverlay(model: model, size: size, corner: PerfCorner(rawValue: perfCorner) ?? .topLeft)
    }

    /// One line: what the session does now; live, the numbers as chips (Matgate's status bar, ThixGate's): frames a second, the latency
    /// coloured, the data rate – each only when it is measured.
    private var statusLine: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Self.statusColor(model.phase, latency: model.meter.latest?.latency))
                .frame(width: 8, height: 8)
            if model.phase == .live, let sample = model.meter.latest {
                Text("Connected")
                    .font(.footnote)
                    .lineLimit(1)
                chip(Text(verbatim: "\(Int((sample.sent ?? sample.shown).rounded())) fps"))
                if let latency = SessionMeter.latency(sample) {
                    chip(Text(verbatim: latency), tone: SessionMeter.tone(sample.latency))
                }
                if let kbps = sample.kbps {
                    chip(Text(verbatim: SessionMeter.rate(kbps)))
                }
            } else {
                Text(Self.status(of: model))
                    .font(.footnote.monospacedDigit())
                    .lineLimit(1)
            }
            if model.phase == .ended || model.phase == .suspended {
                Button("Reconnect") { model.reconnect() }
                    .font(.footnote.weight(.semibold))
            }
        }
        .padding(.horizontal, 6)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sessionStatus")
    }

    private func chip(_ text: Text, tone: SessionMeter.Tone? = nil) -> some View {
        text
            .font(.caption.weight(.semibold).monospacedDigit())
            .lineLimit(1)
            .foregroundStyle(Self.toneColour(tone))
            .padding(.horizontal, 7)
            .padding(.vertical, 1)
            .background(.quaternary, in: Capsule())
    }

    /// The bar folds itself 5 s after the last touch of it while the session is live (the iPad's line with room for everything never folds).
    /// How long the unfolded bar stays when nobody uses it: long enough to look for a button – after five seconds it went from under the finger.
    static let foldsAfter: TimeInterval = 8

    private func scheduleHide() {
        hideTask?.cancel()
        guard phone || placement == .over || !padWide else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(Self.foldsAfter * 1_000_000_000))
            guard !Task.isCancelled, model.phase == .live, model.credentialPrompt == nil, model.certificatePrompt == nil else { return }
            if showDisplay || showSessions { return }
            withAnimation(.spring(duration: 0.3)) { model.controlsShown = false }
        }
    }


    // MARK: - words

    static func status(of model: SessionModel) -> String {
        switch model.phase {
        case .waiting, .connecting:
            switch model.deskPhase {
            case "password": return String(localized: "The other computer asks for its password…")
            case "waiting": return String(localized: "Waiting for the person at the other computer to allow it…")
            case "opening": return String(localized: "Allowed – the picture opens…")
            default: return String(localized: "Connecting…")
            }
        case .authenticating:
            return String(localized: "Signing in…")
        case .certificate:
            return String(localized: "Checking the certificate…")
        case .live:
            guard let sample = model.meter.latest else { return String(localized: "Connected") }
            let fps = Int((sample.sent ?? sample.shown).rounded())
            if let rtt = sample.latency {
                return String(localized: "Connected · \(fps) fps · \(Int(rtt.rounded())) ms")
            }
            return String(localized: "Connected · \(fps) fps")
        case .reconnecting(let attempt, let seconds):
            return seconds > 0 ? String(localized: "Attempt \(attempt), in \(seconds) s") : String(localized: "Attempt \(attempt)…")
        case .suspended:
            return String(localized: "Paused")
        case .ended:
            return endText(model.endReason)
        }
    }

    static func endText(_ reason: EndReason?) -> String {
        switch reason {
        case .none, .userClosed:
            return String(localized: "Disconnected.")
        case .remoteClosed(let message):
            return message.map { String(localized: "The remote computer ended the session: \($0)") }
                ?? String(localized: "The remote computer ended the session.")
        case .taken:
            return String(localized: "The session was taken over somewhere else.")
        case .authFailed(let message):
            if let message, let desk = deskText(message) { return desk }
            return message.map { String(localized: "The sign-in was refused: \($0)") } ?? String(localized: "The sign-in was refused.")
        case .certificateRejected:
            return String(localized: "The certificate was not trusted.")
        case .network(let message):
            return String(localized: "The connection broke: \(message)")
        case .signedOut:
            return String(localized: "The MatGate signed this device out.")
        case .error(let message):
            return deskText(message) ?? message
        }
    }

    /// The codes of a desk session (MatgateScreen's `DeskScreen`) in words (MatGate Desktop `DeniedText`).
    static func deskText(_ code: String) -> String? {
        switch code {
        case DeskScreen.deniedPrefix + DeskDeniedReasons.password:
            return String(localized: "The password was wrong. After three failed tries the other computer locks for 30 seconds.")
        case DeskScreen.deniedPrefix + DeskDeniedReasons.declined: return String(localized: "The access was declined at the other computer.")
        case DeskScreen.deniedPrefix + DeskDeniedReasons.busy: return String(localized: "This computer is being controlled by someone else right now.")
        case DeskScreen.deniedPrefix + DeskDeniedReasons.gone: return String(localized: "The other computer is no longer connected to the server.")
        case DeskScreen.deniedPrefix + DeskDeniedReasons.timeout: return String(localized: "Nobody answered at the other computer.")
        case DeskScreen.deniedPrefix + DeskDeniedReasons.viewUnsupported:
            return String(localized: "The other computer cannot do “View only”. Connect to control it.")
        case DeskScreen.errorPrefix + "noscreen": return String(localized: "The other computer does not share its screen.")
        case DeskScreen.errorPrefix + "cancelled": return String(localized: "The connection was canceled.")
        default:
            return code.hasPrefix(DeskScreen.deniedPrefix) ? String(localized: "The access was declined.") : nil
        }
    }

    /// What an agent says of its screen, in words (as MatGate Desktop).
    static func agentText(_ state: String?) -> String? {
        switch state {
        case AgentScreen.inputBlocked:
            return String(localized: "For mouse and keyboard: switch on “matgate-agent” on the Mac under Privacy & Security › Accessibility, then connect again.")
        case "unavailable": return String(localized: "The screen cannot be shown there right now.")
        case "nosound": return String(localized: "There is no sound from there.")
        default: return nil
        }
    }

    /// What a change of a desk session's mode means for the viewer (nil: the session began in it).
    static func deskModeText(_ reason: String?) -> String? {
        switch reason {
        case DeskModeReasons.granted: return String(localized: "Control allowed – you are controlling the computer now.")
        case DeskModeReasons.revoked: return String(localized: "The person at the other computer took control back – you are only watching now.")
        case DeskModeReasons.declined: return String(localized: "The person at the other computer declined control – you are still only watching.")
        case DeskModeReasons.timeout: return String(localized: "Nobody answered the request for control – you are still only watching.")
        case DeskModeReasons.unsupported: return String(localized: "This computer cannot be asked for control (an older program).")
        case DeskModeReasons.notAllowed: return String(localized: "You may only view this computer.")
        default: return nil
        }
    }

    static func statusColor(_ phase: SessionModel.Phase, latency: Double? = nil) -> Color {
        switch phase {
        case .live: return SessionMeter.tone(latency) == .poor ? .red : SessionMeter.tone(latency) == .fair ? .orange : .green
        case .ended: return .red
        case .suspended: return .gray
        default: return .orange
        }
    }

    /// Green, amber, red for text on the bar (the system's, readable light and dark); nil = the normal text.
    static func toneColour(_ tone: SessionMeter.Tone?) -> Color {
        switch tone {
        case .good: return .green
        case .fair: return .orange
        case .poor: return .red
        case nil: return .primary
        }
    }

    static func qualityName(_ quality: Quality) -> Text {
        switch quality {
        case .auto: return Text("Smooth")
        case .medium: return Text("Medium")
        case .low: return Text("Low data")
        case .fast: return Text("Fastest response")
        case .ultra: return Text("Ultra low (half the resolution)")
        }
    }

    /// As on Matgate's page: of a computer with an agent only the picture is fitted, unless its own resolution is to change (its words there, "Auflösung des
    /// PCs anpassen", left no room for the name of the line).
    static func resolutionName(_ resolution: String, agent: Bool = false) -> Text {
        switch resolution {
        case "native" where agent: return Text("Fit to window")
        case "auto" where agent: return Text("Adapt the PC")
        case "auto": return Text("Fit to window")
        case "native": return Text("As on the machine")
        default: return Text(verbatim: resolution.replacingOccurrences(of: "x", with: " × "))
        }
    }
}

/// The UIKit screen of a session in SwiftUI.
struct SessionCanvasView: UIViewRepresentable {
    let model: SessionModel
    /// The picture ends above the home indicator, not at the lower edge of the window.
    var aboveHomeIndicator = false

    func makeUIView(context: Context) -> SessionInputView {
        SessionInputView(model: model)
    }

    func updateUIView(_ view: SessionInputView, context: Context) {
        // read here, so SwiftUI calls again when they change
        _ = model.pointerMode
        _ = model.quality
        _ = model.keyboardShown
        _ = model.zoomResetToken
        _ = model.refocusToken
        _ = model.phase
        view.aboveHomeIndicator = aboveHomeIndicator
        view.refresh()
    }

    static func dismantleUIView(_ view: SessionInputView, coordinator: ()) {
        view.releaseEverything()
    }
}

/// The panel of the display, line by line the same as Matgate's page on a phone (its HtmlViews.PhoneCards.cs; owner 24.12.2026): resolution, the scale of
/// "fit to window" (a slider 25–300 %, steps 50–200 %), quality, the numbers in the picture and their corner, the bar, the sound, the safe area (the phone),
/// the keyboard's room, the whole picture.
struct DisplayPanel: View {
    let model: SessionModel
    let phone: Bool
    @Binding var barPlacement: String
    @Binding var safeArea: Bool
    @Binding var perfSize: String
    @Binding var perfCorner: String
    @Binding var keyboardFit: Bool
    let done: () -> Void
    @State private var slider: Double = 100
    /// The scale stands below the resolution "auto".
    @State private var showsScale = false
    @Environment(\.dynamicTypeSize) private var letters

    /// A phone held across is lower than the panel: there it scrolls (it was cut off at the top and the bottom, "Whole picture" out of reach).
    var body: some View {
        ViewThatFits(in: .vertical) {
            rows
            ScrollView { rows }
        }
        .frame(width: 356)
        .onAppear {
            slider = Double(model.scale)
            showsScale = model.resolution == "auto"
        }
        // Once the menu of the resolution has closed: a panel that grew under it kept it open on the iPad.
        .task(id: model.resolution) {
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { showsScale = model.resolution == "auto" }
        }
        .onChange(of: model.scale) { _, scale in slider = Double(scale) }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 2) {
            if model.monitors.list.count > 1 { monitor }
            if model.choosesResolution { size }
            others
        }
        .labelStyle(PanelLabelStyle())
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    /// Which monitor of a computer with an agent is shown.
    private var monitor: some View {
        row("Monitor", systemImage: "display.2", id: "monitor") {
            Picker(selection: Binding(get: { model.monitors.shown }, set: { model.showMonitor($0) })) {
                ForEach(model.monitors.list) { monitor in
                    Text(verbatim: "\(monitor.index + 1) · \(monitor.width) × \(monitor.height)").tag(monitor.index)
                }
                if model.monitors.offersAll { Text("All monitors").tag(ScreenMonitors.all) }
            } label: { EmptyView() }
        }
    }

    private var size: some View {
        Group {
            row("Resolution", systemImage: "aspectratio", id: "resolution") {
                Picker(selection: Binding(get: { model.resolution }, set: { model.setResolution($0) })) {
                    ForEach(model.resolutions, id: \.self) { resolution in
                        SessionScreen.resolutionName(resolution, agent: model.target.agent != nil).tag(resolution)
                    }
                } label: { EmptyView() }
            }

            if showsScale {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Scale", systemImage: "plus.magnifyingglass")
                        Spacer()
                        Text(verbatim: "\(Int(slider)) %")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("scaleValue")
                    }
                    .frame(minHeight: Self.line)
                    Slider(value: $slider, in: 25...300, step: 5) { editing in
                        if !editing { model.setScale(Int(slider)) }
                    }
                    .accessibilityIdentifier("scaleSlider")
                    Picker(selection: Binding(get: { model.scale }, set: { slider = Double($0); model.setScale($0) })) {
                        ForEach(SessionModel.scales, id: \.self) { step in
                            Text(verbatim: "\(step) %").tag(step)
                        }
                    } label: { EmptyView() }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("scaleSteps")
                    if model.desktopSize != .zero {
                        Text("Resolution of the computer: \(String(model.desktopSize.width)) × \(String(model.desktopSize.height))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.bottom, 8)
            }
        }
    }

    private var others: some View {
        Group {
            row("Quality", systemImage: "speedometer", id: "quality") {
                Picker(selection: Binding(get: { model.quality }, set: { model.setQuality($0) })) {
                    ForEach(model.qualities, id: \.self) { quality in
                        SessionScreen.qualityName(quality).tag(quality)
                    }
                } label: { EmptyView() }
            }
            row("Numbers in the picture", systemImage: "chart.xyaxis.line", id: "perfSize") {
                Picker(selection: $perfSize) {
                    ForEach(PerfSize.allCases, id: \.self) { size in
                        Text(size.title).tag(size.rawValue)
                    }
                } label: { EmptyView() }
            }
            if perfSize != PerfSize.off.rawValue {
                row("Corner", systemImage: "rectangle.portrait.inset.filled", id: "perfCorner") {
                    Picker(selection: $perfCorner) {
                        ForEach(PerfCorner.allCases, id: \.self) { corner in
                            Text(corner.title).tag(corner.rawValue)
                        }
                    } label: { EmptyView() }
                }
            }
            row("Bar", systemImage: "menubar.rectangle", id: "barPlacement") {
                Picker(selection: BarPlacement.binding($barPlacement)) {
                    ForEach(BarPlacement.allCases, id: \.self) { Text($0.title).tag($0) }
                } label: { EmptyView() }
            }
            if model.capabilities.contains(.sound) {
                Toggle(isOn: Binding(get: { model.soundOn }, set: { model.setSound($0) })) {
                    Label("Sound", systemImage: "speaker.wave.2")
                }
                .frame(minHeight: Self.line)
                .accessibilityIdentifier("soundToggle")
            }
            if phone {
                Toggle(isOn: $safeArea) {
                    Label("Safe area", systemImage: "rectangle.inset.filled")
                }
                .frame(minHeight: Self.line)
                .accessibilityIdentifier("safeAreaToggle")
            }
            Toggle(isOn: $keyboardFit) {
                Label("Fit to the keyboard", systemImage: "keyboard")
            }
            .frame(minHeight: Self.line)
            .accessibilityIdentifier("keyboardFitToggle")
            Button {
                model.resetZoom()
                done()
            } label: {
                Label("Whole picture", systemImage: "arrow.down.right.and.arrow.up.left")
                    .frame(maxWidth: .infinity, minHeight: Self.line, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("wholePicture")
        }
    }

    /// The height of a line, whatever it holds.
    private static let line: CGFloat = 38

    private func row<Content: View>(_ title: LocalizedStringKey, systemImage: String, id: String, @ViewBuilder _ content: () -> Content) -> some View {
        // one line each: a value that wrapped made the panel higher than the popover asked for, cut off above and below – with large letters the value below
        // its name, beside a long value that had no room
        let layout = letters.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 4))
        return layout {
            Label(title, systemImage: systemImage)
                .lineLimit(1)
            if !letters.isAccessibilitySize { Spacer(minLength: 0) }
            content()
                .pickerStyle(.menu)
                .lineLimit(1)
                .fixedSize()
                .padding(letters.isAccessibilitySize ? .leading : .trailing, letters.isAccessibilitySize ? 22 : -12)
                .accessibilityIdentifier(id)
        }
        .frame(minHeight: Self.line)
    }
}

/// The signs of the panel's lines in a column of their own, the names below each other.
private struct PanelLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            configuration.icon.frame(width: 24)
            configuration.title
        }
    }
}

extension BarPlacement {
    var title: LocalizedStringKey {
        switch self {
        case .over: return "Over the picture"
        case .beside: return "Beside the picture"
        }
    }

    @MainActor
    static func binding(_ raw: Binding<String>) -> Binding<BarPlacement> {
        Binding(get: { resolve(raw.wrappedValue, pad: UIDevice.current.userInterfaceIdiom == .pad) }, set: { raw.wrappedValue = $0.rawValue })
    }
}
