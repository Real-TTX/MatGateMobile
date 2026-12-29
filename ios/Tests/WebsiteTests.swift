import MatKit
import MatRemoteCore
import SwiftUI
import WebKit
import XCTest
@testable import MatGate

/// The websites of this device (docs/MATGATE.md › 17): their address, who gets the login, which certificate is taken, their data.
@MainActor
final class WebsiteTests: XCTestCase {
    private func connection(_ url: String) -> RemoteConnection {
        var c = RemoteConnection()
        c.name = "Router"
        c.protocolKind = .website
        c.url = url
        c.ignoreCertificate = false
        return c
    }

    private func model() -> AppModel {
        AppModel(folder: FileManager.default.temporaryDirectory.appendingPathComponent("MatGateTests-" + UUID().uuidString), accountSecrets: MemorySecrets(),
                 vaultSecrets: MemorySecrets(), temporary: true, started: true)
    }

    private func certificate(_ host: String, port: Int = 443, _ digit: Character = "a", trusted: Bool = false) -> CertificateInfo {
        CertificateInfo(host: host, port: port, sha256: String(repeating: digit, count: 64), subject: host, issuer: host, systemTrusted: trusted, der: [])
    }

    private func knownHosts() -> KnownHosts {
        KnownHosts(folder: FileManager.default.temporaryDirectory.appendingPathComponent("MatGateTests-" + UUID().uuidString))
    }

    private func wait(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(condition(), what)
    }

    // MARK: - the address

    func testTheAddressIsKeptAsTheDesktopKeepsIt() {
        for (typed, kept) in [("", ""), ("  ", ""), ("nas.local", "https://nas.local/"), (" NAS.Local:8443 ", "https://nas.local:8443/"), ("http://nas", "http://nas/"),
                              ("https://nas:443/a?b=c#/login", "https://nas/a?b=c#/login"), ("http://nas:80/Pfad", "http://nas/Pfad"), ("HTTPS://nas/", "https://nas/"),
                              ("nas/weiter?nach=https://x/", "https://nas/weiter?nach=https://x/"), ("[fe80::1]:8006", "https://[fe80::1]:8006/"), ("ftp://nas", "ftp://nas/")] {
            XCTAssertEqual(LibraryRules.webAddress(typed), kept, typed)
            XCTAssertEqual(LibraryRules.webAddress(kept), kept, "twice is as once")
        }
    }

    func testTheRulesOfAWebsite() {
        func check(_ url: String) -> (RemoteConnection, String?) {
            let c = LibraryRules.normalize(connection(url))
            return (c, LibraryRules.problem(c, in: LibraryData())?.field)
        }
        for (url, host, port) in [("nas.local", "nas.local", 0), ("https://nas:8443/x", "nas", 8443), ("http://nas", "nas", 0), ("http://nas:8080", "nas", 8080), ("https://[fe80::1]/", "fe80::1", 0)] {
            let (c, problem) = check(url)
            XCTAssertNil(problem, url)
            XCTAssertEqual(c.host, host)
            XCTAssertEqual(c.port, port, url)
        }
        for url in ["", "ftp://nas", "https://", "https://my nas/", "javascript://x/%0Aalert(1)", "https://nas:99999/", "https://anna:geheim@nas/", "https://anna@nas/",
                    "https://nas/" + String(repeating: "x", count: 2000)] {
            XCTAssertEqual(check(url).1, "Url", url)
        }
        // what does not belong to a website goes, the rest stays
        var c = connection("nas")
        c.keyFile = "id"
        c.domain = "D"
        c.rootPath = "/x"
        c.others = ["Neu": .string("bleibt")]
        c = LibraryRules.normalize(c)
        XCTAssertEqual([c.keyFile, c.domain, c.rootPath], ["", "", ""])
        XCTAssertEqual(c.others, ["Neu": .string("bleibt")])
        c.protocolKind = .ssh
        XCTAssertEqual(LibraryRules.normalize(c).url, "", "another kind keeps no web address")
    }

    /// A website of the Desktop's library opens, and saved again its fields mean the same.
    func testAWebsiteOfTheDesktop() throws {
        let text = #"{"Id":"a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d","Name":"Proxmox","Protocol":"Web","Host":"pve.lan","Port":8006,"Url":"https://pve.lan:8006/","UserName":"root","IgnoreCertificate":true,"Farbe":"rot"}"#
        let read = try JSONDecoder().decode(RemoteConnection.self, from: Data(text.utf8))
        let entry = ConnectionEntry.local(read)
        XCTAssertTrue(entry.isSupported && entry.opensInApp && !entry.opensFiles && !entry.needsNewerMatgate)
        XCTAssertNil(SessionTarget(entry), "never a session")
        XCTAssertEqual(entry.address, "pve.lan:8006")
        XCTAssertTrue(read.skipsCertificate)
        XCTAssertFalse(read.isUnencrypted)
        let written = try JSONValue.parse(LibraryStore.encoder.encode(LibraryRules.normalize(read)))
        for (key, value) in ["Protocol": "Web", "Host": "pve.lan", "Url": "https://pve.lan:8006/", "UserName": "root", "Farbe": "rot"] { XCTAssertEqual(written[key], .string(value)) }
        XCTAssertTrue(LibraryRules.normalize(connection("http://nas")).isUnencrypted)
        XCTAssertFalse(connection("http://nas").skipsCertificate, "no TLS, no certificate")
    }

    func testAnAddressTypedOnHome() {
        XCTAssertEqual(QuickAddress("https://NAS:8443/a?b=1"), QuickAddress(host: "nas", kind: .website, port: 8443, url: "https://nas:8443/a?b=1"))
        XCTAssertEqual(QuickAddress("http://anna:geheim@nas/"), QuickAddress(host: "nas", kind: .website, user: "anna", url: "http://nas/"), "a password is not taken")
        XCTAssertEqual(QuickAddress("nas.local/admin", wanted: .website)?.url, "https://nas.local/admin")
        XCTAssertNil(QuickAddress("nas.local/admin")?.kind, "without a scheme it may be anything")
        XCTAssertNil(QuickAddress("https://"))
        XCTAssertEqual(QuickAddress("https://nas/dav", wanted: .webdav)?.kind, .webdav)
        XCTAssertEqual(QuickAddress.named("https://nas", beside: .rdp), .website)
        XCTAssertNil(QuickAddress.named("https://nas", beside: .webdav))
        let c = QuickAddress("http://nas:8080/x")!.connection(as: .website)
        XCTAssertEqual([c.url, c.host, c.name], ["http://nas:8080/x", "nas", "nas"])
        XCTAssertNil(LibraryRules.problem(LibraryRules.normalize(c), in: LibraryData()))

        let hits = HomeHit.all(for: "https://nas", in: LibraryTree(library: LibraryData(), accounts: [], matgate: [:]))
        XCTAssertEqual(hits.map(\.kind), [.website])
    }

    /// Another kind in the form: the address typed last goes along, and nothing of it is lost on the way there and back.
    func testTheAddressGoesAlongToAnotherKind() {
        /// The draft after the kinds; `url` or `host` typed under the first one.
        func along(_ typed: String, _ kinds: [RemoteProtocol], port: Int = 0, host: String = "") -> RemoteConnection {
            var c = RemoteConnection()
            c.host = host
            if kinds[0].isWebsite { c.url = typed } else { c.host = typed }
            for (old, kind) in zip(kinds, kinds.dropFirst()) { c.carryAddress(from: old, to: kind, port: port) }
            return c
        }
        XCTAssertEqual(along("https://server2/", [.website, .rdp], host: "nas").host, "server2", "not the address of before")
        XCTAssertEqual(along("http://cloud:8080/dav", [.website, .webdav]).host, "http://cloud:8080/dav")
        XCTAssertEqual(along("cloud:8443/dav?a=1#b", [.website, .webdav]).host, "https://cloud:8443/dav")
        XCTAssertEqual(along("10.0.0.1:8443", [.website, .webdav]).host, "https://10.0.0.1:8443/")
        XCTAssertEqual(along("nas", [.website, .webdav]).host, "nas")
        XCTAssertEqual(along("", [.website, .rdp], host: "nas").host, "")
        XCTAssertEqual(along("my nas", [.website, .rdp]).host, "my nas")
        XCTAssertEqual(along("nas.local", [.rdp, .website]).url, "nas.local")
        XCTAssertEqual(along("fe80::1", [.rdp, .website]).url, "[fe80::1]")
        XCTAssertEqual(along("NAS", [.rdp, .ssh]).host, "NAS")
        XCTAssertEqual(along("https://cloud/dav", [.webdav, .website]).url, "https://cloud/dav")
        XCTAssertEqual(along("cloud", [.webdav, .website], port: 8080).url, "http://cloud:8080/")
        XCTAssertEqual(along("https://cloud/dav", [.webdav, .smb]).host, "cloud")
        XCTAssertEqual(along("http://cloud:8080/dav", [.website, .rdp, .ssh, .website]).url, "http://cloud:8080/dav")
        XCTAssertEqual(along("http://cloud:8080/dav", [.website, .rdp, .webdav]).host, "http://cloud:8080/dav")
        var c = along("http://cloud:8080/dav", [.website, .rdp])
        c.host = "server2"
        c.carryAddress(from: .rdp, to: .website)
        XCTAssertEqual(c.url, "server2", "changed on the way")
    }

    // MARK: - who gets the login

    func testTheLoginGoesToTheOwnServerOnly() async {
        var c = connection("https://nas.local:8443/")
        c.userName = "anna"
        let site = OwnWebsite(c, store: .nonPersistent(), context: .init(knownHosts: knownHosts(), userName: "anna", password: "geheim"))!
        let own = WebsiteOrigin(scheme: "https", host: "NAS.local", port: 8443)
        let page = own
        let known = await site.login(for: own, failures: 0, tried: nil, page: page)
        XCTAssertEqual(known, Credentials(userName: "anna", password: "geheim"))
        // another host, another port, and the same without TLS: a part of the page gets nothing and nobody is asked
        for other in [WebsiteOrigin(scheme: "https", host: "evil.example", port: 8443), WebsiteOrigin(scheme: "https", host: "nas.local", port: 443),
                      WebsiteOrigin(scheme: "http", host: "nas.local", port: 8443)] {
            let given = await site.login(for: other, failures: 0, tried: nil, page: page)
            XCTAssertNil(given)
            XCTAssertNil(site.prompt)
        }
    }

    /// The page itself went to another server that asks: the person is asked, sees which one it is and that http can be read – the saved login is not in it.
    func testAnotherServerAsksThePerson() async throws {
        let site = OwnWebsite(connection("https://nas/"), store: .nonPersistent(),
                              context: .init(knownHosts: knownHosts(), userName: "anna", password: "geheim", remember: { _, _ in XCTFail("not the login of this connection") }))!
        let other = WebsiteOrigin(scheme: "http", host: "nas", port: 80)
        let answer = Task { await site.login(for: other, failures: 0, tried: nil, page: other) }
        try await wait("asked") { site.prompt != nil }
        guard case .credentials(let prompt, let origin) = site.prompt else { return XCTFail("no sign-in") }
        XCTAssertEqual(origin, other)
        XCTAssertTrue(prompt.isUnencrypted)
        XCTAssertFalse(prompt.canRemember)
        XCTAssertEqual(prompt.website, .init(name: "http://nas", opened: "https://nas"), "who asks, and that it is not the website of the connection")
        XCTAssertEqual(prompt.request.userName, "")
        site.answerCredentials(Credentials(userName: "ben", password: "x", remember: true))
        let given = await answer.value
        XCTAssertEqual(given?.userName, "ben")
        let again = await site.login(for: other, failures: 0, tried: nil, page: other)
        XCTAssertEqual(again?.userName, "ben", "typed once is enough while it is open")
    }

    /// The saved one is sent once; refused, the person is asked – once for all parts of the page –, and "Abbrechen" is not asked again.
    func testARefusedLoginAsks() async throws {
        var remembered: [String] = []
        let site = OwnWebsite(connection("https://nas/"), store: .nonPersistent(),
                              context: .init(knownHosts: knownHosts(), userName: "anna", password: "alt", remember: { user, password in remembered = [user, password] }))!
        let own = site.rules.site
        let old = Credentials(userName: "anna", password: "alt")
        let first = Task { await site.login(for: own, failures: 1, tried: old, page: own) }
        let second = Task { await site.login(for: own, failures: 1, tried: old, page: own) }
        try await wait("asked") { site.prompt != nil }
        guard case .credentials(let prompt, _) = site.prompt else { return XCTFail("no sign-in") }
        XCTAssertTrue(prompt.request.failed && prompt.canRemember && !prompt.isUnencrypted)
        XCTAssertEqual(prompt.request.userName, "anna")
        try await Task.sleep(nanoseconds: 100_000_000)
        site.answerCredentials(Credentials(userName: "anna", password: "neu", remember: true))
        let (a, b) = (await first.value, await second.value)
        XCTAssertEqual([a?.password, b?.password], ["neu", "neu"])
        XCTAssertEqual(remembered, ["anna", "neu"])
        let late = await site.login(for: own, failures: 1, tried: old, page: own)
        XCTAssertEqual(late?.password, "neu", "a part refused with the old one takes the new one")
        XCTAssertNil(site.prompt)

        let refused = Task { await site.login(for: own, failures: 1, tried: Credentials(userName: "anna", password: "neu"), page: own) }
        try await wait("asked again") { site.prompt != nil }
        site.answerCredentials(nil)
        let nothing = await refused.value
        XCTAssertNil(nothing)
        let next = await site.login(for: own, failures: 1, tried: Credentials(userName: "anna", password: "neu"), page: own)
        XCTAssertNil(next)
        XCTAssertNil(site.prompt)
    }

    /// Reloading asks again after "Abbrechen", and a refused login is not sent once more by itself, however often the page is loaded.
    func testReloadingNeverSendsARefusedLogin() async throws {
        let old = Credentials(userName: "anna", password: "alt")
        let site = OwnWebsite(connection("https://nas/"), store: .nonPersistent(), context: .init(knownHosts: knownHosts(), userName: "anna", password: "alt"))!
        let own = site.rules.site
        let refused = Task { await site.login(for: own, failures: 1, tried: old, page: own) }
        try await wait("asked") { site.prompt != nil }
        site.answerCredentials(nil)
        _ = await refused.value
        let silent = await site.login(for: own, failures: 0, tried: nil, page: own)
        XCTAssertNil(silent)
        XCTAssertNil(site.prompt)
        site.askAgain()
        let reloaded = Task { await site.login(for: own, failures: 0, tried: nil, page: own) }
        try await wait("asked by the reload") { site.prompt != nil }
        guard case .credentials(let prompt, _) = site.prompt else { return XCTFail("no sign-in") }
        XCTAssertEqual(prompt.request.userName, "anna")
        site.answerCredentials(Credentials(userName: "anna", password: "neu"))
        let given = await reloaded.value
        XCTAssertEqual(given?.password, "neu")
        let next = await site.login(for: own, failures: 0, tried: nil, page: own)
        XCTAssertEqual(next?.password, "neu")
    }

    /// "Website-Daten löschen" keeps the login in the keychain, also one saved just now, and forgets one that was only typed.
    func testClearingKeepsTheSavedLogin() async throws {
        for remember in [true, false] {
            let site = OwnWebsite(connection("https://nas/"), store: .nonPersistent(), context: .init(knownHosts: knownHosts(), remember: { _, _ in }))!
            let own = site.rules.site
            let asked = Task { await site.login(for: own, failures: 0, tried: nil, page: own) }
            try await wait("asked") { site.prompt != nil }
            site.answerCredentials(Credentials(userName: "anna", password: "neu", remember: remember))
            _ = await asked.value
            await site.clear()
            let after = Task { await site.login(for: own, failures: 0, tried: nil, page: own) }
            if !remember {
                try await wait("asked again") { site.prompt != nil }
            } else {
                try await Task.sleep(nanoseconds: 200_000_000)
                XCTAssertNil(site.prompt)
            }
            site.close()
            let given = await after.value
            XCTAssertEqual(given?.password, remember ? "neu" : nil)
        }
    }

    /// An IP address is the same server however it was typed: WebKit reports it in its own way.
    func testAnAddressInAnotherNotation() async {
        for (typed, host, reported) in [("https://[fe80:0:0::1]:8443/", "fe80::1", "fe80::1"), ("https://192.168.001.010/", "192.168.1.8", "192.168.1.8"),
                                        ("https://[::FFFF:1.2.3.4]/", "::ffff:102:304", "::ffff:102:304"), ("https://[2001:db8:0:1:1:1:1:1]/", "2001:db8:0:1:1:1:1:1", "2001:db8:0:1:1:1:1:1"),
                                        ("https://[1:0:0:2:0:0:0:3]/", "1:0:0:2::3", "1:0:0:2::3"), ("https://[::]/", "::", "::")] {
            var c = connection(typed)
            c.ignoreCertificate = true
            XCTAssertEqual(LibraryRules.normalize(c).host, host, typed)
            // also one the Desktop's library brings, never saved here
            let site = OwnWebsite(c, store: .nonPersistent(), context: .init(knownHosts: knownHosts(), userName: "anna", password: "x"))!
            XCTAssertTrue(site.takes(certificate(reported, port: site.rules.site.port)), typed)
            let given = await site.login(for: WebsiteOrigin(scheme: "https", host: reported, port: site.rules.site.port), failures: 0, tried: nil, page: nil)
            XCTAssertNotNil(given, typed)
        }
        for name in ["nas.local", "10gbit", "1.2.3.4.5", "my-nas", "3com.example"] { XCTAssertEqual(LibraryRules.normalize(connection("https://\(name)/")).host, name) }
    }

    /// The camera of a file input, or a film, lies full screen over the website and goes again: the page stays the very same one.
    func testAPageOfTheSystemOverItKeepsTheWebsite() async throws {
        let model = model()
        let saved = try await model.save(connection("http://127.0.0.1:14999/"), password: "", keepPassword: false)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Color.clear.browsing().environment(model))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        func webView(_ view: UIView?) -> WKWebView? {
            guard let view else { return nil }
            return view as? WKWebView ?? view.subviews.lazy.compactMap { webView($0) }.first
        }
        func cover() -> UIViewController? { window.rootViewController?.presentedViewController }
        model.browsing = BrowseTarget(saved)
        try await wait("open") { webView(cover()?.view) != nil }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let before = try XCTUnwrap(webView(cover()?.view))

        let camera = UIViewController()
        camera.modalPresentationStyle = .fullScreen
        cover()?.present(camera, animated: false)
        try await wait("covered") { before.window == nil }
        try await Task.sleep(nanoseconds: 500_000_000)
        cover()?.dismiss(animated: false)
        try await wait("back") { webView(cover()?.view)?.window != nil }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertTrue(webView(cover()?.view) === before, "the same page")

        model.browsing = nil
        try await wait("closed") { cover() == nil }
    }

    func testClosingAnswersWhoWaits() async throws {
        let site = OwnWebsite(connection("https://nas/"), store: .nonPersistent(), context: .init(knownHosts: knownHosts()))!
        let answer = Task { await site.login(for: site.rules.site, failures: 0, tried: nil, page: site.rules.site) }
        try await wait("asked") { site.prompt != nil }
        site.close()
        let given = await answer.value
        XCTAssertNil(given)
        XCTAssertNil(site.prompt)
    }

    // MARK: - the certificate

    func testTheCertificateOfTheOwnHostOnly() {
        for ignore in [false, true] {
            let rules = WebsiteRules(site: WebsiteOrigin(scheme: "https", host: "nas.local", port: 443), ignoreCertificate: ignore)
            func trust(_ host: String, _ port: Int, _ known: KnownHosts.Verdict, once: Bool = false) -> WebsiteRules.Trust {
                rules.trust(certificate(host, port: port), known: known, trustedOnce: once)
            }
            XCTAssertEqual(trust("nas.local", 443, .known), .accept)
            XCTAssertEqual(trust("NAS.local", 5001, .unknown), ignore ? .accept : .ask(.unknown), "its other ports are the same host")
            XCTAssertEqual(trust("nas.local", 443, .unknown, once: true), .accept)
            XCTAssertEqual(trust("nas.local", 443, .changed(previous: "b")), ignore ? .accept : .ask(.changed(previous: "b")))
            for known in [KnownHosts.Verdict.known, .unknown] {
                XCTAssertEqual(trust("cdn.example", 443, known), .refuse, "the switch and the question are for the own host")
                XCTAssertEqual(trust("evil.nas.local", 443, known, once: true), .refuse)
            }
        }
    }

    /// Unknown: refused for now, asked once, and the page is asked for again; "Vertrauen" is kept with the sessions' certificates.
    func testAnUnknownCertificateAsks() async throws {
        let known = knownHosts()
        let site = OwnWebsite(connection("https://nas/"), store: .nonPersistent(), context: .init(knownHosts: known))!
        var retries = 0
        site.retry = { retries += 1 }
        XCTAssertFalse(site.takes(certificate("nas")))
        try await wait("asked") { site.prompt != nil }
        XCTAssertFalse(site.takes(certificate("nas")), "still asking")
        XCTAssertFalse(site.takes(certificate("other")))
        site.answerCertificate(.trust)
        try await wait("asked for again") { retries == 1 }
        XCTAssertTrue(site.takes(certificate("nas")))
        XCTAssertEqual(known.verdict(host: "nas", port: 443, sha256: certificate("nas").sha256), .known)

        // another one than before: the warning; "Abbrechen" is not asked again until the page is opened anew
        XCTAssertFalse(site.takes(certificate("nas", "b")))
        try await wait("warned") { site.prompt != nil }
        guard case .certificate(let prompt) = site.prompt, case .changed = prompt.kind else { return XCTFail("no warning") }
        site.answerCertificate(.cancel)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(site.takes(certificate("nas", "b")))
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNil(site.prompt)
        XCTAssertEqual(retries, 1)
        site.askAgain()
        XCTAssertFalse(site.takes(certificate("nas", "b")))
        try await wait("warned again") { site.prompt != nil }
        site.answerCertificate(.trust)
        try await wait("asked for again") { retries == 2 }
        XCTAssertTrue(site.takes(certificate("nas", "b")))

        // "Nur dieses Mal"
        let once = OwnWebsite(connection("https://nas:8443/"), store: .nonPersistent(), context: .init(knownHosts: known))!
        XCTAssertFalse(once.takes(certificate("nas", port: 8443)))
        try await wait("asked") { once.prompt != nil }
        once.answerCertificate(.once)
        try await wait("taken") { once.takes(certificate("nas", port: 8443)) }
        XCTAssertEqual(known.verdict(host: "nas", port: 8443, sha256: certificate("nas").sha256), .unknown)
    }

    // MARK: - Proxmox

    func testProxmoxSignsInWithATicket() throws {
        func names(_ url: String, _ user: String, _ password: String = "x") -> [String]? { ProxmoxSignIn(URL(string: url)!, userName: user, password: password)?.names }
        XCTAssertEqual(names("https://pve:8006/", "root"), ["root@pam", "root@pve"])
        XCTAssertEqual(names("https://pbs:8007/", "root"), ["root@pam", "root@pbs"])
        XCTAssertEqual(names("https://pve:8006/", "anna@firma"), ["anna@firma"])
        XCTAssertNil(names("http://pve:8006/", "root"), "never without TLS")
        XCTAssertNil(names("https://pve/", "root"))
        XCTAssertNil(names("https://pve:8006/", "root", ""))
        XCTAssertEqual(ProxmoxSignIn.form("a@pve", "ä&= +"), "username=a%40pve&password=%C3%A4%26%3D%20%2B")

        func ticket(_ status: Int, _ body: String) -> String? { ProxmoxSignIn.ticket(status: status, body: Data(body.utf8)) }
        XCTAssertEqual(ticket(200, #"{"data":{"ticket":"PVE:root@pam:1::a+/="}}"#), "PVE:root@pam:1::a+/=")
        XCTAssertNil(ticket(401, #"{"data":{"ticket":"PVE:x"}}"#))
        XCTAssertNil(ticket(200, #"{"data":null}"#))
        XCTAssertNil(ticket(200, #"{"data":{"ticket":"PVE:!tfa!root@pam:1::a","NeedTFA":1}}"#), "the second factor is asked by the page")

        let cookie = try XCTUnwrap(ProxmoxSignIn(URL(string: "https://pve.lan:8006/")!, userName: "root", password: "x")?.cookie(ticket: "PVE:root@pam:1::a+/="))
        XCTAssertEqual([cookie.name, cookie.value, cookie.domain, cookie.path], ["PVEAuthCookie", "PVE:root@pam:1::a+/=", "pve.lan", "/"])
        XCTAssertTrue(cookie.isSecure)
        XCTAssertEqual(ProxmoxSignIn(URL(string: "https://pbs:8007/")!, userName: "root", password: "x")?.cookie(ticket: "x")?.name, "PBSAuthCookie")
    }

    func testAnAnswerIsReadToItsEnd() {
        func parse(_ text: String, whole: Bool = false) -> String? {
            ProxmoxSignIn.parse(Data(text.replacingOccurrences(of: "\n", with: "\r\n").utf8), isWhole: whole).map { "\($0.status) " + String(decoding: $0.body, as: UTF8.self) }
        }
        XCTAssertEqual(parse("HTTP/1.1 200 OK\nContent-Length: 2\n\n{}"), "200 {}")
        XCTAssertNil(parse("HTTP/1.1 200 OK\nContent-Length: 3\n\n{}"))
        XCTAssertEqual(parse("HTTP/1.1 200 OK\ntransfer-encoding: chunked\n\n1\n{\n1;x=y\n}\n0\n\n"), "200 {}")
        XCTAssertNil(parse("HTTP/1.1 200 OK\nTransfer-Encoding: chunked\n\n5\n{"))
        XCTAssertNil(parse("HTTP/1.1 401 No\n\nx"))
        XCTAssertEqual(parse("HTTP/1.1 401 No\n\nx", whole: true), "401 x")
        XCTAssertNil(parse("garbage\n\n", whole: true))
    }

    /// `MATGATE_LIVE_WEB`: the throwaway of scripts/test-website.mjs, whose certificate is its own.
    func testLiveProxmox() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let host = environment["MATGATE_LIVE_WEB"], let password = environment["MATGATE_LIVE_WEB_PASSWORD"] else { throw XCTSkip("no test website") }
        func cookie(_ password: String, takes: Bool = true) async -> HTTPCookie? {
            await ProxmoxSignIn(origin: WebsiteOrigin(scheme: "https", host: host, port: 14885), userName: "demo", password: password)?.cookie { certificate in
                XCTAssertFalse(certificate.systemTrusted)
                return takes
            }
        }
        let ticket = await cookie(password)
        XCTAssertEqual(ticket?.value, "PVE:demo@pve:6950::abc+/=")
        let wrong = await cookie("falsch")
        XCTAssertNil(wrong)
        let refused = await cookie(password, takes: false)
        XCTAssertNil(refused)
    }

    /// The web view may open http and certificates of their own on full names (`NSAllowsArbitraryLoadsInWebContent`); the app's own requests may not, and still
    /// reach a server by its IP address (`NSAllowsLocalNetworking`). Needs the internet and `MATGATE_LIVE_WEB`.
    func testLiveTheAppsOwnRequestsStayStrict() async throws {
        guard let host = ProcessInfo.processInfo.environment["MATGATE_LIVE_WEB"] else { throw XCTSkip("no test website") }
        let (_, answer) = try await URLSession.shared.data(from: URL(string: "http://\(host):14880/")!)
        XCTAssertEqual((answer as? HTTPURLResponse)?.statusCode, 200)
        do {
            _ = try await URLSession.shared.data(from: URL(string: "http://example.com/")!)
            XCTFail("http to a full name")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .appTransportSecurityRequiresSecureConnection)
        }
    }

    // MARK: - its data

    func testTheDataGoesWithTheConnection() async throws {
        let model = model()
        let saved = try await model.save(connection("https://nas/"), password: "", keepPassword: false)
        let cookie = HTTPCookie(properties: [.name: "sitzung", .value: "ja", .domain: "nas", .path: "/", .expires: Date().addingTimeInterval(86_400)])!
        do {
            let site = try XCTUnwrap(model.ownWebsite(saved.id))
            XCTAssertTrue(site.store.isPersistent)
            XCTAssertEqual(site.store.identifier, saved.id)
            await site.store.httpCookieStore.setCookie(cookie)
            await site.clear()
            var left = await site.store.httpCookieStore.allCookies()
            XCTAssertEqual(left, [], "cleared")
            await site.store.httpCookieStore.setCookie(cookie)
            left = await site.store.httpCookieStore.allCookies()
            XCTAssertEqual(left.count, 1)
        }
        let before = await WKWebsiteDataStore.allDataStoreIdentifiers
        XCTAssertTrue(before.contains(saved.id))
        let files = FilesWindow()
        model.open(.local(saved), in: files)
        XCTAssertEqual(model.browsing, BrowseTarget(saved))
        XCTAssertTrue(model.sessions.sessions.isEmpty)
        await model.delete(connection: saved.id)
        XCTAssertNil(model.browsing, "a website that is open in another window closes")
        for _ in 0..<180 where !model.websiteData.toDelete.isEmpty { try await Task.sleep(nanoseconds: 500_000_000) }
        XCTAssertEqual(model.websiteData.toDelete, [])
        let after = await WKWebsiteDataStore.allDataStoreIdentifiers
        XCTAssertFalse(after.contains(saved.id))
    }

    /// A website that was never opened has none.
    func testAStoreThatNeverWas() async throws {
        let data = WebsiteData(defaults: nil)
        data.remove(UUID())
        for _ in 0..<180 where !data.toDelete.isEmpty { try await Task.sleep(nanoseconds: 500_000_000) }
        XCTAssertEqual(data.toDelete, [])
    }

    /// The system does not delete a store that is in use: tried again, also after the app ended.
    func testAStoreInUseIsDeletedLater() async throws {
        struct InUse: Error {}
        let defaults = UserDefaults(suiteName: "WebsiteTests-" + UUID().uuidString)!
        let id = UUID()
        let first = WebsiteData(defaults: defaults) { _ in throw InUse() }
        first.remove(id)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(first.toDelete, [id])
        var tries = 0
        let next = WebsiteData(defaults: defaults) { deleted in
            XCTAssertEqual(deleted, id)
            tries += 1
            if tries == 1 { throw InUse() }
        }
        XCTAssertEqual(next.toDelete, [id])
        next.finish()
        try await wait("deleted") { next.toDelete.isEmpty }
        XCTAssertEqual(tries, 2)
        XCTAssertEqual(WebsiteData(defaults: defaults).toDelete, [])
    }

    func testAnAddressAloneKeepsNothing() async throws {
        let model = model()
        let files = FilesWindow()
        model.connect(to: QuickAddress("https://nas/a")!, as: .website, in: files)
        let id = try XCTUnwrap(model.browsing?.connectionID)
        XCTAssertFalse(try XCTUnwrap(model.ownWebsite(id)).store.isPersistent)
        model.connect(to: QuickAddress("https://nas/b")!, as: .website, in: files)
        XCTAssertNotEqual(model.browsing?.connectionID, id, "another page of it is another one")
    }

    /// "Passwort speichern" keeps the user name too; another kind loses the data of the website.
    func testRememberAndAnotherKind() async throws {
        let model = model()
        var saved = try await model.save(connection("https://nas/"), password: "", keepPassword: false)
        await model.rememberLogin(userName: "anna", password: "geheim", of: saved.id)
        XCTAssertEqual(model.data.connection(saved.id)?.userName, "anna")
        XCTAssertEqual(model.vault.password(for: saved.id), "geheim")
        let file = try String(contentsOf: await model.library.file, encoding: .utf8)
        XCTAssertFalse(file.contains("geheim"))
        saved = try XCTUnwrap(model.data.connection(saved.id))
        saved.protocolKind = .rdp
        try await model.save(saved, password: "", keepPassword: true)
        XCTAssertEqual(model.websiteData.toDelete, [saved.id])
        XCTAssertEqual(model.data.connection(saved.id)?.url, "")
    }
}
