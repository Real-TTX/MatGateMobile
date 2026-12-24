import MatKit
import SwiftUI
import UIKit

/// A page of a desk server (docs/MATGATE.md › 18): Neue Verbindung, Warteschlange, Meine Computer, Einladungen.
struct DeskPage: Hashable {
    enum Kind: String, Hashable { case connect, queue, computers, invites }

    let account: UUID
    let kind: Kind
}

// MARK: - the section of a desk server in the library

/// A desk server in the library (like a Matgate's section): its rows – a new connection by Desk-ID, the queue with the count of the waiting hosts,
/// the saved computers, the invitations – or "Anmelden" while this device is not signed in there.
struct DeskSection: View {
    @Environment(AppModel.self) private var model
    let account: DeskAccount

    var body: some View {
        Section {
            DeskRows(account: account)
        } header: {
            DeskHeader(account: account)
        }
    }
}

struct DeskHeader: View {
    let account: DeskAccount

    var body: some View {
        Label {
            Text(verbatim: account.kindName + " · " + account.host)
        } icon: {
            Image(systemName: "display.2")
        }
        .accessibilityIdentifier("deskHeader")
    }
}

/// The rows of a desk server (the phone's section; the iPad's sidebar has the same as its own items).
struct DeskRows: View {
    @Environment(AppModel.self) private var model
    let account: DeskAccount

    var body: some View {
        if account.isSignedIn {
            NavigationLink(value: DeskPage(account: account.id, kind: .connect)) {
                Label("New connection", systemImage: "plus.circle")
            }
            .accessibilityIdentifier("desk.connect")
            NavigationLink(value: DeskPage(account: account.id, kind: .queue)) {
                Label("Queue", systemImage: "person.2.wave.2")
                    .queueBadge(DeskQueueBadge(count: model.deskQueue(account.id).count))
            }
            .accessibilityIdentifier("desk.queue")
            if account.hasComputers {
                NavigationLink(value: DeskPage(account: account.id, kind: .computers)) {
                    Label("My computers", systemImage: "desktopcomputer")
                }
                .accessibilityIdentifier("desk.computers")
            }
            NavigationLink(value: DeskPage(account: account.id, kind: .invites)) {
                Label("Invitations", systemImage: "envelope.badge.person.crop")
            }
            .accessibilityIdentifier("desk.invites")
            if let problem = model.deskProblems[account.id] {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        } else {
            DeskSignInRow(account: account)
        }
    }
}

/// The red count of the waiting hosts (nothing at zero).
struct DeskQueueBadge: View {
    let count: Int

    var body: some View {
        if count > 0 {
            Text(verbatim: "\(count)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color.red, in: Capsule())
                .accessibilityLabel(Text("\(count) waiting"))
        }
    }
}

extension View {
    /// A badge that is a view (the queue's red count) on a row of a list.
    func queueBadge(_ content: DeskQueueBadge) -> some View {
        HStack {
            self
            Spacer(minLength: 8)
            content
        }
    }
}

/// "Anmelden": the sign-in in the browser, then the lists.
struct DeskSignInRow: View {
    @Environment(AppModel.self) private var model
    let account: DeskAccount
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                signIn()
            } label: {
                HStack {
                    Label("Sign in", systemImage: "person.crop.circle.badge.checkmark")
                    if busy {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(busy)
            .accessibilityIdentifier("desk.signIn")
            Text("This device is not signed in at this desk server.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let problem {
                Text(verbatim: problem)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }

    private func signIn() {
        guard let server = account.server else { return }
        busy = true
        problem = nil
        Task {
            defer { busy = false }
            do {
                let answer = try await DeskSignIn.run(server: server, deviceName: UIDevice.current.name)
                try await model.deskSignedIn(account.id, answer: answer)
            } catch is CancellationError {
            } catch DeskError.signInDeclined {
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

// MARK: - the pages

/// The page of a `DeskPage`.
struct DeskPageView: View {
    @Environment(AppModel.self) private var model
    let page: DeskPage

    var body: some View {
        if let account = model.deskAccounts.first(where: { $0.id == page.account }) {
            switch page.kind {
            case .connect: DeskConnectView(account: account)
            case .queue: DeskQueueView(account: account)
            case .computers: DeskComputersView(account: account)
            case .invites: DeskInvitesView(account: account)
            }
        } else {
            ContentUnavailableView("This desk server no longer exists.", systemImage: "display.2")
        }
    }
}

/// "Neue Verbindung": a Desk-ID (nine digits, "123 456 789"), the mode where the server knows modes, a name; optionally kept in "Meine Computer".
struct DeskConnectView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let account: DeskAccount
    @State private var deskId = ""
    @State private var name = ""
    @State private var viewOnly = false
    @State private var save = false
    @State private var problem: String?
    @FocusState private var focused: Bool

    private var parsed: String? { DeskAPI.parseId(deskId) }

    var body: some View {
        Form {
            Section {
                TextField("123 456 789", text: $deskId)
                    .keyboardType(.numberPad)
                    .font(.title2.monospacedDigit())
                    .focused($focused)
                    .accessibilityIdentifier("desk.id")
                    .onChange(of: deskId) { _, text in
                        // as it is read aloud: three groups of three
                        if let digits = DeskAPI.parseId(text), text != DeskAPI.formatId(digits) { deskId = DeskAPI.formatId(digits) }
                    }
                TextField("Name (optional)", text: $name)
                    .accessibilityIdentifier("desk.name")
            } header: {
                Text("Desk ID")
            } footer: {
                Text("The ID the other computer shows in QuickDesk or MatDesk – nine digits.")
            }
            if account.canViewOnly {
                Section {
                    Picker("Mode", selection: $viewOnly) {
                        Text("Control").tag(false)
                        Text("View only").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("desk.mode")
                } footer: {
                    Text("View only: you watch, the person at the computer keeps the mouse and keyboard. You can ask for control later.")
                }
            }
            if account.hasComputers {
                Section {
                    Toggle("Keep in “My computers”", isOn: $save)
                        .accessibilityIdentifier("desk.save")
                }
            }
            if let problem {
                Section {
                    Text(verbatim: problem).foregroundStyle(.red)
                }
            }
            Section {
                Button {
                    connect()
                } label: {
                    Label("Connect", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(MatTheme.gate)
                .disabled(parsed == nil)
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("desk.go")
            }
        }
        .matReadableWidth()
        .navigationTitle("New connection")
        .onAppear { focused = true }
    }

    private func connect() {
        guard let digits = parsed else { return }
        let mode = viewOnly ? "view" : "control"
        if save {
            Task {
                guard let api = await model.deskAPI(account.id) else { return }
                let computer = DeskSavedComputer(id: UUID().uuidString.lowercased(), deskId: digits,
                                                 name: name.isEmpty ? DeskAPI.formatId(digits) : name, mode: mode)
                do { try await api.saveComputer(computer) } catch { problem = error.localizedDescription }
            }
        }
        model.openDesk(account, deskId: digits, name: name, mode: mode)
    }
}

/// "Warteschlange": the QuickDesk hosts waiting for a supporter (with their note, the design, who already took one) and the installed devices; a tap
/// connects. Read again every 10 seconds while the page shows.
struct DeskQueueView: View {
    @Environment(AppModel.self) private var model
    let account: DeskAccount

    private var entries: [DeskSessionEntry] { model.deskSessions[account.id] ?? [] }

    var body: some View {
        List {
            let waiting = entries.filter(\.isWaiting)
            let devices = entries.filter { !$0.isWaiting }
            Section {
                if waiting.isEmpty {
                    Text("Nobody is waiting.")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("desk.queue.empty")
                }
                ForEach(waiting) { DeskHostRow(account: account, entry: $0) }
            } header: {
                Text("Waiting")
            } footer: {
                Text("Computers that started QuickDesk with this server and wait for help.")
            }
            if !devices.isEmpty {
                Section("Devices") {
                    ForEach(devices) { DeskHostRow(account: account, entry: $0) }
                }
            }
            if let problem = model.deskProblems[account.id] {
                Section {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
        }
        .matReadableWidth()
        .navigationTitle("Queue")
        .refreshable { await model.refreshDesk(account.id) }
        .task(id: account.id) {
            while !Task.isCancelled {
                await model.refreshDesk(account.id)
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        }
    }
}

/// A waiting host or a device: its name, the note it came with, how long it waits, who took it; tap = control, the menu = view only.
struct DeskHostRow: View {
    @Environment(AppModel.self) private var model
    let account: DeskAccount
    let entry: DeskSessionEntry

    var body: some View {
        Button {
            model.openDesk(account, deskId: entry.deskId, name: entry.name, mode: "control")
        } label: {
            HStack(spacing: 12) {
                Image(systemName: entry.os.lowercased().contains("mac") ? "laptopcomputer" : "desktopcomputer")
                    .font(.title3)
                    .foregroundStyle(MatTheme.gateText)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: entry.name.isEmpty ? DeskAPI.formatId(entry.deskId) : entry.name)
                        .foregroundStyle(.primary)
                    if let note = entry.invite, !note.isEmpty {
                        Text(verbatim: "„\(note)“")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 6) {
                        Text(verbatim: DeskAPI.formatId(entry.deskId))
                            .monospacedDigit()
                        if !entry.os.isEmpty { Text(verbatim: "· " + entry.os) }
                        if let since = entry.since, entry.isWaiting {
                            Text("· waiting since \(since, style: .time)")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    if let taken = entry.takenBy, !taken.isEmpty {
                        Label("\(taken) is helping", systemImage: "person.fill.checkmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                    } else if entry.busy {
                        Label("In a session", systemImage: "dot.radiowaves.left.and.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .tint(.primary)
        .accessibilityIdentifier("desk.host")
        .contextMenu {
            Button("Control", systemImage: "cursorarrow.click.2") {
                model.openDesk(account, deskId: entry.deskId, name: entry.name, mode: "control")
            }
            if account.canViewOnly && entry.viewMode {
                Button("View only", systemImage: "eye") {
                    model.openDesk(account, deskId: entry.deskId, name: entry.name, mode: "view")
                }
            }
            Button("Copy ID", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = DeskAPI.formatId(entry.deskId)
            }
        }
    }
}

/// "Meine Computer": the account's saved computers on the server (feature "computers"), the same list as in the browser and MatGate Desktop.
struct DeskComputersView: View {
    @Environment(AppModel.self) private var model
    let account: DeskAccount
    @State private var list = DeskComputerList()
    @State private var loaded = false
    @State private var problem: String?
    @State private var deleting: DeskSavedComputer?

    var body: some View {
        List {
            if !loaded {
                HStack { Spacer(); ProgressView(); Spacer() }
            } else if problem == nil && list.computers.isEmpty {
                Text("No saved computers yet. “New connection” can keep one here.")
                    .foregroundStyle(.secondary)
            }
            let groups = list.groups
            ForEach([DeskComputerGroup?.none] + groups.map { Optional($0) }, id: \.?.id) { group in
                let members = list.computers.filter { $0.groupId == group?.id }
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                if !members.isEmpty {
                    Section {
                        ForEach(members) { computer in
                            Button {
                                model.openDesk(account, deskId: computer.deskId, name: computer.name, mode: computer.mode ?? "control")
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: computer.name).foregroundStyle(.primary)
                                    Text(verbatim: DeskAPI.formatId(computer.deskId) + (computer.mode == "view" ? " · " + String(localized: "View only") : ""))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .tint(.primary)
                            .accessibilityIdentifier("desk.computer")
                            .swipeActions(allowsFullSwipe: false) {
                                Button("Delete") { deleting = computer }.tint(.red)
                            }
                            .contextMenu {
                                Button("Delete", systemImage: "trash", role: .destructive) { deleting = computer }.tint(.red)
                            }
                        }
                    } header: {
                        if let group { Text(verbatim: group.name) }
                    }
                }
            }
            if let problem {
                Section {
                    Text(verbatim: problem).foregroundStyle(.red)
                    Button("Try again") { Task { await load() } }
                }
            }
        }
        .matReadableWidth()
        .navigationTitle("My computers")
        .alert(Text("Delete “\(deleting?.name ?? "")”?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) { if let deleting { delete(deleting) } }
            Button("Cancel", role: .cancel) {}
        }
        .refreshable { await load() }
        .task(id: account.id) { await load() }
    }

    private func load() async {
        #if DEBUG
        if account.id == DebugHooks.demoDeskID {
            list = DeskComputerList(computers: [DeskSavedComputer(id: "1", deskId: "905118244", name: "Kasse 2"),
                                                DeskSavedComputer(id: "2", deskId: "120554398", name: "Lager-PC", mode: "view")])
            loaded = true
            return
        }
        #endif
        guard let api = await model.deskAPI(account.id) else { return }
        do {
            list = try await api.computers()
            problem = nil
        } catch DeskError.signedOut {
            await model.deskSignedOut(account.id)
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
        }
        loaded = true
    }

    private func delete(_ computer: DeskSavedComputer) {
        list.computers.removeAll { $0.id == computer.id }
        Task {
            guard let api = await model.deskAPI(account.id) else { return }
            do {
                try await api.deleteComputer(computer.id)
            } catch {
                await load() // the server kept it: so does the list
                problem = error.localizedDescription
            }
        }
    }
}

/// "Einladungen": a QuickDesk invitation for a person who needs help (a code of four characters and its link, seven days), shared from here; the
/// ones that still count (feature "invites") with "Zurückziehen".
struct DeskInvitesView: View {
    @Environment(AppModel.self) private var model
    let account: DeskAccount
    @State private var note = ""
    @State private var created: DeskInvite?
    @State private var invites: [DeskInvite] = []
    @State private var busy = false
    @State private var problem: String?
    @State private var withdrawing: DeskInvite?

    var body: some View {
        List {
            Section {
                TextField("What is it about? (optional)", text: $note)
                    .accessibilityIdentifier("desk.invite.note")
                Button {
                    create()
                } label: {
                    HStack {
                        Label("Create invitation", systemImage: "envelope.badge.person.crop")
                        if busy { Spacer(); ProgressView() }
                    }
                }
                .disabled(busy)
                .accessibilityIdentifier("desk.invite.create")
            } footer: {
                Text("The person opens the link, starts QuickDesk and appears in your queue – without a password.")
            }
            if let created {
                Section("New invitation") {
                    inviteRow(created, highlighted: true)
                }
            }
            if account.listsInvites {
                Section("Valid invitations") {
                    if invites.isEmpty {
                        Text("None.").foregroundStyle(.secondary)
                    }
                    ForEach(invites) { invite in
                        inviteRow(invite, highlighted: false)
                            .swipeActions(allowsFullSwipe: false) {
                                Button("Withdraw") { withdrawing = invite }.tint(.red)
                            }
                            .contextMenu {
                                Button("Withdraw", systemImage: "trash", role: .destructive) { withdrawing = invite }.tint(.red)
                            }
                    }
                }
            }
            if let problem {
                Section { Text(verbatim: problem).foregroundStyle(.red) }
            }
        }
        .matReadableWidth()
        .navigationTitle("Invitations")
        .alert(Text("Withdraw the invitation “\(withdrawing?.code ?? "")”?"), isPresented: Binding(get: { withdrawing != nil }, set: { if !$0 { withdrawing = nil } })) {
            Button("Withdraw", role: .destructive) { if let withdrawing { withdraw(withdrawing) } }
            Button("Cancel", role: .cancel) {}
        }
        .refreshable { await load() }
        .task(id: account.id) { await load() }
    }

    private func link(_ invite: DeskInvite) -> URL {
        DeskAPI(server: account.server ?? URL(string: "https://invalid")!).inviteLink(invite.code)
    }

    private func inviteRow(_ invite: DeskInvite, highlighted: Bool) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: invite.code)
                    .font(highlighted ? .title.monospaced().weight(.semibold) : .headline.monospaced())
                    .accessibilityIdentifier("desk.invite.code")
                if let text = invite.note, !text.isEmpty {
                    Text(verbatim: text).font(.subheadline).foregroundStyle(.secondary)
                }
                if let expires = invite.expires {
                    Text("Valid until \(expires, style: .date)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            ShareLink(item: link(invite), subject: Text("QuickDesk"),
                      message: Text("Please open this link and start QuickDesk – code \(invite.code)")) {
                Image(systemName: "square.and.arrow.up")
                    .font(.title3)
            }
            .accessibilityLabel(Text("Share"))
            .accessibilityIdentifier("desk.invite.share")
        }
    }

    private func load() async {
        guard account.listsInvites else { return }
        #if DEBUG
        if account.id == DebugHooks.demoDeskID {
            invites = [DeskInvite(code: "K7PX", note: "Praxis Dr. Weber", expires: Date().addingTimeInterval(6 * 86_400))]
            return
        }
        #endif
        guard let api = await model.deskAPI(account.id) else { return }
        do {
            invites = try await api.invites()
        } catch DeskError.signedOut {
            await model.deskSignedOut(account.id)
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
        }
    }

    private func create() {
        busy = true
        problem = nil
        Task {
            defer { busy = false }
            #if DEBUG
            if account.id == DebugHooks.demoDeskID {
                created = DeskInvite(code: "R3MZ", note: note, expires: Date().addingTimeInterval(7 * 86_400))
                return
            }
            #endif
            guard let api = await model.deskAPI(account.id) else { return }
            do {
                created = try await api.createInvite(note: note)
                note = ""
                await load()
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func withdraw(_ invite: DeskInvite) {
        invites.removeAll { $0.code == invite.code }
        Task {
            guard let api = await model.deskAPI(account.id) else { return }
            do {
                try await api.deleteInvite(invite.code)
            } catch {
                await load()
                problem = error.localizedDescription
            }
        }
    }
}

// MARK: - adding a server, its settings

/// "Desk-Server hinzufügen": the address (asked at once: a MatGate server from 0.66 on or a MatDesk), a name; then the sign-in in the browser.
struct DeskServerForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var name = ""
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("desk.example.com", text: $address)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("desk.address")
                    TextField("Name (optional)", text: $name)
                        .accessibilityIdentifier("desk.serverName")
                } header: {
                    Text("Address")
                } footer: {
                    Text("A MatGate server from 0.66 on or a MatDesk – for example desk.matcloud.info.")
                }
                if let problem {
                    Section { Text(verbatim: problem).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Add desk server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button("Add") { add() }
                            .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
                            .accessibilityIdentifier("desk.add")
                    }
                }
            }
        }
    }

    private func add() {
        busy = true
        problem = nil
        Task {
            defer { busy = false }
            do {
                let account = try await model.addDesk(address: address, name: name)
                guard let server = account.server else { return }
                #if DEBUG
                if DebugHooks.flag("NO_BROWSER") {
                    dismiss()
                    return
                }
                #endif
                do {
                    let answer = try await DeskSignIn.run(server: server, deviceName: UIDevice.current.name)
                    try await model.deskSignedIn(account.id, answer: answer)
                } catch {
                    // the server stays; "Anmelden" in its section tries again
                }
                dismiss()
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

/// A desk server in the settings: its name, address, kind and version, who this device is signed in as; Anmelden/Abmelden, Entfernen.
struct DeskAccountView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let account: DeskAccount
    @State private var name = ""
    @State private var confirmRemove = false

    var body: some View {
        Form {
            Section("Name") {
                TextField("Name", text: $name)
                    .onSubmit { Task { await model.renameDesk(account.id, to: name) } }
            }
            Section {
                LabeledContent("Address", value: account.serverUrl)
                LabeledContent("Server", value: account.kindName + (account.version.isEmpty ? "" : " " + account.version))
                if account.isSignedIn {
                    LabeledContent("Signed in as", value: account.displayName.isEmpty ? account.userName : account.displayName)
                }
            }
            Section {
                if account.isSignedIn {
                    Button("Sign out", role: .destructive) {
                        Task { await model.signOutDesk(account.id) }
                    }
                } else {
                    DeskSignInRow(account: account)
                }
                Button("Remove desk server", role: .destructive) { confirmRemove = true }
            }
        }
        .matReadableWidth()
        .navigationTitle(Text(verbatim: account.name))
        .onAppear { name = account.name }
        .confirmationDialog("Remove “\(account.name)”?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                Task {
                    await model.removeDesk(account.id)
                    dismiss()
                }
            }
        } message: {
            Text("This device signs out there. Open sessions keep running until they end.")
        }
    }
}
