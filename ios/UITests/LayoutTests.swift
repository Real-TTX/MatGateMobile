import MatTestSupport
import XCTest

/// Every page of the app, on the phone and on the iPad, at its top and with its rows scrolled under the bar: no two controls lie over one another, none is cut off
/// at the edge, nothing of a row shows between the buttons of the bar (user 26.12.2026, first in MatDo: "teilweise sind die buttons in der ios app übereinander
/// oder an der falschen stelle"). What is wrong is said by `LayoutCheck`; all of it at the end, not only the first.
final class LayoutTests: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var wrong: [String] = []
    private var prefix = ""

    override func setUp() {
        continueAfterFailure = true
        wrong = []
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(wrong.isEmpty, "\n" + wrong.joined(separator: "\n"))
    }

    // each a start of its own: together they would take longer than a test may on a busy Mac
    func test1Home() { home("a", Self.usual) }
    func test2Library() { library("a", Self.usual) }
    func test3Forms() { forms("a", Self.usual) }
    func test4Desk() { desk("a", Self.usual) }
    func test5Settings() { settings("a", Self.usual) }
    func test6Database() { database("a", Self.usual) }
    func test7Session() { session("a", Self.usual) }
    func test8Questions() { questions("a", Self.usual) }
    func test9LongName() { longName("a", Self.usual) }
    func test10OpenSessions() { openSessions("a", Self.usual) }
    func test11HomeLargeLetters() { home("b", Self.large) }
    func test12LibraryLargeLetters() { library("b", Self.large) }
    func test13FormsLargeLetters() { forms("b", Self.large) }
    func test14DeskLargeLetters() { desk("b", Self.large) }
    func test15SettingsLargeLetters() { settings("b", Self.large) }
    func test16DatabaseLargeLetters() { database("b", Self.large) }
    func test17SessionLargeLetters() { session("b", Self.large) }
    func test18QuestionsLargeLetters() { questions("b", Self.large) }

    func test19LongNameLargeLetters() { longName("b", Self.large) }
    func test20OpenSessionsLargeLetters() { openSessions("b", Self.large) }
    func test21Files() { files("a", Self.usual) }
    func test22FilesLargeLetters() { files("b", Self.large) }
    func test23ServerForms() { serverForms("a", Self.usual) }
    func test24ServerFormsLargeLetters() { serverForms("b", Self.large) }

    private static let usual = "UICTContentSizeCategoryL", large = "UICTContentSizeCategoryAccessibilityM"

    private func launch(_ size: String, more: [String: String] = [:], first: String = "add") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE", "-UIPreferredContentSizeCategoryName", size]
        for (name, value) in ["MATGATE_DEMO": "1", "MATGATE_NO_BROWSER": "1", "MATGATE_APPEARANCE": environment["MATGATE_APPEARANCE"] ?? "light"] {
            app.launchEnvironment[name] = value
        }
        for (name, value) in more { app.launchEnvironment[name] = value }
        app.launch(for: self)
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        XCTAssertTrue(item(app, first).waitForExistence(timeout: 30))
        sleep(1)
        return app
    }

    // MARK: the pages

    private func home(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size)
        look(app, "10-home")
        let field = app.searchFields.firstMatch
        for _ in 0..<4 where !(field.exists && field.isHittable) { app.swipeDown() }
        field.tap()
        field.typeText("10.0.0.5")
        look(app, "11-home-address", steps: 1)
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 8) + "pi")
        look(app, "12-home-search", steps: 1)
    }

    private func library(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size)
        connections(app)
        look(app, "15-library")
        toTop(app, app.buttons["Als Kacheln zeigen"].firstMatch)
        app.buttons["Als Kacheln zeigen"].firstMatch.tap()
        sleep(1)
        look(app, "16-tiles", steps: 2)
        toTop(app, app.buttons["Als Liste zeigen"].firstMatch)
        app.buttons["Als Liste zeigen"].firstMatch.tap()
        if isPad {
            item(app, "sidebar.matgate").tap()
            look(app, "17-matgate")
        }
    }

    private func forms(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size)
        item(app, "add").tap()
        XCTAssertTrue(app.textFields["connectionName"].waitForExistence(timeout: 10))
        look(app, "20-connection")
        app.buttons["cancelConnection"].firstMatch.tap()
        XCTAssertTrue(app.textFields["connectionName"].waitForNonExistence(timeout: 5))
        sleep(1)

        // SSH has a section more
        connections(app)
        item(app, "connection").press(forDuration: 1.2)
        let edit = app.buttons["Bearbeiten"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        look(app, "21-menu", steps: 1)
        edit.tap()
        XCTAssertTrue(app.textFields["connectionName"].waitForExistence(timeout: 10))
        look(app, "22-edit", steps: 2)
        app.buttons["cancelConnection"].firstMatch.tap()
    }

    /// The form for the connections that live on a MatGate server, new and changed, and the question before one goes.
    private func serverForms(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size)
        if isPad { item(app, "sidebar.matgate").tap() } else { connections(app) }
        let add = item(app, isPad ? "add" : "matgate.add")
        reach(app, add)
        look(app, "23-server", steps: 1)
        add.tap()
        XCTAssertTrue(app.textFields["connectionName"].waitForExistence(timeout: 10))
        look(app, "24-new-on-server")
        app.buttons["cancelConnection"].firstMatch.tap()
        XCTAssertTrue(app.textFields["connectionName"].waitForNonExistence(timeout: 5))
        sleep(1)

        // one that Anna may change and delete; the iPad shows a server folder by folder
        if isPad { app.staticTexts.matching(NSPredicate(format: "label == 'Server'")).allElementsBoundByIndex.last { $0.isHittable }?.tap() }
        let row = app.buttons.matching(identifier: "connection").matching(NSPredicate(format: "label CONTAINS 'Dateiserver'")).firstMatch
        reach(app, row)
        row.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Bearbeiten"].firstMatch.waitForExistence(timeout: 5))
        look(app, "25-menu", steps: 1)
        app.buttons["Bearbeiten"].firstMatch.tap()
        XCTAssertTrue(app.textFields["connectionName"].waitForExistence(timeout: 10))
        look(app, "26-edit-on-server")
        app.buttons["cancelConnection"].firstMatch.tap()
        XCTAssertTrue(app.textFields["connectionName"].waitForNonExistence(timeout: 5))
        sleep(1)
        reach(app, row)
        row.press(forDuration: 1.2)
        app.buttons["Löschen"].firstMatch.tap()
        XCTAssertTrue(app.alerts.buttons["Abbrechen"].firstMatch.waitForExistence(timeout: 5), "a question with a way back")
        look(app, "27-delete-on-server", steps: 1)
        app.alerts.buttons["Abbrechen"].firstMatch.tap()
    }

    /// The remote support of a desk server: its pages from the library.
    private func desk(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size)
        if !isPad { connections(app) }
        let pages = [("connect", "Neue Verbindung"), ("queue", "Warteschlange"), ("invites", "Einladungen"), ("computers", "Meine Computer")]
        for (index, (page, title)) in pages.enumerated() {
            // the iPad's sidebar has them by their names
            let row = isPad ? app.staticTexts[title].firstMatch : item(app, "desk." + page)
            reach(app, row, x: isPad ? 0.13 : 0.5)
            guard row.exists else { XCTFail("no \(page)"); continue }
            row.tap()
            look(app, "3\(index)-desk-\(page)", steps: 2)
            if !isPad { app.navigationBars.buttons.firstMatch.tap() }
            sleep(1)
        }
    }

    private func settings(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size)
        openSettings(app)
        look(app, "40-settings")
        toTop(app, item(app, "serverRow"))
        let server = item(app, "serverRow")
        reach(app, server)
        server.tap()
        sleep(1)
        look(app, "41-server", steps: 2)
        back(app)
        reach(app, item(app, "addServer"))
        item(app, "addServer").tap()
        XCTAssertTrue(app.textFields["server"].waitForExistence(timeout: 5))
        look(app, "42-add-server", steps: 1)
        app.buttons["Abbrechen"].firstMatch.tap()
        sleep(1)
        for (index, page) in ["knownHosts", "licences"].enumerated() {
            let row = item(app, page)
            reach(app, row)
            guard row.exists else { XCTFail("no \(page)"); continue }
            row.tap()
            look(app, "4\(index + 3)-\(page)", steps: 2)
            back(app)
        }
    }

    private func database(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size)
        if isPad { item(app, "sidebar.matgate").tap() } else { connections(app) }
        let shop = app.staticTexts["Warenwirtschaft"].firstMatch
        reach(app, shop)
        shop.tap()
        XCTAssertTrue(app.staticTexts["shop"].firstMatch.waitForExistence(timeout: 10))
        look(app, "50-databases", steps: 1)
        app.staticTexts["shop"].firstMatch.tap()
        let table = app.staticTexts["kunden"].firstMatch
        XCTAssertTrue(table.waitForExistence(timeout: 10))
        look(app, "51-tables", steps: 2)
        toTop(app, table)
        table.tap()
        XCTAssertTrue(item(app, "dbRow").waitForExistence(timeout: 10))
        look(app, "52-rows", steps: 2)
        item(app, "dbRow").tap()
        XCTAssertTrue(app.buttons["Fertig"].firstMatch.waitForExistence(timeout: 5))
        look(app, "53-row", steps: 2)
        app.buttons["Fertig"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Fertig"].firstMatch.waitForNonExistence(timeout: 5))
        sleep(1)
        back(app)
        if !item(app, "openQuery").waitForExistence(timeout: 5) { look(app, "53-missing", steps: 1) }
        item(app, "openQuery").tap()
        let editor = item(app, "sqlEditor")
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("select name, ort\nfrom kunden\nwhere ort = 'Berlin'\norder by name")
        look(app, "54-query", steps: 1)
        item(app, "runQuery").tap()
        XCTAssertTrue(item(app, "querySummary").waitForExistence(timeout: 10))
        look(app, "55-result", steps: 1)
    }

    /// The bar of a session is measured by `BarButtonsTests`; here what lies beside it: the panels, upright and across.
    private func session(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size)
        item(app, "connection").tap()
        XCTAssertTrue(item(app, "sessionScreen").waitForExistence(timeout: 20))
        sleep(4)
        look(app, "60-session", steps: 1)
        unfold(app)
        look(app, "61-bar", steps: 1)
        press(app, "bar.keys")
        XCTAssertTrue(item(app, "keyPanel").waitForExistence(timeout: 5))
        look(app, "62-keys", steps: 1)
        item(app, "panel.close").tap()
        press(app, "display")
        XCTAssertTrue(item(app, "resolution").waitForExistence(timeout: 5))
        look(app, "63-display", steps: 1)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap()
        sleep(1)
        press(app, "bar.clipboard")
        XCTAssertTrue(item(app, "clip.close").waitForExistence(timeout: 5))
        look(app, "64-clipboard", steps: 1)
        item(app, "clip.close").tap()
        sleep(1)
        XCUIDevice.shared.orientation = isPad ? .portrait : .landscapeLeft
        sleep(3)
        unfold(app)
        look(app, "65-turned", steps: 1)
    }

    /// The open sessions: cards, each with a way to end it.
    private func openSessions(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size)
        // on the iPad XCUITest waits a minute at every step here: it never sees the page idle
        for _ in 0..<(isPad ? 1 : 2) {
            // back from a session the list still makes room for the open one: a tap can meet the gap
            for _ in 0..<3 where !item(app, "sessionScreen").exists {
                item(app, "connection").tap()
                _ = item(app, "sessionScreen").waitForExistence(timeout: 10)
            }
            XCTAssertTrue(item(app, "sessionScreen").exists)
            sleep(3)
            if isPad { item(app, "toHome").tap() } else { press(app, "toLibrary") }
            sleep(2)
        }
        look(app, "85-home-open", steps: 2)
        guard !isPad else { return }
        app.tabBars.buttons["Sitzungen"].tap()
        XCTAssertTrue(item(app, "session").waitForExistence(timeout: 5))
        look(app, "86-sessions", steps: 2)
    }

    /// The files of a connection on the invented tree: a folder, its files chosen, the sheets, and what is on its way.
    private func files(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size, more: ["MATGATE_FILES_DEMO": "1", "MATGATE_FILES_SLOW": "1"], first: "file-Notizen.txt")
        func file(_ name: String) -> XCUIElement { item(app, "file-" + name) }
        func menu(_ name: String, _ entry: String) {
            reach(app, file(name))
            file(name).press(forDuration: 1.2)
            XCTAssertTrue(app.buttons[entry].firstMatch.waitForExistence(timeout: 5), entry)
            app.buttons[entry].firstMatch.tap()
        }

        look(app, "90-files")
        toTop(app, file("Dokumente"))
        item(app, "filesAdd").tap()
        XCTAssertTrue(item(app, "filesNewFolder").waitForExistence(timeout: 5))
        look(app, "91-files-add", steps: 1)
        item(app, "filesNewFolder").tap()
        XCTAssertTrue(app.textFields["fileName"].waitForExistence(timeout: 5))
        app.textFields["fileName"].typeText("Notizen.txt")
        app.buttons["fileNameSend"].tap()
        XCTAssertTrue(item(app, "fileNameProblem").waitForExistence(timeout: 5))
        look(app, "92-files-name", steps: 1)
        app.buttons["Abbrechen"].firstMatch.tap()
        sleep(1)

        item(app, "filesMore").tap()
        XCTAssertTrue(item(app, "filesSelect").waitForExistence(timeout: 5))
        look(app, "93-files-more", steps: 1)
        item(app, "filesSelect").tap()
        XCTAssertTrue(item(app, "filesSelectDone").waitForExistence(timeout: 5))
        reach(app, file("Notizen.txt"))
        file("Notizen.txt").tap()
        look(app, "94-files-chosen", steps: 2)
        item(app, "filesMove").tap()
        XCTAssertTrue(item(app, "folder-Dokumente").waitForExistence(timeout: 5))
        look(app, "95-files-chooser", steps: 1)
        app.buttons["Abbrechen"].firstMatch.tap()
        sleep(1)
        XCTAssertTrue(item(app, "filesSelectDone").waitForNonExistence(timeout: 5)) // the choice ended with the sheet

        menu("Notizen.txt", "Löschen")
        XCTAssertTrue(app.alerts.buttons["Abbrechen"].firstMatch.waitForExistence(timeout: 5))
        look(app, "96-files-delete", steps: 1)
        app.alerts.buttons["Abbrechen"].firstMatch.tap()
        menu("Notizen.txt", "Info")
        XCTAssertTrue(item(app, "fileInfoDone").waitForExistence(timeout: 5))
        look(app, "97-files-info", steps: 1)
        item(app, "fileInfoDone").tap()
        sleep(1)

        reach(app, file("Backup.vbk"))
        file("Backup.vbk").tap()
        XCTAssertTrue(item(app, "filesTransfers").waitForExistence(timeout: 5))
        look(app, "98-files-progress", steps: 1)
        XCTAssertTrue(item(app, "previewDone").waitForExistence(timeout: 60))
        look(app, "99-files-preview", steps: 1)
        item(app, "previewDone").tap()
    }

    /// A question is in the middle with its own way back, whatever it was asked from.
    private func questions(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size)
        func ask(_ name: String) {
            let no = app.alerts.buttons["Abbrechen"].firstMatch
            XCTAssertTrue(no.waitForExistence(timeout: 5), "\(name): a question with a way back")
            look(app, name, steps: 1)
            if no.exists { no.tap() }
            sleep(1)
        }

        connections(app)
        item(app, "connection").press(forDuration: 1.2)
        app.buttons["Löschen"].firstMatch.tap()
        ask("70-delete-connection")

        openSettings(app)
        let server = item(app, "serverRow")
        reach(app, server)
        server.tap()
        sleep(1)
        reach(app, item(app, "server.remove"))
        item(app, "server.remove").tap()
        ask("71-remove-server")
        let out = item(app, "server.signOut")
        if out.exists {
            out.tap()
            ask("72-sign-out")
        }
    }

    /// Servers bear the name somebody gave them, often their address: its pages keep their buttons.
    private func longName(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let name = "matgate.buero-mustermann.example.com"
        let app = launch(size, more: ["MATGATE_DEMO_NAME": name])
        if isPad {
            item(app, "sidebar.matgate").tap()
            XCTAssertTrue(item(app, "viewSwitch").waitForExistence(timeout: 5))
        } else {
            connections(app)
            reach(app, app.staticTexts[name].firstMatch)
        }
        look(app, "80-library", steps: 1)
        XCTAssertTrue(item(app, "viewSwitch").exists, "beside a long name the button has room in the bar")
        openSettings(app)
        let server = item(app, "serverRow")
        reach(app, server)
        look(app, "81-settings", steps: 1)
        server.tap()
        sleep(1)
        look(app, "82-server", steps: 2)
    }

    // MARK: helpers

    private func item(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func connections(_ app: XCUIApplication) {
        if isPad { item(app, "sidebar.own").tap() } else { app.tabBars.buttons["Verbindungen"].tap() }
        XCTAssertTrue(item(app, "viewSwitch").waitForExistence(timeout: 10))
        sleep(1)
    }

    private func openSettings(_ app: XCUIApplication) {
        if isPad { item(app, "sidebar.settings").tap() } else { app.tabBars.buttons["Einstellungen"].tap() }
        XCTAssertTrue(item(app, "appHeader").waitForExistence(timeout: 10))
        sleep(1)
    }

    private func back(_ app: XCUIApplication) {
        // more than one page has a bar: the sheet of the settings and the page under it, a database and the library it covers
        let ways = app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex
        (ways.last { $0.isHittable } ?? app.navigationBars.firstMatch.buttons.firstMatch).tap()
        sleep(1)
    }

    /// Draws the page down until the element stands clear below the bar (or is in it) – not further: a sheet would close.
    private func toTop(_ app: XCUIApplication, _ element: XCUIElement) {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: isPad ? 0.6 : 0.5, dy: 0.35)), bar = isPad ? 75.0...165.0 : 100.0...130.0
        for _ in 0..<12 where !(element.exists && element.isHittable && !bar.contains(element.frame.minY)) { from.press(forDuration: 0.02, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 400)), withVelocity: .fast, thenHoldForDuration: 0) }
        sleep(1)
    }

    /// Draws the page up until the element stands clear of the bars.
    private func reach(_ app: XCUIApplication, _ element: XCUIElement, x: CGFloat = 0.5) {
        let height = app.windows.firstMatch.frame.height
        _ = element.waitForExistence(timeout: 2)
        for _ in 0..<18 where !(element.exists && element.isHittable && element.frame.maxY < height * 0.86) {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.6))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -height * 0.3)), withVelocity: .slow, thenHoldForDuration: 0.2)
        }
    }

    /// The bar of a session folds itself.
    private func unfold(_ app: XCUIApplication) {
        let end = item(app, "disconnect"), menu = item(app, "bar.menu")
        for _ in 0..<3 where !(end.exists && end.isHittable) {
            if menu.exists, menu.isHittable { menu.tap() }
            _ = end.waitForExistence(timeout: 3)
        }
    }

    /// A button of the session's bar: it folds by itself after a while, also between a look and a tap.
    private func press(_ app: XCUIApplication, _ id: String) {
        for _ in 0..<4 {
            unfold(app)
            let button = item(app, id)
            if button.exists, button.isHittable { button.tap(); return }
        }
        XCTFail("\(id) cannot be reached")
    }

    /// The page as it opens, a little scrolled (the rows under the bar) and at its end.
    private func look(_ app: XCUIApplication, _ name: String, steps: Int = 3) {
        sleep(1)
        check(app, name)
        guard steps > 1 else { return }
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: isPad ? 0.6 : 0.5, dy: 0.62))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -150)), withVelocity: .slow, thenHoldForDuration: 0.3)
        sleep(1)
        check(app, name + "-scrolled")
        guard steps > 2 else { return }
        for _ in 0..<3 { from.press(forDuration: 0.02, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -420)), withVelocity: .fast, thenHoldForDuration: 0) }
        sleep(1)
        check(app, name + "-end")
    }

    private func check(_ app: XCUIApplication, _ name: String) {
        let name = "\(isPad ? "ipad-" : "")\(environment["MATGATE_APPEARANCE"] == "dark" ? "dark-" : "")\(prefix)\(name)"
        let picture = XCUIScreen.main.screenshot()
        if let folder = environment["SCREENSHOT_DIR"], !folder.isEmpty {
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try? IPadScreenshotCase.upright(picture).write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
            LayoutCheck.write(app, name, to: folder)
        }
        guard let findings = try? LayoutCheck.findings(in: app) else { return XCTFail("\(name): no snapshot") }
        // the picture of the other computer takes the keys, so it counts as a field: the panels lie over it on purpose; the x of an open session has its own corner of the card
        wrong += findings.filter { $0.isWrong && !$0.what.contains("sessionScreen|") && !$0.what.contains("closeSession|") }.map { "\(name) – \($0)" }
    }
}
