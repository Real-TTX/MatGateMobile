import XCTest

/// The websites of this device (docs/MATGATE.md › 17). The form needs nothing; the others need `MATGATE_LIVE_WEB=<host>` and `MATGATE_LIVE_WEB_PASSWORD`: the
/// throwaway of scripts/test-website.mjs.
final class WebsiteUITests: XCTestCase {
    private var app: XCUIApplication!
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var environment: [String: String] { ProcessInfo.processInfo.environment }

    private func item(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func shot(_ name: String) {
        guard let folder = environment["SCREENSHOT_DIR"] else { return }
        sleep(1)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(isPad ? "ipad" : "iphone")-web-\(name).png"))
    }

    private func launch(_ appearance: String = "light", live: Bool = true, url: String? = nil) throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE"]
        app.launchEnvironment["MATGATE_DEMO"] = "1"
        app.launchEnvironment["MATGATE_APPEARANCE"] = appearance
        if live {
            for name in ["MATGATE_LIVE_WEB", "MATGATE_LIVE_WEB_PASSWORD"] {
                guard let value = environment[name] else { throw XCTSkip("no test website") }
                app.launchEnvironment[name] = value
            }
        }
        for name in ["MATGATE_LIVE_WEB_URL", "MATGATE_LIVE_PROXMOX"] { app.launchEnvironment[name] = environment[name] }
        if let url { app.launchEnvironment["MATGATE_LIVE_WEB_URL"] = url }
        app.launch(for: self)
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        XCTAssertTrue(item("add").waitForExistence(timeout: 30))
    }

    private var host: String { environment["MATGATE_LIVE_WEB"] ?? "" }
    private var password: String { environment["MATGATE_LIVE_WEB_PASSWORD"] ?? "" }

    /// A connection of the library over the search of Home.
    private func open(_ name: String) {
        let search = app.searchFields.firstMatch
        if !search.waitForExistence(timeout: 3) { app.swipeDown() }
        XCTAssertTrue(search.waitForExistence(timeout: 10), app.debugDescription)
        search.tap()
        search.typeText(name)
        let hit = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        XCTAssertTrue(hit.waitForExistence(timeout: 10), app.debugDescription)
        hit.tap()
        XCTAssertTrue(item("closeBrowser").waitForExistence(timeout: 15), app.debugDescription)
    }

    private func text(_ text: String) -> XCUIElement { app.webViews.staticTexts[text].firstMatch }

    private func expect(_ line: String, _ timeout: TimeInterval = 20) {
        if !text(line).waitForExistence(timeout: timeout) {
            shot("missing")
            XCTFail("“\(line)” is not there; \(item("website").value ?? "-")\n" + app.debugDescription)
        }
    }

    private func link(_ name: String) {
        let link = app.webViews.links[name].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10), name)
        link.tap()
    }

    private func signIn(_ user: String?, _ password: String, remember: Bool = false) {
        let field = app.secureTextFields["credentialPassword"]
        XCTAssertTrue(field.waitForExistence(timeout: 20), app.debugDescription)
        if let user {
            app.textFields["credentialUser"].tap()
            app.textFields["credentialUser"].typeText(user)
        }
        field.tap()
        field.typeText(password)
        if remember { item("credentialRemember").switches.firstMatch.tap() }
        app.buttons["credentialSend"].tap()
    }

    /// The form of a website: its address and no port, what it says when that is none, and the row it makes – then away again.
    func test1Form() throws {
        for appearance in ["dark", "light"] {
            try launch(appearance, live: false)
            item("add").tap()
            XCTAssertTrue(app.textFields["connectionName"].waitForExistence(timeout: 10))
            app.textFields["connectionName"].tap()
            app.textFields["connectionName"].typeText("Fritzbox")
            item("connectionHost").tap()
            item("connectionHost").typeText("nas.local")
            item("connectionProtocol").tap()
            XCTAssertTrue(app.buttons["Website"].firstMatch.waitForExistence(timeout: 5))
            shot("kinds-\(appearance)")
            app.buttons["Website"].firstMatch.tap()
            XCTAssertTrue(item("connectionURL").waitForExistence(timeout: 5))
            XCTAssertEqual(item("connectionURL").value as? String, "nas.local", "the address goes along")
            XCTAssertFalse(item("connectionPort").exists)
            XCTAssertFalse(item("connectionRootPath").exists)
            shot("form-\(appearance)")
        }
        // the address as it stands now goes along: whole for WebDAV, its computer for the others
        func kind(_ name: String) {
            item("connectionProtocol").tap()
            XCTAssertTrue(app.buttons[name].firstMatch.waitForExistence(timeout: 5))
            app.buttons[name].firstMatch.tap()
        }
        item("connectionURL").tap()
        item("connectionURL").typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 30) + "http://cloud:8080/dav")
        kind("WebDAV")
        XCTAssertTrue(item("connectionHost").waitForExistence(timeout: 5))
        XCTAssertEqual(item("connectionHost").value as? String, "http://cloud:8080/dav")
        kind("RDP")
        XCTAssertTrue(item("connectionPort").waitForExistence(timeout: 5))
        XCTAssertEqual(item("connectionHost").value as? String, "cloud")
        kind("Website")
        XCTAssertTrue(item("connectionURL").waitForExistence(timeout: 5))
        XCTAssertEqual(item("connectionURL").value as? String, "http://cloud:8080/dav")
        item("connectionURL").tap()
        item("connectionURL").typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 30) + "nas.local x")
        item("saveConnection").tap()
        XCTAssertTrue(item("formProblem").waitForExistence(timeout: 5))
        shot("refused")
        item("connectionURL").tap()
        item("connectionURL").typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 30) + "http://nas.local:8080/admin")
        item("saveConnection").tap()
        XCTAssertTrue(item("connectionURL").waitForNonExistence(timeout: 10))
        if app.tabBars.buttons["Verbindungen"].exists { app.tabBars.buttons["Verbindungen"].tap() } else { item("sidebar.own").tap() }
        let row = app.buttons.matching(identifier: "connection").matching(NSPredicate(format: "label CONTAINS 'Fritzbox'")).firstMatch
        _ = row.waitForExistence(timeout: 5)
        for _ in 0..<6 where !(row.exists && row.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(row.label.contains("Unverschlüsselt") && row.label.contains("nas.local:8080"), row.label)
        shot("library")
        // its menu, and away
        row.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Bearbeiten"].firstMatch.waitForExistence(timeout: 5))
        shot("row-menu")
        app.buttons["Löschen"].firstMatch.tap()
        app.buttons["Verbindung löschen"].firstMatch.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 10))
    }

    /// A browser: links, back and forward, a new window, dialogs, a download, the menu.
    func test2Browser() throws {
        try launch()
        open("Live http")
        expect("Port 14880")
        XCTAssertTrue(item("websiteAddress").label.contains("\(host):14880"), item("websiteAddress").label)
        XCTAssertTrue(item("websiteAddress").label.contains("Unverschlüsselt"))
        XCTAssertFalse(item("websiteBack").isEnabled)
        // nothing over another, and on the iPad one line
        let (close, back, reload) = (item("closeBrowser").frame, item("websiteBack").frame, item("reloadWebsite").frame)
        XCTAssertFalse(close.intersects(back))
        if isPad { XCTAssertLessThan(close.maxX, back.minX, "closing is first") }
        XCTAssertFalse(item("websiteAddress").frame.intersects(item("websiteMenu").frame))
        if isPad { XCTAssertEqual(close.midY, back.midY, accuracy: 4) } else { XCTAssertGreaterThan(back.minY, close.maxY + 200) }
        XCTAssertEqual(back.midY, reload.midY, accuracy: 4)
        shot("page-light")

        link("Seite zwei")
        expect("Die zweite Seite")
        item("websiteBack").tap()
        expect("Port 14880")
        XCTAssertTrue(item("websiteForward").isEnabled)
        item("websiteForward").tap()
        expect("Die zweite Seite")
        item("websiteBack").tap()
        expect("Port 14880")
        link("Neues Fenster")
        expect("In derselben Ansicht")
        item("websiteBack").tap()
        expect("Port 14880")
        app.webViews.buttons["Skriptfenster"].tap()
        expect("In derselben Ansicht")
        item("websiteBack").tap()
        expect("Port 14880")

        app.webViews.buttons["Meldung"].tap()
        XCTAssertTrue(app.alerts.staticTexts["Eine Meldung"].waitForExistence(timeout: 5))
        app.alerts.buttons["OK"].tap()
        app.webViews.buttons["Frage"].tap()
        XCTAssertTrue(app.alerts.staticTexts["Wirklich?"].waitForExistence(timeout: 5))
        shot("dialog")
        app.alerts.buttons["Abbrechen"].tap()
        expect("Antwort: false")
        app.webViews.buttons["Eingabe"].tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "Anna")
        field.typeText("bel")
        app.alerts.buttons["OK"].tap()
        expect("Antwort: Annabel")

        for (name, file) in [("Herunterladen", "Bericht 2026"), ("Archiv", "gross")] {
            link(name)
            let sheet = app.otherElements["ActivityListView"].firstMatch
            XCTAssertTrue(sheet.waitForExistence(timeout: 20), app.debugDescription)
            XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", file)).firstMatch.waitForExistence(timeout: 5))
            shot("download-\(file)")
            app.coordinate(withNormalizedOffset: isPad ? CGVector(dx: 0.1, dy: 0.8) : CGVector(dx: 0.5, dy: 0.25)).tap()
            XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
        }
        expect("Port 14880")

        // a file from the photos of the simulator
        app.webViews.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Datei wählen'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Dateien auswählen"].firstMatch.waitForExistence(timeout: 10) || app.buttons["Datei auswählen"].firstMatch.exists, app.debugDescription)
        shot("upload")
        app.buttons["Fotomediathek"].firstMatch.tap()
        let photo = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 20), app.debugDescription)
        photo.tap()
        shot("upload-picked")
        // the iPad wants it confirmed
        let confirm = app.buttons["Fertig"].firstMatch
        if confirm.waitForExistence(timeout: 5) {
            sleep(2)
            confirm.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(app.webViews.buttons["Hochladen"].waitForExistence(timeout: 10))
        sleep(2)
        app.webViews.buttons["Hochladen"].tap()
        expect("Angekommen")
        shot("uploaded")

        item("websiteMenu").tap()
        XCTAssertTrue(app.buttons["In Safari öffnen"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Adresse teilen"].exists)
        shot("menu")
        app.buttons["In Safari öffnen"].tap()
        XCTAssertTrue(XCUIApplication(bundleIdentifier: "com.apple.mobilesafari").wait(for: .runningForeground, timeout: 10))
        app.activate()
        item("closeBrowser").tap()
        XCTAssertTrue(item("closeBrowser").waitForNonExistence(timeout: 5))
    }

    /// The certificate of its own: asked the first time, refused with a message, trusted and known the next time; with the switch nobody is asked.
    /// (Known hosts of the demo are thrown away with the app.) What it keeps: signed in the next time, gone after "Website-Daten löschen".
    func test3CertificateAndData() throws {
        try launch("dark")
        open("Live TLS")
        XCTAssertTrue(item("certificateTrust").waitForExistence(timeout: 20), app.debugDescription)
        shot("certificate")
        item("certificateCancel").tap()
        XCTAssertTrue(item("websiteRetry").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Dem Zertifikat von „\(host)“ wird nicht vertraut."].exists, app.debugDescription)
        shot("not-trusted")
        item("websiteRetry").tap()
        XCTAssertTrue(item("certificateTrust").waitForExistence(timeout: 20), "asked again")
        item("certificateTrust").tap()
        expect("Port 14881")
        XCTAssertFalse(item("websiteAddress").label.contains("Unverschlüsselt"))
        link("Anmelden")
        expect("Angemeldet geblieben")
        shot("page-dark")
        item("closeBrowser").tap()

        open("Live TLS")
        expect("Angemeldet geblieben")
        item("websiteMenu").tap()
        app.buttons["Website-Daten löschen"].firstMatch.tap()
        shot("clear")
        app.buttons.matching(NSPredicate(format: "label == 'Website-Daten löschen'")).firstMatch.tap()
        expect("Nicht angemeldet")
        item("closeBrowser").tap()

        open("Live ohne Prüfung")
        expect("Port 14881")
        XCTAssertFalse(item("certificateTrust").exists)
        expect("Nicht angemeldet")
    }

    /// The saved login answers the website itself (also over http, that is what was saved); another server it leads to gets nothing: the person is asked.
    func test4SavedLogin() throws {
        try launch()
        let before = seen()
        open("Live Klartext Basic")
        expect("Port 14882")
        XCTAssertFalse(app.secureTextFields["credentialPassword"].exists)
        item("closeBrowser").tap()
        open("Live Basic")
        expect("Port 14883")
        XCTAssertGreaterThan(seen()["14883"] ?? 0, before["14883"] ?? 0)

        item("closeBrowser").tap()

        // the page goes to another port: a question without the saved name, and the saved login stays here
        let other = seen()["14882"] ?? 0
        open("Live Weiter")
        XCTAssertTrue(app.secureTextFields["credentialPassword"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertNotEqual(app.textFields["credentialUser"].value as? String, "demo")
        XCTAssertTrue(item("credentialUnencrypted").exists)
        XCTAssertFalse(item("credentialRemember").exists)
        app.buttons["credentialCancel"].tap()
        expect("Kein Zutritt")
        XCTAssertEqual(seen()["14882"] ?? 0, other)
        item("closeBrowser").tap()

        // the same over https: the sheet names who asks, never the app
        open("Live Umleitung TLS")
        XCTAssertTrue(app.secureTextFields["credentialPassword"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertEqual(item("credentialOtherWebsite").label, "„\(host):14883“ fragt nach dieser Anmeldung, nicht „\(host):14881“.")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'MatGate fragt'")).firstMatch.exists)
        shot("sign-in-other")
        app.buttons["credentialCancel"].tap()
    }

    /// No password saved: asked, refused, asked again, signed in with Digest – after a pause longer than a request waits; the other parts of the page come too.
    func test5AsksForTheLogin() throws {
        try launch("dark")
        open("Live Digest")
        XCTAssertTrue(app.secureTextFields["credentialPassword"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertEqual(app.textFields["credentialUser"].value as? String, "demo")
        XCTAssertFalse(item("credentialUnencrypted").exists)
        shot("sign-in")
        signIn(nil, "falsch")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Die Anmeldung wurde abgelehnt'")).firstMatch.waitForExistence(timeout: 20), "asked again\n" + app.debugDescription)
        shot("sign-in-refused")
        sleep(70)
        signIn(nil, password)
        expect("Port 14884")
        link("Seite zwei")
        expect("Die zweite Seite")
        XCTAssertFalse(app.secureTextFields["credentialPassword"].exists, "once while it is open")
        item("closeBrowser").tap()
        open("Live Digest")
        signIn(nil, password, remember: true)
        expect("Port 14884")
        item("closeBrowser").tap()
        open("Live Digest")
        expect("Port 14884")
        XCTAssertFalse(app.secureTextFields["credentialPassword"].exists, "kept")
    }

    /// An address typed on Home, with a redirect to another server that wants a password: asked with the warning; "Abbrechen" shows the page.
    func test6AddressTyped() throws {
        try launch()
        let before = seen()["14882"] ?? 0
        item("home.kind.rdp").tap()
        let address = app.textFields["quick.address"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.typeText("http://\(host):14880/weiter?nach=http://\(host):14882/")
        XCTAssertEqual(item("connectionProtocol").value as? String, "Website", "the address says it")
        shot("quick")
        app.buttons["quick.connect"].tap()
        XCTAssertTrue(app.secureTextFields["credentialPassword"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(item("credentialUnencrypted").exists)
        XCTAssertFalse(item("credentialRemember").exists, "nothing to keep it with")
        shot("sign-in-http")
        item("credentialCancel").tap()
        expect("Kein Zutritt")
        XCTAssertEqual(seen()["14882"] ?? 0, before)
        item("reloadWebsite").tap()
        XCTAssertTrue(app.secureTextFields["credentialPassword"].waitForExistence(timeout: 20), "reloading asks again")
        item("credentialCancel").tap()
        item("closeBrowser").tap()
        XCTAssertTrue(item("closeBrowser").waitForNonExistence(timeout: 5))
    }

    /// A refused login is never sent again by itself: reloading asks, and a wrong password costs one try however often the page is loaded.
    func test8RefusedIsNotSentAgain() throws {
        try launch()
        open("Live Digest")
        signIn(nil, "falsch", remember: true)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Die Anmeldung wurde abgelehnt'")).firstMatch.waitForExistence(timeout: 20))
        app.buttons["credentialCancel"].tap()
        expect("Kein Zutritt")
        let before = seen()["14884"] ?? 0
        for _ in 0..<3 {
            item("reloadWebsite").tap()
            XCTAssertTrue(app.secureTextFields["credentialPassword"].waitForExistence(timeout: 20), "asked, not sent")
            XCTAssertEqual(app.textFields["credentialUser"].value as? String, "demo")
            app.buttons["credentialCancel"].tap()
            expect("Kein Zutritt")
        }
        XCTAssertEqual(seen()["14884"] ?? 0, before)
        item("reloadWebsite").tap()
        signIn(nil, password)
        expect("Port 14884")
        // still open: loaded again without a question
        item("reloadWebsite").tap()
        sleep(3)
        expect("Port 14884")
        XCTAssertFalse(app.secureTextFields["credentialPassword"].exists)
    }

    func test9NTLM() throws {
        try launch()
        open("Live NTLM")
        expect("Port 14886")
        XCTAssertFalse(app.secureTextFields["credentialPassword"].exists)
    }

    /// `MATGATE_LIVE_PROXMOX=https://<host>:8006/`, led to port 14885 of the test website: the page is opened with the ticket.
    func testAProxmoxOpensSignedIn() throws {
        guard environment["MATGATE_LIVE_PROXMOX"] != nil else { throw XCTSkip("no address") }
        try launch()
        open("Live Proxmox")
        expect("Mit Ticket")
    }

    /// `MATGATE_LIVE_WEB_URL`: http or a certificate of its own on a full name of the internet – only the web view may (App Transport Security).
    func test7FullName() throws {
        guard environment["MATGATE_LIVE_WEB_URL"] != nil else { throw XCTSkip("no address") }
        try launch(live: false)
        open("Live URL")
        XCTAssertTrue(app.webViews.staticTexts.firstMatch.waitForExistence(timeout: 30), "\(item("website").value ?? "-")\n" + app.debugDescription)
        XCTAssertFalse(item("websiteRetry").exists)
        shot("full-name")
    }

    /// A picture of a website kept in the photos from its menu: without the sentence for iOS's question the app ended there. Needs no server.
    func test10APictureIntoThePhotos() throws {
        let site = try TestWebsite()
        try launch(live: false, url: "http://127.0.0.1:\(site.port)/bild")
        open("Live URL")
        let picture = app.webViews.images.firstMatch
        XCTAssertTrue(picture.waitForExistence(timeout: 20), app.debugDescription)
        picture.press(forDuration: 1.5)
        let save = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Fotos'")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 10), app.debugDescription)
        shot("picture-menu")
        save.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if springboard.alerts.firstMatch.waitForExistence(timeout: 8) {
            shot("picture-question")
            XCTAssertTrue(springboard.alerts.staticTexts["MatGate sichert ein Bild einer Website in deinen Fotos, wenn du es möchtest."].exists, springboard.alerts.firstMatch.debugDescription)
            let buttons = springboard.alerts.buttons
            (buttons["Erlauben"].firstMatch.exists ? buttons["Erlauben"].firstMatch : buttons.element(boundBy: buttons.count - 1)).tap()
        }
        sleep(3)
        XCTAssertEqual(app.state, .runningForeground, "the app goes on")
        XCTAssertTrue(picture.isHittable)
    }

    /// How many requests with a login each port of the test website got.
    private func seen() -> [String: Int] {
        let done = expectation(description: "seen")
        var result: [String: Int] = [:]
        URLSession.shared.dataTask(with: URL(string: "http://\(host):14880/gesehen")!) { data, _, _ in
            result = data.flatMap { try? JSONDecoder().decode([String: Int].self, from: $0) } ?? [:]
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 10)
        return result
    }
}
