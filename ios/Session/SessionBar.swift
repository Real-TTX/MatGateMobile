import MatKit
import MatRemoteCore
import SwiftUI
import UIKit

/// The session bar (docs/MATGATE.md › 7; owner 20.12.2026: "eine Leiste … die soll nicht weggehen sondern nur kleiner werden. Und man kann
/// Konfigurieren was die anzeigt"): always over the picture, never hidden. Small, it is a capsule of the system's material – "Menü" in the middle, a
/// side on each hand (by default the keyboard and the clipboard; "Anpassen" chooses) – that can be dragged to any edge (remembered) and sits above
/// the keyboard while it is up. "Menü" makes it wide: a panel from the bottom with the keys a touch keyboard lacks (sticky Strg/Alt until the next
/// key), "Maus wie Trackpad", "Ganzes Bild" and the small bar again with "Kleiner". The clipboard side opens the clipboard's card: "Zum PC",
/// "Aufs iPhone", the last texts both ways, "Als Tastendrücke eintippen". It replaced the key bar that was the keyboard's accessory and went with it.
struct SessionBarHost: View {
    @Bindable var model: SessionModel
    /// The phone's full screen (else the iPad's detail or a window of its own).
    let phone: Bool

    enum Mode: Equatable { case compact, keys, clipboard }

    @State private var mode = Mode.compact
    @State private var layout = SessionBarLayout.load(.standard)
    @State private var drag: CGPoint?
    @State private var barSize = CGSize(width: 180, height: 50)
    @State private var customizing = false
    @State private var tall = false

    private var german: Bool { (Bundle.main.preferredLocalizations.first ?? "en").hasPrefix("de") }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                switch mode {
                case .compact:
                    capsule(vertical: drag == nil && layout.edge.vertical)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { barSize = $0 }
                        .position(drag ?? SessionBarLayout.centre(edge: layout.edge, position: layout.position, barSize: barSize, in: size))
                        .gesture(DragGesture(minimumDistance: 12, coordinateSpace: .named("sessionBarArea"))
                            .onChanged { value in drag = value.location }
                            .onEnded { value in
                                let snapped = SessionBarLayout.snap(value.location, in: size)
                                withAnimation(.spring(duration: 0.3)) {
                                    layout.edge = snapped.edge
                                    layout.position = snapped.position
                                    drag = nil
                                }
                                layout.save(.standard)
                            })
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                case .keys:
                    panel(height: size.height, width: size.width) { keyPanel }
                case .clipboard:
                    panel(height: size.height, width: size.width) {
                        ClipboardPanel(model: model) { close() }
                    }
                }
            }
            .frame(width: size.width, height: size.height)
        }
        .coordinateSpace(name: "sessionBarArea")
        .animation(.spring(duration: 0.3), value: mode)
        .sheet(isPresented: $customizing) {
            BarCustomizeView(layout: $layout)
        }
        .onChange(of: layout) { _, value in value.save(.standard) }
        .onChange(of: customizing) { _, open in
            if !open { model.refocusKeyboard() }
        }
    }

    private func close() {
        withAnimation(.spring(duration: 0.3)) { mode = .compact }
        tall = false
        model.refocusKeyboard()
    }

    // MARK: - the small bar

    /// Menü in the middle, a side on each hand; upright at a side edge. Watching only: what the session is, and – a desk session that may – "Steuerung
    /// anfordern".
    @ViewBuilder
    private func capsule(vertical: Bool) -> some View {
        let stack = vertical ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 2))
        stack {
            if model.isWatchOnly {
                watching
            } else {
                slotButton(layout.left)
                menuButton(title: "More", systemImage: "chevron.up", id: "bar.menu") { mode = .keys }
                slotButton(layout.right)
            }
        }
        .padding(5)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.28), radius: 10, y: 3)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sessionBar")
    }

    @ViewBuilder
    private var watching: some View {
        Label(model.target.kind == .desk ? String(localized: "View only") : String(localized: "Watch only"), systemImage: "eye")
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 12)
            .frame(height: 40)
            .accessibilityIdentifier("bar.watching")
        if model.canRequestControl {
            Button {
                model.requestControl()
            } label: {
                Label("Request control", systemImage: "hand.raised")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .background(MatTheme.gate, in: Capsule())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("bar.requestControl")
        } else if model.controlRequested {
            Label("Asked…", systemImage: "hourglass")
                .font(.subheadline)
                .padding(.horizontal, 12)
                .frame(height: 40)
        }
    }

    private func menuButton(title: LocalizedStringKey, systemImage: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.footnote.weight(.bold))
                Text(title)
                    .font(.subheadline.weight(.semibold))
            }
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(.white.opacity(0.14), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .accessibilityIdentifier(id)
    }

    @ViewBuilder
    private func slotButton(_ slot: BarSlot) -> some View {
        switch slot {
        case .none:
            EmptyView()
        default:
            Button {
                perform(slot)
            } label: {
                Image(systemName: symbol(slot))
                    .font(.body.weight(.medium))
                    .frame(width: 44, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .accessibilityLabel(Text(slotTitle(slot, active: true)))
            .accessibilityIdentifier("bar." + slot.rawValue)
        }
    }

    private func perform(_ slot: BarSlot) {
        switch slot {
        case .keyboard: model.keyboardShown.toggle()
        case .clipboard: mode = .clipboard
        case .pointer: model.pointerMode = model.pointerMode == .touchpad ? .direct : .touchpad
        case .wholePicture: model.resetZoom()
        case .secureAttention: model.secureAttention()
        case .none: break
        }
    }

    private func symbol(_ slot: BarSlot) -> String {
        switch slot {
        case .keyboard: return model.keyboardShown ? "keyboard.chevron.compact.down" : "keyboard"
        case .clipboard: return "doc.on.clipboard"
        case .pointer: return model.pointerMode == .touchpad ? "rectangle.and.hand.point.up.left" : "hand.point.up.left"
        case .wholePicture: return "arrow.down.right.and.arrow.up.left"
        case .secureAttention: return "command"
        case .none: return ""
        }
    }

    /// What a side does, in words (the button's label; "Anpassen" lists them).
    private func slotTitle(_ slot: BarSlot, active: Bool) -> String {
        if slot == .keyboard && active && model.keyboardShown { return String(localized: "Hide keyboard") }
        return Self.title(slot)
    }

    static func title(_ slot: BarSlot) -> String {
        switch slot {
        case .keyboard: return String(localized: "Keyboard")
        case .clipboard: return String(localized: "Clipboard")
        case .pointer: return String(localized: "Mouse / touch")
        case .wholePicture: return String(localized: "Whole picture")
        case .secureAttention: return String(localized: "Ctrl+Alt+Del")
        case .none: return String(localized: "Nothing")
        }
    }

    // MARK: - the wide bar

    /// A panel from the bottom: about half of what the keyboard leaves (the picture stays in sight above it); its grabber pulled up makes it tall.
    private func panel<Content: View>(height: CGFloat, width: CGFloat, @ViewBuilder _ content: () -> Content) -> some View {
        let medium = min(max(height * 0.52, 240), 420)
        let large = max(medium, height * 0.88)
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
                        withAnimation(.spring(duration: 0.3)) { tall = true }
                    } else if value.translation.height > 30 {
                        if tall {
                            withAnimation(.spring(duration: 0.3)) { tall = false }
                        } else {
                            close()
                        }
                    }
                })
                .accessibilityIdentifier("bar.grabber")
            content()
        }
        .frame(maxWidth: min(width, 640))
        .frame(height: tall ? large : medium)
        .background(.regularMaterial, in: UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22, style: .continuous))
        .shadow(color: .black.opacity(0.3), radius: 14, y: -2)
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .transition(.move(edge: .bottom))
    }

    private var keyPanel: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Keys")
                    .font(.headline)
                Spacer()
                Button("Customize") { customizing = true }
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("bar.customize")
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 8)

            ScrollView {
                VStack(spacing: 14) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 62), spacing: 8)], spacing: 8) {
                        ForEach(layout.shownKeys(de: german), id: \.id) { key in
                            keyButton(key)
                        }
                    }
                    .padding(.horizontal, 14)

                    VStack(spacing: 0) {
                        Toggle(isOn: Binding(get: { model.pointerMode == .touchpad },
                                             set: { model.pointerMode = $0 ? .touchpad : .direct })) {
                            Label("Mouse like a trackpad", systemImage: "rectangle.and.hand.point.up.left")
                        }
                        .padding(.vertical, 10)
                        .accessibilityIdentifier("bar.trackpad")
                        Divider()
                        Button {
                            model.resetZoom()
                        } label: {
                            Label("Whole picture", systemImage: "arrow.down.right.and.arrow.up.left")
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 12)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("bar.wholePicture")
                    }
                    .padding(.horizontal, 14)
                    .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.horizontal, 14)
                }
                .padding(.bottom, 10)
            }

            // the small bar again: "Kleiner"
            HStack(spacing: 2) {
                slotButton(layout.left)
                menuButton(title: "Smaller", systemImage: "chevron.down", id: "bar.smaller") { close() }
                slotButton(layout.right)
            }
            .padding(5)
            .background(.white.opacity(0.08), in: Capsule())
            .padding(.vertical, 8)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("keyPanel")
    }

    private func keyButton(_ key: KeyBar.ScreenButton) -> some View {
        let down = model.isDown(key)
        return Button {
            model.press(key)
        } label: {
            Text(verbatim: key.label)
                .font(.system(size: 16, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, minHeight: 42)
                .foregroundStyle(down ? Color.white : Color.primary)
                .background(down ? AnyShapeStyle(MatTheme.gate) : AnyShapeStyle(.white.opacity(0.13)),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: key.title))
        .accessibilityAddTraits(down ? .isSelected : [])
        .accessibilityIdentifier("key." + key.id)
    }
}

// MARK: - the clipboard

/// The clipboard of a session as a card (docs/MATGATE.md › 7): the text of this device for the computer (pasted in with iOS's own paste button –
/// no question – or typed), "Zum PC" (onto the computer's clipboard, then Strg+V there if wanted), "Aufs iPhone" (the computer's last text onto this
/// device's clipboard), "Als Tastendrücke eintippen" (where pasting does not work: a sign-in screen), and the last texts both ways – kept for this
/// session only.
struct ClipboardPanel: View {
    @Bindable var model: SessionModel
    let done: () -> Void
    @State private var text = ""
    @AppStorage(Preferences.pasteAfter) private var pasteAfter = true
    @FocusState private var editing: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Clipboard")
                    .font(.headline)
                Spacer()
                Button {
                    done()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .symbolRenderingMode(.hierarchical)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Close"))
                .accessibilityIdentifier("clip.close")
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 8)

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
                        TextField("Text for the computer", text: $text, axis: .vertical)
                            .lineLimit(2...5)
                            .focused($editing)
                            .padding(10)
                            .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .accessibilityIdentifier("clip.text")
                        PasteButton(payloadType: String.self) { strings in
                            let pasted = strings.joined(separator: "\n")
                            Task { @MainActor in text = pasted }
                        }
                        .labelStyle(.iconOnly)
                        .buttonBorderShape(.capsule)
                        .tint(MatTheme.gate)
                        .accessibilityIdentifier("clip.paste")
                    }

                    HStack(spacing: 10) {
                        tile("To the computer", systemImage: "arrow.up.forward.app", id: "clip.toComputer",
                             enabled: model.canUseClipboard && !text.isEmpty) {
                            model.sendClipboard(text, paste: pasteAfter)
                            editing = false
                        }
                        tile("To the iPhone", systemImage: "iphone.and.arrow.forward", id: "clip.toDevice",
                             enabled: model.lastRemoteText != nil) {
                            model.copyRemoteToDevice()
                        }
                    }
                    Toggle("Then paste (Ctrl+V)", isOn: $pasteAfter)
                        .font(.subheadline)
                        .accessibilityIdentifier("clip.pasteAfter")
                    Button {
                        model.typeText(text)
                        editing = false
                    } label: {
                        Label("Type as keystrokes", systemImage: "keyboard.badge.ellipsis")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(text.isEmpty || model.isWatchOnly)
                    .opacity(text.isEmpty ? 0.5 : 1)
                    .accessibilityIdentifier("clip.type")
                    Text("For places where pasting does not work, such as a sign-in screen.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if !model.clipboardHistory.isEmpty {
                        Text("Recent")
                            .font(.subheadline.weight(.semibold))
                            .padding(.top, 4)
                        ForEach(model.clipboardHistory) { item in
                            Button {
                                if item.toComputer {
                                    text = item.text
                                } else {
                                    model.copyRemoteToDevice(item.text)
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: item.toComputer ? (item.typed ? "keyboard" : "arrow.up.forward") : "arrow.down.backward")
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
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("clipboardPanel")
    }

    private func tile(_ title: LocalizedStringKey, systemImage: String, id: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.title2)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 74)
            .foregroundStyle(enabled ? Color.white : Color.secondary)
            .background(enabled ? AnyShapeStyle(MatTheme.gate) : AnyShapeStyle(.white.opacity(0.08)),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityIdentifier(id)
    }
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
                    Picker("Left", selection: $layout.left) {
                        ForEach(BarSlot.allCases, id: \.self) { Text(SessionBarHost.title($0)).tag($0) }
                    }
                    .accessibilityIdentifier("customize.left")
                    Picker("Right", selection: $layout.right) {
                        ForEach(BarSlot.allCases, id: \.self) { Text(SessionBarHost.title($0)).tag($0) }
                    }
                    .accessibilityIdentifier("customize.right")
                } header: {
                    Text("Small bar")
                } footer: {
                    Text("“More” stays in the middle. Drag the small bar to any edge of the picture.")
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
            .navigationTitle("Customize")
            .navigationBarTitleDisplayMode(.inline)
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
