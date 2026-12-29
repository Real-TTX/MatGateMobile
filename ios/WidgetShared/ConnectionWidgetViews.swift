import MatKit
import SwiftUI
import WidgetKit

/// "Connections": the favourites and what was used last; a tap connects.
struct ConnectionsWidgetView: View {
    let board: ConnectionBoard
    var forcedFamily: WidgetFamily?
    @Environment(\.widgetFamily) private var environmentFamily

    private var rows: Int { (forcedFamily ?? environmentFamily) == .systemLarge ? 7 : 3 }
    private static let columns = 2

    var body: some View {
        let items = Array(board.items.prefix(rows * Self.columns))
        if items.isEmpty {
            NoConnection()
        } else {
            HStack(spacing: 14) {
                ForEach(0..<Self.columns, id: \.self) { column in
                    VStack(spacing: 6) {
                        ForEach(0..<rows, id: \.self) { row in
                            // line by line, as they are read
                            let index = row * Self.columns + column
                            Group {
                                if index < items.count { tile(items[index]) } else { Color.clear }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        }
                    }
                }
            }
        }
    }

    private func tile(_ item: ConnectionBoard.Item) -> some View {
        Link(destination: item.url) {
            HStack(spacing: 8) {
                ProtocolSign(kind: item.kind, size: 32)
                    .widgetAccentable()
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: item.name)
                        .font(.subheadline)
                        .foregroundStyle(Color.primary)
                    if let server = item.server {
                        Text(verbatim: server)
                            .font(.caption2)
                            .foregroundStyle(Color.secondary)
                    }
                }
                .lineLimit(1)
                .privacySensitive()
            }
        }
    }
}

/// One connection, chosen in the widget: on the home screen and on the lock screen.
struct ConnectionWidgetView: View {
    let item: ConnectionBoard.Item?
    var forcedFamily: WidgetFamily?
    @Environment(\.widgetFamily) private var environmentFamily

    var body: some View {
        if let item {
            content(item)
                .widgetURL(item.url)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Connect to \(item.name)"))
        } else {
            NoConnection()
        }
    }

    @ViewBuilder
    private func content(_ item: ConnectionBoard.Item) -> some View {
        switch forcedFamily ?? environmentFamily {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                sign(item, 26)
            }
        case .accessoryRectangular:
            HStack(spacing: 8) {
                sign(item, 24)
                Text(verbatim: item.name)
                    .font(.headline)
                    .lineLimit(2)
                    .privacySensitive()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            VStack(alignment: .leading, spacing: 4) {
                ProtocolSign(kind: item.kind, size: 48)
                    .widgetAccentable()
                Spacer(minLength: 0)
                Text(verbatim: item.name)
                    .font(.headline)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .privacySensitive()
                Text(verbatim: item.server ?? String(localized: "On this device"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    /// On the lock screen iOS colours it.
    private func sign(_ item: ConnectionBoard.Item, _ size: CGFloat) -> some View {
        KindLook.of(item.kind).image
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
    }
}

private struct NoConnection: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if family == .accessoryCircular {
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "desktopcomputer")
            }
            .accessibilityLabel(Text(verbatim: "MatGate"))
        } else {
            Text("Add a connection in MatGate.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
