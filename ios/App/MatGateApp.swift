import MatKit
import SwiftUI

@main
struct MatGateApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var model = AppModel.shared
    @State private var editor = LibraryEditor()

    init() {
        FileTemp.emptyAtStart()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(editor)
                .tint(MatTheme.gateText)
                .modifier(AppearanceModifier())
                .task { await model.load() }
        }
        .onChange(of: phase) { _, phase in
            switch phase {
            case .active: model.becameActive()
            case .background: model.wentToBackground()
            default: break
            }
        }

        // a session in a window of its own (iPad: Stage Manager, Split View) – the session stays the manager's, so moving it between a tab and a
        // window keeps it running
        WindowGroup(id: "session", for: String.self) { $id in
            SessionWindow(id: id)
                .environment(model)
                .tint(MatTheme.gateText)
                .modifier(AppearanceModifier())
        }
    }
}

/// The welcome on the first start, then the library: tabs on a phone (and in a narrow window), the sidebar on a wide screen.
struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            #if DEBUG
            if DebugHooks.flag("WIDGET_GALLERY") {
                WidgetGallery()
            } else if ProcessInfo.processInfo.environment["MATGATE_NARROW"] == "1" {
                // the screenshots of a narrow window on the iPad (Slide Over, a third of the screen): XCUITest cannot make one
                content.environment(\.horizontalSizeClass, .compact)
            } else if ProcessInfo.processInfo.environment["MATGATE_NARROW"] == "upright" {
                // the window that becomes narrow and wide again while something is open: by turning the iPad
                GeometryReader { window in
                    content.environment(\.horizontalSizeClass, window.size.width < window.size.height ? .compact : .regular)
                }
            } else {
                content
            }
            #else
            content
            #endif
        }
        .libraryEditing()
        .alert(Text("MatGate"), isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: model.notice ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.started {
            LibraryRoot()
                .openingFromWidgets()
                .browsingFiles()
        } else {
            WelcomeView()
        }
    }
}

private struct OpeningFromWidgets: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(FilesWindow.self) private var files

    func body(content: Content) -> some View {
        content.onOpenURL { url in Task { await model.follow(url, in: files) } }
    }
}

private extension View {
    /// Inside `browsingFiles`: a connection to files opens in this window.
    func openingFromWidgets() -> some View { modifier(OpeningFromWidgets()) }
}

/// The tabs or the sidebar, by the width of the window.
struct LibraryRoot: View {
    @WideLayout private var wide

    var body: some View {
        if wide {
            LibrarySplitView()
        } else {
            PhoneRootView()
        }
    }
}

/// A session in a window of its own.
struct SessionWindow: View {
    @Environment(AppModel.self) private var model
    let id: String?

    var body: some View {
        if let id, let session = model.sessions.session(id) {
            SessionView(session: session, manager: model.sessions, inWindow: true)
                .statusBarHidden(true)
                .persistentSystemOverlays(.hidden)
        } else {
            ContentUnavailableView("The session has ended", systemImage: "rectangle.slash")
        }
    }
}
