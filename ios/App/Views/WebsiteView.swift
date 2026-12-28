import MatKit
import SwiftUI
import WebKit

/// A website in the app's web view, full screen over the library (docs/MATGATE.md › 17). One of a Matgate: Matgate hands out an address with a ticket for one
/// use (`MatgateDataAPI.openWebsite`) – the website's own host name when Matgate has them, else a path of Matgate's that reaches only this website –, and its
/// cookies are thrown away when the view closes; a website Matgate shows in a remote browser (its browser farm) is not for the app, it says so. One of this
/// device: its own address, with the store of its connection (`OwnWebsite`).
struct WebsiteView: View {
    @Environment(AppModel.self) private var app
    @WideLayout private var wide
    let target: BrowseTarget
    @State private var phase = Phase.opening
    @State private var page = WebsitePage()
    @State private var own: OwnWebsite?
    @State private var asksToClear = false

    enum Phase: Equatable {
        case opening
        case open(URL)
        case unavailable(String)
        case failed(String)
    }

    private var isOpen: Bool {
        if case .open = phase { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(Text(verbatim: title))
                .navigationBarTitleDisplayMode(.inline)
                .solidBar()
                .toolbar { bar }
                .alert(Text("Delete the data of this website?"), isPresented: $asksToClear) {
                    Button("Delete website data", role: .destructive) { Task { await clear() } }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("You are signed out there on this device.")
                }
        }
        .sheet(item: Binding(get: { own?.prompt }, set: { if $0 == nil { decline() } })) { prompt in
            switch prompt {
            case .certificate(let prompt): CertificateSheet(prompt: prompt) { own?.answerCertificate($0) }
            case .credentials(let prompt, let origin): CredentialSheet(prompt: prompt, name: origin.shown) { own?.answerCredentials($0) }
            }
        }
        .alert(Text(verbatim: page.dialog?.host ?? ""), isPresented: Binding(get: { page.dialog != nil }, set: { _ in }), presenting: page.dialog) { dialog in
            if dialog.kind == .input {
                TextField(text: Bindable(page).typed) { Text(verbatim: "") }
                    .accessibilityIdentifier("websitePrompt")
            }
            if dialog.kind != .message {
                Button("Cancel", role: .cancel) { page.answer(nil) }
            }
            Button("OK") { page.answer(dialog.kind == .input ? page.typed : "") }
        } message: { dialog in
            Text(verbatim: dialog.text)
        }
        .alert(Text("Not downloaded"), isPresented: Binding(get: { page.downloadFailure != nil }, set: { if !$0 { page.downloadFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: page.downloadFailure ?? "")
        }
        .background(FilesOut(outgoing: page.outgoing) { page.outgoing = nil })
        // a page of the system over this one (the camera, a film) makes the view go and come back: opened once, and closed only when it is left
        .task { if phase == .opening { await open() } }
        .onDisappear { if app.browsing?.id != target.id { own?.close() } }
        .tint(MatTheme.gateText)
    }

    private var title: String { page.title.isEmpty ? target.name : page.title }

    // MARK: - the bar

    /// A wide screen has room for everything in the line of the title; a phone has the arrows at the bottom, where the thumb is.
    @ToolbarContentBuilder
    private var bar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {
                app.browsing = nil
            } label: {
                Label("Close", systemImage: "xmark")
            }
            .accessibilityIdentifier("closeBrowser")
        }
        if own != nil {
            ToolbarItem(placement: .principal) { heading }
        }
        if isOpen {
            if wide {
                // "Schließen" stands for itself
                if #available(iOS 26, *) { ToolbarSpacer(.fixed, placement: .topBarLeading) }
                ToolbarItemGroup(placement: .topBarLeading) {
                    back
                    forward
                }
                ToolbarItem(placement: .topBarTrailing) { reload }
            } else {
                ToolbarItemGroup(placement: .bottomBar) {
                    back
                    forward
                    Spacer()
                    reload
                }
            }
            if own != nil {
                ToolbarItem(placement: .topBarTrailing) { menu }
            }
        }
    }

    /// The title and below it who one is talking to: the page chooses its title, not its host.
    private var heading: some View {
        VStack(spacing: 0) {
            Text(verbatim: title)
                .font(.subheadline.weight(.semibold))
            if let origin = (page.url ?? own?.address).flatMap(WebsiteOrigin.init) {
                HStack(spacing: 3) {
                    if !origin.isEncrypted {
                        Image(systemName: "lock.slash.fill")
                            .foregroundStyle(.orange)
                            .accessibilityLabel(Text("Unencrypted"))
                    }
                    Text(verbatim: origin.shown)
                        .foregroundStyle(.secondary)
                }
                .font(.caption2)
            }
        }
        .lineLimit(1)
        .truncationMode(.middle)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("websiteAddress")
    }

    private var back: some View {
        Button {
            page.goBack()
        } label: {
            Label("Back", systemImage: "chevron.backward")
        }
        .disabled(!page.canGoBack)
        .accessibilityIdentifier("websiteBack")
    }

    private var forward: some View {
        Button {
            page.goForward()
        } label: {
            Label("Forward", systemImage: "chevron.forward")
        }
        .disabled(!page.canGoForward)
        .accessibilityIdentifier("websiteForward")
    }

    @ViewBuilder
    private var reload: some View {
        Button {
            // a Matgate's needs a new ticket, a page that did not come is opened from the start
            if let own, page.failure == nil, page.url != nil {
                own.askAgain()
                page.reload()
            } else {
                Task { await open() }
            }
        } label: {
            if own != nil { Label("Reload", systemImage: "arrow.clockwise") } else { Label("Open again", systemImage: "arrow.clockwise") }
        }
        .keyboardShortcut("r")
        .accessibilityIdentifier("reloadWebsite")
    }

    private var menu: some View {
        Menu {
            if let url = page.url ?? own?.address {
                ShareLink(item: url) { Label("Share address", systemImage: "square.and.arrow.up") }
                Button("Open in Safari", systemImage: "safari") { UIApplication.shared.open(url) }
            }
            Divider()
            Button("Delete website data", systemImage: "trash", role: .destructive) { asksToClear = true }
        } label: {
            Label("More", systemImage: "ellipsis")
        }
        .accessibilityIdentifier("websiteMenu")
    }

    // MARK: - the page

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .opening:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .open(let url):
            WebsiteWebView(url: url, page: page)
                .id(ObjectIdentifier(page))
                .ignoresSafeArea(.container, edges: .bottom)
                .accessibilityIdentifier("website")
                .accessibilityValue(Text(verbatim: page.traceText))
                .overlay {
                    if let failure = page.failure {
                        failed(failure)
                            .background(Color(.systemBackground))
                            // while a question is asked it is not decided yet
                            .opacity(own?.prompt == nil ? 1 : 0)
                    }
                }
                .overlay(alignment: .top) {
                    if page.loading {
                        ProgressView(value: min(max(page.progress, 0), 1))
                            .progressViewStyle(.linear)
                            .accessibilityHidden(true)
                    }
                }
                .overlay(alignment: .bottom) { downloads }
        case .unavailable(let text):
            ContentUnavailableView {
                Label("Not in the app", systemImage: "globe")
            } description: {
                Text(verbatim: text)
            }
        case .failed(let text):
            failed(text)
        }
    }

    private func failed(_ text: String) -> some View {
        ContentUnavailableView {
            Label("The website cannot be opened", systemImage: "exclamationmark.triangle")
        } description: {
            Text(verbatim: text)
        } actions: {
            Button("Try again") { Task { await open() } }
                .accessibilityIdentifier("websiteRetry")
        }
    }

    @ViewBuilder
    private var downloads: some View {
        if let name = page.downloads.values.sorted().first {
            HStack(spacing: 10) {
                ProgressView()
                Text(verbatim: name)
                    .font(.footnote)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button {
                    page.cancelDownloads()
                } label: {
                    Label("Cancel", systemImage: "xmark")
                        .labelStyle(.iconOnly)
                        .padding(6)
                        .contentShape(Rectangle())
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: Capsule())
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("websiteDownload")
        }
    }

    // MARK: -

    private func decline() {
        own?.answerCertificate(.cancel)
        own?.answerCredentials(nil)
    }

    private func clear() async {
        // the page goes first: it would write what it still knows
        phase = .opening
        await own?.clear()
        await open()
    }

    private func open() async {
        phase = .opening
        if let id = target.connectionID {
            await openOwn(id)
        } else {
            await openThroughMatgate()
        }
    }

    private func openOwn(_ id: UUID) async {
        if let own {
            own.askAgain()
        } else {
            own = app.ownWebsite(id)
        }
        guard let own else {
            phase = .failed(String(localized: "This connection has no web address."))
            return
        }
        await own.prepare()
        guard !Task.isCancelled else { return }
        page = WebsitePage(own: own)
        phase = .open(own.address)
    }

    /// A new ticket each time: one is good for one use only.
    private func openThroughMatgate() async {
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
            guard !Task.isCancelled else { return }
            phase = .failed(error.localizedDescription)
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
