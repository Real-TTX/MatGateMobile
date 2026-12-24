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

    var body: some View {
        if let terminal = manager.terminal(session.id) {
            TerminalScreen(model: terminal, manager: manager, onLibrary: onLibrary, inWindow: inWindow)
                .id(session.id)
        } else if let model = manager.model(session.id) {
            SessionScreen(model: model, manager: manager, onLibrary: onLibrary, inWindow: inWindow)
                .id(session.id)
        } else {
            ContentUnavailableView("The session has ended", systemImage: "rectangle.slash")
        }
    }
}

struct SessionScreen: View {
    @Bindable var model: SessionModel
    let manager: SessionManager
    var onLibrary: (() -> Void)?
    var inWindow = false

    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var multipleWindows
    @State private var token = UUID()
    @State private var hideTask: Task<Void, Never>?
    /// The display panel is open: the bar stays.
    @State private var showDisplay = false
    /// The list of the sessions is open: the bar stays.
    @State private var showSessions = false
    @State private var visible = false
    /// What a change of a desk session's mode means, for a few seconds.
    @State private var deskToast: String?
    /// The picture keeps to the safe area (Settings › Bildschirm, the display menu).
    @AppStorage(Preferences.safeArea) private var safeArea = true
    /// The numbers in the picture (Settings › Bildschirm, the display menu).
    @AppStorage(Preferences.perfSize) private var perfSize = PerfSize.off.rawValue
    @AppStorage(Preferences.perfCorner) private var perfCorner = PerfCorner.topLeft.rawValue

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
        .onChange(of: model.deskModeReason) { _, reason in
            guard let text = Self.deskModeText(reason) else { return }
            withAnimation { deskToast = text }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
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
                SessionBarStrip(model: model, bar: bar, strip: strip, used: scheduleHide) { card(withFolded: false) }
            }
            // the one bar: never hidden, only folded (above the keyboard while it is up - lifted by itself, see below)
            SessionBarHost(model: model, bar: bar, placement: placement, topInset: barTop, used: scheduleHide) { card(withFolded: true) }
                .modifier(KeyboardLift(top: model.keyboardTop))
                .ignoresSafeArea(.container, edges: safeArea ? [] : [.horizontal])
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { insets = $0 }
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

    /// How far the numbers in an upper corner keep below the bar.
    private var perfTop: CGFloat {
        guard PerfCorner(rawValue: perfCorner)?.top == true else { return 0 }
        let line = placement == .beside && phone && strip == .line ? BarStrip.lineHeight : 0
        if model.controlsShown && (phone || placement == .over) { return line + (bar.layout.edge == .bottom && placement == .over ? 0 : 100) }
        return placement == .over && bar.layout.edge == .top ? 44 + barTop : line
    }

    /// What the unfolded bar holds in both places: the session – back to the library, its name and state, the others –, below it every action over the whole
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
                SessionNameLine(model: model)
                    .padding(.leading, onLibrary == nil ? 10 : 2)
                DeskModeLabel(model: model)
                if !inWindow && manager.sessions.count > 1 {
                    switchMenu
                }
                if withFolded {
                    BarFoldedButtons(model: model, bar: bar, narrow: true, used: scheduleHide)
                    BarUnfoldButton(model: model, upwards: bar.layout.edge == .bottom)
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

    /// The open sessions as a small panel, not a `Menu`: nobody is told when a menu is open, so the bar folded itself after its seconds and took the menu along
    /// from under the finger (22.12.2026).
    private var switchMenu: some View {
        Button {
            showSessions = true
        } label: {
            Image(systemName: "rectangle.on.rectangle")
                .font(BarStyle.symbol)
                .modifier(BarCell())
        }
        .buttonStyle(BarButtonStyle())
        .accessibilityLabel(Text("Switch session"))
        .accessibilityIdentifier("switchSession")
        .popover(isPresented: $showSessions) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(manager.sessions) { session in
                    Button {
                        showSessions = false
                        manager.presented = session.id
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .opacity(session.id == model.id ? 1 : 0)
                            Text(verbatim: session.target.name).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 16)
                        .frame(minWidth: 220, minHeight: BarCell.size)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(session.id == model.id ? .isSelected : [])
                }
            }
            .padding(.vertical, 8)
            .presentationCompactAdaptation(.popover)
        }
        .onChange(of: showSessions) { _, open in
            if !open { scheduleHide() }
        }
    }

    // MARK: - the iPad (and a window of its own)

    private var padBody: some View {
        VStack(spacing: 0) {
            if placement == .beside { padBar }
            // the keyboard does not shrink the picture by its height (it resized an "auto" desktop each time it came; 20 points still go –
            // docs/MATGATE.md › 8). The split view's detail reaches the bottom edge already: the safe area setting is the phone's.
            ZStack {
                screen
                    .ignoresSafeArea(.keyboard)
                    .overlay(alignment: (PerfCorner(rawValue: perfCorner) ?? .topLeft).alignment) {
                        perfOverlay?.padding(8).padding(.top, perfTop)
                    }
                SessionBarHost(model: model, bar: bar, placement: placement, used: scheduleHide) { card(withFolded: true) }
                    .modifier(KeyboardLift(top: model.keyboardTop))
            }
        }
        // black only behind the picture: painted into the safe areas it lay under the navigation bar and the floating sidebar of iPadOS 26, whose
        // glass then turned the whole window grey in the light appearance
        .background(Color.black, ignoresSafeAreaEdges: [])
        // as the phone: SwiftUI's keyboard area is left out (it kept the keyboard's height after it went), the bar lifts itself
        .ignoresSafeArea(.keyboard)
    }

    /// The iPad's one line above the picture – the only thing that takes space from it (owner 21.12.2026: "nur die obere Leiste verkleinert das Bild … nur
    /// eine Leiste, die sich halt verändert"): wide enough, the tabs and every action; else it changes – folded the tabs, the keyboard and paste,
    /// unfolded the actions in their place. Its height never changes, so the picture does not either.
    private var padBar: some View {
        let actions = padWide || model.controlsShown
        return HStack(spacing: 4) {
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
                displayMenu()
                newWindowButton
                toolButton("Disconnect", systemImage: "xmark", id: "disconnect", kind: .ends) {
                    manager.close(model.id)
                }
            }
            if !padWide {
                BarUnfoldButton(model: model, symbols: ("chevron.left", "chevron.right"))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: BarStrip.lineHeight)
        .frame(maxWidth: .infinity)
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
                SessionCanvasView(model: model)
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

    /// The display: a small panel (as the dialog of Matgate's page) – quality, resolution and, fitting the window, the scale in steps and on a
    /// slider; the numbers in the picture and their corner; the safe area (the phone); "the whole picture". A panel, not a menu: the bar stays while it is open (hiding the bar closed a menu under the finger).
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
            DisplayPanel(model: model, phone: phone, barPlacement: $barPlacement, safeArea: $safeArea, perfSize: $perfSize, perfCorner: $perfCorner) { showDisplay = false }
                .presentationCompactAdaptation(.popover)
                // on the glass alone the picture shone through the words
                .presentationBackground(.thickMaterial)
        }
        .onChange(of: showDisplay) { _, open in
            if !open { scheduleHide() }
        }
    }

    private var resolutions: [String] {
        let all = ConnectionForm.resolutions
        return all.contains(model.resolution) ? all : all + [model.resolution]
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
            return String(localized: "The other computer cannot do “View only” (an older program). Connect to control it instead.")
        case DeskScreen.errorPrefix + "noscreen": return String(localized: "The other computer does not share its screen.")
        case DeskScreen.errorPrefix + "cancelled": return String(localized: "The connection was canceled.")
        default:
            return code.hasPrefix(DeskScreen.deniedPrefix) ? String(localized: "The access was declined.") : nil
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
        case .auto: return Text("Automatic")
        case .medium: return Text("Medium")
        case .low: return Text("Low (slow networks)")
        case .fast: return Text("Fast (16 bits)")
        }
    }

    static func resolutionName(_ resolution: String) -> Text {
        switch resolution {
        case "auto": return Text("Fit to window")
        case "native": return Text("The computer's")
        default: return Text(verbatim: resolution.replacingOccurrences(of: "x", with: " × "))
        }
    }
}

/// The UIKit screen of a session in SwiftUI.
struct SessionCanvasView: UIViewRepresentable {
    let model: SessionModel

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
        view.refresh()
    }

    static func dismantleUIView(_ view: SessionInputView, coordinator: ()) {
        view.releaseEverything()
    }
}

/// The panel of the display (as Matgate's dialog): quality, resolution, the scale of "fit to window" (steps 50–200 %, a slider 25–300 %, as
/// Matgate's page), the numbers in the picture and their corner, the safe area (the phone), the whole picture.
struct DisplayPanel: View {
    let model: SessionModel
    let phone: Bool
    @Binding var barPlacement: String
    @Binding var safeArea: Bool
    @Binding var perfSize: String
    @Binding var perfCorner: String
    let done: () -> Void
    @State private var slider: Double = 100

    /// A phone held across is lower than the panel: there it scrolls (it was cut off at the top and the bottom, "Whole picture" out of reach).
    var body: some View {
        ViewThatFits(in: .vertical) {
            rows
            ScrollView { rows }
        }
        .frame(width: 356)
        .onAppear { slider = Double(model.scale) }
        .onChange(of: model.scale) { _, scale in slider = Double(scale) }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 14) {
            row("Quality", systemImage: "speedometer", id: "quality") {
                Picker(selection: Binding(get: { model.quality }, set: { model.setQuality($0) })) {
                    ForEach(Quality.allCases, id: \.self) { quality in
                        SessionScreen.qualityName(quality).tag(quality)
                    }
                } label: { EmptyView() }
            }
            row("Resolution", systemImage: "aspectratio", id: "resolution") {
                Picker(selection: Binding(get: { model.resolution }, set: { model.setResolution($0) })) {
                    ForEach(resolutions, id: \.self) { resolution in
                        SessionScreen.resolutionName(resolution).tag(resolution)
                    }
                } label: { EmptyView() }
            }

            if model.resolution == "auto" {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Scale", systemImage: "plus.magnifyingglass")
                        Spacer()
                        Text(verbatim: "\(Int(slider)) %")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("scaleValue")
                    }
                    HStack(spacing: 6) {
                        ForEach(SessionModel.scales, id: \.self) { step in
                            let chosen = model.scale == step
                            Button {
                                slider = Double(step)
                                model.setScale(step)
                            } label: {
                                Text(verbatim: "\(step)")
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                    .lineLimit(1)
                                    .fixedSize()
                                    .frame(maxWidth: .infinity, minHeight: 34)
                                    .foregroundStyle(chosen ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                                    .background(chosen ? AnyShapeStyle(MatTheme.gate) : AnyShapeStyle(.quaternary), in: Capsule())
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(verbatim: "\(step) %"))
                            .accessibilityAddTraits(model.scale == step ? .isSelected : [])
                            .accessibilityIdentifier("scale-\(step)")
                        }
                    }
                    Slider(value: $slider, in: 25...300, step: 5) { editing in
                        if !editing { model.setScale(Int(slider)) }
                    }
                    .accessibilityIdentifier("scaleSlider")
                    Text("Smaller: more room on the computer, everything smaller.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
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
            if phone {
                Toggle(isOn: $safeArea) {
                    Label("Safe area", systemImage: "rectangle.inset.filled")
                }
                .accessibilityIdentifier("safeAreaToggle")
            }
            Button {
                model.resetZoom()
                done()
            } label: {
                Label("Whole picture", systemImage: "arrow.down.right.and.arrow.up.left")
            }
            .accessibilityIdentifier("wholePicture")
        }
        .padding(20)
    }

    private func row<Content: View>(_ title: LocalizedStringKey, systemImage: String, id: String, @ViewBuilder _ content: () -> Content) -> some View {
        // one line each: a value that wrapped made the panel higher than the popover asked for, cut off above and below
        HStack(spacing: 4) {
            Label(title, systemImage: systemImage)
                .lineLimit(1)
            Spacer(minLength: 0)
            content()
                .pickerStyle(.menu)
                .lineLimit(1)
                .fixedSize()
                .padding(.trailing, -12)
                .accessibilityIdentifier(id)
        }
    }

    private var resolutions: [String] {
        let all = ConnectionForm.resolutions
        return all.contains(model.resolution) ? all : all + [model.resolution]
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
