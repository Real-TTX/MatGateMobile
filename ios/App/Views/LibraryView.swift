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
        .fullScreenCover(item: Binding(get: { model.sessions.presented.flatMap(model.sessions.session) },
                                       set: { if $0 == nil { model.sessions.presented = nil } })) { session in
            SessionView(session: session, manager: model.sessions) { model.sessions.presented = nil }
                .environment(model)
        }
    }
}

/// The library on the phone: the favourites, the own library, one section per Matgate; a search over all of them.
struct LibraryHome: View {
    @Environment(AppModel.self) private var model
    @Environment(LibraryEditor.self) private var editor
    @AppStorage(ConnectionsAs.library) private var tiles = false
    @State private var search = ""

    var body: some View {
        let tree = model.tree
        List {
            if !search.isEmpty {
                SearchResults(term: search)
            } else {
                if !tree.favorites.isEmpty {
                    Section("Favorites") {
                        Connections(entries: tree.favorites, tiles: tiles, showsFolder: true)
                    }
                }

                Section {
                    ScopeRows(folders: tree.own.folders, connections: tree.own.connections)
                    if tree.own.count == 0 && tree.own.folders.isEmpty {
                        EmptyLibraryRow()
                    }
                } header: {
                    Text("On this device")
                }
                TilesBelowFolders(folders: tree.own.folders, connections: tree.own.connections)

                ForEach(tree.sections.dropFirst()) { section in
                    MatgateSection(section: section)
                }

                ForEach(model.deskAccounts) { account in
                    DeskSection(account: account)
                }
            }
        }
        .matReadableWidth()
        .navigationTitle("Connections")
        .navigationDestination(for: LibraryScope.self) { ScopeView(scope: $0) }
        .navigationDestination(for: DeskPage.self) { DeskPageView(page: $0) }
        .searchable(text: $search, prompt: Text("Name, address, user"))
        .refreshable { await model.refreshAll(force: true) }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                AddMenu(folderID: nil)
            }
            ToolbarItem(placement: .topBarLeading) {
                ViewSwitch(tiles: $tiles)
            }
        }
    }
}

/// A section of a Matgate on the phone: its folders and connections, or why there are none.
struct MatgateSection: View {
    @Environment(AppModel.self) private var model
    let section: TreeSection

    var body: some View {
        Section {
            ScopeRows(folders: section.folders, connections: section.connections)
            if let account = section.account {
                if let problem = model.problems[account.id] {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                } else if section.count == 0 && model.refreshing.contains(account.id) {
                    ProgressView()
                } else if section.count == 0 {
                    Text("No connections in this MatGate.")
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Label {
                Text(verbatim: section.title)
            } icon: {
                Image(systemName: "server.rack")
            }
        }
        TilesBelowFolders(folders: section.folders, connections: section.connections)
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
        .matReadableWidth()
        .navigationTitle(Text(verbatim: title(tree)))
        .searchable(text: $search, prompt: Text("Name, address, user"))
        .refreshable { await model.refreshAll(force: true) }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ViewSwitch(tiles: $tiles)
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
        case .matgate(let account, _): return model.accounts.first { $0.id == account }?.name ?? "MatGate"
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
    @Environment(AppModel.self) private var model
    let folderID: UUID?
    @State private var addDesk = false

    var body: some View {
        Menu {
            Button("New connection", systemImage: "desktopcomputer") { editor.newConnection(in: folderID) }
                .accessibilityIdentifier("newConnection")
            Button("New folder", systemImage: "folder.badge.plus") { editor.newFolder(in: folderID) }
                .accessibilityIdentifier("newFolder")
            if folderID == nil {
                Button("Add desk server", systemImage: "display.2") { addDesk = true }
                    .accessibilityIdentifier("addDeskServer")
            }
        } label: {
            Label("Add", systemImage: "plus")
        }
        .accessibilityIdentifier("add")
        .sheet(isPresented: $addDesk) {
            DeskServerForm()
                .environment(model)
        }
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

/// A connection: a tap opens its session (RDP, VNC); the others are shown dimmed ("In MatGate noch nicht").
struct ConnectionRow: View {
    @Environment(AppModel.self) private var model
    @Environment(LibraryEditor.self) private var editor
    let entry: ConnectionEntry
    var showsFolder = false
    var folderPath = ""

    var body: some View {
        Button {
            model.open(entry)
        } label: {
            HStack(spacing: 12) {
                ConnectionIcon(entry: entry)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(verbatim: entry.name)
                            .foregroundStyle(entry.isSupported ? Color.primary : Color.secondary)
                            .lineLimit(1)
                        if entry.isFavorite {
                            Image(systemName: "star.fill")
                                .font(.caption)
                                .foregroundStyle(.yellow)
                                .accessibilityLabel(Text("Favorite"))
                        }
                    }
                    Text(verbatim: subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    ConnectionNote(entry: entry)
                }
                Spacer(minLength: 0)
                if model.sessions.session(entry.id) != nil {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .foregroundStyle(MatTheme.gateText)
                        .accessibilityLabel(Text("Open"))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // not `.disabled` for a protocol MatGate cannot open: that took the context menu and the swipes too, so a connection of ThixGate (SSH, a
        // website …) could not be edited or deleted here; a tap on it does nothing (`AppModel.open` opens only RDP and VNC)
        .accessibilityHint(entry.opensInApp ? (entry.protocolKind.isDatabase ? Text("Opens the database") : Text("Opens the website"))
                           : entry.isSupported ? Text("Opens the session") : Text("Not yet in MatGate"))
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

/// The symbol of a connection on the colour of MatGate; dimmed for what MatGate does not open.
struct ConnectionIcon: View {
    let entry: ConnectionEntry

    var body: some View {
        Image(systemName: entry.protocolKind.symbol)
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(entry.isSupported ? Color.white : Color.secondary)
            .frame(width: 36, height: 36)
            .background(entry.isSupported ? MatTheme.gate : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// What to know before opening a connection (a row and a tile say it alike), or nothing.
struct ConnectionNote: View {
    let entry: ConnectionEntry

    var body: some View {
        Group {
            if !entry.isSupported {
                Text("Not yet in MatGate")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if entry.opensInApp {
                if entry.isWatchOnly && entry.protocolKind.isDatabase {
                    Text("Read only")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if entry.isWatchOnly {
                Text("Watch only")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if entry.protocolKind == .vnc && entry.local != nil {
                Text("Unencrypted")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if let local = entry.local, local.protocolKind == .rdp, local.ignoreCertificate {
                Text("Certificate not checked")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }
}

/// What a long press on a connection offers.
struct ConnectionMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(LibraryEditor.self) private var editor
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var multipleWindows
    let entry: ConnectionEntry

    var body: some View {
        if entry.opensInApp {
            Button("Open in the app", systemImage: "arrow.up.forward.app") { model.open(entry) }
        } else if entry.isSupported {
            Button("Connect", systemImage: "play.fill") { model.open(entry) }
            if multipleWindows && UIDevice.current.userInterfaceIdiom == .pad, let target = SessionTarget(entry) {
                Button("Open in new window", systemImage: "macwindow.badge.plus") {
                    model.open(entry, present: false)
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
                    Text("Tap a connection to open it. Its session keeps running while you look at the library.")
                }
            } else {
                List {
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
                        .accessibilityIdentifier("session")
                        .swipeActions {
                            Button {
                                model.sessions.close(session.id)
                            } label: {
                                Label("Disconnect", systemImage: "xmark.circle")
                            }
                            .tint(.red)
                        }
                    }
                }
            }
        }
        .navigationTitle("Sessions")
    }
}
