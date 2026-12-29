import SwiftUI
import WidgetKit

/// The app's side of the widgets (docs/MATGATE.md › 21): what they show, and what a tap on them opens.
extension ConnectionBoard {
    @MainActor
    init(_ model: AppModel) {
        let tree = model.tree
        let favorites = tree.favorites.filter(\.isSupported)
        let used = model.recent(tree, limit: .max, favorites: false).filter(\.isSupported)
        let known = Set((favorites + used).map(\.id))
        let others = tree.allConnections.map(\.entry).filter { $0.isSupported && !known.contains($0.id) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let names = Dictionary(model.accounts.map { ($0.id, $0.name) }) { first, _ in first }
        items = (favorites + used + others).map { entry in
            var item = Item(id: entry.id, name: entry.name, kind: entry.protocolKind)
            if case .matgate(let account, _) = entry { item.server = names[account] }
            return item
        }
    }
}

extension AppModel {
    /// Hands the connections to the widgets. Nothing of a test run gets there.
    func shareWithWidgets() {
        guard !temporary, ConnectionBoard(self).write() else { return }
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// A tap on a widget: the connection opens as if it were tapped in the list. The address names one by its id; one this device does not have opens nothing.
    func follow(_ url: URL, in files: FilesWindow) async {
        guard let id = ConnectionBoard.id(in: url) else { return }
        func entry() -> ConnectionEntry? { tree.allConnections.map(\.entry).first { $0.id == id && $0.isSupported } }
        // the app was started by the tap: the library is not read yet
        if entry() == nil { await load() }
        guard let entry = entry() else { return }
        // it is open already, or a statement runs that only the person stops
        guard browsing?.id != entry.id, !runsStatement else { return }
        if let model = files.model {
            // files on their way are not broken off
            guard !model.isTransferring else { return }
            // the same ones are open
            if entry.opensFiles, FilesTarget.Source(entry) == model.target.source { return }
            files.close()
        }
        browsing = nil
        open(entry, in: files)
    }
}

private extension FilesTarget.Source {
    init(_ entry: ConnectionEntry) {
        switch entry {
        case .local(let connection): self = .local(connection.id)
        case .matgate(let account, let item): self = .matgate(account: account, connection: item.id)
        }
    }
}

#if DEBUG
/// `MATGATE_WIDGET_GALLERY=1` (DEBUG): the widgets in their sizes with the connections of the app – no script can place a widget in the simulator.
struct WidgetGallery: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let board = ConnectionBoard(model)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 16) {
                    tile(ConnectionWidgetView(item: board.items.first, forcedFamily: .systemSmall), 170, 170)
                    tile(ConnectionWidgetView(item: board.items.first { $0.server != nil }, forcedFamily: .systemSmall), 170, 170)
                }
                tile(ConnectionsWidgetView(board: board, forcedFamily: .systemMedium), 356, 170)
                tile(ConnectionsWidgetView(board: board, forcedFamily: .systemLarge), 356, 370)
                HStack(spacing: 16) {
                    ConnectionWidgetView(item: board.items.first, forcedFamily: .accessoryCircular).frame(width: 72, height: 72).clipShape(Circle())
                    ConnectionWidgetView(item: board.items.first, forcedFamily: .accessoryRectangular).frame(width: 170, height: 72)
                }
                .padding(14)
                .background(Color(white: 0.15), in: RoundedRectangle(cornerRadius: 20))
                .environment(\.colorScheme, .dark)
            }
            .padding()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("widgetGallery")
        }
        .frame(maxWidth: .infinity)
        .background(Color(.systemGroupedBackground))
    }

    private func tile(_ content: some View, _ width: CGFloat, _ height: CGFloat) -> some View {
        content
            .padding(16)
            .frame(width: width, height: height)
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}
#endif
