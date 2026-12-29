import Observation
import SwiftUI

/// The files open in ONE window of the app, over its library (docs/MATGATE.md › 19): the browser's model lives here, not in the browser – the window may get another
/// width and the iPad turn round while files are on their way, and another window has its own.
@MainActor
@Observable
final class FilesWindow {
    private(set) var model: FilesModel?
    @ObservationIgnored private let left = Left()

    var target: FilesTarget? { model?.target }

    func open(_ target: FilesTarget, app: AppModel) {
        if let model, model.target == target { return }
        close()
        show(FilesModel(target: target, context: .live(target, app: app) { [weak self] in
            // not another one opened since
            if self?.target == target { self?.close() }
        }))
    }

    func show(_ model: FilesModel) {
        self.model = model
        left.model = model
    }

    /// Ends the connection and everything on its way.
    func close() {
        model?.close()
        model = nil
        left.model = nil
    }

    /// The window was closed with its files open.
    private final class Left: @unchecked Sendable {
        var model: FilesModel?

        deinit {
            guard let model else { return }
            Task { @MainActor in model.close() }
        }
    }
}

extension FilesModel: Identifiable {}

extension View {
    /// The files opened in this window, full screen over its library. Once per window, above what changes with its width.
    func browsingFiles() -> some View {
        modifier(FilesCover())
    }
}

private struct FilesCover: ViewModifier {
    @Environment(AppModel.self) private var app
    @State private var files = FilesWindow()

    func body(content: Content) -> some View {
        content
            .environment(files)
            .fullScreenCover(item: Binding(get: { files.model }, set: { if $0 == nil { files.close() } })) { model in
                FileBrowserView(model: model) { files.close() }
                    .environment(app)
                    .environment(files)
            }
            #if DEBUG
            .task { DemoFiles.openAtStart(app, files) }
            #endif
    }
}
