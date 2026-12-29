import MatKit
import SwiftUI

// MARK: - the phone

/// The phone (and a narrow window): Home · Verbindungen · Sitzungen · Einstellungen; a session opens full screen over them.
struct PhoneRootView: View {
    @Environment(AppModel.self) private var model
    @State private var tab = "home"

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack {
                HomeView()
                    .environment(\.showConnections) { tab = "library" }
            }
            .browsing()
            .tabItem { Label { Text(verbatim: "Home") } icon: { Image(systemName: "house") } }
            .tag("home")

            NavigationStack {
                LibraryHome()
            }
            .browsing()
            .tabItem { Label("Connections", systemImage: "desktopcomputer") }
            .tag("library")

            NavigationStack {
                SessionsList()
            }
            .tabItem { Label("Sessions", systemImage: "rectangle.on.rectangle") }
            .badge(model.sessions.sessions.count)
            .tag("sessions")

            NavigationStack {
                SettingsView()
            }
            .tabItem { Label("Settings", systemImage: "gearshape") }
            .tag("settings")
        }
        // shown while one is chosen, not one cover per session: another one takes the place of the first without a cover going and coming
        .fullScreenCover(isPresented: Binding(get: { model.sessions.presented.flatMap(model.sessions.session) != nil },
                                              set: { if !$0 { model.sessions.presented = nil } })) {
            PhoneSession()
                .environment(model)
                .environment(\.goToNewConnection) {
                    tab = "home"
                    model.sessions.presented = nil
                }
        }
    }
}

/// The session chosen, over the phone's pages; the last one while the cover goes.
private struct PhoneSession: View {
    @Environment(AppModel.self) private var model
    @State private var last: SessionManager.Session?

    private var chosen: SessionManager.Session? { model.sessions.presented.flatMap(model.sessions.session) }

    var body: some View {
        ZStack {
            if let session = chosen ?? last {
                // by its name: a closure without one went to the last parameter (`onHome`), and the phone took the iPad's layout
                SessionView(session: session, manager: model.sessions, onLibrary: { model.sessions.presented = nil })
            }
        }
        .onChange(of: chosen, initial: true) { _, session in
            if let session { last = session }
        }
    }
}

/// "Verbindungen" on the phone, as Matgate's page lists them: the favourites, what was used last, then every folder as a group that unfolds in place – the own
/// ones first, then server by server; a search over all of them.
struct LibraryHome: View {
    private static let recentCount = 5

    @Environment(AppModel.self) private var model
    @AppStorage(ConnectionsAs.library) private var tiles = false
    @State private var search = ""

    var body: some View {
        let tree = model.tree
        let recent = model.recent(tree, limit: Self.recentCount, favorites: true)
        List {
            if !search.isEmpty {
                SearchResults(term: search)
            } else {
                if !tree.favorites.isEmpty {
                    ConnectionGroup("favorites", String(localized: "Favorites"), symbol: "star", colour: PageLook.star, count: tree.favorites.count) {
                        Connections(entries: tree.favorites, tiles: tiles, showsFolder: true)
                    }
                }
                if !recent.isEmpty {
                    ConnectionGroup("recent", String(localized: "Recent"), symbol: "clock", colour: Color(.secondaryLabel), count: recent.count) {
                        Connections(entries: recent, tiles: tiles, showsFolder: true)
                    }
                }

                if !model.servers.isEmpty { SourceTitle(title: tree.own.title) }
                Levels(section: tree.own, tiles: tiles)
                if tree.own.count == 0 && tree.own.folders.isEmpty {
                    Section { EmptyLibraryRow() }
                }

                // server by server: its connections, then its remote support
                ForEach(model.servers) { server in
                    if let section = tree.sections.first(where: { $0.account?.id == server.matgate?.id && $0.account != nil }) {
                        SourceTitle(title: section.title, account: section.account?.id)
                        Levels(section: section, tiles: tiles)
                        if let account = section.account { MatgateState(account: account, isEmpty: section.count == 0) }
                    }
                    if let account = server.desk {
                        DeskSection(account: account)
                    }
                }
            }
        }
        .listSectionSpacing(.compact)
        .gatePage()
        .navigationTitle("Connections")
        .pageTitle()
        .navigationDestination(for: DeskPage.self) { DeskPageView(page: $0) }
        .pageSearch(text: $search, prompt: "Search")
        .refreshable { await model.refreshAll(force: true) }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ViewSwitch(tiles: $tiles)
            }
            ToolbarItem(placement: .primaryAction) {
                AddMenu(folderID: nil)
            }
        }
    }

    /// Whose connections follow.
    private struct SourceTitle: View {
        @Environment(AppModel.self) private var model
        @Environment(LibraryEditor.self) private var editor
        let title: String
        /// The Matgate they are on; nil: this device.
        var account: UUID?

        var body: some View {
            Section {} header: {
                HStack {
                    Text(verbatim: title)
                        .font(.title3.bold())
                        .foregroundStyle(Color.primary)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    if let account, model.canCreate(on: account) {
                        Button {
                            editor.open(.init(account: account))
                        } label: {
                            Image(systemName: "plus")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(MatTheme.gateText)
                                .frame(width: 44, height: 32, alignment: .trailing)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(Text("New connection"))
                        .accessibilityIdentifier("matgate.add")
                    }
                }
                .textCase(nil)
                .headingInsets()
            }
        }
    }

    /// Every folder of a section and what is in none, one group after the other; a folder in a folder follows it with its path.
    private struct Levels: View {
        let section: TreeSection
        let tiles: Bool
        @AppStorage(Folded.key) private var folded = ""

        private struct Level: Identifiable {
            let folder: TreeFolder
            let title: String
            var id: UUID { folder.id }
        }

        private func levels(_ folders: [TreeFolder], _ path: String) -> [Level] {
            folders.flatMap { folder -> [Level] in
                let title = path.isEmpty ? folder.name : path + " / " + folder.name
                let level = Level(folder: folder, title: title)
                return Folded.contains(folder.id.uuidString, in: folded) ? [level] : [level] + levels(folder.folders, title)
            }
        }

        var body: some View {
            ForEach(levels(section.folders, "")) { level in
                ConnectionGroup(level.folder.id.uuidString, level.title, symbol: "folder", colour: MatTheme.gateText, count: level.folder.count, scope: level.folder.scope) {
                    if level.folder.connections.isEmpty && level.folder.folders.isEmpty {
                        Text("No connections here.")
                            .foregroundStyle(.secondary)
                    } else {
                        Connections(entries: level.folder.connections, tiles: tiles)
                    }
                }
            }
            if !section.connections.isEmpty {
                if section.folders.isEmpty {
                    Section { Connections(entries: section.connections, tiles: tiles) }
                } else {
                    ConnectionGroup("loose." + section.id, String(localized: "No folder"), symbol: "tray", colour: Color(.secondaryLabel), count: section.connections.count) {
                        Connections(entries: section.connections, tiles: tiles)
                    }
                }
            }
        }
    }

    /// A group of connections: its heading folds it.
    private struct ConnectionGroup<Content: View>: View {
        let id: String
        let title: String
        let symbol: String
        let colour: Color
        let count: Int
        let scope: LibraryScope?
        @ViewBuilder let content: () -> Content
        @AppStorage(Folded.key) private var folded = ""

        init(_ id: String, _ title: String, symbol: String, colour: Color, count: Int, scope: LibraryScope? = nil, @ViewBuilder content: @escaping () -> Content) {
            self.id = id
            self.title = title
            self.symbol = symbol
            self.colour = colour
            self.count = count
            self.scope = scope
            self.content = content
        }

        var body: some View {
            let open = !Folded.contains(id, in: folded)
            Section {
                if open { content() }
            } header: {
                GroupHeading(title: title, symbol: symbol, colour: colour, count: count, open: open, scope: scope) {
                    withAnimation(.snappy(duration: 0.25)) { folded = Folded.toggled(id, in: folded) }
                }
            }
        }
    }

    private struct GroupHeading: View {
        @Environment(AppModel.self) private var model
        @Environment(LibraryEditor.self) private var editor
        let title: String
        let symbol: String
        let colour: Color
        let count: Int
        let open: Bool
        let scope: LibraryScope?
        let toggle: () -> Void

        var body: some View {
            Group {
                if case .own(let id?) = scope, let folder = model.data.folder(id) {
                    // the own folders: a long press offers what one can do with them
                    Menu {
                        Button("New connection", systemImage: "desktopcomputer") { editor.newConnection(in: id) }
                        Button("New folder", systemImage: "folder.badge.plus") { editor.newFolder(in: id) }
                        Divider()
                        Button("Rename folder", systemImage: "pencil") { editor.rename(folder) }
                        Button("Delete folder", systemImage: "trash", role: .destructive) { editor.deleteFolder = folder }
                    } label: {
                        label
                    } primaryAction: {
                        toggle()
                    }
                    .menuStyle(.button)
                } else if case .matgate(let account, let path) = scope, model.canCreate(on: account) {
                    Menu {
                        Button("New connection", systemImage: "desktopcomputer") { editor.open(.init(account: account, path: path)) }
                    } label: {
                        label
                    } primaryAction: {
                        toggle()
                    }
                    .menuStyle(.button)
                } else {
                    Button(action: toggle) { label }
                }
            }
            .buttonStyle(.plain)
            .textCase(nil)
            .headingInsets()
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityValue(open ? Text("Unfolded") : Text("Folded"))
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(scope == nil ? "group" : "folder")
        }

        private var label: some View {
            HStack(spacing: 9) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .bold))
                    .rotationEffect(.degrees(open ? 0 : -90))
                    .foregroundStyle(Color(.secondaryLabel))
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(colour)
                Text(verbatim: title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(verbatim: "\(count)")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Color(.secondaryLabel))
            }
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
    }
}

/// The groups of the list that are folded, kept on this device.
enum Folded {
    static let key = "connections.folded"

    static func contains(_ id: String, in folded: String) -> Bool {
        folded.split(separator: "|").contains { $0 == id }
    }

    static func toggled(_ id: String, in folded: String) -> String {
        var ids = folded.split(separator: "|").map(String.init)
        if let index = ids.firstIndex(of: id) { ids.remove(at: index) } else { ids.append(id) }
        return ids.joined(separator: "|")
    }
}

/// Why a Matgate shows no connections, or none that are fresh.
struct MatgateState: View {
    @Environment(AppModel.self) private var model
    let account: MatgateAccount
    let isEmpty: Bool

    var body: some View {
        if let problem = model.problems[account.id] {
            Section {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        } else if isEmpty {
            Section {
                if model.refreshing.contains(account.id) {
                    ProgressView()
                } else {
                    Text("No connections in this MatGate.")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// The folders (pushed) and connections of a level.
struct ScopeRows: View {
    let folders: [TreeFolder]
    let connections: [ConnectionEntry]
    @AppStorage(ConnectionsAs.library) private var tiles = false

    var body: some View {
        ForEach(folders) { folder in
            NavigationLink(value: folder.scope) {
                FolderRow(folder: folder)
            }
        }
        if !(tiles && !folders.isEmpty) {
            Connections(entries: connections, tiles: tiles)
        }
    }
}

/// The tiles of a level that has folders too: a section of their own below the folders' (`ScopeRows` leaves them out).
struct TilesBelowFolders: View {
    let folders: [TreeFolder]
    let connections: [ConnectionEntry]
    @AppStorage(ConnectionsAs.library) private var tiles = false

    var body: some View {
        if tiles && !folders.isEmpty && !connections.isEmpty {
            Section {
                Connections(entries: connections, tiles: true)
            }
            .listSectionSpacing(12)
        }
    }
}

/// A level of the library: a folder of this device or of a Matgate, or the top of a Matgate.
struct ScopeView: View {
    @Environment(AppModel.self) private var model
    @Environment(LibraryEditor.self) private var editor
    let scope: LibraryScope
    @AppStorage(ConnectionsAs.library) private var tiles = false
    @State private var search = ""

    var body: some View {
        let tree = model.tree
        let contents = tree.contents(scope)
        List {
            if !search.isEmpty {
                SearchResults(term: search)
            } else if contents.folders.isEmpty && contents.connections.isEmpty {
                if case .own = scope {
                    EmptyLibraryRow(folderID: scope.folderID)
                } else {
                    Text("No connections here.")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section {
                    ScopeRows(folders: contents.folders, connections: contents.connections)
                }
                TilesBelowFolders(folders: contents.folders, connections: contents.connections)
            }
        }
        .gatePage()
        .navigationTitle(Text(verbatim: title(tree)))
        .pageTitle()
        .listSearch(text: $search, prompt: "Name, address, user")
        .refreshable { await model.refreshAll(force: true) }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ViewSwitch(tiles: $tiles)
            }
            if case .matgate(let account, let path) = scope, model.canCreate(on: account) {
                ToolbarItem(placement: .primaryAction) {
                    Button("New connection", systemImage: "plus") { editor.open(.init(account: account, path: path)) }
                        .accessibilityIdentifier("add")
                }
            }
            if case .own(let folderID) = scope {
                ToolbarItem(placement: .primaryAction) {
                    AddMenu(folderID: folderID)
                }
                if let folderID, let folder = model.data.folder(folderID) {
                    ToolbarItem(placement: .secondaryAction) {
                        Button("Rename folder", systemImage: "pencil") { editor.rename(folder) }
                    }
                    ToolbarItem(placement: .secondaryAction) {
                        Button("Delete folder", systemImage: "trash", role: .destructive) { editor.deleteFolder = folder }
                    }
                }
            }
        }
    }

    private func title(_ tree: LibraryTree) -> String {
        if let id = scope.folderID, let folder = tree.folder(id) {
            return folder.name
        }
        switch scope {
        case .own: return String(localized: "On this device")
        case .matgate(let account, let path):
            // (a folder of a Matgate goes with its last connection)
            return path.split(separator: "/").last.map(String.init) ?? model.accounts.first { $0.id == account }?.name ?? "MatGate"
        }
    }
}

/// What a search finds in the whole library: the connections with the folder they are in.
struct SearchResults: View {
    @Environment(AppModel.self) private var model
    let term: String

    var body: some View {
        let tree = model.tree(search: term)
        let found = tree.allConnections
        if found.isEmpty {
            ContentUnavailableView.search(text: term)
        } else {
            let sections = Dictionary(grouping: found, by: \.section.id)
            ForEach(tree.sections.filter { sections[$0.id] != nil }) { section in
                Section {
                    ForEach(sections[section.id] ?? []) { result in
                        ConnectionRow(entry: result.entry, folderPath: result.path)
                    }
                } header: {
                    Text(verbatim: section.title)
                }
            }
        }
    }
}

/// The first connection of an empty library.
struct EmptyLibraryRow: View {
    @Environment(LibraryEditor.self) private var editor
    var folderID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No connections yet")
                .font(.headline)
            Text("Add a computer with RDP or VNC – in your network or through your VPN.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button {
                editor.newConnection(in: folderID)
            } label: {
                // white like its title: inside a list row the icon of a plain Label takes the tint (dark green on the green fill)
                Label {
                    Text("Add connection")
                } icon: {
                    Image(systemName: "plus")
                        .foregroundStyle(.white)
                }
                .foregroundStyle(.white)
            }
            .buttonStyle(.borderedProminent)
            .tint(MatTheme.gate)
            .padding(.top, 4)
            .accessibilityIdentifier("addFirstConnection")
        }
        .padding(.vertical, 6)
    }
}

/// "+": a connection or a folder (in the folder shown).
struct AddMenu: View {
    @Environment(LibraryEditor.self) private var editor
    let folderID: UUID?

    var body: some View {
        Menu {
            Button("New connection", systemImage: "desktopcomputer") { editor.newConnection(in: folderID) }
                .accessibilityIdentifier("newConnection")
            Button("New folder", systemImage: "folder.badge.plus") { editor.newFolder(in: folderID) }
                .accessibilityIdentifier("newFolder")
        } label: {
            Label("Add", systemImage: "plus")
        }
        .accessibilityIdentifier("add")
    }
}

// MARK: - rows

struct FolderRow: View {
    let folder: TreeFolder

    var body: some View {
        Label {
            HStack {
                Text(verbatim: folder.name)
                Spacer()
                Text(verbatim: "\(folder.count)")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        } icon: {
            Image(systemName: "folder")
                .foregroundStyle(MatTheme.gateText)
        }
        .accessibilityIdentifier("folder")
    }
}

/// A connection: a tap opens its session or its files; the others are shown dimmed ("In MatGate noch nicht").
struct ConnectionRow: View {
    @Environment(AppModel.self) private var model
    @Environment(FilesWindow.self) private var files
    @Environment(LibraryEditor.self) private var editor
    let entry: ConnectionEntry
    var showsFolder = false
    var folderPath = ""
    /// When it was opened last ("Zuletzt" on Home): at the right, the address left out.
    var used: Date?
    /// What a tap does instead of only opening it.
    var tapped: (() -> Void)?

    var body: some View {
        Button {
            if let tapped { tapped() } else { model.open(entry, in: files) }
        } label: {
            HStack(spacing: 12) {
                ConnectionIcon(entry: entry)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(verbatim: entry.name)
                            .foregroundStyle(entry.isSupported ? Color.primary : Color.secondary)
                            .lineLimit(1)
                        if model.sessions.running(entry.id) != nil { LiveDot() }
                        if entry.isFavorite {
                            Image(systemName: "star.fill")
                                .font(.caption)
                                .foregroundStyle(PageLook.star)
                                .accessibilityLabel(Text("Favorite"))
                        }
                    }
                    if used == nil {
                        Text(verbatim: subtitle)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        ConnectionNote(entry: entry)
                    }
                }
                Spacer(minLength: 0)
                if let used {
                    Text(verbatim: used.whenUsed)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // not `.disabled` for a protocol MatGate cannot open: that took the context menu and the swipes too, so a connection of ThixGate (a
        // website …) could not be edited or deleted here; a tap on it does nothing (`AppModel.open`)
        .accessibilityHint(entry.hint)
        .accessibilityIdentifier("connection")
        .contextMenu { ConnectionMenu(entry: entry) }
        .swipeActions(edge: .trailing) {
            if let connection = entry.local {
                // a red button without the destructive role: the list would take the row away before the question
                Button {
                    editor.deleteConnection = connection
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .tint(.red)
                Button {
                    editor.edit(connection)
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
            }
            if let server = entry.deletesOnServer {
                Button {
                    editor.deleteOnServer = server
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .tint(.red)
            }
            if let server = entry.editsOnServer {
                Button {
                    editor.open(server)
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
            }
        }
        .swipeActions(edge: .leading) {
            if let connection = entry.local {
                Button {
                    Task { await model.toggleFavorite(connection.id) }
                } label: {
                    if connection.isFavorite {
                        Label("Remove from favorites", systemImage: "star.slash")
                    } else {
                        Label("Add to favorites", systemImage: "star")
                    }
                }
                .tint(.yellow)
            }
        }
    }

    private var subtitle: String {
        var parts = [entry.protocolKind.label, entry.address]
        if showsFolder, let connection = entry.local, connection.folderId != nil {
            parts.append(model.data.path(of: connection.folderId).map(\.name).joined(separator: " / "))
        }
        if !folderPath.isEmpty {
            parts.append(folderPath)
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

}

/// The sign of a connection; dimmed for what MatGate does not open.
struct ConnectionIcon: View {
    @Environment(AppModel.self) private var model
    let entry: ConnectionEntry

    var body: some View {
        let asked = model.askingAgent == entry.id
        ProtocolSign(kind: entry.protocolKind, dimmed: !entry.isSupported)
            .opacity(asked ? 0.25 : 1)
            .overlay { if asked { ProgressView() } }
    }
}

/// What to know before opening a connection (a row and a tile say it alike), or nothing.
struct ConnectionNote: View {
    let entry: ConnectionEntry

    var body: some View {
        Group {
            if !entry.isSupported {
                entry.whyNot
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if entry.local == nil && (entry.opensInApp || entry.opensFiles) {
                if entry.isWatchOnly && !entry.protocolKind.isWebsite {
                    Text("Read only")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if entry.isWatchOnly {
                Text("Watch only")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if entry.local?.isUnencrypted == true {
                Text("Unencrypted")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if entry.local?.skipsCertificate == true {
                Text("Certificate not checked")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }
}

extension ConnectionEntry {
    /// Why it does not open: this app has nothing for it, or its Matgate is too old for the app.
    var whyNot: Text {
        needsNewerMatgate ? Text("This MatGate server needs an update") : Text("Not yet in MatGate")
    }

    /// What a tap does, for VoiceOver.
    var hint: Text {
        guard isSupported else { return whyNot }
        if opensFiles { return Text("Opens the files") }
        if opensInApp { return protocolKind.isDatabase ? Text("Opens the database") : Text("Opens the website") }
        return Text("Opens the session")
    }
}

/// What a long press on a connection offers.
struct ConnectionMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(FilesWindow.self) private var files
    @Environment(LibraryEditor.self) private var editor
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var multipleWindows
    let entry: ConnectionEntry

    var body: some View {
        if entry.opensInApp {
            Button("Open in the app", systemImage: "arrow.up.forward.app") { model.open(entry, in: files) }
        } else if entry.opensFiles {
            Button("Open files", systemImage: "folder") { model.open(entry, in: files) }
        } else if entry.isSupported {
            Button("Connect", systemImage: "play.fill") { model.open(entry, in: files) }
            if entry.protocolKind.isAgent, case .matgate(let account, let item) = entry { agent(account, item) }
            if multipleWindows && UIDevice.current.userInterfaceIdiom == .pad, let target = SessionTarget(entry) {
                Button("Open in new window", systemImage: "macwindow.badge.plus") {
                    model.open(entry, in: files, present: false)
                    openWindow(id: "session", value: target.id)
                }
            }
        }
        if let connection = entry.local {
            Button("Edit", systemImage: "pencil") { editor.edit(connection) }
            if connection.isFavorite {
                Button("Remove from favorites", systemImage: "star.slash") { Task { await model.toggleFavorite(connection.id) } }
            } else {
                Button("Add to favorites", systemImage: "star") { Task { await model.toggleFavorite(connection.id) } }
            }
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) { editor.deleteConnection = connection }
        }
        if let server = entry.editsOnServer {
            Button("Edit", systemImage: "pencil") { editor.open(server) }
        }
        if let server = entry.deletesOnServer {
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) { editor.deleteOnServer = server }
        }
    }

    /// What it offered last; before it was ever asked, everything an agent may have. One that is only watched has its screen alone.
    @ViewBuilder
    private func agent(_ account: UUID, _ item: MatgateConnectionItem) -> some View {
        if let access = model.agents[entry.id], !access.agent.services.isEmpty {
            ForEach(access.agent.services) { service in
                Button(service.name, systemImage: service.symbol) { model.open(service, of: access, in: files) }
            }
        } else if !item.isWatchOnly {
            ForEach(AgentService.Kind.allCases, id: \.self) { kind in
                let service = AgentService(kind: kind)
                Button(service.name, systemImage: service.symbol) { model.openAgent(account, item, kind, in: files) }
            }
        }
    }
}

// MARK: - sessions

/// The open sessions (the tab Sitzungen on the phone).
struct SessionsList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.sessions.sessions.isEmpty {
                ContentUnavailableView {
                    Label("No open sessions", systemImage: "rectangle.on.rectangle")
                } description: {
                    Text("Tap a connection to open it.")
                }
            } else {
                ScrollView {
                    SessionCards(manager: model.sessions) { model.sessions.presented = $0.id }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PageLook.ground.ignoresSafeArea())
        .navigationTitle("Sessions")
    }
}
