import MatRemoteCore
import SwiftUI
import WebKit

/// What a page asks with JavaScript's alert, confirm and prompt.
struct WebsiteDialog: Identifiable {
    enum Kind { case message, question, input }

    let id = UUID()
    let kind: Kind
    /// Who asks: the host of the frame.
    let host: String
    let text: String
    var preset = ""
    /// nil: "Abbrechen".
    let answer: @MainActor (String?) -> Void
}

/// What the pages around the web view show of it, and the buttons' way back to it.
@MainActor
@Observable
final class WebsitePage {
    /// A website of this device; nil: one of a Matgate.
    let own: OwnWebsite?
    var title = ""
    var url: URL?
    var canGoBack = false
    var canGoForward = false
    var loading = false
    var progress = 0.0
    /// Why the last page did not load (shown over the web view; cleared by the next page).
    var failure: String?
    private(set) var dialog: WebsiteDialog? {
        // (before the alert is built: it does not take a text that comes later)
        willSet { if let newValue { typed = newValue.preset } }
    }
    /// What is typed as the answer.
    var typed = ""
    /// The names of the files on their way.
    private(set) var downloads: [ObjectIdentifier: String] = [:]
    /// A file that has come: the share sheet.
    var outgoing: OutgoingFiles?
    var downloadFailure: String?
    #if DEBUG
    /// What the web view did (the UI tests read it as the accessibility value of `website`).
    private(set) var trace: [String] = []
    #endif

    @ObservationIgnored weak var webView: WKWebView?
    /// What the page is asked for once more after a certificate was trusted.
    @ObservationIgnored fileprivate var lastRequest: URLRequest?
    /// Whose certificate was refused just now: the web view only says "cancelled".
    @ObservationIgnored fileprivate var refusedHost: String?
    @ObservationIgnored private var waitingDialogs: [WebsiteDialog] = []
    @ObservationIgnored private var running: [ObjectIdentifier: WKDownload] = [:]
    @ObservationIgnored private var files: [ObjectIdentifier: URL] = [:]
    @ObservationIgnored private var temp: URL?
    @ObservationIgnored private var isClosed = false

    init(own: OwnWebsite? = nil) {
        self.own = own
        own?.retry = { [weak self] in self?.loadAgain() }
    }

    func note(_ line: String) {
        #if DEBUG
        trace.append(line)
        if trace.count > 20 { trace.removeFirst(trace.count - 20) }
        #endif
    }

    var traceText: String {
        #if DEBUG
        return trace.suffix(8).joined(separator: " | ")
        #else
        return ""
        #endif
    }

    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }
    func reload() { webView?.reload() }

    /// The request that failed, else the page as it is.
    private func loadAgain() {
        guard let webView else { return }
        if failure != nil || webView.url == nil, let lastRequest { webView.load(lastRequest) } else { webView.reload() }
    }

    /// The view goes: whoever waits gets an answer (WebKit demands one), what is on its way ends.
    func close() {
        isClosed = true
        for dialog in [dialog].compactMap({ $0 }) + waitingDialogs { dialog.answer(nil) }
        dialog = nil
        waitingDialogs = []
        for download in running.values { download.cancel(nil) }
        running = [:]
        if let temp { try? FileManager.default.removeItem(at: temp) }
    }

    // MARK: - dialogs

    func show(_ new: WebsiteDialog) {
        if isClosed { return new.answer(nil) }
        if dialog == nil { dialog = new } else { waitingDialogs.append(new) }
    }

    func answer(_ text: String?) {
        guard let answered = dialog else { return }
        dialog = nil
        answered.answer(text)
        guard !waitingDialogs.isEmpty else { return }
        Task {
            // (the one before has to be gone)
            try? await Task.sleep(nanoseconds: 500_000_000)
            if dialog == nil, !waitingDialogs.isEmpty { dialog = waitingDialogs.removeFirst() }
        }
    }

    // MARK: - downloads

    func target(of download: WKDownload, name: String) -> URL? {
        if isClosed { return nil }
        let session = temp ?? FileTemp.session()
        temp = session
        let name = (name as NSString).lastPathComponent
        let url = FileTemp.folder(in: session).appendingPathComponent(name.isEmpty ? "download" : name)
        let id = ObjectIdentifier(download)
        running[id] = download
        files[id] = url
        downloads[id] = url.lastPathComponent
        return url
    }

    func ended(_ download: WKDownload, error: Error?) {
        let id = ObjectIdentifier(download)
        running[id] = nil
        downloads[id] = nil
        let file = files.removeValue(forKey: id)
        if isClosed { return }
        if let error {
            if (error as NSError).code != NSURLErrorCancelled { downloadFailure = error.localizedDescription }
        } else if let file {
            outgoing = OutgoingFiles(files: [file], way: .share)
        }
    }

    func cancelDownloads() {
        for (id, download) in running {
            download.cancel(nil)
            running[id] = nil
            downloads[id] = nil
        }
    }
}

/// The web view of a website: a Matgate's with a store thrown away when it closes, one of this device with the store of its connection.
struct WebsiteWebView: UIViewRepresentable {
    let url: URL
    let page: WebsitePage

    func makeCoordinator() -> Coordinator { Coordinator(page: page) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // a Matgate's: never on disk, the website's cookie (and Matgate's for this website) goes with the view
        configuration.websiteDataStore = page.own?.store ?? .nonPersistent()
        configuration.allowsInlineMediaPlayback = true
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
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
        coordinator.page.close()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
        let page: WebsitePage
        var observations: [NSKeyValueObservation] = []

        init(page: WebsitePage) {
            self.page = page
        }

        func observe(_ view: WKWebView) {
            func watch<Value: Sendable>(_ path: KeyPath<WKWebView, Value>, _ change: @escaping @MainActor (WebsitePage, Value) -> Void) -> NSKeyValueObservation {
                view.observe(path, options: [.initial, .new]) { [weak self] view, _ in
                    // (WebKit tells them on the main thread)
                    MainActor.assumeIsolated {
                        let value = view[keyPath: path]
                        // not while SwiftUI makes the view
                        Task { @MainActor in if let page = self?.page { change(page, value) } }
                    }
                }
            }
            observations = [
                watch(\.title) { $0.title = $1 ?? "" },
                watch(\.url) { $0.url = $1 },
                watch(\.canGoBack) { $0.canGoBack = $1 },
                watch(\.canGoForward) { $0.canGoForward = $1 },
                watch(\.isLoading) { $0.loading = $1 },
                watch(\.estimatedProgress) { $0.progress = $1 },
            ]
        }

        // MARK: loading

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            page.failure = nil
            page.refusedHost = nil
            page.note("start " + (webView.url?.absoluteString ?? "-"))
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            page.note("finish " + (webView.url?.absoluteString ?? "-"))
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            page.note("terminated")
            webView.reload()
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        /// A stopped load (a new one began, a link to another app, a download) is no failure – unless it was stopped for its certificate.
        private func report(_ error: Error) {
            let error = error as NSError
            let host = (error.userInfo[NSURLErrorFailingURLErrorKey] as? URL).flatMap(WebsiteOrigin.init)?.host
            let badCertificate = [NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
                                  NSURLErrorServerCertificateNotYetValid]
            if error.domain == NSURLErrorDomain, badCertificate.contains(error.code) || (error.code == NSURLErrorCancelled && host != nil && host == page.refusedHost) {
                page.failure = String(localized: "The certificate of “\(host ?? "")” is not trusted.")
                page.note("failed certificate")
                return
            }
            if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
            if error.domain == "WebKitErrorDomain" && error.code == 102 { return }
            page.failure = error.localizedDescription
            page.note("failed \(error.domain) \(error.code)")
        }

        /// A link to anything but the web (mail, phone, a store) goes to the system; the web stays here.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            page.note("policy " + (action.request.url?.absoluteString ?? "-"))
            guard let url = action.request.url, let scheme = url.scheme?.lowercased() else { return .allow }
            if ["http", "https", "about", "data", "blob"].contains(scheme) {
                if action.shouldPerformDownload { return .download }
                if action.targetFrame?.isMainFrame == true { page.lastRequest = action.request }
                return .allow
            }
            await UIApplication.shared.open(url)
            return .cancel
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            let disposition = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
            return !response.canShowMIMEType || disposition.hasPrefix("attachment") ? .download : .allow
        }

        // MARK: sign-in and certificate

        func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            await answer(challenge)
        }

        /// Only for a website of this device: the ones of a Matgate sign in there.
        private func answer(_ challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            let space = challenge.protectionSpace
            guard let own = page.own, !space.isProxy() else { return (.performDefaultHandling, nil) }
            switch space.authenticationMethod {
            case NSURLAuthenticationMethodServerTrust:
                guard let trust = space.serverTrust else { return (.performDefaultHandling, nil) }
                // (it may ask the network: not on the main thread)
                let isTrusted = await Task.detached { SecTrustEvaluateWithError(trust, nil) }.value
                if isTrusted { return (.performDefaultHandling, nil) }
                if let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
                   own.takes(Certificate.info(der: [UInt8](SecCertificateCopyData(leaf) as Data), host: space.host, port: space.port, systemTrusted: false)) {
                    return (.useCredential, URLCredential(trust: trust))
                }
                page.refusedHost = WebsiteOrigin(scheme: "https", host: space.host, port: space.port).host
                return (.cancelAuthenticationChallenge, nil)

            case NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodNTLM:
                let origin = WebsiteOrigin(scheme: space.protocol ?? "", host: space.host, port: space.port)
                let tried = challenge.proposedCredential.flatMap { given in
                    given.user.flatMap { user in given.password.map { Credentials(userName: user, password: $0) } }
                }
                guard let login = await own.login(for: origin, realm: space.realm ?? "", failures: challenge.previousFailureCount, tried: tried,
                                                  page: page.webView?.url.flatMap(WebsiteOrigin.init))
                else { return (.rejectProtectionSpace, nil) }
                // (kept by `OwnWebsite` only: WebKit would go on with it after the view closed)
                return (.useCredential, URLCredential(user: login.userName, password: login.password, persistence: .none))

            case NSURLAuthenticationMethodNegotiate:
                return (.rejectProtectionSpace, nil)

            default:
                return (.performDefaultHandling, nil)
            }
        }

        // MARK: what a page asks of its window

        /// A new window (target=_blank, window.open) is the same view.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url, !url.absoluteString.isEmpty, url.scheme != "about" { webView.load(action.request) }
            return nil
        }

        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
            _ = await ask(.message, message, frame)
        }

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
            await ask(.question, message, frame) != nil
        }

        func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
            await ask(.input, prompt, frame, preset: defaultText ?? "")
        }

        private func ask(_ kind: WebsiteDialog.Kind, _ text: String, _ frame: WKFrameInfo, preset: String = "") async -> String? {
            await withCheckedContinuation { continuation in
                page.show(WebsiteDialog(kind: kind, host: frame.securityOrigin.host, text: text, preset: preset) { continuation.resume(returning: $0) })
            }
        }

        /// The camera is there for a photo to upload, not for a page that films.
        func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
            .deny
        }

        // MARK: downloads

        func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }

        func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
            page.target(of: download, name: suggestedFilename)
        }

        func download(_ download: WKDownload, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            await answer(challenge)
        }

        func downloadDidFinish(_ download: WKDownload) { page.ended(download, error: nil) }

        func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) { page.ended(download, error: error) }
    }
}
