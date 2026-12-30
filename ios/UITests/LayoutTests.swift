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
    func test25Kinds() { kinds("a", Self.usual) }
    func test26KindsLargeLetters() { kinds("b", Self.large) }
    func test27DatabaseKinds() { databaseKinds("a", Self.usual) }
    func test28DatabaseKindsLargeLetters() { databaseKinds("b", Self.large) }
    func test29DatabaseQuestions() { databaseQuestions("a", Self.usual) }
    func test30DatabaseQuestionsLargeLetters() { databaseQuestions("b", Self.large) }
    func test31OwnDatabase() { ownDatabase("a", Self.usual) }
    func test32OwnDatabaseLargeLetters() { ownDatabase("b", Self.large) }
    func test33Statements() { statements("a", Self.usual) }
    func test34StatementsLargeLetters() { statements("b", Self.large) }
    func test35Website() throws { try website("a", Self.usual) }
    func test36WebsiteLargeLetters() throws { try website("b", Self.large) }
    func test37TerminalQuestions() { terminalQuestions("a", Self.usual) }
    func test38TerminalQuestionsLargeLetters() { terminalQuestions("b", Self.large) }
    func test39Agent() { agent("a", Self.usual) }
    func test40AgentLargeLetters() { agent("b", Self.large) }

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
        toTop(app, app.buttons["Als Kacheln zeigen"].firstMatch, inBar: true)
        app.buttons["Als Kacheln zeigen"].firstMatch.tap()
        sleep(1)
        look(app, "16-tiles", steps: 2)
        toTop(app, app.buttons["Als Liste zeigen"].firstMatch, inBar: true)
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
        let app = launch(size, more: ["MATGATE_DEMO_OWN": "1"])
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
            if page == "knownHosts" {
                XCTAssertTrue(item(app, "encryptedHost").exists, "a server that was only encrypted is there too")
                app.buttons["Alle vergessen"].firstMatch.tap()
                app.alerts.buttons["Alle vergessen"].firstMatch.tap()
                XCTAssertTrue(item(app, "encryptedHost").waitForNonExistence(timeout: 5))
                look(app, "43b-no-hosts", steps: 1)
            }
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
        for name in ["Auflösung", "Qualität", "Leiste"] {
            let label = app.staticTexts[name].firstMatch
            print("PANEL \(name) \(label.exists ? label.frame : .zero)")
            if !label.exists || label.frame.width < (size == Self.large ? 80 : 45) { wrong.append("63-display – no room for “\(name)”: \(label.exists ? label.frame : .zero)") }
        }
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

    // MARK: the form with each kind, the databases and websites of this device

    private func newConnection(_ app: XCUIApplication, _ kinds: [(String, String)], steps: Int) {
        item(app, "add").tap()
        XCTAssertTrue(app.textFields["connectionName"].waitForExistence(timeout: 10))
        for (index, (kind, name)) in kinds.enumerated() {
            toTop(app, item(app, "connectionProtocol"))
            item(app, "connectionProtocol").tap()
            let choice = app.buttons[kind].firstMatch
            let shown = app.buttons.matching(NSPredicate(format: "label IN %@", ["RDP", "VNC", "SSH", "SFTP", "FTP", "SMB", "WebDAV", "Website", "PostgreSQL", "MySQL", "SQL Server"]))
            XCTAssertTrue(shown.firstMatch.waitForExistence(timeout: 5), kind)
            if index == 0 { look(app, name + "-menu", steps: 1) }
            // with large letters the menu is longer than its room
            for step in 0..<8 where !(choice.exists && choice.isHittable) {
                let from = shown.element(boundBy: shown.count / 2).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: step < 4 ? -200 : 200)), withVelocity: .slow, thenHoldForDuration: 0.2)
            }
            choice.tap()
            sleep(1)
            look(app, name, steps: steps)
        }
    }

    private func kinds(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size)
        newConnection(app, [("SSH", "100-ssh"), ("SFTP", "101-sftp"), ("FTP", "102-ftp"), ("SMB", "103-smb"), ("WebDAV", "104-webdav"), ("VNC", "105-vnc")], steps: 2)
    }

    private func databaseKinds(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size)
        newConnection(app, [("Website", "106-website"), ("PostgreSQL", "107-postgres"), ("MySQL", "108-mysql"), ("SQL Server", "109-sqlserver")], steps: 3)
        // refused: said at the field, with the keyboard
        item(app, "saveConnection").tap()
        XCTAssertTrue(item(app, "formProblem").waitForExistence(timeout: 5))
        look(app, "109-refused", steps: 1)
    }

    private func openOwn(_ app: XCUIApplication, _ name: String) {
        connections(app)
        let row = app.buttons.matching(identifier: "connection").matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        reach(app, row)
        row.tap()
        XCTAssertTrue(item(app, "closeBrowser").waitForExistence(timeout: 15), name)
    }

    private func closeBrowser(_ app: XCUIApplication) {
        item(app, "closeBrowser").tap()
        XCTAssertTrue(item(app, "closeBrowser").waitForNonExistence(timeout: 10))
        sleep(1)
    }

    /// A button at the end of a sheet, which may be drawn up first.
    private func answer(_ app: XCUIApplication, _ id: String) {
        let button = item(app, id)
        XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 5))
        reach(app, button)
        button.tap()
        XCTAssertTrue(button.waitForNonExistence(timeout: 10), id)
        sleep(1)
    }

    private func signIn(_ app: XCUIApplication, _ password: String) {
        let field = app.secureTextFields["credentialPassword"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText(password)
        app.buttons["credentialSend"].tap()
        app.declineSavingThePassword(timeout: 8)
    }

    /// What a database server asks: its certificate (new, another one), the sign-in (also refused), no encryption; and the page after a "no".
    private func databaseQuestions(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size, more: ["MATGATE_DEMO_OWN": "1"])
        openOwn(app, "Kundendatenbank")
        XCTAssertTrue(app.staticTexts["Unbekanntes Zertifikat"].waitForExistence(timeout: 10))
        // (with large letters the end of the sheet is drawn up)
        if size == Self.usual { XCTAssertTrue(item(app, "certificateOnce").exists && item(app, "certificateOnce").isHittable, "every answer is seen at once") }
        look(app, "110-certificate")
        answer(app, "certificateTrust")
        XCTAssertTrue(app.secureTextFields["credentialPassword"].waitForExistence(timeout: 10))
        look(app, "111-sign-in", steps: 2)
        signIn(app, "falsch")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Die Anmeldung wurde abgelehnt'")).firstMatch.waitForExistence(timeout: 10))
        look(app, "112-sign-in-refused", steps: 2)
        app.buttons["credentialCancel"].tap()
        XCTAssertTrue(app.buttons["Erneut versuchen"].firstMatch.waitForExistence(timeout: 10))
        look(app, "113-not-read", steps: 1)
        closeBrowser(app)

        openOwn(app, "Lagerdaten")
        XCTAssertTrue(item(app, "unencryptedExposure").waitForExistence(timeout: 10))
        look(app, "114-unencrypted", steps: 2)
        answer(app, "unencryptedAllow")
        XCTAssertTrue(item(app, "database").waitForExistence(timeout: 10))
        look(app, "115-unencrypted-databases", steps: 1)
        closeBrowser(app)

        openOwn(app, "Rechnungswesen")
        XCTAssertTrue(app.staticTexts["Das Zertifikat hat sich geändert"].waitForExistence(timeout: 10))
        if size == Self.usual { XCTAssertTrue(item(app, "certificateTrustNew").exists && item(app, "certificateTrustNew").isHittable, "every answer is seen at once") }
        look(app, "116-certificate-changed")
        answer(app, "certificateTrustNew")
        XCTAssertTrue(item(app, "database").waitForExistence(timeout: 10))
        closeBrowser(app)
    }

    /// The one whose password is saved: after one that is typed iOS asks about it, some seconds later and over everything.
    private func openAccounts(_ size: String) -> XCUIApplication {
        let app = launch(size, more: ["MATGATE_DEMO_OWN": "1"])
        openOwn(app, "Rechnungswesen")
        XCTAssertTrue(app.staticTexts["Das Zertifikat hat sich geändert"].waitForExistence(timeout: 10))
        answer(app, "certificateTrustNew")
        XCTAssertTrue(item(app, "database").waitForExistence(timeout: 10))
        return app
    }

    /// The pages of a database of this device: two lines in the bar, long names, a column that cannot be sorted by, the next rows that do not come.
    private func ownDatabase(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = openAccounts(size)
        look(app, "120-databases", steps: 1)
        item(app, "database").tap()
        XCTAssertTrue(item(app, "dbObject").waitForExistence(timeout: 10))
        look(app, "121-tables")
        let search = app.searchFields.firstMatch
        toTop(app, search)
        search.tap()
        search.typeText("bestellpos")
        look(app, "122-search", steps: 1)
        item(app, "dbObject").tap()
        XCTAssertTrue(item(app, "dbRow").waitForExistence(timeout: 10))
        look(app, "123-rows", steps: 2)
        // the column is beside the screen of a phone, and wider than it with large letters
        let column = app.buttons.matching(NSPredicate(format: "label == 'inhalt'")).firstMatch
        let grid = item(app, "resultGrid")
        let width = app.windows.firstMatch.frame.width
        for _ in 0..<3 where !(column.exists && column.frame.minX < width - 60) { grid.swipeLeft(velocity: .slow) }
        column.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: max(0, -column.frame.minX) + 30, dy: 15)).tap()
        XCTAssertTrue(item(app, "sortProblem").waitForExistence(timeout: 10))
        look(app, "124-sort-refused", steps: 1)
        grid.swipeRight(velocity: .fast)
        let more = item(app, "moreRows")
        for wanted in ["200 von 240", ""] {
            for _ in 0..<40 where !(more.exists && more.isHittable) { grid.swipeUp(velocity: .fast) }
            more.tap()
            if !wanted.isEmpty {
                let count = expectation(for: NSPredicate(format: "label CONTAINS %@", wanted), evaluatedWith: item(app, "rowCount"))
                wait(for: [count], timeout: 10)
            }
        }
        XCTAssertTrue(item(app, "moreProblem").waitForExistence(timeout: 10))
        for _ in 0..<3 { grid.swipeUp(velocity: .fast) }
        look(app, "125-more-refused", steps: 1)
        grid.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)).tap()
        XCTAssertTrue(app.buttons["Fertig"].firstMatch.waitForExistence(timeout: 5))
        look(app, "126-row", steps: 2)
    }

    /// The SQL page: empty, results with what the server says, refused, lost, running, and the question before it is left.
    private func statements(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = openAccounts(size)
        item(app, "openQuery").tap()
        let editor = app.textViews["sqlEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        func run(_ sql: String) {
            editor.replaceText(with: sql)
            item(app, "runQuery").tap()
        }
        look(app, "130-sql", steps: 1)
        run("select * from kunden")
        XCTAssertTrue(item(app, "querySummary").waitForExistence(timeout: 10))
        look(app, "131-result", steps: 2)
        // typed on below the text: the cursor is at its end; and the button that ends typing has a place of its own
        let typed = "select *\nfrom kunden\nwhere id > 0"
        run(typed)
        XCTAssertTrue(item(app, "querySummary").waitForExistence(timeout: 10))
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: size == Self.usual ? 0.5 : 0.95)).tap()
        let done = app.buttons["Fertig"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        look(app, "131b-typing", steps: 1)
        for part in [item(app, "querySummary"), item(app, "resultGrid"), editor] where part.exists {
            if part.frame.intersects(done.frame) { wrong.append("131b-typing – Fertig \(done.frame) lies over \(part.identifier) \(part.frame)") }
        }
        editor.typeText(" ")
        XCTAssertEqual(editor.value as? String, typed + " ", "typed at the end")
        run("select * from kunden; select 7 as sieben")
        XCTAssertTrue(item(app, "queryMessages").waitForExistence(timeout: 10))
        look(app, "132-results", steps: 2)
        run("select * from gibtsnicht")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '42P01'")).firstMatch.waitForExistence(timeout: 10))
        look(app, "133-refused", steps: 1)
        run("select weg")
        XCTAssertTrue(item(app, "reconnectDatabase").waitForExistence(timeout: 10))
        look(app, "134-lost", steps: 1)
        run("select warten")
        XCTAssertTrue(item(app, "stopQuery").waitForExistence(timeout: 10))
        look(app, "135-running", steps: 1)
        back(app)
        item(app, "closeBrowser").tap()
        XCTAssertTrue(app.alerts.buttons["Abbrechen"].firstMatch.waitForExistence(timeout: 5), "a question with a way back")
        look(app, "136-stop", steps: 1)
        app.alerts.buttons["Abbrechen"].firstMatch.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertTrue(item(app, "database").exists, "still open")
    }

    /// A website of this device: a long title over the address, the menu, its questions, a download, one that does not come, held the other way.
    private func website(_ prefix: String, _ size: String) throws {
        self.prefix = prefix
        let site = try TestWebsite()
        let app = launch(size, more: ["MATGATE_LIVE_WEB_URL": "http://127.0.0.1:\(site.port)/"])
        func link(_ name: String) {
            let link = app.webViews.links[name].firstMatch
            XCTAssertTrue(link.waitForExistence(timeout: 20), name)
            link.tap()
        }
        openOwn(app, "Live URL")
        XCTAssertTrue(app.webViews.links["Anmelden"].firstMatch.waitForExistence(timeout: 20))
        look(app, "140-website")
        let page = app.webViews.firstMatch.frame, buttons = item(app, "websiteBack").frame
        XCTAssertFalse(page.intersects(buttons), "the page ends at the buttons: \(page) \(buttons)")
        toTop(app, app.webViews.links["Anmelden"].firstMatch)
        item(app, "websiteMenu").tap()
        XCTAssertTrue(app.buttons["Website-Daten löschen"].firstMatch.waitForExistence(timeout: 5))
        look(app, "141-website-menu", steps: 1)
        app.buttons["Website-Daten löschen"].firstMatch.tap()
        XCTAssertTrue(app.alerts.buttons["Abbrechen"].firstMatch.waitForExistence(timeout: 5), "a question with a way back")
        look(app, "142-website-clear", steps: 1)
        app.alerts.buttons["Abbrechen"].firstMatch.tap()
        sleep(1)
        app.webViews.buttons["Eingabe"].firstMatch.tap()
        XCTAssertTrue(app.alerts.textFields.firstMatch.waitForExistence(timeout: 5))
        look(app, "143-website-asks", steps: 1)
        app.alerts.buttons["Abbrechen"].firstMatch.tap()
        sleep(1)
        link("Herunterladen")
        XCTAssertTrue(item(app, "websiteDownload").waitForExistence(timeout: 10))
        look(app, "144-website-download", steps: 1)
        item(app, "websiteDownload").buttons.firstMatch.tap()
        XCTAssertTrue(item(app, "websiteDownload").waitForNonExistence(timeout: 5))
        for (name, picture) in [("Anmelden", "145-website-sign-in"), ("Anderer Server", "146-website-other-sign-in")] {
            link(name)
            XCTAssertTrue(app.secureTextFields["credentialPassword"].waitForExistence(timeout: 20))
            look(app, picture, steps: 1)
            app.buttons["credentialCancel"].tap()
            XCTAssertTrue(app.webViews.staticTexts["Kein Zutritt"].waitForExistence(timeout: 10))
            item(app, "websiteBack").tap()
            sleep(1)
        }
        XCUIDevice.shared.orientation = isPad ? .portrait : .landscapeLeft
        sleep(2)
        look(app, "147-website-turned", steps: 1)
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
        sleep(2)
        link("Geht nicht")
        XCTAssertTrue(item(app, "websiteRetry").waitForExistence(timeout: 20))
        look(app, "148-website-failed", steps: 1)
    }

    /// What an SSH server asks before its shell: the host key, the passphrase of a key.
    private func terminalQuestions(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size, more: ["MATGATE_DEMO_OWN": "1"])
        connections(app)
        let row = app.buttons.matching(identifier: "connection").matching(NSPredicate(format: "label CONTAINS 'NAS-Konsole'")).firstMatch
        reach(app, row)
        row.tap()
        XCTAssertTrue(app.staticTexts["Unbekannter Hostschlüssel"].waitForExistence(timeout: 15))
        look(app, "150-host-key")
        answer(app, "certificateTrust")
        XCTAssertTrue(app.secureTextFields["passphrase"].waitForExistence(timeout: 10))
        look(app, "151-passphrase", steps: 1)
        app.buttons["passphraseCancel"].tap()
        XCTAssertTrue(app.buttons["passphraseCancel"].waitForNonExistence(timeout: 10))
    }

    /// A computer with an agent: the line of its services in the bar of its screen and of a terminal, its display, its files, its form.
    private func agent(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size)
        if isPad {
            item(app, "sidebar.matgate").tap()
            let folder = app.staticTexts["Kunden"].firstMatch
            reach(app, folder)
            folder.tap()
        } else {
            connections(app)
            app.searchFields.firstMatch.tap()
            app.searchFields.firstMatch.typeText("Müller")
        }
        let row = app.buttons.matching(identifier: "connection").matching(NSPredicate(format: "label CONTAINS 'Müller Werkstatt'")).firstMatch
        reach(app, row)
        look(app, "160-agents", steps: 1)
        row.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Bearbeiten"].firstMatch.waitForExistence(timeout: 5))
        look(app, "161-agent-menu", steps: 1)
        app.buttons["Bearbeiten"].firstMatch.tap()
        XCTAssertTrue(app.textFields["connectionName"].waitForExistence(timeout: 5))
        look(app, "162-agent-form", steps: 2)
        app.buttons["cancelConnection"].tap()
        sleep(1)
        row.tap()
        XCTAssertTrue(item(app, "sessionScreen").waitForExistence(timeout: 20))
        sleep(2)
        unfold(app)
        look(app, "163-agent-bar", steps: 1)
        press(app, "display")
        XCTAssertTrue(item(app, "monitor").waitForExistence(timeout: 5))
        look(app, "164-agent-display", steps: 1)
        item(app, "resolution").tap()
        app.buttons["Auflösung des PCs anpassen"].firstMatch.tap()
        XCTAssertTrue(item(app, "scaleSlider").waitForExistence(timeout: 5))
        look(app, "164-agent-display-fitted", steps: 1)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap()
        sleep(1)
        XCUIDevice.shared.orientation = isPad ? .portrait : .landscapeLeft
        sleep(3)
        unfold(app)
        look(app, "165-agent-turned", steps: 1)
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
        sleep(3)
        press(app, "agent.files")
        XCTAssertTrue(item(app, "file-Notizen.txt").waitForExistence(timeout: 15))
        look(app, "166-agent-files", steps: 1)
        item(app, "agent.terminal").tap()
        XCTAssertTrue(app.buttons["PowerShell"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["PowerShell"].firstMatch.tap()
        XCTAssertTrue(item(app, "sessionStatus").waitForExistence(timeout: 15) || item(app, "bar.menu").exists)
        sleep(3)
        unfold(app)
        look(app, "167-agent-terminal", steps: 1)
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

    /// Draws the page down until the element stands clear below the bar (or is in it) – not further: a sheet would close. A row under the bar counts as hittable,
    /// and a tap on it goes to the bar, however far up it is.
    private func toTop(_ app: XCUIApplication, _ element: XCUIElement, inBar: Bool = false) {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: isPad ? 0.6 : 0.5, dy: 0.35)), bar = isPad ? 75.0...165.0 : (inBar ? 100.0 : 0.0)...130.0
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
        // unfolded a while ago it is about to go under the finger: unfolded anew it has its whole time
        if !isPad, item(app, "disconnect").exists { _ = item(app, "disconnect").waitForNonExistence(timeout: 12) }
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
        // the picture of the other computer takes the keys, so it counts as a field, and so does a terminal: the bar and the panels lie over them on purpose; the x of an open session has its own corner of the card; the
        // rows of a database go below the line of its columns, which has a ground
        wrong += findings.filter { $0.isWrong && !$0.what.contains("sessionScreen|") && !$0.what.contains("“terminal|") && !$0.what.contains("closeSession|") && !($0.what.contains("dbRow|") && $0.what.contains("dbColumn|")) }.map { "\(name) – \($0)" }
    }
}
