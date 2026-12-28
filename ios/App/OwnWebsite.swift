import Foundation
import MatRemoteCore
import Observation
import WebKit

/// A website of this device while it is open (docs/MATGATE.md › 17): its store, who gets its login, and which certificate is taken – with the sheets and the known
/// hosts of the sessions. The password is only here and in the keychain, never in the page.
@MainActor
@Observable
final class OwnWebsite {
    struct Context {
        var knownHosts: KnownHosts
        /// The user name and password known at the start; "" = none.
        var userName = ""
        var password = ""
        /// "Passwort speichern": a connection that is in the library.
        var remember: (@MainActor (_ userName: String, _ password: String) -> Void)?
    }

    /// One at a time.
    enum Prompt: Identifiable {
        case certificate(SessionModel.CertificatePrompt)
        case credentials(SessionModel.CredentialPrompt, WebsiteOrigin)

        var id: UUID {
            switch self {
            case .certificate(let prompt): return prompt.id
            case .credentials(let prompt, _): return prompt.id
            }
        }
    }

    let address: URL
    let rules: WebsiteRules
    let store: WKWebsiteDataStore
    private(set) var prompt: Prompt?
    /// A certificate was trusted: the page is asked for once more.
    @ObservationIgnored var retry: @MainActor () -> Void = {}

    @ObservationIgnored private let context: Context
    @ObservationIgnored private var logins: [WebsiteOrigin: Credentials] = [:]
    /// The login in the keychain, also one saved while this is open.
    @ObservationIgnored private var saved: Credentials?
    /// The login each part said no to: not sent there again, it could lock the account.
    @ObservationIgnored private var refused: [Area: Credentials] = [:]
    @ObservationIgnored private var trustedOnce: Set<String> = []
    /// Said no to: not asked again until the person opens the page anew.
    @ObservationIgnored private var declinedCertificates: Set<String> = []
    @ObservationIgnored private var declinedLogins: Set<WebsiteOrigin> = []

    /// A server may have parts with a sign-in of their own ("realm").
    private struct Area: Hashable {
        let origin: WebsiteOrigin
        let realm: String
    }

    @ObservationIgnored private var certificateWaiter: CheckedContinuation<SessionModel.CertificateAnswer, Never>?
    @ObservationIgnored private var loginWaiters: [CheckedContinuation<Credentials?, Never>] = []

    /// nil: the address is no website.
    init?(_ connection: RemoteConnection, store: WKWebsiteDataStore, context: Context) {
        guard let url = LibraryRules.websiteURL(LibraryRules.webAddress(connection.url.isEmpty ? connection.host : connection.url)),
              let origin = WebsiteOrigin(url) else { return nil }
        address = url
        rules = WebsiteRules(site: origin, ignoreCertificate: connection.ignoreCertificate)
        self.store = store
        self.context = context
        if !context.password.isEmpty { saved = Credentials(userName: context.userName, password: context.password) }
        logins[origin] = saved
    }

    /// Before the page: Proxmox gets its ticket. Again at every opening – a ticket is good for two hours.
    func prepare() async {
        guard let login = logins[rules.site], let proxmox = ProxmoxSignIn(address, userName: login.userName, password: login.password) else { return }
        let cookie = await proxmox.cookie { [weak self] certificate in await self?.decide(certificate) ?? false }
        if let cookie { await store.httpCookieStore.setCookie(cookie) }
    }

    /// The person opens or reloads the page: what was said no to is asked again.
    func askAgain() {
        declinedCertificates = []
        declinedLogins = []
    }

    /// "Website-Daten löschen": what was typed goes too, the saved login stays.
    func clear() async {
        logins = [:]
        logins[rules.site] = saved
        askAgain()
        await WebsiteData.clear(store)
    }

    /// The view closes: nobody waits for an answer.
    func close() {
        answerCertificate(.cancel)
        answerCredentials(nil)
    }

    // MARK: - the certificate

    private static func key(_ certificate: CertificateInfo) -> String {
        KnownHosts.key(host: certificate.host, port: certificate.port) + "/" + KnownHosts.normalized(certificate.sha256)
    }

    private func verdict(_ certificate: CertificateInfo) -> WebsiteRules.Trust {
        rules.trust(certificate, known: context.knownHosts.verdict(host: certificate.host, port: certificate.port, sha256: certificate.sha256),
                    trustedOnce: trustedOnce.contains(Self.key(certificate)))
    }

    /// The web view met a certificate the system does not trust. Unknown: no now, the person is asked, and the page asked for once more – the server and the
    /// web view would not wait for the answer.
    func takes(_ certificate: CertificateInfo) -> Bool {
        switch verdict(certificate) {
        case .accept: return true
        case .refuse: return false
        case .ask(let kind):
            if prompt == nil, !declinedCertificates.contains(Self.key(certificate)) {
                Task { if await ask(certificate, kind) { retry() } }
            }
            return false
        }
    }

    /// The same for the app's own connection, which waits.
    private func decide(_ certificate: CertificateInfo) async -> Bool {
        if certificate.systemTrusted { return true }
        switch verdict(certificate) {
        case .accept: return true
        case .refuse: return false
        case .ask(let kind): return prompt == nil ? await ask(certificate, kind) : false
        }
    }

    private func ask(_ certificate: CertificateInfo, _ kind: SessionModel.CertificatePrompt.Kind) async -> Bool {
        let answer = await withCheckedContinuation { continuation in
            certificateWaiter?.resume(returning: .cancel)
            certificateWaiter = continuation
            prompt = .certificate(SessionModel.CertificatePrompt(certificate: certificate, kind: kind))
        }
        switch answer {
        case .trust:
            context.knownHosts.trust(host: certificate.host, port: certificate.port, sha256: certificate.sha256, subject: certificate.subject)
            return true
        case .once:
            trustedOnce.insert(Self.key(certificate))
            return true
        case .cancel:
            declinedCertificates.insert(Self.key(certificate))
            return false
        }
    }

    func answerCertificate(_ answer: SessionModel.CertificateAnswer) {
        guard let waiter = certificateWaiter else { return }
        certificateWaiter = nil
        prompt = nil
        waiter.resume(returning: answer)
    }

    // MARK: - the sign-in

    /// HTTP Basic, Digest or NTLM. `tried`: the login that was refused just now, nil: none yet. nil: go on without one.
    func login(for origin: WebsiteOrigin, realm: String = "", failures: Int, tried: Credentials?, page: WebsiteOrigin?) async -> Credentials? {
        let known = logins[origin]
        let area = Area(origin: origin, realm: realm)
        if failures > 0, let tried { refused[area] = tried }
        let wasRefused = known.map { Self.isSame($0, refused[area]) } ?? false
        // several parts of a page were refused with the old one while the person typed the new one
        let isNewer = failures > 0 && tried != nil && known != nil && !wasRefused
        switch rules.signIn(for: origin, failures: isNewer ? 0 : failures, hasLogin: known != nil && !wasRefused, page: page) {
        case .none: return nil
        case .known: return known
        case .ask(let failed):
            if declinedLogins.contains(origin) { return nil }
            if let prompt {
                guard case .credentials(_, origin) = prompt else { return nil }
                return await withCheckedContinuation { loginWaiters.append($0) }
            }
            let isSite = origin == rules.site
            var request = CredentialRequest(need: [.username, .password], failed: failed)
            request.userName = known?.userName ?? (isSite ? context.userName : "")
            let website = SessionModel.CredentialPrompt.Website(name: origin.shown(beside: rules.site), opened: isSite ? nil : rules.site.shown(beside: origin))
            return await withCheckedContinuation { continuation in
                loginWaiters.append(continuation)
                prompt = .credentials(SessionModel.CredentialPrompt(request: request, canRemember: isSite && context.remember != nil, isUnencrypted: !origin.isEncrypted,
                                                                    website: website), origin)
            }
        }
    }

    private static func isSame(_ a: Credentials, _ b: Credentials?) -> Bool { a.userName == b?.userName && a.password == b?.password }

    func answerCredentials(_ answer: Credentials?) {
        guard case .credentials(_, let origin) = prompt else { return }
        prompt = nil
        if let answer {
            logins[origin] = answer
            // typed once more by the person: it may go once more
            refused = refused.filter { $0.key.origin != origin }
            if answer.remember, origin == rules.site, let remember = context.remember {
                saved = answer
                remember(answer.userName, answer.password)
            }
        } else {
            declinedLogins.insert(origin)
        }
        let waiters = loginWaiters
        loginWaiters = []
        waiters.forEach { $0.resume(returning: answer) }
    }
}

extension AppModel {
    /// An own website to open; nil: it is gone, or has no address. One opened by its address alone keeps nothing.
    func ownWebsite(_ id: UUID) -> OwnWebsite? {
        guard let connection = connection(id) else { return nil }
        let isKept = data.connection(id) != nil
        var context = OwnWebsite.Context(knownHosts: knownHosts, userName: connection.userName, password: vault.password(for: id) ?? "")
        if isKept {
            context.remember = { [weak self] userName, password in
                Task { await self?.rememberLogin(userName: userName, password: password, of: id) }
            }
        }
        return OwnWebsite(connection, store: isKept ? websiteData.store(for: id) : .nonPersistent(), context: context)
    }
}
