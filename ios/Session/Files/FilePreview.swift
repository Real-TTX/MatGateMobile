import MatKit
import QuickLook
import SwiftUI
import UIKit

/// Files on their way out of the app.
struct OutgoingFiles: Identifiable {
    enum Way {
        /// The share sheet of iOS.
        case share
        /// A folder of the app Files.
        case files
    }

    let id = UUID()
    let files: [URL]
    let way: Way
}

/// Whether something lies over the page, whoever presented it: UIKit knows, but does not say when that changes, so it is looked at.
@MainActor
final class PageLookout {
    fileprivate weak var controller: UIViewController?

    /// Waits until the page is free (twice in a row: a message may just be coming); false when the task was cancelled.
    func isFree() async -> Bool {
        var looks = 0
        while looks < 2 {
            do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return false }
            looks = controller?.view.window != nil && controller?.presentedViewController == nil ? looks + 1 : 0
        }
        return true
    }

    struct Controller: UIViewControllerRepresentable {
        let lookout: PageLookout

        func makeUIViewController(context: Context) -> UIViewController {
            let controller = UIViewController()
            controller.view.backgroundColor = .clear
            controller.view.isUserInteractionEnabled = false
            lookout.controller = controller
            return controller
        }

        func updateUIViewController(_ controller: UIViewController, context: Context) {}
    }
}

/// Presents the share sheet of iOS, or the choice of a folder of Files, from the page behind it – while something else lies over the page (a name is typed, a file
/// looked at), as soon as that is gone. UIKit presents it, not `.sheet`: inside a sheet of SwiftUI iOS never says that it was closed (as MatDrive's `ShareSheet`).
struct FilesOut: UIViewControllerRepresentable {
    let outgoing: OutgoingFiles?
    let onEnd: () -> Void

    func makeUIViewController(context: Context) -> Presenter { Presenter() }

    func updateUIViewController(_ presenter: Presenter, context: Context) {
        guard let outgoing, presenter.isNew(outgoing) else { return }
        presenter.show(outgoing, onEnd: onEnd)
    }

    static func dismantleUIViewController(_ presenter: Presenter, coordinator: ()) { presenter.stop() }

    @MainActor
    final class Presenter: UIViewController, UIDocumentPickerDelegate {
        private var last: UUID?
        private var onEnd: (() -> Void)?
        private var waiting: [(OutgoingFiles, () -> Void)] = []
        private var watch: Task<Void, Never>?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
        }

        /// Everything is shown once, however often the page is drawn meanwhile.
        func isNew(_ outgoing: OutgoingFiles) -> Bool {
            defer { last = outgoing.id }
            return last != outgoing.id
        }

        /// Its turn comes when nothing lies over the page (UIKit does not say when that is, so it is looked at).
        func show(_ outgoing: OutgoingFiles, onEnd: @escaping () -> Void) {
            waiting.append((outgoing, onEnd))
            guard watch == nil else { return }
            watch = Task { [weak self] in
                while let self, !Task.isCancelled, let (next, onEnd) = self.waiting.first {
                    if self.view.window != nil, self.presentedViewController == nil {
                        self.waiting.removeFirst()
                        self.present(next, onEnd: onEnd)
                    }
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
                self?.watch = nil
            }
        }

        /// The page is gone.
        func stop() {
            watch?.cancel()
            waiting = []
        }

        private func present(_ outgoing: OutgoingFiles, onEnd: @escaping () -> Void) {
            switch outgoing.way {
            case .share:
                let sheet = UIActivityViewController(activityItems: outgoing.files, applicationActivities: nil)
                sheet.completionWithItemsHandler = { _, _, _, _ in onEnd() }
                // on the iPad it hangs below the buttons at the top right
                sheet.popoverPresentationController?.sourceView = view
                sheet.popoverPresentationController?.sourceRect = CGRect(x: max(0, view.bounds.maxX - 36), y: view.bounds.minY, width: 1, height: 1)
                present(sheet, animated: true)
            case .files:
                self.onEnd = onEnd
                let picker = UIDocumentPickerViewController(forExporting: outgoing.files, asCopy: true)
                picker.delegate = self
                present(picker, animated: true)
            }
        }

        nonisolated func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { MainActor.assumeIsolated { onEnd?() } }
        nonisolated func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { MainActor.assumeIsolated { onEnd?() } }
    }
}

/// A file as iOS shows it (QuickLook), with "Fertig" and the share button. A kind QuickLook does not know is shown as text when it is text (a server's
/// configuration files have the strangest endings), else it says so and offers to share or save it.
struct FilePreview: View {
    let preview: PreviewFile
    @Environment(\.dismiss) private var dismiss
    @State private var outgoing: OutgoingFiles?
    @State private var shown: URL?
    @State private var isKnown = false

    var body: some View {
        NavigationStack {
            Group {
                if let shown {
                    QuickLookPage(url: shown, title: preview.file.name)
                        .ignoresSafeArea(edges: .bottom)
                } else if isKnown {
                    nothing
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(Text(verbatim: preview.file.name))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(PageLook.ground, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("previewDone")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { outgoing = OutgoingFiles(files: [preview.url], way: .share) } label: { Label("Share", systemImage: "square.and.arrow.up") }
                        .accessibilityIdentifier("previewShare")
                }
            }
        }
        .background(FilesOut(outgoing: outgoing) { outgoing = nil })
        .task {
            let url = preview.url
            if QLPreviewController.canPreview(url as NSURL) {
                shown = url
            } else {
                shown = await Task.detached { Self.asText(url) }.value
            }
            isKnown = true
        }
        .tint(MatTheme.gateText)
    }

    private var nothing: some View {
        ContentUnavailableView {
            Label("No preview", systemImage: "doc")
        } description: {
            Text(verbatim: preview.file.facts)
        } actions: {
            Button("Save to Files") { outgoing = OutgoingFiles(files: [preview.url], way: .files) }
                .accessibilityIdentifier("previewSave")
        }
    }

    /// The file under a name QuickLook takes for text, when its beginning is text: no NUL and UTF-8 (as Matgate's page decides).
    nonisolated static func asText(_ url: URL) -> URL? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 4096)) ?? Data()
        guard looksLikeText(head) else { return nil }
        let folder = url.deletingLastPathComponent().appendingPathComponent("text-" + UUID().uuidString, isDirectory: true)
        let copy = folder.appendingPathComponent(url.lastPathComponent + ".txt")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: copy)
            return copy
        } catch {
            return nil
        }
    }

    nonisolated static func looksLikeText(_ head: Data) -> Bool {
        if head.contains(0) { return false }
        // the piece may end inside a character
        for cut in 0...min(3, head.count) where String(data: head.dropLast(cut), encoding: .utf8) != nil { return true }
        return false
    }
}

private struct QuickLookPage: UIViewControllerRepresentable {
    let url: URL
    let title: String

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}

    func makeCoordinator() -> Item { Item(url: url, title: title) }

    final class Item: NSObject, QLPreviewControllerDataSource, QLPreviewItem {
        let previewItemURL: URL?
        let previewItemTitle: String?

        init(url: URL, title: String) {
            previewItemURL = url
            previewItemTitle = title
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { self }
    }
}
