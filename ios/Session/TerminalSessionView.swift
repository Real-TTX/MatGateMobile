import MatKit
import MatRemoteCore
import MatSSH
import SwiftTerm
import SwiftUI
import UIKit

/// A terminal as the library shows it (docs/MATGATE.md › 16), like `SessionScreen`: the phone's full screen with the bar a desktop has beside its picture
/// (`SessionBarStrip`; never over the terminal: its first line is text one wants to read), the iPad's detail with the tab strip of the open sessions, or a
/// window of its own. The terminal fills what the keyboard leaves free: its size in characters follows, and the server is told.
struct TerminalScreen: View {
    @State private var askingToClose = false
    @Bindable var model: TerminalModel
    let manager: SessionManager
    /// The cards of the open sessions are shown: the bar stays.
    @Binding var showSessions: Bool
    var onLibrary: (() -> Void)?
    var inWindow = false
    var onHome: (() -> Void)?

    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var multipleWindows
    @State private var token = UUID()
    @State private var visible = false
    /// The phone's safe area: where the bar goes (its lower edge with the keyboard, which the terminal's size follows).
    @State private var insets = EdgeInsets()
    @State private var hideTask: Task<Void, Never>?
    /// The keys stay without the keyboard (Settings › Tastatur, the same choice).
    @AppStorage(Preferences.keyBarAlways) private var keyBarAlways = false

    private var phone: Bool { onLibrary != nil }
    private var strip: BarStrip { .of(insets) }

    var body: some View {
        Group {
            if phone {
                phoneBody
            } else {
                VStack(spacing: 0) {
                    // one line, as a desktop's (`SessionScreen.padBar`): the tabs, then the terminal's few actions
                    HStack(spacing: 6) {
                        if let onHome { HomeButton(action: onHome) }
                        if !inWindow {
                            SessionTabStrip(manager: manager, selected: model.id)
                        }
                        toolbar
                    }
                    .modifier(PadLine())
                    .background(SwiftUI.Color(BarStyle.line))
                    screen
                }
                .background(SwiftUI.Color(white: 0.06), ignoresSafeAreaEdges: [])
            }
        }
        .onAppear {
            visible = true
            model.claim(token)
        }
        .onDisappear {
            visible = false
            model.release(token)
        }
        .onChange(of: model.owner) { _, owner in
            if owner == nil && visible { model.claim(token) }
        }
        .sheet(item: Binding(get: { model.credentialPrompt }, set: { if $0 == nil { model.answerCredentials(nil) } })) { prompt in
            CredentialSheet(prompt: prompt, name: model.name) { model.answerCredentials($0) }
        }
        .sheet(item: Binding(get: { model.passphrasePrompt }, set: { if $0 == nil { model.answerPassphrase(nil) } })) { prompt in
            PassphraseSheet(prompt: prompt, name: model.name) { model.answerPassphrase($0) }
        }
        .sheet(item: Binding(get: { model.hostKeyPrompt }, set: { if $0 == nil { model.answerHostKey(.cancel) } })) { prompt in
            HostKeySheet(prompt: prompt) { model.answerHostKey($0) }
        }
        .alert(Text("Disconnect “\(model.name)”?"), isPresented: $askingToClose) {
            Button("Disconnect", role: .destructive) { manager.close(model.id) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Running commands are ended.")
        }
        .alert(Text("Many sessions"), isPresented: Binding(get: { manager.capWarning != nil }, set: { if !$0 { manager.capWarning = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: manager.capWarning ?? "")
        }
    }

    // MARK: - the parts

    /// A shell ends with its connection: asked while it runs (a desktop goes on, so it is never asked for one).
    private func disconnect() {
        if model.phase == .live { askingToClose = true } else { manager.close(model.id) }
    }

    /// The phone's page: the terminal, and the bar a desktop has beside its picture – around the island, unfolded a card over the first lines.
    private var phoneBody: some View {
        ZStack(alignment: .top) {
            screen
                .simultaneousGesture(TapGesture().onEnded { fold() })
                .padding(.top, strip == .line ? BarStrip.lineHeight : 0)
            SessionBarStrip(shown: $model.controlsShown, strip: strip, keyboard: insets.bottom > 120, dot: Self.statusColor(model.phase),
                            sessions: SessionSwitchButton(manager: manager, open: $showSessions)) { width in
                toolButton(model.keyboardShown ? "Hide keyboard" : "Keyboard",
                           systemImage: model.keyboardShown ? "keyboard.chevron.compact.down" : "keyboard", id: "bar.keyboard",
                           kind: model.keyboardShown ? .on : .plain, width: width) {
                    model.keyboardShown.toggle()
                }
                BarPasteControl(receiver: model.terminalView)
                    .modifier(BarCell(width: width))
            } card: {
                barCard
            }
        }
        .modifier(SessionPage(insets: $insets))
        .background(SwiftUI.Color(BarStyle.surface))
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onChange(of: model.controlsShown) { _, shown in
            if shown { scheduleHide() }
        }
        .onChange(of: showSessions) { _, open in
            if !open { scheduleHide() }
        }
        .onDisappear { hideTask?.cancel() }
    }

    private func fold() {
        guard model.controlsShown else { return }
        withAnimation(.spring(duration: 0.3)) { model.controlsShown = false }
    }

    /// Unused it folds itself, as a desktop's.
    private func scheduleHide() {
        hideTask?.cancel()
        guard phone else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(SessionScreen.foldsAfter * 1_000_000_000))
            if !Task.isCancelled && !showSessions { fold() }
        }
    }

    /// The unfolded bar: the session above – back to the library, its name and state –, below it the terminal's actions, the end last and red.
    private var barCard: some View {
        VStack(spacing: 2) {
            HStack(spacing: 0) {
                toolButton("To the library", systemImage: "chevron.backward", id: "toLibrary") {
                    model.keyboardShown = false
                    onLibrary?()
                }
                statusLine
                Spacer(minLength: 0)
            }
            HStack(spacing: 0) {
                toolButton("Keys", systemImage: "command", id: "bar.keys", kind: keyBarAlways ? .on : .plain, width: .infinity) {
                    // the keys instead of the keyboard, which has them too
                    keyBarAlways.toggle()
                    if keyBarAlways { model.keyboardShown = false }
                }
                toolButton("Smaller text", systemImage: "textformat.size.smaller", id: "textSmaller", width: .infinity) {
                    model.setFontSize(model.fontSize - 1)
                }
                .disabled(model.fontSize <= TerminalModel.fontSizes.lowerBound)
                toolButton("Larger text", systemImage: "textformat.size.larger", id: "textLarger", width: .infinity) {
                    model.setFontSize(model.fontSize + 1)
                }
                .disabled(model.fontSize >= TerminalModel.fontSizes.upperBound)
                toolButton("Disconnect", systemImage: "xmark", id: "disconnect", kind: .ends, width: .infinity) {
                    disconnect()
                }
            }
            if !inWindow { AgentServices(target: model.target, look: .line, used: scheduleHide) }
        }
    }

    /// The iPad's actions, beside the tabs.
    private var toolbar: some View {
        HStack(spacing: 4) {
            statusLine
            Spacer(minLength: 0)
            toolButton(model.keyboardShown ? "Hide keyboard" : "Keyboard",
                       systemImage: model.keyboardShown ? "keyboard.chevron.compact.down" : "keyboard", id: "keyboard") {
                model.keyboardShown.toggle()
            }
            if !inWindow { AgentServices(target: model.target, look: .symbols) }
            textSizeMenu
            if multipleWindows && !inWindow && UIDevice.current.userInterfaceIdiom == .pad {
                toolButton("Open in new window", systemImage: "macwindow.badge.plus", id: "newWindow") {
                    openWindow(id: "session", value: model.id)
                }
            }
            toolButton("Disconnect", systemImage: "xmark", id: "disconnect", kind: .ends) {
                disconnect()
            }
        }
    }

    private var textSizeMenu: some View {
        Menu {
            Button {
                model.setFontSize(model.fontSize + 1)
            } label: {
                Label("Larger text", systemImage: "textformat.size.larger")
            }
            .disabled(model.fontSize >= TerminalModel.fontSizes.upperBound)
            Button {
                model.setFontSize(model.fontSize - 1)
            } label: {
                Label("Smaller text", systemImage: "textformat.size.smaller")
            }
            .disabled(model.fontSize <= TerminalModel.fontSizes.lowerBound)
            Text("Text size \(Int(model.fontSize)) pt")
        } label: {
            Image(systemName: "textformat.size")
                .font(BarStyle.symbol)
                .modifier(BarCell())
        }
        .buttonStyle(BarButtonStyle())
        .accessibilityLabel(Text("Text size"))
        .accessibilityIdentifier("textSize")
    }

    private func toolButton(_ title: LocalizedStringKey, systemImage: String, id: String, kind: BarButtonStyle.Kind = .plain, width: CGFloat = BarCell.size,
                            action: @escaping () -> Void) -> some View {
        Button {
            action()
            scheduleHide()
        } label: {
            Image(systemName: systemImage)
                .font(BarStyle.symbol)
                .modifier(BarCell(width: width, shares: width == .infinity))
        }
        .buttonStyle(BarButtonStyle(kind: kind))
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier(id)
    }

    /// The state; on the phone the name above it, as a desktop's (`SessionNameLine`) – the iPad's tabs say it already.
    private var statusLine: some View {
        VStack(alignment: .leading, spacing: 1) {
            if phone {
                Text(verbatim: model.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            HStack(spacing: 5) {
                Circle()
                    .fill(Self.statusColor(model.phase))
                    .frame(width: 8, height: 8)
                Text(model.title.isEmpty || model.phase != .live ? model.status : model.title)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.leading, onLibrary == nil ? 6 : 2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sessionStatus")
    }

    /// The terminal with what lies over it (connecting, the end).
    private var screen: some View {
        ZStack {
            SwiftUI.Color.clear
            if model.owner != token, model.owner != nil {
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
        .background {
            // the terminal ends at the keyboard by itself (`TerminalContainer`)
            ZStack {
                SwiftUI.Color(white: 0.06)
                if model.owner == token {
                    TerminalCanvas(model: model)
                        .padding(.horizontal, 4)
                }
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)
        }
    }

    @ViewBuilder
    private var overlay: some View {
        switch model.phase {
        case .waiting, .connecting, .authenticating, .hostKey:
            card {
                ProgressView()
                Text(model.status)
            }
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
            VStack {
                Spacer()
                HStack(spacing: 12) {
                    Image(systemName: "bolt.horizontal.circle")
                    Text(TerminalModel.endText(model.endReason))
                        .font(.footnote)
                        .accessibilityIdentifier("endReason")
                    Spacer(minLength: 0)
                    Button("Reconnect") { model.reconnect() }
                        .buttonStyle(.borderedProminent)
                        .tint(MatTheme.gate)
                        .accessibilityIdentifier("reconnect")
                    Button("Close") { manager.close(model.id) }
                        .buttonStyle(.bordered)
                }
                .lineLimit(1)
                .padding(14)
                .background(SwiftUI.Color(BarStyle.surface), in: RoundedRectangle(cornerRadius: BarStyle.radius, style: .continuous))
                .padding(12)
            }
        case .live:
            EmptyView()
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 12, content: content)
            .padding(24)
            .frame(maxWidth: 360)
            .background(SwiftUI.Color(BarStyle.surface), in: RoundedRectangle(cornerRadius: BarStyle.radius, style: .continuous))
            .padding(24)
    }

    static func statusColor(_ phase: TerminalModel.Phase) -> SwiftUI.Color {
        switch phase {
        case .live: return .green
        case .ended: return .red
        case .suspended: return .gray
        default: return .orange
        }
    }
}

/// The tabs in the iPad's one line above a session: every open session (desktops and terminals), the one shown marked.
struct SessionTabStrip: View {
    let manager: SessionManager
    let selected: String
    /// The terminal whose x was tapped while its shell runs.
    @State private var closing: SessionManager.Session?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(manager.sessions) { session in
                    let isSelected = session.id == selected
                    HStack(spacing: 6) {
                        Button {
                            manager.presented = session.id
                        } label: {
                            Label {
                                Text(verbatim: session.target.name)
                                    .lineLimit(1)
                            } icon: {
                                ProtocolSign(kind: session.target.protocolKind, size: 22)
                            }
                            .font(.subheadline.weight(isSelected ? .semibold : .regular))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("sessionTab")
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        Button {
                            if manager.terminal(session.id)?.phase == .live { closing = session } else { manager.close(session.id) }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        // the finger gets 44 points, the tab stays as high as it was; nothing of it over the name, a tap on its last letter closed the session
                        .padding(.vertical, -12)
                        .padding(.leading, -6)
                        .padding(.trailing, -14)
                        .accessibilityLabel(Text("Disconnect"))
                        .accessibilityIdentifier("closeTab")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(isSelected ? AnyShapeStyle(MatTheme.gate.opacity(0.18)) : AnyShapeStyle(.quaternary), in: Capsule())
                    .overlay {
                        if isSelected {
                            Capsule().strokeBorder(MatTheme.gateText.opacity(0.6), lineWidth: 1)
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("sessionTabs")
        .alert(Text("Disconnect “\(closing?.target.name ?? "")”?"), isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } })) {
            Button("Disconnect", role: .destructive) { if let closing { manager.close(closing.id) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Running commands are ended.")
        }
    }
}

// MARK: - the terminal in SwiftUI

/// The model's terminal view in a container of this view (the terminal moves between containers as views come and go).
struct TerminalCanvas: UIViewRepresentable {
    let model: TerminalModel

    func makeUIView(context: Context) -> TerminalContainer {
        TerminalContainer(model: model)
    }

    func updateUIView(_ view: TerminalContainer, context: Context) {
        _ = model.keyboardShown
        _ = model.phase
        _ = model.fontSize
        view.refresh()
    }

    static func dismantleUIView(_ view: TerminalContainer, coordinator: ()) {
        view.detach()
    }
}

final class TerminalContainer: UIView {
    let model: TerminalModel
    private var keyBar: TerminalKeyBarView?
    /// The terminal's "keyboard" while the key bar shows without it (Settings › Tastatur "Tastenleiste immer zeigen").
    private let emptyInput = UIView(frame: .zero)

    init(model: TerminalModel) {
        self.model = model
        super.init(frame: .zero)
        backgroundColor = UIColor(white: 0.06, alpha: 1)
        accessibilityIdentifier = "terminalScreen"
        isAccessibilityElement = false
        clipsToBounds = true
        let terminal = model.terminalView
        terminal.removeFromSuperview()
        terminal.translatesAutoresizingMaskIntoConstraints = false
        addSubview(terminal)
        // Down to the keyboard or to the row of keys alone, as UIKit knows them. SwiftUI keeps the height of before when only the row is there and the device is
        // turned: a quarter of an iPad stayed empty, on a phone the last lines were behind the keys (28.12.2026).
        keyboardLayoutGuide.usesBottomSafeArea = false
        NSLayoutConstraint.activate([
            terminal.topAnchor.constraint(equalTo: topAnchor), terminal.leadingAnchor.constraint(equalTo: leadingAnchor),
            terminal.trailingAnchor.constraint(equalTo: trailingAnchor), terminal.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor),
        ])
        let bar = TerminalKeyBarView(terminal: terminal, model: model)
        terminal.inputAccessoryView = bar
        keyBar = bar
        NotificationCenter.default.addObserver(self, selector: #selector(defaultsChanged), name: UserDefaults.didChangeNotification, object: nil)
    }

    private var keyBarAlways = UserDefaults.standard.bool(forKey: Preferences.keyBarAlways)

    @objc private func defaultsChanged() {
        let always = UserDefaults.standard.bool(forKey: Preferences.keyBarAlways)
        guard always != keyBarAlways else { return }
        DispatchQueue.main.async { [weak self] in
            self?.keyBarAlways = always
            self?.refresh()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 20, bounds.height > 20 else { return }
        model.viewLaidOut()
        // after SwiftTerm laid itself out (the next turn)
        DispatchQueue.main.async { [model] in model.syncSize() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { refresh() }
    }

    func refresh() {
        keyBar?.refresh()
        // the keyboard on or off in the NEXT turn: a first responder changed inside SwiftUI's update (updateUIView) makes SwiftUI update its
        // responder graph re-entrantly – an endless AttributeGraph cycle (seen after "Trennen")
        guard !responderChangeQueued else { return }
        responderChangeQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.responderChangeQueued = false
            let terminal = self.model.terminalView
            guard terminal.superview === self, self.window != nil else { return }
            let wantsKeyboard = self.model.keyboardShown && self.model.phase != .ended
            // the key bar always: the terminal stays first responder, its "keyboard" an empty view while the keyboard is off – iOS lays the
            // bar out at the bottom edge or on the keyboard, after a turn of the device too
            let wantsBar = wantsKeyboard || (self.keyBarAlways && self.model.phase != .ended)
            let input: UIView? = wantsKeyboard ? nil : (wantsBar ? self.emptyInput : nil)
            if terminal.inputView !== input {
                terminal.inputView = input
                if terminal.isFirstResponder { terminal.reloadInputViews() }
            }
            if wantsBar && !terminal.isFirstResponder {
                terminal.becomeFirstResponder()
            } else if !wantsBar && terminal.isFirstResponder {
                terminal.resignFirstResponder()
            }
        }
    }

    private var responderChangeQueued = false

    /// The view goes: the terminal leaves it in the next turn (not inside SwiftUI's update – see `refresh`); a container that went with it took
    /// the terminal out of the window already.
    func detach() {
        DispatchQueue.main.async { [model, weak self] in
            guard let self, model.terminalView.superview === self else { return }
            model.terminalView.removeFromSuperview()
        }
    }
}

// MARK: - the key bar

/// The keys a touch keyboard lacks for a shell, the terminal's `inputAccessoryView`: Esc, Tab, Ctrl and Alt (sticky: with the next key – SwiftTerm's
/// modifiers), the arrows, | ~ / -, Home/End, PgUp/PgDn, F1–F12 on a second page of the phone, "Einfügen" (iOS's paste control: no question) and
/// hiding the keyboard. One scrolling row; an iPad shows every key.
final class TerminalKeyBarView: UIInputView {
    private weak var terminal: MatTerminalView?
    private weak var model: TerminalModel?
    private let wide = UIDevice.current.userInterfaceIdiom == .pad
    private var page = 0
    private let stack = UIStackView()
    private let pageButton = UIButton(configuration: .plain())
    private var ctrlButton: UIButton?
    private var altButton: UIButton?
    private var observers: [NSObjectProtocol] = []

    static let rowHeight: CGFloat = 46

    init(terminal: MatTerminalView, model: TerminalModel) {
        self.terminal = terminal
        self.model = model
        super.init(frame: CGRect(x: 0, y: 0, width: 375, height: Self.rowHeight + 8), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        autoresizingMask = .flexibleHeight
        accessibilityIdentifier = "keyBar"

        let background = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
        background.frame = bounds
        background.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(background)

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.spacing = 5
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        var trailing: [UIView] = [pasteControl(), hideButton()]
        if !wide {
            configure(pageButton, symbol: "ellipsis.circle", label: String(localized: "More keys"))
            pageButton.accessibilityIdentifier = "key.page"
            pageButton.addAction(UIAction { [weak self] _ in self?.switchPage() }, for: .primaryActionTriggered)
            trailing.insert(pageButton, at: 0)
        }
        let tools = UIStackView(arrangedSubviews: trailing)
        tools.spacing = 2
        tools.setContentHuggingPriority(.required, for: .horizontal)
        tools.setContentCompressionResistancePriority(.required, for: .horizontal)
        let line = UIStackView(arrangedSubviews: [scroll, tools])
        line.spacing = 4
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 6),
            line.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -6),
            line.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            line.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            scroll.heightAnchor.constraint(equalToConstant: Self.rowHeight - 4),
        ])
        build()

        // SwiftTerm lets a sticky modifier go after the next key: the buttons follow
        for name in [Notification.Name.terminalViewControlModifierReset, .terminalViewMetaModifierReset] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: terminal, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: Self.rowHeight + 8)
    }

    private struct Item {
        let id: String
        let label: String
        let title: String
        let key: TerminalKey?
    }

    private static var mainItems: [Item] {
        [
            Item(id: "esc", label: "Esc", title: "Escape", key: .escape),
            Item(id: "tab", label: "Tab", title: "Tab", key: .tab),
            Item(id: "ctrl", label: "Ctrl", title: String(localized: "Control"), key: nil),
            Item(id: "alt", label: "Alt", title: "Alt", key: nil),
            Item(id: "left", label: "←", title: String(localized: "Left"), key: .left),
            Item(id: "down", label: "↓", title: String(localized: "Down"), key: .down),
            Item(id: "up", label: "↑", title: String(localized: "Up"), key: .up),
            Item(id: "right", label: "→", title: String(localized: "Right"), key: .right),
            Item(id: "pipe", label: "|", title: "|", key: .text("|")),
            Item(id: "tilde", label: "~", title: "~", key: .text("~")),
            Item(id: "slash", label: "/", title: "/", key: .text("/")),
            Item(id: "dash", label: "-", title: "-", key: .text("-")),
        ]
    }

    private static var moreItems: [Item] {
        [
            Item(id: "home", label: String(localized: "Home"), title: String(localized: "Home"), key: .home),
            Item(id: "end", label: String(localized: "End"), title: String(localized: "End"), key: .end),
            Item(id: "pageup", label: String(localized: "PgUp"), title: String(localized: "Page up"), key: .pageUp),
            Item(id: "pagedown", label: String(localized: "PgDn"), title: String(localized: "Page down"), key: .pageDown),
            Item(id: "del", label: String(localized: "Del"), title: String(localized: "Delete forward"), key: .delete),
        ] + (1...12).map { Item(id: "f\($0)", label: "F\($0)", title: "F\($0)", key: .function($0)) }
    }

    private func build() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        ctrlButton = nil
        altButton = nil
        let items = wide ? Self.mainItems + Self.moreItems : (page == 0 ? Self.mainItems : Self.moreItems)
        for item in items {
            let button = UIButton(configuration: KeyButtonStyle.keyConfiguration(item.label))
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 38).isActive = true
            // the row scrolls: a key keeps its width (squeezed, "Esc" broke into two lines)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.titleLabel?.numberOfLines = 1
            button.accessibilityLabel = item.title
            button.accessibilityIdentifier = "key." + item.id
            switch item.id {
            case "ctrl":
                ctrlButton = button
                button.addAction(UIAction { [weak self] _ in self?.toggle(control: true) }, for: .primaryActionTriggered)
            case "alt":
                altButton = button
                button.addAction(UIAction { [weak self] _ in self?.toggle(control: false) }, for: .primaryActionTriggered)
            default:
                if let key = item.key {
                    button.addAction(UIAction { [weak self] _ in self?.press(key) }, for: .primaryActionTriggered)
                }
            }
            stack.addArrangedSubview(button)
        }
        refresh()
    }

    private func press(_ key: TerminalKey) {
        UIDevice.current.playInputClick()
        terminal?.sendKey(key)
        if case .text = key {} else {
            // SwiftTerm drops a sticky modifier only after text it typed itself
            terminal?.controlModifier = false
            terminal?.metaModifier = false
        }
        refresh()
    }

    private func toggle(control: Bool) {
        guard let terminal else { return }
        if control {
            terminal.controlModifier.toggle()
        } else {
            terminal.metaModifier.toggle()
        }
        refresh()
    }

    private func switchPage() {
        page = page == 0 ? 1 : 0
        build()
    }

    func refresh() {
        for (button, on, label) in [(ctrlButton, terminal?.controlModifier ?? false, "Ctrl"), (altButton, terminal?.metaModifier ?? false, "Alt")] {
            guard let button else { continue }
            button.configuration = KeyButtonStyle.keyConfiguration(label, on: on)
            button.isSelected = on
            button.accessibilityTraits = on ? [.button, .selected] : [.button]
        }
        pageButton.configuration?.image = UIImage(systemName: page == 0 ? "ellipsis.circle" : "ellipsis.circle.fill",
                                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        let keyboardUp = model?.keyboardShown ?? true
        keyboardButton.configuration?.image = UIImage(systemName: keyboardUp ? "keyboard.chevron.compact.down" : "keyboard",
                                                      withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        keyboardButton.accessibilityLabel = keyboardUp ? String(localized: "Hide keyboard") : String(localized: "Show keyboard")
    }

    /// Hides the keyboard – and with the key bar always shown (no keyboard under it) brings it back.
    private let keyboardButton = UIButton(configuration: .plain())

    private func pasteControl() -> UIView {
        // opaque: a translucent colour came out dark grey under the light keyboard
        let paste = BarPasteView(surface: .systemGray5, receiver: terminal, identifier: "key.paste")
        paste.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            paste.widthAnchor.constraint(equalToConstant: 40),
            paste.heightAnchor.constraint(equalToConstant: 36),
        ])
        return paste
    }

    private func hideButton() -> UIView {
        let hide = keyboardButton
        configure(hide, symbol: "keyboard.chevron.compact.down", label: String(localized: "Hide keyboard"))
        hide.accessibilityIdentifier = "key.hideKeyboard"
        // one button for the bar's life, built into every page: the action by its identifier replaces itself instead of piling up
        hide.addAction(UIAction(identifier: UIAction.Identifier("toggleKeyboard")) { [weak self] _ in self?.model?.keyboardShown.toggle() },
                       for: .primaryActionTriggered)
        return hide
    }

    private func configure(_ button: UIButton, symbol: String, label: String) {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        configuration.baseForegroundColor = .label
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 7, bottom: 6, trailing: 7)
        button.configuration = configuration
        button.accessibilityLabel = label
    }
}

// MARK: - the sheets

/// The passphrase of the connection's key ("Im Schlüsselbund speichern" keeps it on this device). Cancel leaves the key out: the password may still do.
struct PassphraseSheet: View {
    let prompt: TerminalModel.PassphrasePrompt
    let name: String
    let answer: ((passphrase: String, remember: Bool)?) -> Void

    @State private var passphrase = ""
    @State private var remember = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Passphrase", text: $passphrase)
                        .textContentType(.password)
                        .focused($focused)
                        .submitLabel(.go)
                        .onSubmit(send)
                        .accessibilityIdentifier("passphrase")
                } header: {
                    Text(verbatim: name)
                } footer: {
                    if prompt.failed {
                        Text("The passphrase does not open the key.")
                            .foregroundStyle(.red)
                    } else if !prompt.keyName.isEmpty {
                        Text("The key \(prompt.keyName) is protected by a passphrase.")
                    } else {
                        Text("The key is protected by a passphrase.")
                    }
                }
                Section {
                    Toggle("Save passphrase", isOn: $remember)
                        .accessibilityIdentifier("passphraseRemember")
                } footer: {
                    Text("In the keychain of this device; it never leaves it.")
                }
            }
            .navigationTitle("Key")
            .navigationBarTitleDisplayMode(.inline)
            .solidBar()
            .toolbar {
                FittingTitle(title: Text("Key"))
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { answer(nil) }
                        .accessibilityIdentifier("passphraseCancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Unlock", action: send)
                        .disabled(passphrase.isEmpty)
                        .accessibilityIdentifier("passphraseSend")
                }
            }
            .gatePage()
        }
        .onAppear { focused = true }
        .tint(MatTheme.gateText)
    }

    private func send() {
        guard !passphrase.isEmpty else { return }
        answer((passphrase, remember))
    }
}

/// An SSH host key this device does not know (trust on first use, as a certificate: "Vertrauen", "Nur diesmal", "Abbrechen"), or – a blocking red
/// warning – another key than the one trusted before at this address. The fingerprint as OpenSSH writes it, to compare with `ssh-keygen -lf` on
/// the server.
struct HostKeySheet: View {
    let prompt: TerminalModel.HostKeyPrompt
    let answer: (SessionModel.CertificateAnswer) -> Void

    private var key: SSHHostKey { prompt.key }

    private var changed: Bool {
        if case .changed = prompt.kind { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Label {
                            Group {
                                if changed {
                                    Text("The host key has changed")
                                } else {
                                    Text("Unknown host key")
                                }
                            }
                            .font(.headline)
                        } icon: {
                            Image(systemName: changed ? "exclamationmark.octagon.fill" : "key.horizontal")
                                .foregroundStyle(changed ? .red : .orange)
                        }
                        if changed {
                            Text("This server’s host key has changed. Someone could be listening in. Only go on if you know why.")
                                .foregroundStyle(.red)
                        } else {
                            Text("Trust this server only if the fingerprint is right (ssh-keygen -lf on the server shows it).")
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Host key") {
                    row("Address", KnownHosts.key(host: key.host, port: key.port))
                    row("Type", key.algorithmName)
                    row("Fingerprint", key.fingerprint, monospaced: true)
                    if case .changed(let previous) = prompt.kind {
                        row("Trusted before", KnownHosts.sshDisplay(previous), monospaced: true)
                    }
                }

                Section {
                    Button(role: .cancel) {
                        answer(.cancel)
                    } label: {
                        Text("Cancel")
                            .frame(maxWidth: .infinity)
                            .fontWeight(.semibold)
                    }
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                    .accessibilityIdentifier("certificateCancel")
                    if changed {
                        Button(role: .destructive) {
                            answer(.trust)
                        } label: {
                            Text("Trust the new host key")
                                .frame(maxWidth: .infinity)
                        }
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                        .accessibilityIdentifier("certificateTrustNew")
                    } else {
                        Button {
                            answer(.trust)
                        } label: {
                            Text("Trust")
                                .frame(maxWidth: .infinity)
                        }
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                        .accessibilityIdentifier("certificateTrust")
                        Button {
                            answer(.once)
                        } label: {
                            Text("Only this time")
                                .frame(maxWidth: .infinity)
                        }
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                        .accessibilityIdentifier("certificateOnce")
                    }
                }
            }
            .navigationTitle(changed ? Text("Warning") : Text("Host key"))
            .navigationBarTitleDisplayMode(.inline)
            .solidBar()
            .gatePage()
        }
        .questionSheet()
        .interactiveDismissDisabled(changed)
        .tint(changed ? .red : MatTheme.gateText)
    }

    private func row(_ title: LocalizedStringKey, _ value: String, monospaced: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(verbatim: value)
                .font(monospaced ? .footnote.monospaced() : .body)
                .textSelection(.enabled)
        }
    }
}
