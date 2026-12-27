import MatFiles
import MatKit
import SwiftUI
import UIKit

/// The name of a new folder, or a new name: the old one stands there with its part before the extension selected.
struct FileNameSheet: View {
    let title: LocalizedStringKey
    let isFolder: Bool
    let action: LocalizedStringKey
    /// nil: done.
    let send: (String) async -> FileError?
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var problem: String?
    @State private var isSending = false

    init(title: LocalizedStringKey, name: String, isFolder: Bool, action: LocalizedStringKey, send: @escaping (String) async -> FileError?) {
        self.title = title
        self.isFolder = isFolder
        self.action = action
        self.send = send
        _name = State(initialValue: name)
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NameField(text: $name, isFolder: isFolder, submit: submit)
                } footer: {
                    if let problem {
                        Text(verbatim: problem)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("fileNameProblem")
                    }
                }
            }
            .gatePage()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(PageLook.ground, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("fileNameCancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSending {
                        ProgressView()
                    } else {
                        Button(action, action: submit)
                            .disabled(trimmed.isEmpty)
                            .accessibilityIdentifier("fileNameSend")
                    }
                }
            }
        }
        .presentationDetents([.height(230), .medium])
        .interactiveDismissDisabled(isSending)
        .tint(MatTheme.gateText)
    }

    private func submit() {
        guard !trimmed.isEmpty, !isSending else { return }
        isSending = true
        Task {
            let error = await send(trimmed)
            isSending = false
            if let error, error.kind != .cancelled { problem = error.words } else { dismiss() }
        }
    }
}

/// UIKit's field: SwiftUI's cannot select a part of its text.
private struct NameField: UIViewRepresentable {
    @Binding var text: String
    let isFolder: Bool
    let submit: () -> Void

    func makeUIView(context: Context) -> Field {
        let field = Field()
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.smartDashesType = .no
        field.smartQuotesType = .no
        field.returnKeyType = .done
        field.clearButtonMode = .whileEditing
        field.placeholder = String(localized: "Name")
        field.accessibilityLabel = String(localized: "Name")
        field.accessibilityIdentifier = "fileName"
        field.text = text
        field.isFolder = isFolder
        field.delegate = context.coordinator
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        if field.text != text { field.text = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Field: UITextField {
        var isFolder = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { self.becomeFirstResponder() }
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: NameField
        private var hasSelected = false

        init(_ parent: NameField) { self.parent = parent }

        @objc func changed(_ field: UITextField) { parent.text = field.text ?? "" }

        func textFieldDidBeginEditing(_ field: UITextField) {
            guard !hasSelected, let text = field.text, !text.isEmpty else { return }
            hasSelected = true
            let stem = parent.isFolder ? text : (text as NSString).deletingPathExtension
            // after the tap or the focus set its own cursor
            DispatchQueue.main.async {
                guard let end = field.position(from: field.beginningOfDocument, offset: (stem as NSString).length) else { return }
                field.selectedTextRange = field.textRange(from: field.beginningOfDocument, to: end)
            }
        }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            parent.submit()
            return false
        }
    }
}

/// Something of this name is there already.
struct FileConflictSheet: View {
    let conflict: FilesModel.Conflict
    let answer: (FilesModel.ConflictAnswer, Bool) -> Void
    @State private var forAll = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let existing = conflict.existing { FileRow(file: existing) }
                    if conflict.several {
                        Toggle("For all", isOn: $forAll)
                            .accessibilityIdentifier("conflictAll")
                    }
                } header: {
                    Text("Already in this folder")
                }
                Section {
                    if conflict.canReplace {
                        Button { answer(.replace, forAll) } label: {
                            if conflict.isFolder { Text("Merge").frame(maxWidth: .infinity) } else { Text("Replace").frame(maxWidth: .infinity) }
                        }
                        .foregroundStyle(conflict.isFolder ? AnyShapeStyle(.tint) : AnyShapeStyle(.red))
                        .accessibilityIdentifier("conflictReplace")
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                    }
                    Button { answer(.keepBoth, forAll) } label: { Text("Keep both").frame(maxWidth: .infinity) }
                        .accessibilityIdentifier("conflictKeepBoth")
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                    Button { answer(.skip, forAll) } label: { Text("Skip").frame(maxWidth: .infinity) }
                        .accessibilityIdentifier("conflictSkip")
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                }
            }
            .gatePage()
            .navigationTitle(Text("Name is taken"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(PageLook.ground, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { answer(.cancel, true) }
                        .accessibilityIdentifier("conflictCancel")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .tint(MatTheme.gateText)
    }
}

struct FileInfoSheet: View {
    let file: RemoteFile
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row("Name", file.name)
                    row("Type", kind)
                    if let size = file.size { row("Size", size.asFileSize) }
                    if let modified = file.modified { row("Changed", modified.formatted(date: .long, time: .shortened)) }
                    row("Path", file.path)
                }
            }
            .gatePage()
            .navigationTitle(Text("Info"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(PageLook.ground, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("fileInfoDone")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .tint(MatTheme.gateText)
    }

    private var kind: String {
        let kind = file.isFolder ? String(localized: "Folder") : (file.type?.localizedDescription ?? String(localized: "File"))
        return file.isLink ? String(localized: "Link: \(kind)") : kind
    }

    private func row(_ title: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(verbatim: value)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Where files are moved or copied to: the folders of the connection, opened where the files are.
struct FileFolderChooser: View {
    let model: FilesModel
    let files: [RemoteFile]
    let copies: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var path: [String]

    init(model: FilesModel, files: [RemoteFile], copies: Bool) {
        self.model = model
        self.files = files
        self.copies = copies
        // every folder down to the one of the files
        var folder = FilePath.parent(files.first?.path ?? "/")
        var stack: [String] = []
        while folder != "/" {
            stack.insert(folder, at: 0)
            folder = FilePath.parent(folder)
        }
        _path = State(initialValue: stack)
    }

    var body: some View {
        NavigationStack(path: $path) {
            ChooserPage(model: model, files: files, copies: copies, path: "/", dismiss: { dismiss() })
                .navigationDestination(for: String.self) { ChooserPage(model: model, files: files, copies: copies, path: $0, dismiss: { dismiss() }) }
        }
        .tint(MatTheme.gateText)
    }
}

private struct ChooserPage: View {
    let model: FilesModel
    let files: [RemoteFile]
    let copies: Bool
    let path: String
    let dismiss: () -> Void
    @State private var naming = false

    private var folders: [RemoteFile] { model.files(in: path).filter(\.isFolder) }
    private var isAllowed: Bool {
        model.canChange(path) && (copies || files.contains { FilePath.parent($0.path) != path }) && !files.contains { $0.isFolder && FilePath.contains($0.path, path) }
    }

    var body: some View {
        List {
            ForEach(folders) { folder in
                NavigationLink(value: folder.path) { FileRow(file: folder) }
                    // not into itself
                    .disabled(files.contains { $0.path == folder.path })
                    .accessibilityIdentifier("folder-" + folder.name)
            }
        }
        .contentMargins(.top, 12, for: .scrollContent)
        .gatePage()
        .overlay {
            if let problem = model.folders[path]?.problem {
                ContentUnavailableView {
                    Label("The folder cannot be read", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: problem.words)
                } actions: {
                    Button("Try again") { Task { await model.load(path) } }
                }
            } else if model.folders[path]?.readAt == nil {
                ProgressView()
            } else if folders.isEmpty {
                ContentUnavailableView("No folders here", systemImage: "folder")
            }
        }
        .navigationTitle(Text(verbatim: path == "/" ? model.name : FilePath.name(path)))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(PageLook.ground, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Cancel", action: dismiss)
                    .accessibilityIdentifier("chooserCancel")
            }
        }
        // at the bottom: beside Cancel and the way back the name of the folder had no room
        .safeAreaInset(edge: .bottom, spacing: 0) {
            FilesBottomBar {
                Button { naming = true } label: { Label("New folder", systemImage: "folder.badge.plus") }
                    .labelStyle(.iconOnly)
                    .buttonBorderShape(.circle)
                    .disabled(!model.canChange(path))
                    .accessibilityIdentifier("chooserNewFolder")
                Spacer()
                Button {
                    dismiss()
                    Task { if copies { await model.copy(files, to: path) } else { await model.move(files, to: path) } }
                } label: {
                    if copies { Text("Copy here") } else { Text("Move here") }
                }
                .fontWeight(.semibold)
                .buttonBorderShape(.capsule)
                .disabled(!isAllowed)
                .accessibilityIdentifier("chooserSend")
            }
        }
        .sheet(isPresented: $naming) {
            FileNameSheet(title: "New folder", name: "", isFolder: true, action: "Create") { await model.createFolder($0, in: path) }
        }
        .task { await model.appear(path) }
    }
}

/// The actions at the bottom of a page, on the ground of the page: iOS 26 lets the buttons of its own bar float over the rows, whatever ground it is given.
struct FilesBottomBar<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack { content }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .frame(maxWidth: MatLayout.readableWidth)
            .frame(maxWidth: .infinity)
            .background(PageLook.ground.ignoresSafeArea())
    }
}

// MARK: - what is on its way

/// The line at the bottom of a folder: what runs, how far it is, stop; or what failed and "try again". A tap opens the whole list.
struct FileTransferLine: View {
    let model: FilesModel
    let open: () -> Void

    var body: some View {
        if let transfer = model.currentTransfer {
            HStack(spacing: 4) {
                Button(action: open) {
                    TransferFacts(transfer: transfer, more: model.transfers.count - 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("filesTransfers")
                TransferButtons(model: model, transfer: transfer)
            }
            .modifier(LineLook())
        } else if model.preparing > 0 {
            HStack(spacing: 10) {
                ProgressView()
                Text("Reading the files…")
                Spacer()
            }
            .padding(.vertical, 10)
            .modifier(LineLook())
        }
    }

    private struct LineLook: ViewModifier {
        func body(content: Content) -> some View {
            content
                .padding(.leading, 16)
                .padding(.trailing, 6)
                .padding(.vertical, 4)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(maxWidth: MatLayout.readableWidth)
                .frame(maxWidth: .infinity)
                // the rows end at it: none lies under its buttons
                .background(PageLook.ground.ignoresSafeArea())
        }
    }
}

private struct TransferFacts: View {
    let transfer: FileTransfer
    var more = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: transfer.hasFailed ? "exclamationmark.triangle.fill" : symbol)
                    .foregroundStyle(transfer.hasFailed ? AnyShapeStyle(.red) : AnyShapeStyle(.tint))
                Text(verbatim: transfer.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if more > 0 { Text(verbatim: "+\(more)").foregroundStyle(.secondary).monospacedDigit() }
            }
            .font(.subheadline)
            switch transfer.state {
            case .waiting: small(String(localized: "Waiting"))
            case .running:
                ProgressView(value: transfer.fraction)
                    .progressViewStyle(.linear)
                small(done)
            case .failed(let error): small(error.words)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private var done: String {
        guard let total = transfer.total else { return transfer.bytes > 0 ? transfer.bytes.asFileSize : String(localized: "Running") }
        return String(localized: "\(min(transfer.bytes, total).asFileSize) of \(total.asFileSize)")
    }

    private var symbol: String {
        switch transfer.kind {
        case .download: return "arrow.down.circle.fill"
        case .upload: return "arrow.up.circle.fill"
        case .copy: return "plus.square.on.square.fill"
        }
    }

    private func small(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .lineLimit(2)
    }
}

private struct TransferButtons: View {
    let model: FilesModel
    let transfer: FileTransfer

    var body: some View {
        if transfer.hasFailed {
            button("Try again", "arrow.clockwise", "transferRetry") { model.retry(transfer) }
        }
        button(transfer.hasFailed ? "Dismiss" : "Stop transfer", "xmark", "transferStop") { model.cancel(transfer) }
    }

    private func button(_ title: LocalizedStringKey, _ symbol: String, _ identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier(identifier)
    }
}

struct FileTransfersSheet: View {
    let model: FilesModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(model.transfers) { transfer in
                    HStack {
                        TransferFacts(transfer: transfer)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        TransferButtons(model: model, transfer: transfer)
                    }
                    .accessibilityIdentifier("transfer")
                }
            }
            .gatePage()
            .overlay {
                if model.transfers.isEmpty { ContentUnavailableView("Nothing on its way", systemImage: "checkmark.circle") }
            }
            .navigationTitle(Text("Transfers"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(PageLook.ground, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Stop all", role: .destructive) { model.cancelAll() }
                        .disabled(model.transfers.isEmpty)
                        .accessibilityIdentifier("transfersStopAll")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("transfersDone")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .tint(MatTheme.gateText)
    }
}
