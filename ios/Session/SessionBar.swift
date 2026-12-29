import MatKit
import MatRemoteCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The session bar (docs/MATGATE.md › 7; owner 21.12.2026: "jetzt haben wir zwei Leisten … ich dachte man nimmt die obere"): the ONE bar of a desktop
/// session. Folded it has three buttons – unfold, and by default the keyboard and paste – half transparent; unfolded it has what the toolbar had
/// (library, sessions, the state, display, disconnect) and the actions of the session (keys, clipboard, pointer, whole picture, Strg+Alt+Entf), and folds
/// itself again when nobody uses it. Two placements (`BarPlacement`): over the picture (draggable to any edge) or beside it – on a phone in the space
/// around the Dynamic Island (or the notch), which the picture does not use anyway; a phone without one gives it a line of its own.
@MainActor
@Observable
final class SessionBarState {
    enum Panel: Equatable { case keys, clipboard }

    /// The keys or the clipboard's card, open from the bottom.
    var panel: Panel?
    var tall = false
    var customizing = false
    /// What a button just did, for a moment – where the picture itself does not show it (the pointer's way, Strg+Alt+Entf).
    private(set) var said: String?
    @ObservationIgnored private var saying: Task<Void, Never>?

    func say(_ text: String) {
        saying?.cancel()
        withAnimation { said = text }
        saying = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if !Task.isCancelled { withAnimation { self?.said = nil } }
        }
    }
    var layout = SessionBarLayout.load(.standard) {
        didSet { if layout != oldValue { layout.save(.standard) } }
    }
}

/// Where the bar beside the picture sits on the phone.
enum BarStrip: Equatable {
    /// Upright, the safe area above the picture: left and right of the island.
    case earsTop(CGFloat)
    /// Held across, the safe area at the leading side: above and below the island.
    case earsLeading(CGFloat)
    /// No island: a line of its own above the picture.
    case line

    static let lineHeight: CGFloat = 44
    /// The island (126 points) with air.
    static let islandGap: CGFloat = 134
    /// Upright, what a safe area this high keeps free in its middle: the island, or the wider notch of the older Face ID phones (their area is lower).
    static func gap(_ height: CGFloat) -> CGFloat { height >= 55 ? islandGap : 200 }

    static func of(_ insets: EdgeInsets) -> BarStrip {
        if insets.top >= 44 { return .earsTop(insets.top) }
        if insets.leading >= 44 { return .earsLeading(insets.leading) }
        return .line
    }

    /// The edges the picture may fill when the safe area is off: never the bar's.
    var free: Edge.Set {
        switch self {
        case .earsTop: return [.horizontal, .bottom]
        case .earsLeading: return [.top, .bottom, .trailing]
        case .line: return [.horizontal, .bottom]
        }
    }
}

/// The phone's page of a session, and its safe area, which says where the bar goes (`BarStrip`). The page is exactly as large as the room it is given, never
/// as large as what it holds: a bar and a card higher than the room pushed the page into the safe area, the safe area measured there gave the bar another
/// height, that one moved the page again – while a phone was turned with the keyboard up this never ended and the app hung (28.12.2026).
struct SessionPage: ViewModifier {
    @Binding var insets: EdgeInsets

    func body(content: Content) -> some View {
        content
            // with a smallest size too: with the largest alone a frame grows with what it holds
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
            .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { insets = $0 }
    }
}

// MARK: - the buttons

/// The place of a button in the bar: 44 points where there is room (what a finger hits), all of it touched, not only the symbol. The owner, 22.12.2026: "die
/// Buttons funktionieren teilweise nicht" – they were 36 to 40 points, and iOS's paste button took less than that.
struct BarCell: ViewModifier {
    static let size: CGFloat = 44
    var width: CGFloat = size
    /// It shares the line with its neighbours: eight of them fit the smallest iPhone.
    var shares = false

    func body(content: Content) -> some View {
        Group {
            if shares {
                content.frame(minWidth: 30, maxWidth: width, minHeight: Self.size, maxHeight: Self.size)
            } else {
                content.frame(width: width, height: Self.size)
            }
        }
        .contentShape(Rectangle())
    }
}

/// Back to Home from the iPad's session, which has the whole screen; the session goes on.
struct HomeButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "house")
                .font(BarStyle.symbol)
                .modifier(BarCell())
        }
        .buttonStyle(BarButtonStyle())
        .accessibilityLabel(Text(verbatim: "Home"))
        .accessibilityIdentifier("toHome")
    }
}

/// The iPad's one line above a session: its height, and at its start clear of the buttons of a window (iPadOS 26: a window that does not fill the screen
/// has them in its upper corner).
struct PadLine: ViewModifier {
    func body(content: Content) -> some View {
        Group {
            if #available(iOS 26.0, *) {
                content.containerCornerOffset(.leading, sizeToFit: true)
            } else {
                content
            }
        }
        .padding(.horizontal, 10)
        .frame(height: BarStrip.lineHeight)
        .frame(maxWidth: .infinity)
    }
}

/// The button that unfolds and folds the bar.
struct BarUnfoldButton: View {
    @Binding var shown: Bool
    /// The bar sits at the bottom: it unfolds upwards.
    var upwards = false
    var width: CGFloat = BarCell.size
    /// Its symbols folded and unfolded, when it does not unfold up or down.
    var symbols: (String, String)?

    var body: some View {
        Button {
            withAnimation(.spring(duration: 0.3)) { shown.toggle() }
        } label: {
            Image(systemName: symbol)
                .font(BarStyle.symbol)
                // one arrow that turns over, not two that change places
                .rotationEffect(.degrees(symbols == nil && shown ? 180 : 0))
                .modifier(BarCell(width: width))
        }
        .buttonStyle(BarButtonStyle())
        .accessibilityLabel(shown ? Text("Smaller") : Text("Show the toolbar"))
        .accessibilityIdentifier("bar.menu")
    }

    private var symbol: String {
        if let symbols { return shown ? symbols.1 : symbols.0 }
        return upwards ? "chevron.up" : "chevron.down"
    }
}

/// One action of the bar.
struct BarSlotButton: View {
    let slot: BarSlot
    @Bindable var model: SessionModel
    let bar: SessionBarState
    var width: CGFloat = BarCell.size
    var shares = false
    /// It was used: the bar stays unfolded a while longer.
    var used: () -> Void = {}

    var body: some View {
        switch slot {
        case .none:
            EmptyView()
        case .paste:
            // iOS's own button: it hands over the clipboard without the question "Allow paste?" – in the bar's own colours (`pasteSurface`) it looks like the others
            BarPasteControl(pictures: model.canPastePictures) { providers in
                Task { @MainActor in
                    if let word = await model.paste(providers) { bar.say(word) }
                }
                used()
            }
            .modifier(BarCell(width: width, shares: shares))
        default:
            Button {
                perform()
                used()
            } label: {
                Image(systemName: symbol)
                    .font(BarStyle.symbol)
                    .modifier(BarCell(width: width, shares: shares))
            }
            .buttonStyle(BarButtonStyle(kind: slot == .keyboard && model.keyboardShown ? .on : .plain))
            // the picture is whole already: said by its look, not by a button that does nothing
            .disabled(slot == .wholePicture && !model.zoomed)
            .opacity(slot == .wholePicture && !model.zoomed ? 0.35 : 1)
            .accessibilityLabel(Text(title))
            .accessibilityIdentifier("bar." + slot.rawValue)
        }
    }

    private func perform() {
        switch slot {
        case .keyboard: model.keyboardShown.toggle()
        case .keys: open(.keys)
        case .clipboard: open(.clipboard)
        case .pointer:
            model.pointerMode = model.pointerMode == .touchpad ? .direct : .touchpad
            bar.say(model.pointerMode == .touchpad ? String(localized: "Touchpad") : String(localized: "Direct touch"))
        case .wholePicture: model.resetZoom()
        case .secureAttention:
            model.secureAttention()
            bar.say(String(localized: "Ctrl+Alt+Del"))
        case .paste, .none: break
        }
    }

    private func open(_ panel: SessionBarState.Panel) {
        withAnimation(.spring(duration: 0.3)) {
            bar.panel = bar.panel == panel ? nil : panel
            if bar.panel != nil { model.controlsShown = false }
        }
        if bar.panel == nil { model.refocusKeyboard() }
    }

    private var symbol: String {
        switch slot {
        case .keyboard: return model.keyboardShown ? "keyboard.chevron.compact.down" : "keyboard"
        case .paste: return "doc.on.clipboard"
        case .keys: return "command"
        case .clipboard: return "list.clipboard"
        case .pointer: return model.pointerMode == .touchpad ? "rectangle.and.hand.point.up.left" : "hand.point.up.left"
        case .wholePicture: return "arrow.down.right.and.arrow.up.left"
        case .secureAttention: return "lock.shield"
        case .none: return ""
        }
    }

    private var title: String {
        slot == .keyboard && model.keyboardShown ? String(localized: "Hide keyboard") : Self.title(slot)
    }

    /// What an action does, in words ("Anpassen" lists them).
    static func title(_ slot: BarSlot) -> String {
        switch slot {
        case .keyboard: return String(localized: "Keyboard")
        case .paste: return String(localized: "Paste")
        case .keys: return String(localized: "Keys")
        case .clipboard: return String(localized: "Clipboard")
        case .pointer: return String(localized: "Mouse / touch")
        case .wholePicture: return String(localized: "Whole picture")
        case .secureAttention: return String(localized: "Ctrl+Alt+Del")
        case .none: return String(localized: "Nothing")
        }
    }
}

/// The two chosen buttons of the folded bar; watching only: what the session is, and – a desk session that may – "Steuerung anfordern".
struct BarFoldedButtons: View {
    @Bindable var model: SessionModel
    let bar: SessionBarState
    var width: CGFloat = BarCell.size
    var shares = false
    /// No room for words (beside the island, upright at a side).
    var narrow = false
    var used: () -> Void = {}

    var body: some View {
        if model.isWatchOnly {
            let words = model.target.kind == .desk ? String(localized: "View only") : String(localized: "Watch only")
            Group {
                if narrow {
                    Image(systemName: "eye").modifier(BarCell(width: width, shares: shares))
                } else {
                    Label(words, systemImage: "eye").font(.subheadline.weight(.medium)).padding(.horizontal, 8).frame(height: 40)
                }
            }
            .accessibilityLabel(Text(verbatim: words))
            .accessibilityIdentifier("bar.watching")
            if model.canRequestControl {
                Button { model.requestControl() } label: {
                    Group {
                        if narrow {
                            Image(systemName: "hand.raised").frame(width: width, height: 34)
                        } else {
                            Label("Request control", systemImage: "hand.raised").font(.subheadline.weight(.semibold)).padding(.horizontal, 12).frame(height: 34)
                        }
                    }
                    .background(MatTheme.gate, in: Capsule())
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Request control"))
                .accessibilityIdentifier("bar.requestControl")
            } else if model.controlRequested {
                Image(systemName: "hourglass").modifier(BarCell(width: width, shares: shares)).accessibilityLabel(Text("Asked…"))
            }
        } else {
            BarSlotButton(slot: bar.layout.left, model: model, bar: bar, width: width, shares: shares, used: used)
            BarSlotButton(slot: bar.layout.right, model: model, bar: bar, width: width, shares: shares, used: used)
        }
    }
}

/// The actions the folded bar does not show.
struct BarMoreButtons: View {
    @Bindable var model: SessionModel
    let bar: SessionBarState
    var width: CGFloat = .infinity
    var used: () -> Void = {}

    var body: some View {
        ForEach(slots, id: \.self) { slot in
            BarSlotButton(slot: slot, model: model, bar: bar, width: width, shares: true, used: used)
        }
    }

    private var slots: [BarSlot] {
        if model.isWatchOnly { return [.wholePicture] }
        let attention = model.capabilities.contains(.secureAttention) || model.target.protocolKind == .rdp
        return bar.layout.others.filter { $0 != .secureAttention || attention }
    }
}

// MARK: - beside the picture

/// The bar's own buttons for VoiceOver and the tests. The card unfolded beside them stays outside: a container keeps the size it had before the bar unfolded,
/// and everything in the card was the remote picture's to VoiceOver (24.12.2026; a finger was not concerned).
private struct BarContainer: ViewModifier {
    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("sessionBar")
    }
}

/// The bar beside the picture on the phone: around the island, or a line of its own – a surface as the app's cards, light and dark. Unfolded the same surface
/// grows over the picture; it is one piece, not a second bar below the first. A desktop's and a terminal's: what it says and holds is the session's.
struct SessionBarStrip<Folded: View, Card: View>: View {
    @Binding var shown: Bool
    let strip: BarStrip
    /// The device's keyboard is up.
    var keyboard = false
    /// The state: its colour, and a word beside it where there is room (the latency).
    let dot: Color
    var word: String?
    /// The open sessions, beside the arrow.
    let sessions: SessionSwitchButton
    /// The two buttons of the folded bar, as wide as told.
    @ViewBuilder let folded: (_ width: CGFloat) -> Folded
    /// What it holds unfolded, below its own buttons (`SessionScreen.card`).
    @ViewBuilder let card: () -> Card

    /// Two buttons beside the island: 44 points each, on a narrower phone (the wide notch) 40.
    private static var beside: CGFloat { min(UIScreen.main.bounds.width, UIScreen.main.bounds.height) >= 400 ? BarCell.size : 40 }

    var body: some View {
        Group {
            switch strip {
            case .earsTop(let height):
                fromAbove {
                    HStack(spacing: 0) {
                        HStack(spacing: 0) {
                            BarUnfoldButton(shown: $shown, width: Self.beside)
                            sessions.wide(Self.beside)
                            state
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Color.clear.frame(width: BarStrip.gap(height), height: 1)
                        HStack(spacing: 0) {
                            folded(Self.beside)
                        }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .padding(.horizontal, Self.beside < BarCell.size ? 0 : 10)
                    .frame(height: height)
                }
                .ignoresSafeArea(.container, edges: .top)
            case .earsLeading(let width):
                fromTheSide(width)
                    .ignoresSafeArea(.container, edges: [.leading, .vertical])
            case .line:
                fromAbove {
                    HStack(spacing: 0) {
                        BarUnfoldButton(shown: $shown)
                        sessions
                        state
                        Spacer(minLength: 0)
                        folded(BarCell.size)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: BarStrip.lineHeight)
                }
            }
        }
        .environment(\.pasteSurface, BarStyle.surface)
    }

    private var spot: some View {
        Circle().fill(dot).frame(width: 8, height: 8)
    }

    /// The state beside the arrow while the bar is folded: the dot, and the latency where there is room for it.
    @ViewBuilder
    private var state: some View {
        if !shown {
            ViewThatFits(in: .horizontal) {
                if let word {
                    HStack(spacing: 5) {
                        spot
                        Text(verbatim: word)
                            .font(.footnote.weight(.medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .fixedSize()
                }
                spot
                // the wide notch of a small phone leaves no room even for the dot
                Color.clear.frame(width: 0, height: 0)
            }
            .padding(.leading, 2)
            .transition(.opacity)
            .accessibilityHidden(true)
        }
    }

    private func fromAbove<Buttons: View>(@ViewBuilder _ buttons: () -> Buttons) -> some View {
        let shape = UnevenRoundedRectangle(bottomLeadingRadius: shown ? BarStyle.radius : 0,
                                           bottomTrailingRadius: shown ? BarStyle.radius : 0, style: .continuous)
        return VStack(spacing: 0) {
            buttons()
                .modifier(BarContainer())
            if shown {
                card()
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                    .frame(maxWidth: 560)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .background { ground(shape) }
        .contentShape(shape)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// Held across: a column at the island's side, unfolded a card out of it along the upper edge.
    private func fromTheSide(_ width: CGFloat) -> some View {
        // the keyboard covers the lower half of a phone held across: all three go above the island then – below it the button that sends the keyboard
        // away lay behind it (22.12.2026)
        let above = keyboard
        let shape = UnevenRoundedRectangle(bottomTrailingRadius: BarStyle.radius, style: .continuous)
        return HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
                BarUnfoldButton(shown: $shown)
                if !above {
                    sessions
                    if !shown { spot.padding(.top, 2).accessibilityHidden(true) }
                    Spacer(minLength: BarStrip.islandGap)
                }
                folded(BarCell.size)
                if above { Spacer(minLength: 0) }
            }
            .padding(.vertical, above ? 4 : 14)
            .frame(width: width)
            .modifier(BarContainer())
            .background(Color(BarStyle.surface))
            .zIndex(1)
            .animation(.easeOut(duration: 0.25), value: above)
            if shown {
                card()
                    .padding(.trailing, 8)
                    .padding(.vertical, 6)
                    .frame(maxWidth: 520)
                    .background { ground(shape) }
                    .contentShape(shape)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func ground<S: Shape>(_ shape: S) -> some View {
        shape
            .fill(Color(BarStyle.surface))
            .shadow(color: .black.opacity(shown ? 0.28 : 0), radius: 16, y: 6)
    }
}

// MARK: - over the picture

/// What lies over the picture: the bar itself when it is placed there, folded and unfolded, and the panels from the bottom (keys, clipboard).
struct SessionBarHost<Card: View>: View {
    @Bindable var model: SessionModel
    let bar: SessionBarState
    /// The bar beside the picture is somebody else's (`SessionBarStrip`, the iPad's header).
    let placement: BarPlacement
    /// How far the folded bar keeps from the upper edge (`SessionScreen.barTop`).
    var topInset: CGFloat = 6
    /// The open sessions, beside the arrow (nil: a window of its own).
    var sessions: SessionSwitchButton?
    var used: () -> Void = {}
    /// What the unfolded bar holds (`SessionScreen.card`).
    @ViewBuilder let card: () -> Card

    /// Reset by itself, also when the system takes the touch away: the bar never stays where the finger was lost.
    @GestureState(resetTransaction: Transaction(animation: .spring(duration: 0.3))) private var drag: CGPoint?
    @State private var barSize = CGSize(width: 188, height: 46)
    /// What the clipboard's card needs to show everything it holds.
    @State private var clipHeight: CGFloat?

    private var german: Bool { (Bundle.main.preferredLocalizations.first ?? "en").hasPrefix("de") }
    private var edge: BarEdge { bar.layout.edge }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                if placement == .over {
                    // at the bottom the panels take its place
                    if bar.panel == nil || edge != .bottom {
                        if model.controlsShown {
                            unfolded
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge == .bottom ? .bottom : .top)
                        } else {
                            folded(in: size)
                        }
                    }
                }
                switch bar.panel {
                case .keys:
                    panel(height: size.height, width: size.width) { keyPanel }
                case .clipboard:
                    panel(height: size.height, width: size.width, wanted: clipHeight) { ClipboardPanel(model: model, height: $clipHeight, say: bar.say) { close() } }
                case nil:
                    EmptyView()
                }
                if let said = bar.said {
                    Text(verbatim: said)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.thickMaterial, in: Capsule())
                        .allowsHitTesting(false)
                        .transition(.opacity)
                        .accessibilityIdentifier("bar.said")
                }
            }
            .frame(width: size.width, height: size.height)
        }
        .coordinateSpace(name: "sessionBarArea")
        .animation(.spring(duration: 0.3), value: bar.panel)
        .sheet(isPresented: Bindable(bar).customizing) {
            BarCustomizeView(layout: Bindable(bar).layout)
        }
        .onChange(of: bar.customizing) { _, open in
            if !open { model.refocusKeyboard() }
        }
    }

    private func close() {
        withAnimation(.spring(duration: 0.3)) { bar.panel = nil }
        bar.tall = false
        model.refocusKeyboard()
    }

    /// Its buttons, half transparent; upright at a side edge, dragged to any.
    private func folded(in size: CGSize) -> some View {
        let vertical = drag == nil && edge.vertical
        let stack = vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        return stack {
            BarUnfoldButton(shown: $model.controlsShown, upwards: edge == .bottom)
            sessions
            BarFoldedButtons(model: model, bar: bar, narrow: vertical, used: used)
        }
        .padding(vertical ? .vertical : .horizontal, 6)
        .padding(vertical ? .horizontal : .vertical, 1)
        .modifier(BarGlass(shape: Capsule(), strong: false))
        .environment(\.pasteSurface, BarStyle.glass)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sessionBar")
        .onGeometryChange(for: CGSize.self) { $0.size } action: { barSize = $0 }
        .position(drag ?? SessionBarLayout.centre(edge: edge, position: bar.layout.position, barSize: barSize, in: size,
                                                         inset: edge == .top ? topInset : 6))
        // a tap that slips a little is a tap: the bar moves only when it is pulled
        .gesture(DragGesture(minimumDistance: 20, coordinateSpace: .named("sessionBarArea"))
            .updating($drag) { value, location, _ in location = value.location }
            .onEnded { value in
                let snapped = SessionBarLayout.snap(value.location, in: size)
                withAnimation(.spring(duration: 0.3)) {
                    bar.layout.edge = snapped.edge
                    bar.layout.position = snapped.position
                }
            })
        .transition(.opacity)
    }

    /// The unfolded bar: the session above, its actions below.
    private var unfolded: some View {
        card()
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: 520)
            .modifier(BarGlass(shape: RoundedRectangle(cornerRadius: BarStyle.radius, style: .continuous), strong: true))
            .environment(\.pasteSurface, BarStyle.surface)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("sessionBar")
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .transition(.move(edge: edge == .bottom ? .bottom : .top).combined(with: .opacity))
    }

    // MARK: - the panels

    /// A panel from the bottom: about half of what the keyboard leaves (the picture stays in sight above it); its grabber pulled up makes it tall.
    /// With `wanted` it is as high as what it holds, as the web app's cards.
    private func panel<Content: View>(height: CGFloat, width: CGFloat, wanted: CGFloat? = nil, @ViewBuilder _ content: () -> Content) -> some View {
        let half = min(max(height * 0.52, 240), 420, height)
        let large = max(half, height * 0.88)
        let medium = wanted.map { min(max($0 + 15, 240), large) } ?? half
        return VStack(spacing: 0) {
            Capsule()
                .fill(.secondary.opacity(0.6))
                .frame(width: 36, height: 5)
                .padding(.top, 6)
                .padding(.bottom, 4)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 8).onEnded { value in
                    if value.translation.height < -30 {
                        withAnimation(.spring(duration: 0.3)) { bar.tall = true }
                    } else if value.translation.height > 30 {
                        if bar.tall {
                            withAnimation(.spring(duration: 0.3)) { bar.tall = false }
                        } else {
                            close()
                        }
                    }
                })
                .accessibilityIdentifier("bar.grabber")
            content()
        }
        .frame(maxWidth: min(width, 640))
        .frame(height: bar.tall ? large : medium)
        .background {
            // down to the edge of the glass: a strip of the page below it looked like a gap
            UnevenRoundedRectangle(topLeadingRadius: BarStyle.radius, topTrailingRadius: BarStyle.radius, style: .continuous)
                .fill(.thickMaterial)
                .shadow(color: .black.opacity(0.25), radius: 14, y: -2)
                .ignoresSafeArea(.container, edges: .bottom)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .transition(.move(edge: .bottom))
    }

    private var keyPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("Keys")
                    .font(.headline)
                Spacer()
                Button { bar.customizing = true } label: {
                    Text("Customize")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 10)
                        .frame(minHeight: BarCell.size)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("bar.customize")
                Button {
                    model.keyboardShown.toggle()
                } label: {
                    Image(systemName: model.keyboardShown ? "keyboard.chevron.compact.down" : "keyboard")
                        .modifier(BarCell())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.keyboardShown ? Text("Hide keyboard") : Text("Keyboard"))
                .accessibilityIdentifier("panel.keyboard")
                Button {
                    close()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .symbolRenderingMode(.hierarchical)
                        .modifier(BarCell())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Close"))
                .accessibilityIdentifier("panel.close")
            }
            .padding(.leading, 18)
            .padding(.trailing, 6)
            .padding(.bottom, 2)

            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 62), spacing: 8)], spacing: 8) {
                    ForEach(bar.layout.shownKeys(de: german), id: \.id) { key in
                        keyButton(key)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("keyPanel")
    }

    private func keyButton(_ key: KeyBar.ScreenButton) -> some View {
        let down = model.isDown(key)
        return Button {
            model.press(key)
        } label: {
            // three keys at once (Strg+Alt+Entf) on two lines: on one they shrank to a third of the others
            let parts = key.label.split(separator: "+")
            let long = parts.count > 2
            Text(verbatim: long ? parts.dropLast().joined(separator: "+") + "+\n" + parts[parts.count - 1] : key.label)
                .font(.system(size: long ? 12 : 16, weight: .medium))
                .multilineTextAlignment(.center)
                .lineLimit(long ? 2 : 1)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, minHeight: 42)
                .foregroundStyle(down ? Color.white : Color.primary)
                .background(down ? AnyShapeStyle(MatTheme.gate) : AnyShapeStyle(Color(.tertiarySystemFill)),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: key.title))
        .accessibilityAddTraits(down ? .isSelected : [])
        .accessibilityIdentifier("key." + key.id)
    }
}

/// The colour below iOS's paste button: the bar's own, so that it is a symbol among the others.
private struct PasteSurfaceKey: EnvironmentKey {
    static let defaultValue = BarStyle.line
}

extension EnvironmentValues {
    var pasteSurface: UIColor {
        get { self[PasteSurfaceKey.self] }
        set { self[PasteSurfaceKey.self] = newValue }
    }
}

/// iOS's paste control over the whole place of a bar's button. SwiftUI's `PasteButton` keeps a size of its own, smaller than the place: a finger beside it hit
/// nothing. Text, and a picture where the session takes one (`pictures`; until 27.12.2026 text only, a picture copied in another app did nothing here).
struct BarPasteControl: UIViewRepresentable {
    @Environment(\.pasteSurface) private var surface
    /// Who takes what is pasted itself (a terminal's own view), instead of `pasted`.
    private let receiver: UIView?
    private let pictures: Bool
    private let pasted: @MainActor ([NSItemProvider]) -> Void

    init(receiver: UIView? = nil, pictures: Bool = false, pasted: @escaping @MainActor ([NSItemProvider]) -> Void = { _ in }) {
        self.receiver = receiver
        self.pictures = pictures
        self.pasted = pasted
    }

    func makeUIView(context: Context) -> BarPasteView { BarPasteView(surface: surface, receiver: receiver) }
    func updateUIView(_ view: BarPasteView, context: Context) {
        view.pasted = pasted
        view.surface = surface
        view.pictures = pictures
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: BarPasteView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: BarCell.size, height: BarCell.size))
    }
}

final class BarPasteView: UIView {
    var pasted: @MainActor ([NSItemProvider]) -> Void = { _ in }
    /// A picture is taken too: known only once the session is there.
    var pictures = false { didSet { if pictures != oldValue { accept(); build() } } }
    var surface: UIColor { didSet { if surface != oldValue { build() } } }
    private var control: UIPasteControl?
    /// Who gets what is pasted: this view (`pasted`), or the terminal itself.
    private weak var receiver: UIView?
    private let identifier: String

    init(surface: UIColor, receiver: UIView? = nil, identifier: String = "bar.paste") {
        self.surface = surface
        self.receiver = receiver
        self.identifier = identifier
        super.init(frame: .zero)
        accept()
        // its colours are fixed when it is made: made anew for the other appearance
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in view.build() }
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("made in code") }

    private func accept() {
        let configuration = UIPasteConfiguration(forAccepting: NSString.self)
        if pictures {
            configuration.addTypeIdentifiers(forAccepting: UIImage.self)
            configuration.addAcceptableTypeIdentifiers([UTType.image.identifier])
        }
        pasteConfiguration = configuration
    }

    private func build() {
        control?.removeFromSuperview()
        let configuration = UIPasteControl.Configuration()
        configuration.displayMode = .iconOnly
        configuration.cornerStyle = .capsule
        configuration.baseForegroundColor = UIColor.label.resolvedColor(with: traitCollection)
        configuration.baseBackgroundColor = surface.resolvedColor(with: traitCollection)
        let control = UIPasteControl(configuration: configuration)
        control.target = receiver ?? self
        control.accessibilityIdentifier = identifier
        // its place does not grow with the letters: a larger symbol had no room in it, and iOS drew an empty square (28.12.2026)
        control.traitOverrides.preferredContentSizeCategory = .large
        addSubview(control)
        self.control = control
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        control?.frame = bounds.insetBy(dx: 1, dy: 2)
    }

    override func paste(itemProviders: [NSItemProvider]) {
        pasted(itemProviders)
    }
}

/// The bar's look over the picture: folded half transparent, unfolded the surface it is beside the picture (a card shining through had iOS's opaque paste
/// button as a white spot in it); light and dark.
struct BarGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    /// Unfolded: more in it to read.
    let strong: Bool

    func body(content: Content) -> some View {
        content
            .background {
                // the shadow is the ground's alone: on the whole bar iOS's paste button got one of its own and stood out as a white spot (24.12.2026)
                if strong {
                    shape.fill(Color(BarStyle.surface)).shadow(color: .black.opacity(0.25), radius: 16, y: 6)
                } else {
                    shape.fill(.ultraThinMaterial).opacity(0.8)
                    shape.fill(Color(BarStyle.surface).opacity(BarStyle.veil))
                }
            }
            .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
            .contentShape(shape)
    }
}

/// A desk session's mode; a session that only watches.
struct DeskModeLabel: View {
    let model: SessionModel

    var body: some View {
        if model.target.kind == .desk, let mode = model.deskMode {
            let label = Label(mode == "view" ? "View only" : "Control", systemImage: mode == "view" ? "eye" : "cursorarrow.click.2")
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
            ViewThatFits(in: .horizontal) {
                label.labelStyle(.titleAndIcon).fixedSize()
                label.labelStyle(.iconOnly)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(mode == "view" ? AnyShapeStyle(.orange.opacity(0.25)) : AnyShapeStyle(MatTheme.gate.opacity(0.3)), in: Capsule())
            .accessibilityIdentifier("deskMode")
        } else if model.isWatchOnly && model.target.kind != .desk {
            Label("Watch only", systemImage: "eye")
                .font(.footnote)
                .labelStyle(.titleAndIcon)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - the clipboard

/// The clipboard of a session as a card, the same as Matgate's page on a phone (docs/MATGATE.md › 7; its HtmlViews.PhoneCards.cs): the text – or the
/// picture – of this device for the computer (pasted in with iOS's own paste button, no question, or typed), "Zum PC" (onto the computer's clipboard, then
/// Strg+V there if wanted), "Aufs iPhone" (what was copied on the computer last: text and pictures onto this device's clipboard, a file by way of the share sheet), "Als Tastendrücke eintippen" (where pasting does not
/// work: a sign-in screen), as a file or a file of this device, and the last texts both ways – kept for this session only. What was sent closes the card.
struct ClipboardPanel: View {
    @Bindable var model: SessionModel
    /// Told what its lines need, so the card grows with them (a picture, the last texts).
    @Binding var height: CGFloat?
    /// A word over the picture for what it does not show itself.
    let say: (String) -> Void
    let done: () -> Void
    @State private var text = ""
    @State private var picture: UIImage?
    @State private var picking = false
    /// The file on its way here, and the one that arrived (for iOS's own share sheet).
    @State private var fetching: String?
    @State private var fetch: Task<Void, Never>?
    @State private var fetched: FetchedFile?
    @AppStorage(Preferences.pasteAfter) private var pasteAfter = true
    @FocusState private var editing: Bool
    @State private var head: CGFloat = 46
    @State private var lines: CGFloat = 0

    private var hasContent: Bool { picture != nil || !text.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Clipboard")
                    .font(.title3.bold())
                Spacer()
                Button {
                    done()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .symbolRenderingMode(.hierarchical)
                        .modifier(BarCell())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Close"))
                .accessibilityIdentifier("clip.close")
            }
            .padding(.leading, 18)
            .padding(.trailing, 6)
            .padding(.bottom, 2)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { head = $0; height = head + lines }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !model.canUseClipboard {
                        Label(model.target.kind == .desk ? "The clipboard of a desk session comes later. Typing works."
                                                        : "This session has no clipboard. Typing works.",
                              systemImage: "info.circle")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    HStack(alignment: .top, spacing: 8) {
                        if let picture {
                            preview(picture)
                            Spacer(minLength: 0)
                        } else {
                            TextField("Text for the computer", text: $text, axis: .vertical)
                                .lineLimit(2...5)
                                .focused($editing)
                                .padding(10)
                                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .accessibilityIdentifier("clip.text")
                        }
                        PasteButton(supportedContentTypes: model.canSendPictures ? [.image, .plainText, .url] : [.plainText, .url]) { providers in
                            let pictures = model.canSendPictures
                            Task { @MainActor in
                                let pasted = await ClipboardSource.pasted(providers, pictures: pictures)
                                picture = pasted.image
                                if let string = pasted.text { text = string }
                            }
                        }
                        .labelStyle(.iconOnly)
                        .buttonBorderShape(.capsule)
                        .tint(MatTheme.gate)
                        .accessibilityIdentifier("clip.paste")
                    }

                    HStack(spacing: 10) {
                        tile("To the computer", systemImage: "arrow.up.forward.app", id: "clip.toComputer", enabled: model.canUseClipboard && hasContent) {
                            if let picture {
                                guard let pixels = ClipboardSource.picture(picture) else { return }
                                model.sendClipboard(picture: pixels, paste: pasteAfter)
                            } else {
                                model.sendClipboard(text, paste: pasteAfter)
                            }
                            sent(pasteAfter ? nil : String(localized: "On the computer’s clipboard"))
                        }
                        tile(UIDevice.current.userInterfaceIdiom == .pad ? "To the iPad" : "To the iPhone", systemImage: "iphone.and.arrow.forward", id: "clip.toDevice",
                             enabled: model.newestFromComputer != nil && fetching == nil, working: fetching != nil) { bringNewest() }
                    }
                    Toggle("Then paste (Ctrl+V)", isOn: $pasteAfter)
                        .accessibilityIdentifier("clip.pasteAfter")
                    wide("Type as keystrokes", systemImage: "keyboard", id: "clip.type", enabled: picture == nil && !text.isEmpty && !model.isWatchOnly) {
                        model.typeText(text)
                        sent()
                    }
                    if model.canSendFiles {
                        HStack(spacing: 10) {
                            wide("As a file", systemImage: "doc.text", id: "clip.asFile", enabled: hasContent) {
                                var file = ClipboardSource.file(text: text)
                                if let picture {
                                    guard let pixels = ClipboardSource.picture(picture) else { return }
                                    file = ClipboardSource.file(picture: pixels)
                                }
                                send([file])
                            }
                            wide("Choose a file", systemImage: "folder", id: "clip.pickFile", enabled: true) { picking = true }
                        }
                    }

                    if !model.remoteFiles.isEmpty || model.remotePicture != nil {
                        Text("Copied on the computer")
                            .font(.subheadline.weight(.semibold))
                            .padding(.top, 4)
                        // a folder can hold thousands of files
                        if model.remoteFiles.count <= 30 {
                            ForEach(model.remoteFiles) { fileLine($0) }
                        } else {
                            LazyVStack(spacing: 12) { ForEach(model.remoteFiles) { fileLine($0) } }
                        }
                        if let copied = model.remotePicture {
                            Button {
                                model.copyRemoteToDevice(copied)
                                sent(String(localized: "Copied"))
                            } label: {
                                HStack(spacing: 10) {
                                    Image(uiImage: copied.thumbnail)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 74, height: 42)
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    Text("Picture")
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Text(copied.date, style: .time)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("clip.remotePicture")
                        }
                    }
                    if !model.clipboardHistory.isEmpty {
                        Text("Recent")
                            .font(.subheadline.weight(.semibold))
                            .padding(.top, 4)
                        ForEach(model.clipboardHistory) { item in
                            Button {
                                if item.toComputer {
                                    picture = nil
                                    text = item.text
                                } else {
                                    model.copyRemoteToDevice(item.text)
                                    sent(String(localized: "Copied"))
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: item.toComputer ? "arrow.up.forward" : "arrow.down.backward")
                                        .foregroundStyle(item.toComputer ? MatTheme.gateText : .orange)
                                        .frame(width: 20)
                                    Text(verbatim: item.text.replacingOccurrences(of: "\n", with: " ⏎ "))
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Text(item.date, style: .time)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("clip.item")
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { lines = $0; height = head + lines }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            Task { @MainActor in
                // copied off the main thread: a file in the cloud comes first, a large one takes a moment
                let files = await Task.detached { urls.compactMap { try? ClipboardSource.file(at: $0) } }.value
                if files.isEmpty {
                    say(String(localized: "The file could not be read."))
                } else {
                    send(files)
                }
            }
        }
        .sheet(item: $fetched, onDismiss: done) { file in
            ShareSheet(url: file.url) { fetched = nil }
                .presentationDetents([.medium, .large])
        }
        .onDisappear { fetch?.cancel() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("clipboardPanel")
    }

    private func fileLine(_ file: RemoteClipFile) -> some View {
        Button {
            bring(file, asPicture: false)
        } label: {
            HStack(spacing: 10) {
                Group {
                    if fetching == file.id {
                        ProgressView()
                    } else {
                        Image(systemName: file.isDirectory ? "folder" : "arrow.down.backward")
                            .foregroundStyle(file.isDirectory ? Color.secondary : .orange)
                    }
                }
                .frame(width: 20)
                Text(verbatim: file.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !file.isDirectory, file.size >= 0 {
                    Text(file.size, format: .byteCount(style: .memory))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(!file.isDirectory && fetching == nil)
        .accessibilityIdentifier("clip.remoteFile")
    }

    private func bringNewest() {
        switch model.newestFromComputer {
        case .text(let text):
            model.copyRemoteToDevice(text)
            sent(String(localized: "Copied"))
        case .picture(let picture):
            model.copyRemoteToDevice(picture)
            sent(String(localized: "Copied"))
        case .file(let file):
            bring(file, asPicture: UTType(filenameExtension: (file.fileName as NSString).pathExtension)?.conforms(to: .image) == true)
        case nil:
            break
        }
    }

    /// Fetches a file and hands it over to iOS (save, send, open in …); a photo asked for as a picture goes onto this device's clipboard.
    private func bring(_ file: RemoteClipFile, asPicture: Bool) {
        fetching = file.id
        fetch = Task { @MainActor in
            defer { fetching = nil }
            do {
                let url = try await model.fetch(file)
                if asPicture, let picture = await Task.detached(operation: { (try? Data(contentsOf: url)).flatMap { ClipboardSource.picture(from: $0) } }).value {
                    guard !Task.isCancelled else { return }
                    model.copyRemoteToDevice(picture)
                    sent(String(localized: "Copied"))
                } else if !Task.isCancelled {
                    fetched = FetchedFile(url: url)
                }
            } catch {
                if !Task.isCancelled { say(String(localized: "The file is no longer on the computer’s clipboard.")) }
            }
        }
    }

    private func send(_ files: [ClipboardFile]) {
        model.sendClipboard(files: files, paste: pasteAfter)
        sent((pasteAfter ? String(localized: "Pasted") : String(localized: "On the computer’s clipboard")) + ": " + files.map(\.name).joined(separator: ", "))
    }

    /// Done: the picture is what one looks at again.
    private func sent(_ word: String? = nil) {
        editing = false
        if let word { say(word) }
        done()
    }

    private func preview(_ picture: UIImage) -> some View {
        Image(uiImage: picture)
            .resizable()
            .scaledToFit()
            .frame(maxHeight: 132)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(alignment: .topTrailing) {
                Button {
                    self.picture = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.6))
                        .padding(6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Remove the picture"))
                .accessibilityIdentifier("clip.dropPicture")
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("clip.picture")
    }

    private func wide(_ title: LocalizedStringKey, systemImage: String, id: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .accessibilityIdentifier(id)
    }

    private func tile(_ title: LocalizedStringKey, systemImage: String, id: String, enabled: Bool, working: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.title2)
                    .opacity(working ? 0 : 1)
                    .overlay { if working { ProgressView() } }
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 74)
            .foregroundStyle(enabled ? Color.white : Color.secondary)
            .background(enabled ? AnyShapeStyle(MatTheme.gate) : AnyShapeStyle(Color(.quaternarySystemFill)),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityIdentifier(id)
    }
}

/// A file that came from the computer.
private struct FetchedFile: Identifiable {
    let url: URL
    var id: URL { url }
}

/// iOS's own sheet for a file: save it in "Dateien", send it, open it in another app.
private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    let done: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, _, _, _ in done() }
        return sheet
    }

    func updateUIViewController(_ sheet: UIActivityViewController, context: Context) {}
}

// MARK: - "Anpassen"

/// What the sides of the small bar show, and which keys the wide one has in which order (this device).
struct BarCustomizeView: View {
    @Binding var layout: SessionBarLayout
    @Environment(\.dismiss) private var dismiss

    private var german: Bool { (Bundle.main.preferredLocalizations.first ?? "en").hasPrefix("de") }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("First button", selection: $layout.left) {
                        ForEach(BarSlot.allCases, id: \.self) { Text(BarSlotButton.title($0)).tag($0) }
                    }
                    .accessibilityIdentifier("customize.left")
                    Picker("Second button", selection: $layout.right) {
                        ForEach(BarSlot.allCases, id: \.self) { Text(BarSlotButton.title($0)).tag($0) }
                    }
                    .accessibilityIdentifier("customize.right")
                } header: {
                    Text("Small bar")
                } footer: {
                    Text("The arrow unfolds the bar. Over the picture you can drag it to any edge.")
                }

                Section {
                    ForEach(layout.keys, id: \.self) { id in
                        Text(verbatim: name(id))
                    }
                    .onMove { layout.keys.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { layout.keys.remove(atOffsets: $0) }
                } header: {
                    Text("Keys")
                }

                if !layout.hiddenKeys.isEmpty {
                    Section("More keys") {
                        ForEach(layout.hiddenKeys, id: \.self) { id in
                            Button {
                                layout.keys.append(id)
                            } label: {
                                Label {
                                    Text(verbatim: name(id)).foregroundStyle(.primary)
                                } icon: {
                                    Image(systemName: "plus.circle.fill").foregroundStyle(.green)
                                }
                            }
                        }
                    }
                }

                Section {
                    Button("Reset", role: .destructive) {
                        let edge = layout.edge, position = layout.position
                        layout = SessionBarLayout()
                        layout.edge = edge
                        layout.position = position
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .gatePage()
            .navigationTitle("Customize")
            .navigationBarTitleDisplayMode(.inline)
            .solidBar()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("customize.done")
                }
            }
        }
    }

    private func name(_ id: String) -> String {
        guard let button = SessionBarLayout.catalogue.first(where: { $0.id == id }) else { return id }
        let short = KeyBar.label(button, de: german)
        let long = KeyBar.describe(button, de: german)
        return short == long ? short : short + " – " + long
    }
}

/// Lifts the session bar above a docked keyboard (`SessionModel.keyboardTop`, points from the top of the window). The session's views leave
/// SwiftUI's keyboard area out: it kept the keyboard's height after the keyboard went - the bar stayed half way up and the picture short by the
/// keyboard (21.12.2026).
struct KeyboardLift: ViewModifier {
    let top: CGFloat?

    func body(content: Content) -> some View {
        GeometryReader { proxy in
            let lift = top.map { max(0, proxy.frame(in: .global).maxY - $0) } ?? 0
            content
                .padding(.bottom, lift)
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .animation(.easeOut(duration: 0.25), value: top)
    }
}
