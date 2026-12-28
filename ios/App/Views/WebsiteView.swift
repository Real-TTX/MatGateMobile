import MatKit
import SwiftUI
import WebKit

/// A website of a Matgate in the app's web view (docs/MATGATE.md › 17): Matgate hands out an address with a ticket for one use
/// (`MatgateDataAPI.openWebsite`) – the website's own host name when Matgate has them, else a path of Matgate's that reaches only this website – and the
/// web view goes there. Its cookies live in a store of their own that is thrown away when the view closes, so nothing of the website stays on the device.
/// A website Matgate shows in a remote browser (its browser farm) is not for the app; it says so. Full screen over the library.
struct WebsiteView: View {
    @Environment(AppModel.self) private var app
    let target: BrowseTarget
    @State private var phase = Phase.opening
    @State private var page = WebsitePage()

    enum Phase: Equatable {
        case opening
        case open(URL)
        case unavailable(String)
        case failed(String)
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(Text(verbatim: page.title.isEmpty ? target.name : page.title))
                .navigationBarTitleDisplayMode(.inline)
                .solidBar()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            app.browsing = nil
                        } label: {
                            Label("Close", systemImage: "xmark")
                        }
                        .accessibilityIdentifier("closeBrowser")
                    }
                    if case .open = phase {
                        ToolbarItemGroup(placement: .bottomBar) {
                            Button {
                                page.goBack()
                            } label: {
                                Label("Back", systemImage: "chevron.backward")
                            }
                            .disabled(!page.canGoBack)
                            Button {
                                page.goForward()
                            } label: {
                                Label("Forward", systemImage: "chevron.forward")
                            }
                            .disabled(!page.canGoForward)
                            Spacer()
                            if page.loading {
                                ProgressView()
                            }
                            Spacer()
                            Button {
                                Task { await open() }
                            } label: {
                                Label("Open again", systemImage: "arrow.clockwise")
                            }
                            .accessibilityIdentifier("reloadWebsite")
                        }
                    }
                }
        }
        .task { await open() }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .opening:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .open(let url):
            WebsiteWebView(url: url, page: page)
                .ignoresSafeArea(.container, edges: .bottom)
                .accessibilityIdentifier("website")
                .accessibilityValue(Text(verbatim: page.trace.suffix(8).joined(separator: " | ")))
                .overlay {
                    if let failure = page.failure {
                        ContentUnavailableView {
                            Label("The website cannot be opened", systemImage: "exclamationmark.triangle")
                        } description: {
                            Text(verbatim: failure)
                        } actions: {
                            Button("Try again") { Task { await open() } }
                        }
                        .background(Color(.systemBackground))
                        .accessibilityIdentifier("websiteFailure")
                    }
                }
        case .unavailable(let text):
            ContentUnavailableView {
                Label("Not in the app", systemImage: "globe")
            } description: {
                Text(verbatim: text)
            }
        case .failed(let text):
            ContentUnavailableView {
                Label("The website cannot be opened", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: text)
            } actions: {
                Button("Try again") { Task { await open() } }
            }
        }
    }

    /// A new ticket each time: one is good for one use only.
    private func open() async {
        phase = .opening
        guard let source = await app.dataSource(for: target) else {
            app.dataSignedOut(target)
            return
        }
        do {
            switch try await source.openWebsite() {
            case .open(let url, _):
                page = WebsitePage()
                phase = .open(url)
            case .remoteBrowser:
                phase = .unavailable(String(localized: "MatGate shows this website in a remote browser. Open it in MatGate in the browser."))
            case .noAddress:
                phase = .unavailable(String(localized: "This connection has no web address."))
            }
        } catch MatgateDataError.matgate(.signedOut) {
            app.dataSignedOut(target)
        } catch is CancellationError {
            return
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }
}

/// What the toolbar shows of the web view: its title, back and forward, whether it loads – and the buttons' way back to it.
@MainActor
@Observable
final class WebsitePage {
    var title = ""
    var canGoBack = false
    var canGoForward = false
    var loading = false
    /// Why the last page did not load (shown over the web view; cleared by the next page).
    var failure: String?
    /// DEBUG: what the web view did (the UI tests read it as the accessibility value of `website`).
    private(set) var trace: [String] = []

    func note(_ line: String) {
        trace.append(line)
        if trace.count > 20 { trace.removeFirst(trace.count - 20) }
    }
    @ObservationIgnored weak var webView: WKWebView?

    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }
}

private struct WebsiteWebView: UIViewRepresentable {
    let url: URL
    let page: WebsitePage

    func makeCoordinator() -> Coordinator { Coordinator(page: page) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // a store of its own, never on disk: the website's cookie (and Matgate's for this website) goes with the view
        configuration.websiteDataStore = .nonPersistent()
        configuration.allowsInlineMediaPlayback = true
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = true
        context.coordinator.observe(view)
        page.webView = view
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.stopLoading()
        coordinator.observations.removeAll()
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let page: WebsitePage
        var observations: [NSKeyValueObservation] = []

        init(page: WebsitePage) {
            self.page = page
        }

        func observe(_ view: WKWebView) {
            observations = [
                view.observe(\.title, options: [.initial, .new]) { [weak self] view, _ in
                    let title = view.title ?? ""
                    Task { @MainActor in self?.page.title = title }
                },
                view.observe(\.canGoBack, options: [.initial, .new]) { [weak self] view, _ in
                    let value = view.canGoBack
                    Task { @MainActor in self?.page.canGoBack = value }
                },
                view.observe(\.canGoForward, options: [.initial, .new]) { [weak self] view, _ in
                    let value = view.canGoForward
                    Task { @MainActor in self?.page.canGoForward = value }
                },
                view.observe(\.isLoading, options: [.initial, .new]) { [weak self] view, _ in
                    let value = view.isLoading
                    Task { @MainActor in self?.page.loading = value }
                },
            ]
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            let url = webView.url?.absoluteString ?? "-"
            Task { @MainActor in
                self.page.failure = nil
                self.page.note("start " + url)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let url = webView.url?.absoluteString ?? "-"
            Task { @MainActor in self.page.note("finish " + url) }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            Task { @MainActor in self.page.note("terminated") }
            webView.reload()
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        /// A stopped load (a new one began, a link to another app) is no failure.
        private func report(_ error: Error) {
            let error = error as NSError
            if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
            if error.domain == "WebKitErrorDomain" && error.code == 102 { return }
            let text = error.localizedDescription
            let code = "\(error.domain) \(error.code)"
            Task { @MainActor in
                self.page.failure = text
                self.page.note("failed " + code)
            }
        }

        /// A link to anything but the web (mail, phone, a store) goes to the system; the web stays here.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            let requested = action.request.url?.absoluteString ?? "-"
            await MainActor.run { page.note("policy " + requested) }
            guard let url = action.request.url, let scheme = url.scheme?.lowercased() else { return .allow }
            if ["http", "https", "about", "data", "blob"].contains(scheme) {
                return .allow
            }
            await UIApplication.shared.open(url)
            return .cancel
        }
    }
}

extension View {
    /// The database browser or the web view of `AppModel.browsing`, full screen over the library (phone and iPad).
    func browsing() -> some View {
        modifier(BrowsingCover())
    }
}

private struct BrowsingCover: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.fullScreenCover(item: Binding(get: { model.browsing }, set: { model.browsing = $0 })) { target in
            Group {
                if target.protocolKind.isDatabase {
                    DatabaseBrowserView(target: target)
                } else {
                    WebsiteView(target: target)
                }
            }
            .environment(model)
        }
    }
}
