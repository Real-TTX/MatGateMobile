import MatKit
import SwiftUI

/// What the sidebar of a wide screen chose.
enum SidebarItem: Hashable {
    case home
    case session(String)
    case scope(LibraryScope)
    case desk(DeskPage)
}

/// MatGate on a wide screen (an iPad, its app in a large window): the sidebar – Home, Offene Sitzungen, Favoriten, Auf diesem Gerät with its folders, one
/// section per Matgate – beside a level of the library; a session has the whole screen (docs/MATGATE.md › 8).
struct LibrarySplitView: View {
    @Environment(AppModel.self) private var model
    @Environment(FilesWindow.self) private var files
    @Environment(LibraryEditor.self) private var editor
    @State private var selection: SidebarItem? = .home
    @State private var settings = false
    /// The sidebar: away while a session is shown, afterwards as it was. Held across or upright the system decides anew: it writes what "automatic" is
    /// into the binding, and upright that is "away" – it stayed away after the iPad was turned.
    @State private var columns: NavigationSplitViewVisibility = .automatic
    @State private var columnsBefore: NavigationSplitViewVisibility = .automatic

    private var showsSession: Bool {
        if case .session = selection { return true }
        return false
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            sidebar
        } detail: {
            NavigationStack {
                detail
                    .navigationDestination(for: LibraryScope.self) { ScopeView(scope: $0) }
                    .navigationDestination(for: DeskPage.self) { DeskPageView(page: $0) }
            }
            .id(selection)
        }
        // a session has the screen for itself: no status bar, no bar of the page, no sidebar – its one line leads back
        .statusBarHidden(showsSession)
        .persistentSystemOverlays(showsSession ? .hidden : .automatic)
        .onChange(of: showsSession) { _, shows in
            if shows {
                columnsBefore = columns
                columns = .detailOnly
            } else {
                columns = columnsBefore
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width > $0.size.height } action: { _ in
            columnsBefore = .automatic
            if !showsSession { columns = .automatic }
        }
        .browsing()
        .onChange(of: model.sessions.presented) { _, id in
            if let id {
                selection = .session(id)
            }
        }
        // `presented` follows the sidebar: leaving a session for a folder clears it, so opening that connection again changes it and shows the
        // session (else the second `open` of a running session left the folder on screen)
        .onChange(of: selection) { _, item in
            if case .session(let id) = item {
                model.sessions.presented = id
            } else {
                model.sessions.presented = nil
            }
        }
        .onChange(of: model.sessions.sessions) { _, sessions in
            if case .session(let id) = selection, !sessions.contains(where: { $0.id == id }) {
                selection = .home
            }
        }
        .sheet(isPresented: $settings) {
            NavigationStack {
                SettingsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { settings = false }
                        }
                    }
            }
            .environment(\.isSheet, true)
            .environment(model)
            .environment(editor)
        }
    }

    private var sidebar: some View {
        let tree = model.tree
        return List(selection: $selection) {
            Label { Text(verbatim: "Home") } icon: { Image(systemName: "house") }
                .tag(SidebarItem.home)
                .accessibilityIdentifier("sidebar.home")

            if !model.sessions.sessions.isEmpty {
                Section("Open") {
                    ForEach(model.sessions.sessions) { session in
                        Label {
                            Text(verbatim: session.target.name)
                        } icon: {
                            ProtocolSign(kind: session.target.protocolKind, size: 26)
                        }
                        .tag(SidebarItem.session(session.id))
                        .accessibilityIdentifier("sidebar.session")
                    }
                }
            }

            if !tree.favorites.isEmpty {
                Section("Favorites") {
                    ForEach(tree.favorites) { entry in
                        Button {
                            model.open(entry, in: files)
                        } label: {
                            Label {
                                Text(verbatim: entry.name)
                            } icon: {
                                Image(systemName: "star.fill")
                                    .foregroundStyle(.yellow)
                            }
                        }
                        .accessibilityIdentifier("sidebar.favorite")
                    }
                }
            }

            Section("On this device") {
                Label("All connections", systemImage: "desktopcomputer")
                    .badge(tree.own.count)
                    .tag(SidebarItem.scope(.own(folder: nil)))
                    .accessibilityIdentifier("sidebar.own")
                OutlineGroup(tree.own.folders, children: \.children) { folder in
                    folderLabel(folder)
                }
            }

            // server by server: its connections, then its remote support
            ForEach(model.servers) { server in
                if let section = tree.sections.first(where: { $0.account != nil && $0.account?.id == server.matgate?.id }) {
                    Section {
                        Label("All connections", systemImage: "server.rack")
                            .badge(section.count)
                            .tag(SidebarItem.scope(section.scope))
                            .accessibilityIdentifier("sidebar.matgate")
                        OutlineGroup(section.folders, children: \.children) { folder in
                            folderLabel(folder)
                        }
                    } header: {
                        Text(verbatim: section.title)
                    }
                }
                if let account = server.desk {
                    Section {
                        if account.isSignedIn {
                            Label("New connection", systemImage: "plus.circle")
                                .tag(SidebarItem.desk(DeskPage(account: account.id, kind: .connect)))
                            Label("Queue", systemImage: "person.2.wave.2")
                                .queueBadge(DeskQueueBadge(count: model.deskQueue(account.id).count))
                                .tag(SidebarItem.desk(DeskPage(account: account.id, kind: .queue)))
                            if account.hasComputers {
                                Label("My computers", systemImage: "desktopcomputer")
                                    .tag(SidebarItem.desk(DeskPage(account: account.id, kind: .computers)))
                            }
                            Label("Invitations", systemImage: "envelope.badge.person.crop")
                                .tag(SidebarItem.desk(DeskPage(account: account.id, kind: .invites)))
                        } else {
                            DeskSignInRow(account: account)
                        }
                    } header: {
                        DeskHeader(account: account)
                    }
                }
            }
        }
        .navigationTitle(Text(verbatim: "MatGate"))
        .refreshable { await model.refreshAll(force: true) }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    settings = true
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
                .accessibilityIdentifier("sidebar.settings")
            }
        }
    }

    private func folderLabel(_ folder: TreeFolder) -> some View {
        Label(title: { Text(verbatim: folder.name) }, icon: { Image(systemName: "folder") })
            .badge(folder.count)
            .tag(SidebarItem.scope(folder.scope))
            .accessibilityIdentifier("sidebar.folder")
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .home:
            HomeView()
                .environment(\.showConnections) { selection = .scope(.own(folder: nil)) }
        case .session(let id):
            if let session = model.sessions.session(id) {
                SessionView(session: session, manager: model.sessions, onHome: { selection = .home })
                    .navigationTitle(Text(verbatim: session.target.name))
                    .toolbar(.hidden, for: .navigationBar)
            } else {
                ContentUnavailableView("The session has ended", systemImage: "rectangle.slash")
            }
        case .scope(let scope):
            ScopeView(scope: scope)
        case .desk(let page):
            DeskPageView(page: page)
        case nil:
            ContentUnavailableView("Choose a connection", systemImage: "desktopcomputer")
        }
    }
}
