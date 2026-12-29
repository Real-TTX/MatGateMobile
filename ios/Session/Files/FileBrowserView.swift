import MatFiles
import MatKit
import PhotosUI
import SwiftUI

/// What the pages of the browser ask of it: the sheets, the questions and the pickers stand once, over the stack of folders.
@MainActor
@Observable
final class FilesPages {
    enum Sheet: Identifiable {
        case newFolder(String)
        case rename(RemoteFile)
        case info(RemoteFile)
        case choose(files: [RemoteFile], copies: Bool)
        case transfers

        var id: String {
            switch self {
            case .newFolder(let folder): return "new " + folder
            case .rename(let file): return "rename " + file.path
            case .info(let file): return "info " + file.path
            case .choose(let files, let copies): return "choose \(copies) " + (files.first?.path ?? "")
            case .transfers: return "transfers"
            }
        }
    }

    var sheet: Sheet?
    /// The files the question before deleting is about.
    var deleting: [RemoteFile] = []
    var closing = false
    /// What opens when the files are closed.
    var next: AgentService?
    /// The folder the pickers bring something for.
    var folder = "/"
    var picksFiles = false
    var picksPhotos = false
    var outgoing: OutgoingFiles?

    func share(_ files: [RemoteFile], _ model: FilesModel) {
        model.fetch(files) { [weak self] in self?.outgoing = OutgoingFiles(files: $0, way: .share) }
    }

    func save(_ files: [RemoteFile], _ model: FilesModel) {
        model.fetch(files) { [weak self] in self?.outgoing = OutgoingFiles(files: $0, way: .files) }
    }
}

/// The files of a connection, full screen over the library (docs/MATGATE.md › 19): a level per folder, as iOS shows files, with the actions of Matgate's
/// file manager.
struct FileBrowserView: View {
    @Environment(\.scenePhase) private var phase
    /// Of the window (`FilesWindow`), which closes it.
    let model: FilesModel
    let end: () -> Void
    @Environment(AppModel.self) private var app: AppModel?
    @Environment(FilesWindow.self) private var files: FilesWindow?
    @State private var pages = FilesPages()
    @State private var path: [String] = []

    var body: some View {
        NavigationStack(path: $path) {
            FileFolderPage(model: model, pages: pages, path: "/", close: { close(for: nil) }, open: { close(for: $0) })
                .navigationDestination(for: String.self) { path in
                    FileFolderPage(model: model, pages: pages, path: path, close: { close(for: nil) }, open: { close(for: $0) })
                }
        }
        .task { await model.connect() }
        .modifier(FilesQuestions(model: model, pages: pages, end: leave))
        .modifier(FilesConnectionSheets(model: model))
        .modifier(FilesPickers(model: model, pages: pages))
        .onChange(of: phase) { _, phase in
            if phase == .active { model.enterForeground() }
        }
        .tint(MatTheme.gateText)
    }

    /// `next`: the screen or a terminal of the same computer, once these are closed.
    private func close(for next: AgentService?) {
        pages.next = next
        if model.isWorking { pages.closing = true } else { leave() }
    }

    private func leave() {
        if let next = pages.next, let access = model.target.agent(in: app) {
            app?.open(next, of: access, in: files)
        } else {
            end()
        }
    }
}

/// The sheets of the pages and the questions.
private struct FilesQuestions: ViewModifier {
    @Bindable var model: FilesModel
    @Bindable var pages: FilesPages
    let end: () -> Void
    /// The question on screen: a sheet that goes answers its own, never the next one, which is there already.
    @State private var asked: FilesModel.Conflict?
    /// The message on screen.
    @State private var told: FilesModel.Problem?
    @State private var page = PageLookout()

    func body(content: Content) -> some View {
        content
            .sheet(item: $pages.sheet) { sheet in
                switch sheet {
                case .newFolder(let folder):
                    FileNameSheet(title: "New folder", name: "", isFolder: true, action: "Create") { await model.createFolder($0, in: folder) }
                case .rename(let file):
                    FileNameSheet(title: "Rename", name: file.name, isFolder: file.isFolder, action: "Save") { await model.rename(file, to: $0) }
                case .info(let file):
                    FileInfoSheet(file: file)
                case .choose(let files, let copies):
                    FileFolderChooser(model: model, files: files, copies: copies)
                case .transfers:
                    FileTransfersSheet(model: model)
                }
            }
            .sheet(item: Binding(get: { asked }, set: { if $0 == nil { leave() } })) { conflict in
                FileConflictSheet(conflict: conflict) { model.answerConflict($0, forAll: $1, to: conflict.id) }
            }
            // one after another, and only when nothing else lies over the page: SwiftUI never shows a question that comes under a message or the share sheet (its
            // transfer would wait for ever), and a message closes the sheet that is open, which would answer the question
            .task(id: [model.problem?.id, model.conflict?.id]) {
                if asked?.id != model.conflict?.id { asked = nil }
                guard model.problem != nil || model.conflict != nil, await page.isFree() else { return }
                if let problem = model.problem { told = problem } else { asked = model.conflict }
            }
            .background(PageLookout.Controller(lookout: page))
            // a question that comes while a sheet is open would wait below it, unseen
            .onChange(of: model.conflict?.id) { _, id in
                if id != nil { pages.sheet = nil }
            }
            // whoever watched the download has it now; any other sheet is finished first (`FilesOut` waits)
            .onChange(of: pages.outgoing?.id) { _, id in
                if id != nil, case .transfers = pages.sheet { pages.sheet = nil }
            }
            .fullScreenCover(item: $model.preview) { FilePreview(preview: $0) }
            .alert(deleteTitle, isPresented: Binding(get: { !pages.deleting.isEmpty }, set: { if !$0 { pages.deleting = [] } }), presenting: pages.deleting) { files in
                Button("Delete", role: .destructive) { Task { await model.delete(files) } }
                Button("Cancel", role: .cancel) {}
            } message: { files in
                if files.contains(where: { $0.isFolder && !$0.isLink }) {
                    Text("Everything in it goes too. This cannot be undone.")
                } else {
                    Text("This cannot be undone.")
                }
            }
            .alert(Text("Stop the transfer?"), isPresented: $pages.closing) {
                Button("Stop and close", role: .destructive, action: end)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Files are still on their way.")
            }
            .alert(Text(verbatim: told?.title ?? ""), isPresented: Binding(get: { told != nil }, set: { if !$0 { heard() } }), presenting: told) { _ in
                Button("OK", role: .cancel) {}
            } message: { problem in
                Text(verbatim: problem.message)
            }
            .background(FilesOut(outgoing: pages.outgoing) { pages.outgoing = nil })
    }

    /// Another message may have come meanwhile.
    private func heard() {
        if model.problem?.id == told?.id { model.problem = nil }
        told = nil
    }

    /// The question was put away with the finger.
    private func leave() {
        guard let gone = asked else { return }
        asked = nil
        model.answerConflict(.cancel, to: gone.id)
    }

    private var deleteTitle: Text {
        pages.deleting.count == 1 ? Text("Delete “\(pages.deleting[0].name)”?") : Text("Delete \(pages.deleting.count) items?")
    }
}

/// What the server asks while the browser connects: the sheets of the sessions.
private struct FilesConnectionSheets: ViewModifier {
    let model: FilesModel

    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(get: { model.credentialPrompt }, set: { if $0 == nil { model.answerCredentials(nil) } })) { prompt in
                CredentialSheet(prompt: prompt, name: model.name) { model.answerCredentials($0) }
            }
            .sheet(item: Binding(get: { model.passphrasePrompt }, set: { if $0 == nil { model.answerPassphrase(nil) } })) { prompt in
                PassphraseSheet(prompt: prompt, name: model.name) { model.answerPassphrase($0) }
            }
            .sheet(item: Binding(get: { model.hostKeyPrompt }, set: { if $0 == nil { model.answerHostKey(.cancel) } })) { prompt in
                HostKeySheet(prompt: prompt) { model.answerHostKey($0) }
            }
            .sheet(item: Binding(get: { model.certificatePrompt }, set: { if $0 == nil { model.answerCertificate(.cancel) } })) { prompt in
                CertificateSheet(prompt: prompt) { model.answerCertificate($0) }
            }
    }
}

/// A picture or video of the photo library, copied as it lies there (the original, not a JPEG of it).
private struct PickedPhoto: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { PickedPhoto(url: try FileTemp.stage($0.file, in: FileTemp.root)) }
        FileRepresentation(importedContentType: .image) { PickedPhoto(url: try FileTemp.stage($0.file, in: FileTemp.root)) }
    }
}

/// Photos and files picked, copied into the app and uploaded into `pages.folder`.
private struct FilesPickers: ViewModifier {
    let model: FilesModel
    @Bindable var pages: FilesPages
    @State private var photos: [PhotosPickerItem] = []

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $pages.picksFiles, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result else { return }
                model.bring(urls.map { url in { try FileTemp.stage(url, in: $0) } }, to: pages.folder)
            }
            .photosPicker(isPresented: $pages.picksPhotos, selection: $photos, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current)
            .onChange(of: photos) { _, picked in
                guard !picked.isEmpty else { return }
                photos = []
                model.bring(picked.map { item in { temp in
                    guard let photo = try await item.loadTransferable(type: PickedPhoto.self) else { throw CocoaError(.fileReadUnknown) }
                    return try FileTemp.adopt(photo.url, in: temp)
                } }, to: pages.folder)
            }
    }
}

extension FilesModel {
    typealias Source = @Sendable (_ temp: URL) async throws -> URL

    /// Copies what was picked or dropped into the app, one after another, then uploads it.
    func bring(_ sources: [Source], to folder: String) {
        guard !sources.isEmpty else { return }
        preparing += 1
        Task {
            // until every one of them is in the queue: closing asks
            defer { preparing -= 1 }
            var urls: [URL] = []
            var failure: Error?
            for source in sources {
                do { urls.append(try await Task.detached { [temp] in try await source(temp) }.value) } catch { failure = error }
            }
            guard !closed else {
                // staged after the folder of this browser went
                for url in urls { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                return
            }
            if let failure { problem = Problem(title: String(localized: "Not everything could be read on this device"), message: failure.localizedDescription) }
            if !urls.isEmpty { await upload(urls, to: folder) }
        }
    }
}
