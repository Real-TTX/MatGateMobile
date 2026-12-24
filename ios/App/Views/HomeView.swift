import MatKit
import SwiftUI

/// Where "Liste | Kacheln" is kept: Home and the library remember their own (as on the desktop).
enum ConnectionsAs {
    static let home = "home.tiles"
    static let library = "connections.tiles"
}

/// "Home": the open sessions, the favourites and what was used last – one tap opens. Without them the connections there are, without any the way
/// to the first one.
struct HomeView: View {
    private static let recentCount = 8
    private static let otherCount = 24

    @Environment(AppModel.self) private var model
    @AppStorage(ConnectionsAs.home) private var tiles = true
    @State private var search = ""

    var body: some View {
        let tree = model.tree
        let favorites = tree.favorites
        let recent = recent(tree)
        List {
            if !search.isEmpty {
                SearchResults(term: search)
            } else {
                if !model.sessions.sessions.isEmpty {
                    Section("Open sessions") {
                        ForEach(model.sessions.sessions) { session in
                            Button {
                                model.sessions.presented = session.id
                            } label: {
                                Label {
                                    Text(verbatim: session.target.name)
                                        .foregroundStyle(Color.primary)
                                } icon: {
                                    Image(systemName: session.target.protocolKind.symbol)
                                }
                            }
                            .accessibilityIdentifier("home.session")
                        }
                    }
                }

                if !favorites.isEmpty {
                    Section("Favorites") {
                        Connections(entries: favorites, tiles: tiles, showsFolder: true)
                    }
                }

                if !recent.isEmpty {
                    Section("Recently used") {
                        Connections(entries: recent, tiles: tiles, showsFolder: true)
                    }
                }

                if favorites.isEmpty && recent.isEmpty {
                    let others = Array(tree.allConnections.prefix(Self.otherCount))
                    if others.isEmpty {
                        EmptyLibraryRow()
                    } else {
                        Section("Connections") {
                            Connections(entries: others.map(\.entry), tiles: tiles, showsFolder: true)
                        }
                    }
                }
            }
        }
        .matReadableWidth()
        .navigationTitle(Text(verbatim: "Home"))
        .searchable(text: $search, prompt: Text("Name, address, user"))
        .refreshable { await model.refreshAll(force: true) }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                ViewSwitch(tiles: $tiles)
            }
            ToolbarItem(placement: .primaryAction) {
                AddMenu(folderID: nil)
            }
        }
    }

    /// The own connections used last; a favourite stands above already.
    private func recent(_ tree: LibraryTree) -> [ConnectionEntry] {
        let used = tree.allConnections.map(\.entry).filter { !$0.isFavorite && $0.local?.lastUsed != nil }
        return Array(used.sorted { ($0.local?.lastUsed?.date ?? .distantPast) > ($1.local?.lastUsed?.date ?? .distantPast) }.prefix(Self.recentCount))
    }
}

/// The button "Als Kacheln" / "Als Liste" of a page with connections.
struct ViewSwitch: View {
    @Binding var tiles: Bool

    var body: some View {
        Button {
            withAnimation { tiles.toggle() }
        } label: {
            if tiles {
                Label("Show as a list", systemImage: "list.bullet")
            } else {
                Label("Show as tiles", systemImage: "square.grid.2x2")
            }
        }
        .accessibilityIdentifier("viewSwitch")
    }
}

/// Connections of a section, as rows or as tiles in one row of the list.
struct Connections: View {
    let entries: [ConnectionEntry]
    let tiles: Bool
    var showsFolder = false
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        if tiles {
            if !entries.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: width == .regular ? 210 : 155), spacing: 12)], spacing: 12) {
                    ForEach(entries) { ConnectionTile(entry: $0) }
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        } else {
            ForEach(entries) { ConnectionRow(entry: $0, showsFolder: showsFolder) }
        }
    }
}

/// A connection as a tile: a tap opens it, a long press offers the rest.
struct ConnectionTile: View {
    /// The list rounds the outer corners of its rows like this; a smaller one would leave a tile with two kinds of corners.
    static let radius: CGFloat = 26

    @Environment(AppModel.self) private var model
    let entry: ConnectionEntry

    var body: some View {
        // a menu with a first action, not `.contextMenu`: in a row of a List that belongs to the whole row, the long press on any tile had the first one's
        Menu {
            ConnectionMenu(entry: entry)
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    ConnectionIcon(entry: entry)
                    Spacer(minLength: 0)
                    if model.sessions.session(entry.id) != nil {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .foregroundStyle(MatTheme.gateText)
                            .accessibilityLabel(Text("Open"))
                    }
                    if entry.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundStyle(.yellow)
                            .accessibilityLabel(Text("Favorite"))
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: entry.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(entry.isSupported ? Color.primary : Color.secondary)
                        .lineLimit(1)
                    Text(verbatim: [entry.protocolKind.label, entry.address].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    ConnectionNote(entry: entry)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 108, alignment: .topLeading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: ConnectionTile.radius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: ConnectionTile.radius, style: .continuous))
        } primaryAction: {
            model.open(entry)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityHint(entry.opensInApp ? (entry.protocolKind.isDatabase ? Text("Opens the database") : Text("Opens the website"))
                           : entry.isSupported ? Text("Opens the session") : Text("Not yet in MatGate"))
        .accessibilityIdentifier("connection")
    }
}
