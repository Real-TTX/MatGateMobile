import SwiftUI

/// The files of a connection, full screen over the library (docs/MATGATE.md › 19).
struct FileBrowserView: View {
    @Environment(AppModel.self) private var app
    let target: FilesTarget

    var body: some View {
        NavigationStack {
            ProgressView()
                .navigationTitle(Text(verbatim: target.name))
        }
    }
}
