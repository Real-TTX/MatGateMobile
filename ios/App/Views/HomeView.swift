import MatKit
import SwiftUI

/// Where "Liste | Kacheln" is kept: Home and the library remember their own (as on the desktop).
enum ConnectionsAs {
    static let home = "home.tiles"
    static let library = "connections.tiles"
}

/// "Home": the places and the order of Matgate's page – a greeting, one field that searches the connections and takes an address, the kinds of a quick
/// connection, what is open with its picture, the favourites, what was used last – made of what iOS has (owner, 24.12.2026: "native looking, aber
/// Position und Layout wie PWA").
struct HomeView: View {
    private static let recentCount = 6
    private static let otherCount = 24

    @Environment(AppModel.self) private var model
    @Environment(FilesWindow.self) private var files
    @Environment(LibraryEditor.self) private var editor
    @Environment(\.showConnections) private var showConnections
    @AppStorage(ConnectionsAs.home) private var tiles = true
    @WideLayout private var wide
    @State private var typed = ""
    @State private var searching = false
    @State private var asked: QuickRequest?

    /// "Schnell verbinden" for a kind.
    struct QuickRequest: Identifiable {
        let kind: RemoteProtocol
        var id: String { kind.name }
    }

    var body: some View {
        List {
            if term.isEmpty {
                kinds
                sections
            } else {
                matches
            }
        }
        .gatePage()
        // on a wide screen the kinds stand right below the field, as they do on a phone
        .contentMargins(.top, wide ? 12 : nil, for: .scrollContent)
        .navigationTitle(Text(verbatim: greeting))
        .pageTitle()
        .pageSearch(text: $typed, isPresented: $searching, prompt: "Search or enter an address")
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .submitLabel(.go)
        .onSubmit(of: .search) {
            if let first = hits.first { take(first) }
        }
        .refreshable { await model.refreshAll(force: true) }
        .toolbar {
            if !wide { brand }
            ToolbarItem(placement: .primaryAction) {
                // a connection only: a folder has no place on Home, it is made in "Verbindungen"
                Button {
                    editor.newConnection()
                } label: {
                    Label("New connection", systemImage: "plus")
                }
                .accessibilityIdentifier("add")
            }
        }
        .sheet(item: $asked) { QuickConnectSheet(kind: $0.kind).environment(model).environment(files) }
    }

    /// The app at the left of the bar, no button.
    @ToolbarContentBuilder
    private var brand: some ToolbarContent {
        if #available(iOS 26.0, *) {
            ToolbarItem(placement: .topBarLeading) { BrandLabel() }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .topBarLeading) { BrandLabel() }
        }
    }

    private var greeting: String {
        #if DEBUG
        // (the pictures of the App Store: the hour of their status bar)
        let hour = ProcessInfo.processInfo.environment["MATGATE_HOUR"].flatMap(Int.init) ?? Calendar.current.component(.hour, from: Date())
        #else
        let hour = Calendar.current.component(.hour, from: Date())
        #endif
        let hello = (4..<11).contains(hour) ? String(localized: "Good morning")
            : (11..<18).contains(hour) ? String(localized: "Good afternoon") : String(localized: "Good evening")
        let name = model.firstName
        return name.isEmpty ? hello : hello + ", " + name
    }

    // MARK: - the field

    private var term: String { typed.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var hits: [HomeHit] { term.isEmpty ? [] : HomeHit.all(for: term, in: model.tree(search: term)) }

    private func take(_ hit: HomeHit) {
        typed = ""
        searching = false
        switch hit.what {
        case .saved(let entry): model.open(entry, in: files)
        case .address(let address, let kind): model.connect(to: address, as: kind, in: files)
        }
    }

    /// The kinds of a quick connection, in their colours; what does not fit the line goes to the next one, as on the page.
    private var kinds: some View {
        Section {
            // (narrow enough for four in the first line of a phone 375 points wide)
            WrappingRow(spacing: 6) {
                ForEach(QuickAddress.kinds, id: \.self) { kind in
                    KindButton(kind: kind) { asked = QuickRequest(kind: kind) }
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
        .listSectionSpacing(12)
    }

    @ViewBuilder
    private var matches: some View {
        let hits = hits
        if hits.isEmpty {
            ContentUnavailableView.search(text: term)
                .listRowBackground(Color.clear)
        } else {
            Section {
                ForEach(hits) { hit in
                    if case .saved(let entry) = hit.what {
                        ConnectionRow(entry: entry, showsFolder: true) { take(hit) }
                    } else {
                        Button {
                            take(hit)
                        } label: {
                            HStack(spacing: 12) {
                                ProtocolSign(kind: hit.kind)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: hit.title)
                                        .foregroundStyle(Color.primary)
                                    Text(verbatim: hit.note)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("home.connect")
                    }
                }
            }
        }
    }

    // MARK: - the sections

    @ViewBuilder
    private var sections: some View {
        let tree = model.tree
        let favorites = tree.favorites
        let recent = model.recent(tree, limit: Self.recentCount, favorites: false)

        if !model.sessions.sessions.isEmpty {
            Section {
                OpenNow(manager: model.sessions)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } header: {
                HomeHeading("Open") {}
            }
        }

        if !favorites.isEmpty {
            Section {
                Connections(entries: favorites, tiles: tiles, showsFolder: true)
            } header: {
                HomeHeading("Favorites") { ListOrTiles(tiles: $tiles) }
            }
        }

        if !recent.isEmpty {
            Section {
                ForEach(recent) { ConnectionRow(entry: $0, used: model.lastUsed($0)) }
            } header: {
                HomeHeading("Recent") {
                    if let showConnections {
                        Button("All", action: showConnections)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(MatTheme.gateText)
                            .accessibilityIdentifier("home.all")
                    }
                }
            }
        }

        if favorites.isEmpty && recent.isEmpty {
            let others = Array(tree.allConnections.prefix(Self.otherCount)).map(\.entry)
            if others.isEmpty {
                Section { EmptyLibraryRow() }
            } else {
                Section {
                    Connections(entries: others, tiles: tiles, showsFolder: true)
                } header: {
                    HomeHeading("Connections") { ListOrTiles(tiles: $tiles) }
                }
            }
        }
    }
}

/// Logo and name of the app in the bar of Home.
private struct BrandLabel: View {
    var body: some View {
        HStack(spacing: 8) {
            Image("Logo")
                .resizable()
                .scaledToFit()
                .frame(width: 30, height: 30)
                .accessibilityHidden(true)
            Text(verbatim: "MatGate")
                .font(.headline)
                .fixedSize()
        }
    }
}

/// What Home's field found: a saved connection, or an address to connect to with a kind.
struct HomeHit: Identifiable {
    enum What {
        case saved(ConnectionEntry)
        case address(QuickAddress, RemoteProtocol)
    }

    let what: What
    let title: String
    let note: String

    var id: String {
        switch what {
        case .saved(let entry): return entry.id
        case .address(_, let kind): return "address:" + kind.name
        }
    }

    var kind: RemoteProtocol {
        switch what {
        case .saved(let entry): return entry.protocolKind
        case .address(_, let kind): return kind
        }
    }

    var isAddress: Bool {
        if case .address = what { return true }
        return false
    }

    /// The saved ones that match – by name first – and, where an address was typed or nothing matches, the address with every kind it may mean. One of
    /// those comes first unless something saved is at exactly this address: "10.0.0.5" must not open the "10.0.0.50" of the list.
    static func all(for term: String, in tree: LibraryTree) -> [HomeHit] {
        func rank(_ entry: ConnectionEntry) -> Int {
            let name = entry.name.lowercased(), typed = term.lowercased()
            return name == typed ? 0 : name.hasPrefix(typed) ? 1 : name.contains(typed) ? 2 : 3
        }
        let found = tree.allConnections.map(\.entry).filter(\.isSupported).enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.prefix(6).map(\.element)
        var hits = found.map { entry in
            HomeHit(what: .saved(entry), title: entry.name, note: [entry.protocolKind.label, entry.address].filter { !$0.isEmpty }.joined(separator: " · "))
        }
        guard QuickAddress.looksLikeAddress(term) || found.isEmpty, let address = QuickAddress(term) else { return hits }

        var ways = address.ways.map { kind in
            HomeHit(what: .address(address, kind), title: kind.isWebsite ? String(localized: "Open website") : String(localized: "Connect with \(kind.label)"), note: term)
        }
        let known = found.contains { entry in
            entry.name.lowercased() == term.lowercased() || entry.address.lowercased() == address.host.lowercased() || entry.address.lowercased() == term.lowercased()
        }
        if !known { hits.insert(ways.removeFirst(), at: 0) }
        return hits + ways
    }
}

/// "Schnell verbinden": a kind and an address, nothing is saved.
struct QuickConnectSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(FilesWindow.self) private var files
    @Environment(\.dismiss) private var dismiss
    @State var kind: RemoteProtocol
    @State private var text = ""
    @FocusState private var focused: Bool

    private var address: QuickAddress? { QuickAddress(text, wanted: kind) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ProtocolPicker(selection: $kind, hasDatabases: false)
                    TextField(kind.isWebsite ? "Address (https://…)" : kind == .webdav ? "Address or URL (https://…)" : "Address (computer name or IP)", text: $text)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .focused($focused)
                        .onSubmit(connect)
                        // "sftp://nas" says it itself
                        .onChange(of: text) { _, typed in
                            if let named = QuickAddress.named(typed, beside: kind) { kind = named }
                        }
                        .accessibilityIdentifier("quick.address")
                }
                .listRowBackground(PageLook.card)
            }
            .gatePage()
            .navigationTitle("Quick connect")
            .navigationBarTitleDisplayMode(.inline)
            .solidBar()
            .toolbar {
                FittingTitle(title: Text("Quick connect"))
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("quick.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect", action: connect)
                        .disabled(address == nil)
                        .accessibilityIdentifier("quick.connect")
                }
            }
        }
        .presentationDetents([.height(240), .medium])
        .presentationDragIndicator(.visible)
        .onAppear { focused = true }
    }

    private func connect() {
        guard let address else { return }
        dismiss()
        model.connect(to: address, as: kind, in: files)
    }
}

/// Views beside each other, in as many lines as they need.
struct WrappingRow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = lines(proposal.width ?? .infinity, subviews)
        return CGSize(width: lines.map(\.width).max() ?? 0, height: lines.map(\.height).reduce(0, +) + spacing * CGFloat(max(lines.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(bounds.width, subviews) {
            var x = bounds.minX
            for index in line.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (line.height - size.height) / 2), proposal: .unspecified)
                x += size.width + spacing
            }
            y += line.height + spacing
        }
    }

    private struct Line {
        var items: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func lines(_ width: CGFloat, _ subviews: Subviews) -> [Line] {
        var lines: [Line] = []
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if let last = lines.last, last.width + spacing + size.width <= width {
                lines[lines.count - 1].width += spacing + size.width
                lines[lines.count - 1].height = max(last.height, size.height)
                lines[lines.count - 1].items.append(index)
            } else {
                lines.append(Line(items: [index], width: size.width, height: size.height))
            }
        }
        return lines
    }
}

/// A kind of a quick connection: a button in its colour.
struct KindButton: View {
    let kind: RemoteProtocol
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let look = KindLook.of(kind)
        Button(action: action) {
            HStack(spacing: 5) {
                look.image
                    .resizable()
                    .scaledToFit()
                    .frame(width: 17, height: 17)
                Text(verbatim: kind.label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.primary)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(look.colour(dark: scheme == .dark))
        .accessibilityLabel(Text("Connect with \(kind.label)"))
        .accessibilityIdentifier("home.kind." + kind.label.lowercased())
    }
}

/// The heading of a section of Home, what belongs to it at the right.
struct HomeHeading<End: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let end: () -> End

    init(_ title: LocalizedStringKey, @ViewBuilder end: @escaping () -> End) {
        self.title = title
        self.end = end
    }

    var body: some View {
        HStack {
            Text(title)
                .font(.headline)
                .foregroundStyle(Color.primary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            end()
        }
        .textCase(nil)
        .headingInsets()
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
    @Environment(FilesWindow.self) private var files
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
                    if entry.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.footnote)
                            .foregroundStyle(PageLook.star)
                            .accessibilityLabel(Text("Favorite"))
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text(verbatim: entry.name)
                            .font(.body.weight(.medium))
                            .foregroundStyle(entry.isSupported ? Color.primary : Color.secondary)
                            .lineLimit(1)
                        if model.sessions.session(entry.id) != nil { LiveDot() }
                    }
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
            .background(PageLook.card, in: RoundedRectangle(cornerRadius: ConnectionTile.radius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: ConnectionTile.radius, style: .continuous))
        } primaryAction: {
            model.open(entry, in: files)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityHint(entry.hint)
        .accessibilityIdentifier("connection")
    }
}
