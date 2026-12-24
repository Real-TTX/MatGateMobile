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
    /// The folded bar over the picture: only iOS's paste button needs a colour of its own there.
    static let glass = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.26, alpha: 1) : UIColor(white: 0.97, alpha: 1) }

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
