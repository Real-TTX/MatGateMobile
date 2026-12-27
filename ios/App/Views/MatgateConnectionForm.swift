import MatKit
import SwiftUI
import UniformTypeIdentifiers

// The connections that live on a MatGate server, made and changed from here (docs/MATGATE.md › 20; owner, 27.12.2026: "connections editieren und pflegen
// können … und nicht nur die lokalen verbindungen").

/// Where a new connection is kept.
enum ConnectionPlace: Hashable {
    case device
    case matgate(UUID)
}

/// What the `LibraryEditor` asks for a connection: the form of this device or the one of a server. A new one may change its place; what was typed goes along.
struct ConnectionForms: View {
    @Environment(AppModel.self) private var model
    let request: LibraryEditor.FormRequest

    @State private var place: ConnectionPlace
    @State private var typed = MatgateDraft()

    init(request: LibraryEditor.FormRequest) {
        self.request = request
        _place = State(initialValue: request.server.map { .matgate($0.account) } ?? .device)
    }

    var body: some View {
        if let connection = request.connection {
            ConnectionForm(original: connection, folderID: request.folderID)
        } else if let server = request.server, let item = server.item {
            MatgateConnectionForm(account: server.account, item: item)
        } else {
            switch place {
            case .device:
                ConnectionForm(original: nil, folderID: request.folderID, start: typed, onMove: model.creatable.isEmpty ? nil : { place, draft in
                    typed.takeOver(draft)
                    self.place = place
                })
            case .matgate(let account):
                MatgateConnectionForm(account: account, folder: request.server?.account == account ? request.server?.path ?? "" : "", start: typed) { place, draft in
                    typed = draft
                    self.place = place
                }
                .id(account)
            }
        }
    }
}

extension MatgateDraft {
    /// Typed in the form of this device: a kind only a server has is still there when one goes back to it.
    mutating func takeOver(_ device: MatgateDraft) {
        let onlyThere = !kind.isSupported && device.kind == .rdp ? kind : nil
        let keeps = (url: url, database: database, shared: shared)
        self = device
        if let onlyThere {
            kind = onlyThere
            ignoreCertificate = Self.ignoresCertificate(kind)
        }
        (url, database, shared) = keeps
    }

    /// As the form of this device begins with it: a website or a database of a server is not opened by the device itself.
    var onDevice: RemoteConnection {
        var connection = RemoteConnection()
        connection.name = name
        connection.protocolKind = kind.isSupported ? kind : .rdp
        connection.host = kind.isWebsite ? URL(string: url)?.host ?? url : host
        connection.userName = userName
        connection.domain = domain
        connection.rootPath = rootPath
        connection.notes = notes
        return connection
    }

    init(onDevice connection: RemoteConnection, port: String, password: String) {
        self.init()
        name = connection.name
        kind = connection.protocolKind
        host = connection.host
        self.port = port
        userName = connection.userName
        domain = connection.domain
        rootPath = connection.rootPath
        notes = connection.notes
        self.password = password
        ignoreCertificate = Self.ignoresCertificate(kind)
    }
}

/// "Speichern auf": this device or a server that takes new connections.
struct PlacePicker: View {
    @Environment(AppModel.self) private var model
    let place: ConnectionPlace
    let choose: (ConnectionPlace) -> Void

    var body: some View {
        Picker("Save on", selection: Binding(get: { place }, set: { if $0 != place { choose($0) } })) {
            Text("This device").tag(ConnectionPlace.device)
            ForEach(model.creatable) { account in
                Text(verbatim: account.name).tag(ConnectionPlace.matgate(account.id))
            }
        }
        .accessibilityIdentifier("connectionPlace")
    }
}

/// A connection of a MatGate server, new or changed: `ConnectionForm`'s fields as far as the server has them. Only what was changed is sent. A password or key
/// typed here goes to the server and nowhere else.
struct MatgateConnectionForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let account: UUID
    let onMove: ((ConnectionPlace, MatgateDraft) -> Void)?

    /// The connection as it was read last – what the changes are measured by; nil: a new one.
    @State private var item: MatgateConnectionItem?
    @State private var draft: MatgateDraft
    /// A folder there is not yet.
    @State private var typesFolder = false
    @State private var problem: LibraryError?
    @State private var saving: Task<Void, Never>?
    /// Counts the saves that were refused: each one scrolls to its message, also when it is the same one again.
    @State private var refusals = 0
    @FocusState private var focused: String?
    @State private var importingKey = false
    @State private var keyName = ""
    @State private var keyProblem: String?

    init(account: UUID, item: MatgateConnectionItem? = nil, folder: String = "", start: MatgateDraft = MatgateDraft(),
         onMove: ((ConnectionPlace, MatgateDraft) -> Void)? = nil) {
        self.account = account
        self.onMove = onMove
        _item = State(initialValue: item)
        var draft = start
        draft.folder = folder
        _draft = State(initialValue: item.map(MatgateDraft.init) ?? draft)
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                Form {
                    if let problem, !fieldsWithMessage.contains(problem.field ?? "") {
                        Section { problemLine(problem) }
                    }
                    if let onMove {
                        Section { PlacePicker(place: .matgate(account)) { onMove($0, draft) } }
                    }
                    target
                    login
                    if draft.kind.hasKey && takesLogin && credential.isEmpty { key }
                    filing
                    if draft.kind.hasCertificate { session }
                    notes
                }
                .gatePage()
                .onChange(of: refusals) {
                    if let field = problem?.field, fieldsWithMessage.contains(field) { focused = field }
                    withAnimation { scroll.scrollTo("formProblem", anchor: .center) }
                }
            }
            .sensoryFeedback(.error, trigger: refusals)
            .onChange(of: draft) { problem = nil }
            .onChange(of: draft.kind) { _, kind in draft.ignoreCertificate = MatgateDraft.ignoresCertificate(kind) }
            .navigationTitle(item == nil ? Text("New connection") : Text("Edit"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(PageLook.ground, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        saving?.cancel()
                        dismiss()
                    }
                    .accessibilityIdentifier("cancelConnection")
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving == nil {
                        Button(item == nil ? "Create" : "Save", action: save)
                            .accessibilityIdentifier("saveConnection")
                    } else {
                        ProgressView()
                    }
                }
            }
            .onAppear {
                // somebody may have changed it: read again behind the form (a task of its own: closing the form must not break it off)
                if item != nil { Task { await model.refresh(account) } }
            }
            .onChange(of: known) { _, fresh in
                guard saving == nil, let item, let fresh else { return }
                draft.follow(item, fresh)
                self.item = fresh
            }
            .fileImporter(isPresented: $importingKey, allowedContentTypes: [.data, .text, .item]) { result in
                if case .success(let url) = result { takeKey(KeyText.read(url) ?? "", name: url.lastPathComponent) }
            }
        }
    }

    // MARK: - what the server says

    private var library: MatgateLibrary? { model.matgateLibraries[account] }
    private var known: MatgateConnectionItem? { item.flatMap { item in library?.connections.first { $0.id == item.id } } }
    private var takesLogin: Bool { model.accounts.first { $0.id == account }?.hasConnectionLogin == true }
    private var credential: String { item?.credentialName ?? "" }
    /// The server has a password for it, and it is to stay.
    private var hasSavedPassword: Bool { item?.hasPassword == true && !draft.removesPassword }
    private var choosesPeople: Bool { item == nil && library?.user.canCreatePrivate == true && library?.user.canCreateShared == true }

    // MARK: - the sections

    private var target: some View {
        Section {
            TextField("Name", text: $draft.name)
                .focused($focused, equals: "name")
                .accessibilityIdentifier("connectionName")
            problemLine(at: "name")
            if item == nil {
                ProtocolPicker(selection: $draft.kind, onServer: true)
            } else {
                LabeledContent("Protocol") {
                    HStack(spacing: 8) {
                        ProtocolSign(kind: draft.kind, size: 24)
                        Text(verbatim: draft.kind.label)
                    }
                }
                .accessibilityIdentifier("connectionKind")
            }
            if draft.kind.isWebsite {
                plain("Address (https://…)", \.url, "url", "connectionURL")
                    .keyboardType(.URL)
                problemLine(at: "url")
            } else {
                plain(draft.kind == .webdav ? "Address or URL (https://…)" : "Address (computer name or IP)", \.host, "host", "connectionHost")
                    .keyboardType(.URL)
                problemLine(at: "host")
                if !draft.hasWholeURL {
                    TextField("Port", text: $draft.port)
                        .keyboardType(.numberPad)
                        .focused($focused, equals: "port")
                        .accessibilityIdentifier("connectionPort")
                    problemLine(at: "port")
                }
            }
            if draft.kind.isFiles {
                plain(startFolderPrompt, \.rootPath, "rootPath", "connectionRootPath")
                problemLine(at: "rootPath")
            }
            if draft.kind.isDatabase {
                plain("Database (empty: all)", \.database, "database", "connectionDatabase")
                problemLine(at: "database")
            }
        } footer: {
            if !draft.kind.isWebsite && !draft.hasWholeURL {
                Text("Port empty: \(String(draft.kind.defaultPort)).")
            }
        }
    }

    private var startFolderPrompt: LocalizedStringKey {
        switch draft.kind {
        case .smb: return "Share/folder (empty: all shares)"
        case .webdav: return "Start folder (optional)"
        default: return "Start folder (e.g. /home/anna)"
        }
    }

    private var login: some View {
        Section {
            if !credential.isEmpty {
                LabeledContent("Stored credentials") { Text(verbatim: credential) }
                    .accessibilityIdentifier("connectionCredential")
                if !draft.userName.isEmpty {
                    LabeledContent("User") { Text(verbatim: draft.userName) }
                }
            } else {
                if draft.kind.hasUser {
                    plain("User", \.userName, "userName", "connectionUser")
                    problemLine(at: "userName")
                }
                if draft.kind.hasDomain {
                    plain("Domain", \.domain, "domain", "connectionDomain")
                    problemLine(at: "domain")
                }
                if takesLogin {
                    // (no content type: iOS must not offer to keep it on this device)
                    SecureField(text: $draft.password, prompt: hasSavedPassword ? Text("Saved") : Text("Password")) {
                        Text("Password")
                    }
                    .focused($focused, equals: "password")
                    .accessibilityIdentifier("connectionPassword")
                    problemLine(at: "password")
                    if hasSavedPassword && draft.password.isEmpty {
                        Button("Remove password", role: .destructive) { draft.removesPassword = true }
                            .accessibilityIdentifier("removePassword")
                    }
                } else if item?.hasStoredLogin == true {
                    LabeledContent("Password") { Text("Saved") }
                }
            }
        } header: {
            Text("Sign-in")
        } footer: {
            if !credential.isEmpty {
                Text("You change them in MatGate in the browser.")
            } else if !takesLogin {
                Text("To set the password here, this MatGate server needs an update.")
            } else if draft.kind.isWebsite {
                Text("Only if the website asks for it in the browser’s own window. The password is kept on the server.")
            } else {
                Text("The password is kept on the server.")
            }
        }
    }

    private var hasKey: Bool {
        switch draft.key {
        case .set: return true
        case .remove: return false
        case .keep: return item?.hasPrivateKey == true
        }
    }

    private var key: some View {
        Section {
            KeyRows(hasKey: hasKey, name: !hasKey ? "" : draft.key == .keep ? String(localized: "Saved") : keyName.isEmpty ? String(localized: "Imported") : keyName,
                    problem: keyProblem) {
                draft.key = .remove
                keyProblem = nil
            } importFile: {
                importingKey = true
            } paste: { text in
                takeKey(text, name: "")
            }
            problemLine(at: "privateKey")
        } header: {
            Text("Key")
        } footer: {
            Text("The key is kept on the server.")
        }
    }

    /// As the server checks it: it uses more kinds of keys than this app does (RSA, PuTTY's files).
    private func takeKey(_ text: String, name: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 32 * 1024, text.contains("PRIVATE KEY-----") || text.hasPrefix("PuTTY-User-Key-File-") else {
            keyProblem = KeyText.refusal(text)
            return
        }
        keyProblem = nil
        keyName = name
        draft.key = .set(text)
    }

    private var filing: some View {
        Section {
            Picker("Folder", selection: Binding<String?>(get: { typesFolder ? nil : draft.folder }, set: { path in
                typesFolder = path == nil
                draft.folder = path ?? ""
                if typesFolder { focused = "folder" }
            })) {
                Text("No folder").tag(String?.some(""))
                ForEach(library?.folderPaths(with: typesFolder ? "" : draft.folder) ?? [], id: \.self) { path in
                    Text(verbatim: path.replacingOccurrences(of: "/", with: " / ")).tag(Optional(path))
                }
                Text("New folder").tag(String?.none)
            }
            .accessibilityIdentifier("connectionFolder")
            if typesFolder {
                plain("Name (e.g. Lab/Linux)", \.folder, "folder", "connectionNewFolder")
            }
            problemLine(at: "folder")
            if choosesPeople {
                Picker("Visible to", selection: $draft.shared) {
                    Text("Only me").tag(false)
                    Text("Everyone").tag(true)
                }
                .accessibilityIdentifier("connectionShared")
            }
        }
    }

    private var session: some View {
        Section {
            if draft.kind == .rdp {
                Picker("Keyboard layout", selection: $draft.keyboardLayout) {
                    ForEach(layouts, id: \.self) { name in
                        Text(verbatim: KeyboardLayoutId.id(matgateName: name).map(KeyboardLayoutId.displayName) ?? name).tag(name)
                    }
                }
            }
            Toggle("Do not check the certificate", isOn: $draft.ignoreCertificate)
                .accessibilityIdentifier("ignoreCertificate")
        } header: {
            draft.kind == .rdp ? Text("Session") : Text("Security")
        } footer: {
            if draft.ignoreCertificate {
                Text("Without the check MatGate does not notice when another computer answers at this address.")
            }
        }
    }

    private var layouts: [String] {
        let names = KeyboardLayoutId.all.map(\.matgateName)
        return names.contains(draft.keyboardLayout) ? names : names + [draft.keyboardLayout]
    }

    private var notes: some View {
        Section("Notes") {
            TextField("Notes", text: $draft.notes, axis: .vertical)
                .lineLimit(3...8)
                .focused($focused, equals: "notes")
                .accessibilityIdentifier("connectionNotes")
            problemLine(at: "notes")
        }
    }

    /// A field for what is no word: nothing is corrected.
    private func plain(_ prompt: LocalizedStringKey, _ field: WritableKeyPath<MatgateDraft, String>, _ name: String, _ identifier: String) -> some View {
        TextField(prompt, text: Binding(get: { draft[keyPath: field] }, set: { draft[keyPath: field] = $0 }))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused($focused, equals: name)
            .accessibilityIdentifier(identifier)
    }

    // MARK: - saving

    /// The fields of this kind that show the message of a refused save right below them; any other message stands at the top of the form.
    private var fieldsWithMessage: Set<String> {
        var fields: Set<String> = ["name", "folder", "notes"]
        if draft.kind.isWebsite { fields.insert("url") } else { fields.insert("host") }
        if !draft.kind.isWebsite && !draft.hasWholeURL { fields.insert("port") }
        if draft.kind.isFiles { fields.insert("rootPath") }
        if draft.kind.isDatabase { fields.insert("database") }
        guard credential.isEmpty else { return fields }
        if draft.kind.hasUser { fields.insert("userName") }
        if draft.kind.hasDomain { fields.insert("domain") }
        if takesLogin { fields.insert("password") }
        if takesLogin && draft.kind.hasKey { fields.insert("privateKey") }
        return fields
    }

    @ViewBuilder private func problemLine(at field: String) -> some View {
        if let problem, problem.field == field { problemLine(problem) }
    }

    private func problemLine(_ problem: LibraryError) -> some View {
        Label(problem.message, systemImage: "exclamationmark.triangle")
            .font(.footnote)
            .foregroundStyle(.red)
            .id("formProblem")
            .accessibilityIdentifier("formProblem")
    }

    private func refuse(_ error: LibraryError) {
        problem = error
        refusals += 1
    }

    private func save() {
        if let wrong = draft.problem { return refuse(wrong) }
        var sent = draft
        sent.folder = library?.existingPath(draft.folder) ?? draft.folder
        // only one of the two allowed: that one
        if let user = library?.user, !choosesPeople { sent.shared = !user.canCreatePrivate }
        let change = sent.change(from: item, login: takesLogin)
        if change.isEmpty { return dismiss() }

        saving = Task {
            defer { saving = nil }
            do {
                try await model.save(change, as: item?.id, on: account)
                dismiss()
            } catch is CancellationError {
            } catch let refusal as MatgateRefusal {
                refuse(LibraryError(message: refusal.localizedDescription, field: refusal.field))
            } catch {
                refuse(LibraryError(message: error.localizedDescription))
            }
        }
    }
}

// MARK: - deleting

/// The question before a connection of a server goes, and why it did not.
struct MatgateDeleting: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(LibraryEditor.self) private var editor

    func body(content: Content) -> some View {
        @Bindable var editor = editor
        content
            .alert(Text("Delete “\(editor.deleteOnServer?.item?.name ?? "")”?"),
                   isPresented: Binding(get: { editor.deleteOnServer != nil }, set: { if !$0 { editor.deleteOnServer = nil } }), presenting: editor.deleteOnServer) { server in
                Button("Cancel", role: .cancel) {}
                Button("Delete connection", role: .destructive) { delete(server) }
            } message: { server in
                if server.item?.isPrivate == true {
                    Text("It disappears from the MatGate server.")
                } else {
                    Text("It disappears for everybody who uses it.")
                }
            }
            .alert(Text("Not deleted"), isPresented: Binding(get: { editor.notDeleted != nil }, set: { if !$0 { editor.notDeleted = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(verbatim: editor.notDeleted ?? "")
            }
    }

    private func delete(_ server: LibraryEditor.ServerRequest) {
        guard let item = server.item else { return }
        Task {
            do {
                try await model.delete(item, on: server.account)
            } catch {
                editor.notDeleted = error.localizedDescription
            }
        }
    }
}

extension ConnectionEntry {
    /// What may be changed on its server; nil: an own connection, or the person may not.
    var editsOnServer: LibraryEditor.ServerRequest? {
        guard case .matgate(let account, let item) = self, item.canEdit else { return nil }
        return LibraryEditor.ServerRequest(account: account, item: item)
    }

    var deletesOnServer: LibraryEditor.ServerRequest? {
        guard case .matgate(let account, let item) = self, item.canDelete else { return nil }
        return LibraryEditor.ServerRequest(account: account, item: item)
    }
}
