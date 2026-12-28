import MatKit
import SwiftUI
import UniformTypeIdentifiers

/// A connection of this device, new or changed: what it IS (ThixGate's fields) and, only when asked for, its password in the keychain. The fields are those
/// of its kind; what another kind had is not kept (`LibraryRules.normalize`).
struct ConnectionForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let original: RemoteConnection?
    /// A new one may be kept on a server instead (`ConnectionForms`); nil: there is none that takes it.
    let onMove: ((ConnectionPlace, DeviceDraft) -> Void)?

    @State private var draft: RemoteConnection
    @State private var portText: String
    @State private var password = ""
    @State private var keepPassword = false
    /// The person set "Im Schlüsselbund speichern" by hand: typing a password no longer switches it on.
    @State private var keepPasswordChosen = false
    @State private var hasStoredPassword = false
    @State private var problem: LibraryError?
    @State private var saving = false
    /// Counts the saves that were refused: each one scrolls to its message, also when it is the same one again.
    @State private var refusals = 0
    @FocusState private var focused: String?
    /// The key (SSH, SFTP): what saving does with it, whether the keychain has one, and the importer.
    @State private var keyChange = KeyChange.keep
    @State private var hasStoredKey = false
    @State private var importingKey = false
    @State private var keyProblem: String?

    /// The resolutions offered (ThixGate's "auto", "native" or "WxH").
    static let resolutions = ["auto", "native", "1280x800", "1366x768", "1600x900", "1920x1080", "2560x1440"]

    init(original: RemoteConnection) {
        self.init(original: original, start: DeviceDraft(connection: original, port: original.port > 0 && !original.protocolKind.isWebsite ? String(original.port) : ""), onMove: nil)
    }

    /// A new one, as far as it was typed.
    init(start: DeviceDraft, onMove: ((ConnectionPlace, DeviceDraft) -> Void)?) {
        self.init(original: nil, start: start, onMove: onMove)
    }

    private init(original: RemoteConnection?, start: DeviceDraft, onMove: ((ConnectionPlace, DeviceDraft) -> Void)?) {
        self.original = original
        self.onMove = onMove
        _draft = State(initialValue: start.connection)
        _portText = State(initialValue: start.port)
        _password = State(initialValue: start.password)
        _keepPassword = State(initialValue: start.keepPassword)
        _keepPasswordChosen = State(initialValue: start.keepPasswordChosen)
        _keyChange = State(initialValue: start.key)
        _keyProblem = State(initialValue: start.keyProblem)
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
            Form {
                if let problem, !Self.fieldsWithMessage.contains(problem.field ?? "") {
                    Section { problemLine(problem) }
                }
                if let onMove {
                    Section { PlacePicker(place: .device) { onMove($0, whole) } }
                }
                Section {
                    TextField("Name", text: $draft.name)
                        .focused($focused, equals: "Name")
                        .accessibilityIdentifier("connectionName")
                    problemLine(at: "Name")
                    if draft.protocolKind.isSupported {
                        ProtocolPicker(selection: $draft.protocolKind)
                    } else {
                        LabeledContent("Protocol") {
                            Text(verbatim: draft.protocolKind.label)
                        }
                    }
                    if draft.protocolKind.isWebsite {
                        TextField("Address (https://…)", text: $draft.url)
                            .textContentType(.URL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focused, equals: "Url")
                            .accessibilityIdentifier("connectionURL")
                        problemLine(at: "Url")
                    } else {
                        TextField(draft.protocolKind == .webdav ? "Address or URL (https://…)" : "Address (computer name or IP)", text: $draft.host)
                            .textContentType(.URL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focused, equals: "Host")
                            .accessibilityIdentifier("connectionHost")
                        problemLine(at: "Host")
                    }
                    if !hasWholeURL {
                        TextField("Port", text: $portText, prompt: portPrompt)
                            .keyboardType(.numberPad)
                            .focused($focused, equals: "Port")
                            .accessibilityIdentifier("connectionPort")
                        problemLine(at: "Port")
                    }
                    if draft.protocolKind.isDatabase {
                        TextField("Database (empty: all)", text: $draft.database)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focused, equals: "Database")
                            .accessibilityIdentifier("connectionDatabase")
                        problemLine(at: "Database")
                    }
                    if draft.protocolKind.isFiles {
                        TextField(startFolderPrompt, text: $draft.rootPath)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focused, equals: "RootPath")
                            .accessibilityIdentifier("connectionRootPath")
                        problemLine(at: "RootPath")
                    }
                } footer: {
                    if !draft.protocolKind.isSupported {
                        Text("MatGate cannot open this protocol yet; the connection is kept as it is.")
                    } else if !hasWholeURL && !draft.protocolKind.isDatabase {
                        Text("Port empty: \(String(draft.protocolKind.defaultPort)).")
                    }
                }

                Section {
                    TextField("User", text: $draft.userName)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("connectionUser")
                    if draft.protocolKind.hasDomain {
                        TextField("Domain", text: $draft.domain)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("connectionDomain")
                    }
                    SecureField(text: $password, prompt: hasStoredPassword ? Text("Saved") : Text("Password")) {
                        Text("Password")
                    }
                    .textContentType(.password)
                    .accessibilityIdentifier("connectionPassword")
                    // A password typed here is meant to be used (user 11.12.2026: "obwohl man Password eingibt, muss man das nochmal eingeben"):
                    // typing one switches the keychain on, unless the person set the switch by hand – off, it is asked for at every connection.
                    .onChange(of: password) { _, typed in
                        if !typed.isEmpty && !keepPasswordChosen { keepPassword = true }
                    }
                    Toggle("Save in the keychain", isOn: Binding(get: { keepPassword }, set: { keepPassword = $0; keepPasswordChosen = true }))
                        .accessibilityIdentifier("keepPassword")
                } header: {
                    Text("Sign-in")
                } footer: {
                    if draft.protocolKind == .sqlServer && !draft.domain.trimmingCharacters(in: .whitespaces).isEmpty {
                        Text("With a domain you sign in with a Windows account.")
                            .accessibilityIdentifier("windowsHint")
                    } else if draft.protocolKind.isWebsite {
                        Text("Only for a website that asks in the browser’s own window, and for Proxmox.")
                    } else if keepPassword {
                        Text("The password stays on this device.")
                    } else {
                        Text("MatGate asks for the password at every connection.")
                    }
                }

                if draft.protocolKind.hasKey {
                    keySection
                }

                if draft.protocolKind == .ftp || draft.protocolKind == .webdav || draft.protocolKind.isWebsite || draft.protocolKind.isDatabase {
                    encryptionSection
                }

                Section {
                    Picker("Folder", selection: $draft.folderId) {
                        Text("No folder").tag(UUID?.none)
                        ForEach(folderChoices, id: \.id) { choice in
                            Text(verbatim: choice.title).tag(Optional(choice.id))
                        }
                    }
                }

                if draft.protocolKind.isScreen {
                    Section {
                        Picker("Quality", selection: $draft.quality) {
                            ForEach(SessionQuality.allCases, id: \.self) { quality in
                                qualityName(quality).tag(quality)
                            }
                        }
                        Picker("Resolution", selection: $draft.resolution) {
                            ForEach(resolutionChoices, id: \.self) { resolution in
                                resolutionName(resolution).tag(resolution)
                            }
                        }
                        if draft.protocolKind == .rdp {
                            Picker("Keyboard layout", selection: $draft.keyboardLayout) {
                                ForEach(layoutChoices, id: \.self) { id in
                                    Text(verbatim: KeyboardLayoutId.displayName(id)).tag(id)
                                }
                            }
                            Toggle("Do not check the certificate", isOn: $draft.ignoreCertificate)
                        }
                    } header: {
                        Text("Session")
                    } footer: {
                        if draft.protocolKind == .vnc {
                            Text("VNC without encryption: only in your own network or through a VPN.")
                        } else if draft.ignoreCertificate {
                            Text("Without the check MatGate does not notice when another computer answers at this address.")
                        }
                    }
                }

                Section("Notes") {
                    TextField("Notes", text: $draft.notes, axis: .vertical)
                        .lineLimit(3...8)
                    Toggle("Favorite", isOn: $draft.isFavorite)
                }

                if draft.via == .matgate {
                    Section {
                        Label("In MatGate for Windows and macOS this connection goes through the MatGate server.", systemImage: "arrow.triangle.branch")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

            }
            .gatePage()
            .onChange(of: refusals) {
                if let field = problem?.field, Self.fieldsWithMessage.contains(field) { focused = field }
                withAnimation { scroll.scrollTo("formProblem", anchor: .center) }
            }
            }
            .sensoryFeedback(.error, trigger: refusals)
            .onChange(of: draft.name) { problem = nil }
            .onChange(of: draft.host) { problem = nil }
            .onChange(of: draft.url) { problem = nil }
            .onChange(of: portText) { problem = nil }
            .onChange(of: draft.rootPath) { problem = nil }
            .onChange(of: draft.database) { problem = nil }
            .onChange(of: draft.protocolKind) { old, kind in changed(from: old, to: kind) }
            .navigationTitle(original == nil ? Text("New connection") : Text("Edit"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(PageLook.ground, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("cancelConnection")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(original == nil ? "Create" : "Save", action: save)
                        .disabled(saving)
                        .accessibilityIdentifier("saveConnection")
                }
            }
            .onAppear {
                if let original {
                    hasStoredPassword = model.vault.hasPassword(original.id)
                    keepPassword = hasStoredPassword
                    hasStoredKey = model.vault.privateKey(for: original.id) != nil
                }
            }
            .fileImporter(isPresented: $importingKey, allowedContentTypes: [.data, .text, .item]) { result in
                if case .success(let url) = result { importKey(url) }
            }
        }
    }

    /// Everything that stands in the form.
    private var whole: DeviceDraft {
        DeviceDraft(connection: draft, port: portText, password: password, keepPassword: keepPassword, keepPasswordChosen: keepPasswordChosen, key: keyChange,
                    keyProblem: keyProblem)
    }

    // MARK: - files

    /// The address is the whole URL of a website or a WebDAV server: it has its own port.
    private var hasWholeURL: Bool { draft.protocolKind.isWebsite || draft.protocolKind == .webdav && draft.host.contains("://") }

    private var startFolderPrompt: LocalizedStringKey {
        switch draft.protocolKind {
        case .smb: return "Share/folder (empty: all shares)"
        case .webdav: return "Start folder (optional)"
        default: return "Start folder (e.g. /home/anna)"
        }
    }

    /// The databases show their default port in the field itself.
    private var portPrompt: Text {
        draft.protocolKind.isDatabase ? Text(verbatim: "Port (\(draft.protocolKind.defaultPort))") : Text("Port")
    }

    /// FTP, WebDAV, a website and a database: whether the way is encrypted and its certificate checked.
    private var encryptionSection: some View {
        Section {
            if draft.protocolKind == .ftp {
                Picker("Encryption", selection: Binding(get: { draft.ftpPlain == true }, set: { draft.ftpPlain = $0 ? true : nil })) {
                    Text("Automatic").tag(false)
                    Text("Off").tag(true)
                }
                .accessibilityIdentifier("connectionEncryption")
            }
            if !typed.isUnencrypted {
                Toggle("Do not check the certificate", isOn: $draft.ignoreCertificate)
                    .accessibilityIdentifier("ignoreCertificate")
            }
        } header: {
            Text("Security")
        } footer: {
            if typed.isUnencrypted {
                Text("\(draft.protocolKind.label) without encryption: only in your own network or through a VPN.")
                    .accessibilityIdentifier("unencryptedHint")
            } else if draft.ignoreCertificate {
                if draft.protocolKind.isDatabase {
                    Text("A server that is not checked can ask for your password in plain text.")
                        .accessibilityIdentifier("uncheckedHint")
                } else {
                    Text("Without the check MatGate does not notice when another computer answers at this address.")
                }
            }
        }
    }

    /// The draft with the port as it is typed.
    private var typed: RemoteConnection {
        var connection = draft
        connection.port = Int(portText.trimmingCharacters(in: .whitespaces)) ?? 0
        connection.url = LibraryRules.webAddress(draft.url)
        return connection
    }

    /// Another kind: what only the one before had goes when saving; the certificate is checked again unless this very kind came with the check off.
    private func changed(from old: RemoteProtocol, to kind: RemoteProtocol) {
        problem = nil
        draft.carryAddress(from: old, to: kind, port: typed.port)
        portText = Self.port(portText, from: old, to: kind, original: original)
        draft.ignoreCertificate = original.map { $0.protocolKind == kind && $0.ignoreCertificate } ?? false
    }

    /// A port belongs to its kind: another kind begins with its own default, unless both have the same one (SSH and SFTP) – or it is the kind the connection had.
    static func port(_ typed: String, from old: RemoteProtocol, to kind: RemoteProtocol, original: RemoteConnection?) -> String {
        if old.defaultPort == kind.defaultPort { return typed }
        guard let original, original.protocolKind == kind, original.port > 0, !kind.isWebsite else { return "" }
        return String(original.port)
    }

    // MARK: - the key (SSH, SFTP)

    /// Whether the connection has a key now (in the keychain, or chosen in this form).
    private var hasKey: Bool {
        switch keyChange {
        case .set: return true
        case .remove: return false
        case .keep: return hasStoredKey
        }
    }

    private var keySection: some View {
        Section {
            // without a key, a name is ThixGate's path of one on a desktop: the file is not on this device
            KeyRows(hasKey: hasKey, name: !hasKey ? (draft.keyFile as NSString).lastPathComponent : draft.keyFile.isEmpty ? String(localized: "Imported") : draft.keyFile,
                    problem: keyProblem) {
                keyChange = keyChange.removed
                draft.keyFile = keyChange == .keep ? original?.keyFile ?? "" : ""
                keyProblem = nil
            } importFile: {
                importingKey = true
            } paste: { text in
                takeKey(text, name: "")
            }
        } header: {
            Text("Key")
        } footer: {
            if !hasKey && !draft.keyFile.isEmpty {
                Text("The key is not on this device yet. Import it here.")
            } else {
                Text("Ed25519, ECDSA or RSA; the key stays on this device.")
            }
        }
    }

    private func importKey(_ url: URL) {
        takeKey(KeyText.read(url) ?? "", name: url.lastPathComponent)
    }

    /// A key from a file or the clipboard: checked (a public key, a DSA key, rubbish are said), kept when saving.
    private func takeKey(_ text: String, name: String) {
        let answer = KeyText.forDevice(text)
        keyProblem = answer.problem
        guard answer.isTaken else { return }
        keyChange = .set(text)
        draft.keyFile = name.isEmpty ? (draft.keyFile.isEmpty ? "id_key" : (draft.keyFile as NSString).lastPathComponent) : name
    }

    private struct FolderChoice {
        let id: UUID
        let title: String
    }

    /// Every folder of the library, indented under its parent.
    private var folderChoices: [FolderChoice] {
        func walk(_ folders: [TreeFolder], depth: Int) -> [FolderChoice] {
            folders.flatMap { [FolderChoice(id: $0.id, title: String(repeating: "   ", count: depth) + $0.name)] + walk($0.folders, depth: depth + 1) }
        }
        return walk(LibraryTree(library: model.data, accounts: [], matgate: [:]).own.folders, depth: 0)
    }

    private var resolutionChoices: [String] {
        Self.resolutions.contains(draft.resolution) ? Self.resolutions : Self.resolutions + [draft.resolution]
    }

    private var layoutChoices: [UInt32] {
        let ids = KeyboardLayoutId.all.map(\.id)
        return ids.contains(draft.keyboardLayout) ? ids : ids + [draft.keyboardLayout]
    }

    private func qualityName(_ quality: SessionQuality) -> Text {
        switch quality {
        case .auto: return Text("Smooth")
        case .medium: return Text("Medium")
        case .low: return Text("Low data")
        case .fast: return Text("Fastest response")
        }
    }

    private func resolutionName(_ resolution: String) -> Text {
        switch resolution {
        case "auto": return Text("Fit to window")
        case "native": return Text("As on the machine")
        default: return Text(verbatim: resolution.replacingOccurrences(of: "x", with: " × "))
        }
    }

    /// The fields that show the message of a refused save right below them; any other message stands at the top of the form.
    private static let fieldsWithMessage: Set<String> = ["Name", "Host", "Url", "Port", "RootPath", "Database"]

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
        let trimmed = portText.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || hasWholeURL {
            draft.port = 0
        } else if let port = Int(trimmed) {
            draft.port = port
        } else {
            refuse(LibraryError(message: String(localized: "The port must be between 1 and 65535 (empty: the default)."), field: "Port"))
            return
        }

        saving = true
        Task {
            defer { saving = false }
            do {
                try await model.save(draft, password: password, keepPassword: keepPassword,
                                     key: draft.protocolKind.hasKey ? keyChange : (hasStoredKey ? .remove : .keep))
                dismiss()
            } catch let error as LibraryError {
                refuse(error)
            } catch {
                refuse(LibraryError(message: error.localizedDescription))
            }
        }
    }
}
