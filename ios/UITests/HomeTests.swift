import XCTest

/// Home and "Liste | Kacheln" (with the invented data of the demo).
final class HomeTests: XCTestCase {
    private var app: XCUIApplication!

    private func item(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func shot(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"] else { return }
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(device)-\(name).png"))
    }

    private func launch(_ appearance: String, first: Bool = false) {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE"]
        app.launchEnvironment[first ? "MATGATE_RESET" : "MATGATE_DEMO"] = "1"
        app.launchEnvironment["MATGATE_APPEARANCE"] = appearance
        app.launchEnvironment["MATGATE_NO_BROWSER"] = "1"
        app.launch(for: self)
        // the iPad with its sidebar
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
    }

    /// Home is first: favourites and what was used last as tiles; the long press offers the actions of that tile; a tap opens it.
    func test1Home() {
        launch("light")
        let anna = app.buttons.matching(identifier: "connection").matching(NSPredicate(format: "label CONTAINS 'Arbeitsplatz Anna'")).firstMatch
        XCTAssertTrue(anna.waitForExistence(timeout: 30), "a favourite")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Guten' AND label ENDSWITH ', Anna'")).firstMatch.exists, "a greeting by name")
        XCTAssertTrue(app.staticTexts["Zuletzt"].exists)
        let second = app.buttons.matching(identifier: "connection").matching(NSPredicate(format: "label CONTAINS 'Mediacenter'")).firstMatch
        XCTAssertEqual(anna.frame.minY, second.frame.minY, accuracy: 2, "tiles stand side by side")
        shot("home-light")

        second.press(forDuration: 1.2)
        let edit = app.buttons["Bearbeiten"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5), "the menu of a tile")
        shot("home-menu")
        edit.tap()
        XCTAssertTrue(app.textFields["connectionName"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.textFields["connectionName"].value as? String, "Mediacenter", "the menu belongs to the tile pressed")
        app.buttons["cancelConnection"].tap()

        anna.tap()
        XCTAssertTrue(item("sessionScreen").waitForExistence(timeout: 20), "one tap opens")
    }

    /// "+" on Home is a new connection and nothing else; an open session stands on Home as a card with its picture.
    func test3PlusAndOpenSessions() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the phone's Home")
        launch("light")
        XCTAssertTrue(item("add").waitForExistence(timeout: 30))
        item("add").tap()
        XCTAssertTrue(app.textFields["connectionName"].waitForExistence(timeout: 10), "the form at once, no menu")
        app.buttons["cancelConnection"].tap()

        app.buttons.matching(identifier: "connection").matching(NSPredicate(format: "label CONTAINS 'Arbeitsplatz Anna'")).firstMatch.tap()
        XCTAssertTrue(item("bar.menu").waitForExistence(timeout: 20))
        sleep(2)
        XCTAssertEqual(item("switchSession").value as? String, "1", "the number is there from the first session on, folded")
        item("switchSession").tap()
        XCTAssertTrue(item("sessions.new").waitForExistence(timeout: 5))
        sleep(2)
        shot("cards-one")
        item("sessions.new").tap()
        let card = item("session")
        XCTAssertTrue(card.waitForExistence(timeout: 10), "back on Home, the session is a card there")
        sleep(3)
        shot("home-open")
        card.press(forDuration: 1.2)
        let end = app.buttons["Trennen"].firstMatch
        XCTAssertTrue(end.waitForExistence(timeout: 5), "a long press offers to end it")
        end.tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 5))
    }

    /// The field: a word finds what is saved, an address connects with the kind one takes, a chip asks for the address.
    func test5Field() {
        launch("light")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 30))
        field.tap()
        field.typeText("pi")
        XCTAssertTrue(app.buttons.matching(identifier: "connection").matching(NSPredicate(format: "label CONTAINS 'Raspberry Pi'")).firstMatch.waitForExistence(timeout: 5))
        sleep(1)
        shot("home-search")
        field.typeText(XCUIKeyboardKey.delete.rawValue + XCUIKeyboardKey.delete.rawValue + "10.0.0.5")
        let ways = app.buttons.matching(identifier: "home.connect")
        XCTAssertTrue(ways.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(ways.count, 5, "as many kinds as Matgate's page offers")
        sleep(1)
        shot("home-address")
        for name in ["Abbrechen", "Schließen"] where app.buttons[name].firstMatch.exists { app.buttons[name].firstMatch.tap(); break }
        // the iPad's field has no "Abbrechen": emptied, the page is back
        if !item("home.kind.vnc").waitForExistence(timeout: 2) { field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 8)) }
        let chip = item("home.kind.vnc")
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        chip.tap()
        let address = app.textFields["quick.address"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["quick.connect"].isEnabled, "no address yet")
        address.typeText("10.0.0.6")
        XCTAssertTrue(app.buttons["quick.connect"].isEnabled)
        sleep(1)
        shot("home-quick")
        app.buttons["quick.connect"].tap()
        XCTAssertTrue(item("sessionScreen").waitForExistence(timeout: 20), "it opens")
    }

    /// The settings: one list of servers, one page for each.
    func test4Servers() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the phone's settings")
        launch("light")
        XCTAssertTrue(app.tabBars.buttons["Einstellungen"].waitForExistence(timeout: 30))
        sleep(1)
        app.tabBars.buttons["Einstellungen"].tap()
        sleep(1)
        shot("settings-servers")
        let rows = app.descendants(matching: .any).matching(identifier: "serverRow")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(rows.count, 2, "the MatGate and the MatDesk in one list")
        rows.element(boundBy: 0).tap()
        XCTAssertTrue(item("server.remove").waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["server.desk.signIn"].exists, "a MatGate offers its remote support")
        sleep(1)
        shot("server-page")
        app.navigationBars.buttons.firstMatch.tap()
        item("addServer").tap()
        XCTAssertTrue(app.textFields["server"].waitForExistence(timeout: 5))
        sleep(1)
        shot("server-add")
    }

    /// The maker's pages in the settings, on a first start (no account, no server): each opens in Safari. In both appearances.
    func test6MakerPages() {
        for appearance in ["light", "dark"] {
            launch(appearance, first: true)
            let start = app.buttons["startLocal"]
            XCTAssertTrue(start.waitForExistence(timeout: 30))
            start.tap()
            let pad = item("sidebar.settings"), phone = app.tabBars.buttons["Einstellungen"]
            XCTAssertTrue(pad.waitForExistence(timeout: 5) || phone.waitForExistence(timeout: 5))
            (pad.exists ? pad : phone).tap()
            XCTAssertTrue(item("appHeader").waitForExistence(timeout: 5))
            let last = item("licences")
            for _ in 0..<8 where !(last.exists && last.isHittable) { app.swipeUp() }
            app.swipeUp()
            sleep(1)
            shot("settings-about-\(appearance)")
            let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
            for (link, name) in [("privacyPolicy", "Datenschutzerklärung"), ("help", "Hilfe und Support"), ("imprint", "Impressum")] {
                XCTAssertEqual(item(link).label, name)
                XCTAssertTrue(item(link).isHittable, link)
                guard appearance == "light" else { continue }
                item(link).tap()
                XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 20), "\(link) opens")
                // the page itself is for the eye: the simulator's Safari does not let a test read it, and its first start takes a while
                sleep(link == "privacyPolicy" ? 15 : 4)
                shot("page-\(link)")
                app.activate()
                XCTAssertTrue(item(link).waitForExistence(timeout: 10))
                sleep(1)
            }
        }
    }

    /// The library: a list, then tiles, and back.
    func test2Library() {
        launch("dark")
        XCTAssertTrue(item("connection").waitForExistence(timeout: 30))
        shot("home-dark")
        if app.tabBars.buttons["Verbindungen"].exists {
            app.tabBars.buttons["Verbindungen"].tap()
        } else {
            item("sidebar.own").tap()
        }
        XCTAssertTrue(item("viewSwitch").waitForExistence(timeout: 10))
        sleep(1)
        shot("library-list")
        app.buttons["Als Kacheln zeigen"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Als Liste zeigen"].firstMatch.waitForExistence(timeout: 5))
        sleep(1)
        shot("library-tiles")
        let tile = item("connection")
        XCTAssertLessThan(tile.frame.width, app.windows.firstMatch.frame.width * 0.6, "a tile")
        app.buttons["Als Liste zeigen"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Als Kacheln zeigen"].firstMatch.waitForExistence(timeout: 5))
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        // a folder folds in place
        let office = app.descendants(matching: .any).matching(identifier: "folder").matching(NSPredicate(format: "label == 'Büro'")).firstMatch
        let ledger = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Buchhaltung'")).firstMatch
        for _ in 0..<4 where !(office.exists && office.isHittable && ledger.exists) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(office.exists, "the folder is a group of the list")
        XCTAssertTrue(ledger.waitForExistence(timeout: 5))
        office.tap()
        XCTAssertTrue(ledger.waitForNonExistence(timeout: 5), "folded")
        sleep(1)
        shot("library-folded")
        office.tap()
        XCTAssertTrue(ledger.waitForExistence(timeout: 5), "and back")
    }
}
