import MatKit
import SwiftUI
import UIKit

/// The session bar's look, light and dark: the surface of the app's cards, one size of symbols, a round spot under a pressed or switched-on button – as
/// Matgate's page on a phone (owner, 24.12.2026: "Leiste neben der Dynamic Island noch nicht hübsch – da ist die PWA schöner").
enum BarStyle {
    /// Beside the picture and unfolded: white, on dark the grey of a card.
    static let surface = UIColor.secondarySystemGroupedBackground
    /// The iPad's line above the picture.
    static let line = UIColor.secondarySystemBackground
    /// The folded bar over the picture: how much of the surface lies on the blurred picture (Matgate's page the same).
    static let veil = 0.66
    /// iOS's paste button there has to be opaque – in a bar half transparent as a whole it pastes nothing (tried 24.12.2026) –, so it gets the tone the
    /// veil comes to over most pictures and hardly shows as a spot.
    static let glass = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.17, alpha: 1) : UIColor(white: 0.88, alpha: 1) }

    static let symbol = Font.system(size: 19, weight: .medium)
    static let spot: CGFloat = 38
    static let radius: CGFloat = 24
}

/// A button of the bar: its symbol, on a round spot while it is pressed or switched on.
struct BarButtonStyle: ButtonStyle {
    enum Kind { case plain, on, ends }
    var kind = Kind.plain

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(kind == .plain ? AnyShapeStyle(.primary) : AnyShapeStyle(.white))
            .background {
                Circle()
                    .fill(fill(pressed: configuration.isPressed))
                    .frame(width: BarStyle.spot, height: BarStyle.spot)
            }
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }

    private func fill(pressed: Bool) -> AnyShapeStyle {
        switch kind {
        case .plain: return AnyShapeStyle(Color.primary.opacity(pressed ? 0.14 : 0))
        case .on: return AnyShapeStyle(MatTheme.gate.opacity(pressed ? 0.75 : 1))
        case .ends: return AnyShapeStyle(Color(hex: 0xD92D4A).opacity(pressed ? 0.75 : 1))
        }
    }
}

/// What the session is, in the unfolded bar: its name, below it the state – live, the numbers that are measured.
struct SessionNameLine: View {
    let model: SessionModel

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: model.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            HStack(spacing: 5) {
                SessionDot(model: model)
                Text(verbatim: words)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sessionStatus")
    }

    private var words: String {
        guard model.phase == .live, let sample = model.meter.latest else { return SessionScreen.status(of: model) }
        return [SessionMeter.latency(sample), "\(Int((sample.sent ?? sample.shown).rounded())) fps", sample.kbps.map(SessionMeter.rate)]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// The state as a dot: green, amber and red by the latency; orange while it connects, red when it ended.
struct SessionDot: View {
    let model: SessionModel

    var body: some View {
        Circle()
            .fill(SessionScreen.statusColor(model.phase, latency: model.meter.latest?.latency))
            .frame(width: 8, height: 8)
    }
}

/// Goes to the other open sessions: how many there are, in a small square – as Matgate's page and a phone's browser show it. The list is a small panel, not a
/// `Menu`: nobody is told when a menu is open, so the bar folded itself after its seconds and took the menu along from under the finger (22.12.2026).
struct SessionSwitchButton: View {
    let manager: SessionManager
    let selected: String
    @Binding var open: Bool

    var body: some View {
        Button {
            open = true
        } label: {
            Text(verbatim: "\(manager.sessions.count)")
                .font(.system(size: 12, weight: .bold).monospacedDigit())
                .padding(.horizontal, 3)
                .frame(minWidth: 21, minHeight: 21, maxHeight: 21)
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(lineWidth: 1.8))
                .fixedSize()
                .modifier(BarCell())
        }
        .buttonStyle(BarButtonStyle())
        .accessibilityLabel(Text("Switch session"))
        .accessibilityValue(Text(verbatim: "\(manager.sessions.count)"))
        .accessibilityIdentifier("switchSession")
        .popover(isPresented: $open) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(manager.sessions) { session in
                    Button {
                        open = false
                        manager.presented = session.id
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .opacity(session.id == selected ? 1 : 0)
                            Text(verbatim: session.target.name).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 16)
                        .frame(minWidth: 220, minHeight: BarCell.size)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(session.id == selected ? .isSelected : [])
                }
            }
            .padding(.vertical, 8)
            .presentationCompactAdaptation(.popover)
        }
    }
}
