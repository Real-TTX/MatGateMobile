import MatFiles
import MatKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// One folder: its entries, "+" and the view menu in the bar, what several files offer while selecting, and the line of what is on its way.
struct FileFolderPage: View {
    let model: FilesModel
    let pages: FilesPages
    let path: String
    let close: () -> Void
    /// Another service of the same computer in place of the files.
    let open: (AgentService) -> Void
    @Environment(AppModel.self) private var app: AppModel?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var search = ""
    @State private var selecting = false
    @State private var selected: Set<String> = []

    private var files: [RemoteFile] { model.files(in: path, search: search) }
    private var chosen: [RemoteFile] { files.filter { selected.contains($0.path) } }
    private var canChange: Bool { model.canChange(path) }
    /// The screen and the terminals of a computer with an agent.
    private var services: [AgentService] { model.target.agent(in: app)?.agent.services.filter { $0.kind != .files } ?? [] }
    private var isWide: Bool { sizeClass == .regular }

    var body: some View {
        let files = files
        List(selection: selecting ? $selected : nil) {
            if !files.isEmpty {
                Section {
                    ForEach(files) { row($0) }
                } header: {
                    if path == "/" { FilesNotes(capabilities: model.capabilities) }
                }
            }
        }
        .environment(\.editMode, .constant(selecting ? .active : .inactive))
        .contentMargins(.top, 12, for: .scrollContent)
        .gatePage()
        .matReadableWidth()
        .overlay { state(files) }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if selecting {
                FilesBottomBar { selectionBar }
            } else {
                VStack(spacing: 0) {
                    FileTransferLine(model: model) { pages.sheet = .transfers }
                    if !isWide, !services.isEmpty { FilesBottomBar { serviceBar } }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        // the buttons of iOS 26 are glass: without a ground the rows would show between them
        .solidBar()
        .navigationBarBackButtonHidden(selecting)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Search in this folder"))
        .autocorrectionDisabled()
        .toolbar { bar }
        .refreshable { await model.load(path) }
        .onDrop(of: canChange ? [.item] : [], isTargeted: nil, perform: drop)
        .task(id: model.phase) { await model.appear(path) }
        .onChange(of: selecting) { _, on in if !on { selected = [] } }
    }

    private var title: Text {
        if selecting { return selected.isEmpty ? Text("Select files") : Text("\(selected.count) selected") }
        return Text(verbatim: path == "/" ? model.name : FilePath.name(path))
    }

    // MARK: - a row

    @ViewBuilder
    private func row(_ file: RemoteFile) -> some View {
        let label = FileRow(file: file, isLoading: model.isOnItsWay(file.path) || model.busy.contains(file.path))
        Group {
            if selecting {
                label
            } else if file.isFolder {
                NavigationLink(value: file.path) { label }
            } else {
                Button { model.open(file) } label: { label }
                    .foregroundStyle(.primary)
            }
        }
        .accessibilityIdentifier("file-" + file.name)
        .modifier(DragOut(file: file, model: model, isOn: !selecting))
        .contextMenu { if !selecting { FileMenu(file: file, model: model, pages: pages, canChange: canChange) } }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if canChange, !selecting {
                Button("Delete", systemImage: "trash") { pages.deleting = [file] }.tint(.red)
                Button("Rename", systemImage: "pencil") { pages.sheet = .rename(file) }.tint(.gray)
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            if !selecting {
                Button("Share", systemImage: "square.and.arrow.up") { pages.share([file], model) }.tint(.blue)
            }
        }
    }

    // MARK: - nothing to list

    @ViewBuilder
    private func state(_ files: [RemoteFile]) -> some View {
        let folder = model.folders[path]
        if case .failed(let error) = model.phase {
            failure("Not connected", error) { await model.connect() }
        } else if let problem = folder?.problem {
            failure("The folder cannot be read", problem) { await model.load(path) }
        } else if folder?.readAt == nil {
            VStack(spacing: 12) {
                ProgressView()
                if model.phase != .live { Text("Connecting…").foregroundStyle(.secondary) }
            }
        } else if files.isEmpty, !search.isEmpty {
            ContentUnavailableView.search(text: search)
        } else if files.isEmpty {
            ContentUnavailableView {
                Label("Empty folder", systemImage: "folder")
            } description: {
                if folder?.onlyHidden == true { Text("There are only hidden files here.") }
            } actions: {
                if folder?.onlyHidden == true {
                    Button("Show hidden files") { model.setShowsHidden(true) }
                } else if canChange {
                    Button("Upload files") { pick(\.picksFiles) }
                        .accessibilityIdentifier("filesUploadEmpty")
                }
            }
        }
    }

    private func failure(_ title: LocalizedStringKey, _ error: FileError, again: @escaping () async -> Void) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: "exclamationmark.triangle")
        } description: {
            Text(verbatim: error.words)
        } actions: {
            Button("Try again") { Task { await again() } }
                .accessibilityIdentifier("filesRetry")
        }
    }

    // MARK: - the bar

    @ToolbarContentBuilder
    private var bar: some ToolbarContent {
        if selecting {
            ToolbarItem(placement: .topBarLeading) {
                Button("Done") { selecting = false }
                    .accessibilityIdentifier("filesSelectDone")
            }
            ToolbarItem(placement: .topBarTrailing) {
                let all = selected.count == files.count
                Button { selected = all ? [] : Set(files.map(\.path)) } label: { all ? Text("Select none") : Text("Select all") }
                    .accessibilityIdentifier("filesSelectAll")
            }
        } else {
            ToolbarItem(placement: .topBarLeading) {
                Button(action: close) { Label("Close", systemImage: "xmark") }
                    .accessibilityIdentifier("closeFiles")
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if isWide {
                    AgentServiceButtons(services: services, open: open) { Label($0, systemImage: $1) }
                }
                if canChange { addMenu }
                viewMenu
            }
        }
    }

    /// On the phone at the bottom, with their names: in the bar they would leave the name of the folder no room.
    private var serviceBar: some View {
        AgentServiceButtons(services: services, open: open) { name, symbol in
            Label(name, systemImage: symbol).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private var selectionBar: some View {
        let chosen = chosen
        Group {
            Button { leave { pages.share(chosen, model) } } label: { Label("Share", systemImage: "square.and.arrow.up") }
                .accessibilityIdentifier("filesShare")
            Spacer()
            Button { leave { pages.save(chosen, model) } } label: { Label("Save to Files", systemImage: "square.and.arrow.down") }
                .accessibilityIdentifier("filesSave")
            Spacer()
            if canChange {
                Button { leave { pages.sheet = .choose(files: chosen, copies: false) } } label: { Label("Move…", systemImage: "arrowshape.turn.up.right") }
                    .accessibilityIdentifier("filesMove")
                Spacer()
                Button { leave { pages.sheet = .choose(files: chosen, copies: true) } } label: { Label("Copy…", systemImage: "plus.square.on.square") }
                    .accessibilityIdentifier("filesCopy")
                Spacer()
                Button(role: .destructive) { leave { pages.deleting = chosen } } label: { Label("Delete", systemImage: "trash") }
                    .tint(.red)
                    .accessibilityIdentifier("filesDelete")
            }
        }
        .labelStyle(.iconOnly)
        .buttonBorderShape(.circle)
        .disabled(chosen.isEmpty)
    }

    private func leave(_ action: () -> Void) {
        action()
        selecting = false
    }

    private var addMenu: some View {
        Menu {
            Button("New folder", systemImage: "folder.badge.plus") { pages.sheet = .newFolder(path) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .accessibilityIdentifier("filesNewFolder")
            Divider()
            Button("Photos", systemImage: "photo.on.rectangle") { pick(\.picksPhotos) }
                .accessibilityIdentifier("filesPhotos")
            Button("Files", systemImage: "doc") { pick(\.picksFiles) }
                .accessibilityIdentifier("filesFiles")
        } label: {
            Label("Add", systemImage: "plus")
        }
        .accessibilityIdentifier("filesAdd")
    }

    private func pick(_ picker: ReferenceWritableKeyPath<FilesPages, Bool>) {
        pages.folder = path
        pages[keyPath: picker] = true
    }

    private var viewMenu: some View {
        Menu {
            Button("Select", systemImage: "checkmark.circle") { selecting = true }
                .disabled(files.isEmpty)
                .accessibilityIdentifier("filesSelect")
            Section("Sort by") {
                sortButton("Name", .name)
                sortButton("Date", .date)
                sortButton("Size", .size)
            }
            Toggle(isOn: Binding(get: { model.showsHidden }, set: { model.setShowsHidden($0) })) {
                Label("Hidden files", systemImage: "eye")
            }
            .accessibilityIdentifier("filesHidden")
        } label: {
            Label("More", systemImage: "ellipsis")
        }
        .accessibilityIdentifier("filesMore")
    }

    /// The order in use has an arrow; chosen again it turns round.
    private func sortButton(_ title: LocalizedStringKey, _ order: FileSort) -> some View {
        Button { model.sort(by: order) } label: {
            if model.sort == order {
                Label(title, systemImage: model.reversed == (order == .name) ? "chevron.down" : "chevron.up")
            } else {
                Text(title)
            }
        }
        .accessibilityIdentifier("filesSort-" + order.rawValue)
    }

    // MARK: - dropped here

    private func drop(_ providers: [NSItemProvider]) -> Bool {
        let sources = Self.sources(providers, in: model.temp)
        model.bring(sources, to: path)
        return !sources.isEmpty
    }

    /// Everything dropped begins to load here and now: iOS keeps it only while the drop is handled.
    static func sources(_ providers: [NSItemProvider], in temp: URL) -> [FilesModel.Source] {
        providers.compactMap { provider in
            guard let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .item) == true }) else { return nil }
            let (staged, end) = AsyncThrowingStream<URL, Error>.makeStream()
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                // the file is only there until this returns
                do {
                    guard let url else { throw error ?? CocoaError(.fileReadUnknown) }
                    end.yield(try FileTemp.stage(url, in: temp))
                    end.finish()
                } catch {
                    end.finish(throwing: error)
                }
            }
            return { _ in
                for try await url in staged { return url }
                throw CocoaError(.fileReadUnknown)
            }
        }
    }
}

/// On the iPad a file can be dragged into another app: fetched when it is dropped.
struct DragOut: ViewModifier {
    let file: RemoteFile
    let model: FilesModel
    let isOn: Bool

    func body(content: Content) -> some View {
        if isOn, !file.isFolder, UIDevice.current.userInterfaceIdiom == .pad {
            content.onDrag { Self.provider(file, model) }
        } else {
            content
        }
    }

    /// Who gets the file hears of it in any case: here it is, or it does not come. The other app may stop it too.
    static func provider(_ file: RemoteFile, _ model: FilesModel) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = (file.name as NSString).deletingPathExtension
        let type = UTType(filenameExtension: (file.name as NSString).pathExtension) ?? .data
        provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { completion in
            let progress = Progress(totalUnitCount: 1)
            Task { @MainActor in
                if progress.isCancelled { return completion(nil, false, CocoaError(.userCancelled)) }
                let transfer = model.fetch([file], givesUp: { completion(nil, false, $0) }) { urls in
                    progress.completedUnitCount = 1
                    completion(urls.first, false, nil)
                }
                progress.cancellationHandler = { [weak transfer] in
                    Task { @MainActor in if let transfer { model.cancel(transfer) } }
                }
                // stopped before the handler was there
                if progress.isCancelled, let transfer { model.cancel(transfer) }
            }
            return progress
        }
        return provider
    }
}

/// What is to be known about the connection, once: over its first folder.
private struct FilesNotes: View {
    let capabilities: FileCapabilities

    var body: some View {
        if capabilities.unencrypted || capabilities.readOnly {
            HStack(spacing: 14) {
                if capabilities.unencrypted {
                    Label("Unencrypted", systemImage: "lock.open")
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("filesUnencrypted")
                }
                if capabilities.readOnly {
                    Label("Read only", systemImage: "lock")
                        .accessibilityIdentifier("filesReadOnly")
                }
            }
            .font(.caption)
            .textCase(nil)
        }
    }
}

/// The symbol of its kind, the name, size and date.
struct FileRow: View {
    let file: RemoteFile
    var isLoading = false

    var body: some View {
        HStack(spacing: 12) {
            FileSymbol(file: file)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: file.name)
                    .lineLimit(2)
                    .truncationMode(.middle)
                let facts = file.facts
                if !facts.isEmpty {
                    Text(verbatim: facts)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if isLoading { ProgressView() }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct FileSymbol: View {
    let file: RemoteFile

    var body: some View {
        Image(systemName: file.symbol)
            .font(.title3)
            .foregroundStyle(file.isFolder ? AnyShapeStyle(MatTheme.gateText) : AnyShapeStyle(.secondary))
            .frame(width: 30)
            .overlay(alignment: .bottomTrailing) {
                if file.isLink {
                    Image(systemName: "arrow.up.right.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityHidden(true)
    }
}

extension RemoteFile {
    var type: UTType? { UTType(filenameExtension: (name as NSString).pathExtension) }

    var symbol: String {
        if isFolder { return "folder.fill" }
        guard let type else { return "doc" }
        let symbols: [(UTType, String)] = [(.image, "photo"), (.movie, "film"), (.audio, "music.note"), (.pdf, "doc.richtext"), (.archive, "doc.zipper"),
                                           (.spreadsheet, "tablecells"), (.commaSeparatedText, "tablecells"), (.presentation, "rectangle.on.rectangle"),
                                           (.sourceCode, "chevron.left.forwardslash.chevron.right"), (.html, "chevron.left.forwardslash.chevron.right"),
                                           (.text, "doc.text")]
        return symbols.first { type.conforms(to: $0.0) }?.1 ?? "doc"
    }

    /// "1,2 MB · 20. Dez. 2026, 18:04".
    var facts: String {
        let parts = [size.map(\.asFileSize), modified?.formatted(date: .abbreviated, time: .shortened)]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }
}

extension Int64 {
    var asFileSize: String { formatted(.byteCount(style: .file, spellsOutZero: false)) }
}

/// What a long press on a file or folder offers.
private struct FileMenu: View {
    let file: RemoteFile
    let model: FilesModel
    let pages: FilesPages
    let canChange: Bool

    var body: some View {
        if !file.isFolder {
            Button("Open file", systemImage: "eye") { model.open(file) }
        }
        Button("Share", systemImage: "square.and.arrow.up") { pages.share([file], model) }
        Button("Save to Files", systemImage: "square.and.arrow.down") { pages.save([file], model) }
        if canChange {
            Divider()
            Button("Rename", systemImage: "pencil") { pages.sheet = .rename(file) }
            Button("Move…", systemImage: "arrowshape.turn.up.right") { pages.sheet = .choose(files: [file], copies: false) }
            Button("Copy…", systemImage: "plus.square.on.square") { pages.sheet = .choose(files: [file], copies: true) }
        }
        Button("Info", systemImage: "info.circle") { pages.sheet = .info(file) }
        if canChange {
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) { pages.deleting = [file] }
        }
    }
}
