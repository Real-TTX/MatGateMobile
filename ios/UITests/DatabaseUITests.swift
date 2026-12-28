import XCTest

/// The databases of this device (docs/MATGATE.md › 17). The form needs nothing; the others need `MATGATE_LIVE_DB=<host>` and `MATGATE_LIVE_DB_PASSWORD` (the throwaway
/// servers of `DebugHooks.liveConnections`), SQL Server `MATGATE_LIVE_MSSQL=<host:port>` too.
final class DatabaseUITests: XCTestCase {
    private var app: XCUIApplication!
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var environment: [String: String] { ProcessInfo.processInfo.environment }
    private var password: String { environment["MATGATE_LIVE_DB_PASSWORD"] ?? "" }

    private func item(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func shot(_ name: String) {
        guard let folder = environment["SCREENSHOT_DIR"] else { return }
        sleep(1)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(isPad ? "ipad" : "iphone")-db-\(name).png"))
    }

    private func launch(_ appearance: String = "light", live: String? = "MATGATE_LIVE_DB") throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE"]
        app.launchEnvironment["MATGATE_DEMO"] = "1"
        app.launchEnvironment["MATGATE_APPEARANCE"] = appearance
        if let live {
            guard environment[live]?.isEmpty == false else { throw XCTSkip("no test database: \(live)") }
            for name in [live, "MATGATE_LIVE_DB_PASSWORD"] { app.launchEnvironment[name] = environment[name] }
        }
        app.launch(for: self)
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        XCTAssertTrue(item("add").waitForExistence(timeout: 30))
    }

    private func expect(_ element: XCUIElement, _ what: String, _ timeout: TimeInterval = 25) {
        if !element.waitForExistence(timeout: timeout) {
            shot("missing")
            XCTFail("\(what) is not there\n" + app.debugDescription)
        }
    }

    private func label(_ element: XCUIElement, contains text: String, _ timeout: TimeInterval = 25) {
        let seen = expectation(for: NSPredicate(format: "label CONTAINS %@", text), evaluatedWith: element)
        if XCTWaiter.wait(for: [seen], timeout: timeout) != .completed {
            shot("missing")
            XCTFail("“\(text)” is not in “\(element.exists ? element.label : "-")”")
        }
    }

    /// A connection of the library over the search of Home.
    private func open(_ name: String) {
        // the browser before is still leaving: a tap would go to nothing
        XCTAssertTrue(item("closeBrowser").waitForNonExistence(timeout: 10))
        let search = app.searchFields.firstMatch
        if !search.waitForExistence(timeout: 3) { app.swipeDown() }
        expect(search, "the search")
        search.tap()
        search.typeText(name)
        let hit = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        expect(hit, name)
        hit.tap()
        expect(item("closeBrowser"), "the browser")
    }

    private func trust() {
        expect(item("certificateTrust"), "the certificate")
        item("certificateTrust").tap()
        // a tap while iOS takes its own question away goes to nothing
        if !item("certificateTrust").waitForNonExistence(timeout: 5) { item("certificateTrust").tap() }
    }

    private func signIn(_ password: String, remember: Bool = false) {
        let field = app.secureTextFields["credentialPassword"]
        expect(field, "the sign-in")
        field.tap()
        field.typeText(password)
        if remember { item("credentialRemember").switches.firstMatch.tap() }
        app.buttons["credentialSend"].tap()
        // iOS offers to keep it too, sometimes, some seconds later, over everything
        for host in [app!, XCUIApplication(bundleIdentifier: "com.apple.springboard")] {
            let later = host.buttons["Später"].firstMatch
            if later.waitForExistence(timeout: 4) { return later.tap() }
        }
    }

    private func back() { app.navigationBars.buttons.matching(NSPredicate(format: "identifier == 'BackButton'")).firstMatch.tap() }

    private func openTable(_ name: String) {
        let table = app.buttons.matching(identifier: "dbObject").matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        expect(table, name)
        table.tap()
        expect(item("dbRow"), "the rows")
    }

    private func openDatabase(_ name: String = "demo") {
        let database = app.buttons.matching(identifier: "database").matching(NSPredicate(format: "label == %@", name)).firstMatch
        expect(database, name)
        database.tap()
        expect(item("dbObject"), "the tables")
    }

    private func write(_ sql: String) {
        let editor = app.textViews["sqlEditor"]
        expect(editor, "the editor")
        editor.tap()
        if let old = editor.value as? String, !old.isEmpty {
            // not the menu of a long press: with something on the clipboard, "select all" is on its second page
            editor.typeKey("a", modifierFlags: .command)
            editor.typeText(XCUIKeyboardKey.delete.rawValue)
        }
        editor.typeText(sql)
        XCTAssertEqual(editor.value as? String, sql, "as it was typed: no other quotes, no other dashes")
    }

    private func run(_ sql: String) {
        write(sql)
        item("runQuery").tap()
    }

    private func problem(_ text: String, _ timeout: TimeInterval = 25) {
        let line = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        expect(line, text, timeout)
    }

    // MARK: - the form

    /// The fields of each kind and no other's; another kind keeps the address and not the port; the row it makes, opened again as it was kept – and away.
    func test1Form() throws {
        func kind(_ name: String) {
            item("connectionProtocol").tap()
            expect(app.buttons[name].firstMatch, name)
            app.buttons[name].firstMatch.tap()
        }
        for appearance in ["dark", "light"] {
            try launch(appearance, live: nil)
            item("add").tap()
            expect(app.textFields["connectionName"], "the form")
            app.textFields["connectionName"].tap()
            app.textFields["connectionName"].typeText("Lagerdaten")
            item("connectionHost").tap()
            item("connectionHost").typeText("db.local")
            XCTAssertFalse(item("connectionDatabase").exists)
            item("connectionProtocol").tap()
            expect(app.buttons["PostgreSQL"].firstMatch, "PostgreSQL")
            for name in ["SQL Server", "MySQL"] { XCTAssertTrue(app.buttons[name].firstMatch.exists) }
            shot("kinds-\(appearance)")
            app.buttons["PostgreSQL"].firstMatch.tap()
            expect(item("connectionDatabase"), "the database")
            XCTAssertEqual(item("connectionHost").value as? String, "db.local")
            XCTAssertFalse(item("connectionDomain").exists)
            XCTAssertFalse(item("connectionRootPath").exists)
            XCTAssertTrue((item("connectionPort").value as? String ?? "").contains("5432") || (item("connectionPort").placeholderValue ?? "").contains("5432"))
            shot("form-\(appearance)")
        }
        item("connectionPort").tap()
        item("connectionPort").typeText("5433")
        // the small number pad of the iPad would take the next tap
        if isPad { item("connectionHost").tap() }
        kind("MySQL")
        XCTAssertTrue((item("connectionPort").placeholderValue ?? "").contains("3306"), item("connectionPort").debugDescription)
        XCTAssertFalse((item("connectionPort").value as? String ?? "").contains("5433"), "the port was the other kind's")
        XCTAssertEqual(item("connectionHost").value as? String, "db.local")
        kind("SQL Server")
        expect(item("connectionDomain"), "the domain")
        item("connectionUser").tap()
        item("connectionUser").typeText("anna")
        item("connectionDomain").tap()
        item("connectionDomain").typeText("BUERO")
        // (below the fields, which may reach to the end of the sheet)
        for _ in 0..<3 where !item("windowsHint").waitForExistence(timeout: 1) { app.swipeUp(velocity: .slow) }
        expect(item("windowsHint"), "whose account it is", 5)
        let ignore = item("ignoreCertificate")
        for _ in 0..<4 where !(ignore.exists && ignore.isHittable) { app.swipeUp(velocity: .slow) }
        ignore.switches.firstMatch.tap()
        expect(item("uncheckedHint"), "what an unchecked server can do", 5)
        shot("form-sqlserver")
        item("saveConnection").tap()
        XCTAssertTrue(item("saveConnection").waitForNonExistence(timeout: 10))
        if app.tabBars.buttons["Verbindungen"].exists { app.tabBars.buttons["Verbindungen"].tap() } else { item("sidebar.own").tap() }
        let row = app.buttons.matching(identifier: "connection").matching(NSPredicate(format: "label CONTAINS 'Lagerdaten'")).firstMatch
        _ = row.waitForExistence(timeout: 5)
        for _ in 0..<6 where !(row.exists && row.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(row.label.contains("Zertifikat nicht geprüft"), row.label)
        shot("library")
        row.press(forDuration: 1.2)
        expect(app.buttons["Bearbeiten"].firstMatch, "its menu", 5)
        app.buttons["Bearbeiten"].firstMatch.tap()
        expect(item("connectionDomain"), "the form")
        XCTAssertEqual(item("connectionDomain").value as? String, "BUERO")
        XCTAssertEqual(item("connectionProtocol").value as? String, "SQL Server")
        item("cancelConnection").tap()
        XCTAssertTrue(item("cancelConnection").waitForNonExistence(timeout: 10))
        row.press(forDuration: 1.2)
        expect(app.buttons["Löschen"].firstMatch, "its menu", 5)
        app.buttons["Löschen"].firstMatch.tap()
        app.buttons["Verbindung löschen"].firstMatch.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 10))
    }

    // MARK: - the servers

    /// The certificate (no, then yes), the databases, the tables, sorting, the next rows, a row, a statement, two of them, the error of the server.
    func test2PostgreSQL() throws {
        try launch("light")
        open("Live PostgreSQL")
        expect(item("certificateTrust"), "the certificate")
        shot("certificate")
        item("certificateCancel").tap()
        problem("Dem Server wurde nicht vertraut.")
        app.buttons["Erneut versuchen"].firstMatch.tap()
        trust()
        expect(item("database"), "the databases")
        XCTAssertFalse(item("databaseHeading").label.contains("Unverschlüsselt"))
        XCTAssertTrue(item("databaseHeading").label.contains("14840"), item("databaseHeading").label)
        shot("databases")
        openDatabase()
        XCTAssertTrue(app.staticTexts["lager"].firstMatch.exists)
        shot("tables")
        browse()
        back()
        unsortable("drop table if exists belege; create table belege as select 1151 - g as nummer, '{}'::json as inhalt from generate_series(1, 150) g")
        back()
        item("openQuery").tap()
        run("select ort, count(*) as anzahl from kunden where name <> 'x' group by ort order by 1 -- je Ort")
        label(item("querySummary"), contains: "4 Zeilen")
        shot("statement")
        run("create temp table t(n int); insert into t values (1),(2); select * from t; do $$ begin raise notice 'Hallo'; end $$; select 7 as sieben")
        label(item("querySummary"), contains: "2 Ergebnisse")
        expect(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Hallo'")).firstMatch, "what the server says beside it")
        shot("statements")
        run("select 1;\nselect * from gibtsnicht")
        problem("gibtsnicht")
        problem("42P01")
        shot("error")
        item("closeBrowser").exists ? item("closeBrowser").tap() : back()
        if item("closeBrowser").waitForExistence(timeout: 5) { item("closeBrowser").tap() }
        XCTAssertTrue(item("closeBrowser").waitForNonExistence(timeout: 10))
        // known now
        open("Live PostgreSQL")
        expect(item("database"), "the databases")
    }

    /// A column the server cannot sort by: said beside the rows, which stay; the next column sorts.
    private func unsortable(_ setUp: String) {
        item("openQuery").tap()
        run(setUp)
        expect(item("querySummary"), "the table for it")
        back()
        app.swipeDown() // reads the tables anew
        openTable("belege")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'inhalt'")).firstMatch.tap()
        expect(item("sortProblem"), "why not")
        XCTAssertTrue(item("dbRow").exists)
        label(item("rowCount"), contains: "150")
        shot("unsortable")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'nummer'")).firstMatch.tap()
        label(item("dbRow"), contains: "1001")
        XCTAssertFalse(item("sortProblem").exists)
        back()
    }

    /// From the tables of "demo": sorted both ways, the next rows, a row as a list.
    private func browse(_ look: String = "") {
        openTable("kunden")
        label(item("rowCount"), contains: "100 von 240")
        XCTAssertGreaterThan(item("rowCount").frame.maxY, app.windows.firstMatch.frame.maxY - 60, "the count is at the bottom, not over the rows")
        shot("rows" + look)
        let column = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'id'")).firstMatch
        column.tap()
        label(item("dbRow"), contains: "Kunde 001")
        column.tap()
        label(item("dbRow"), contains: "Kunde 240")
        shot("sorted" + look)
        let more = item("moreRows")
        for _ in 0..<40 where !(more.exists && more.isHittable) { item("resultGrid").swipeUp(velocity: .fast) }
        more.tap()
        label(item("rowCount"), contains: "200 von 240")
        for _ in 0..<40 where !(more.exists && more.isHittable) { item("resultGrid").swipeUp(velocity: .fast) }
        XCTAssertTrue(more.label.contains("40"), more.label)
        more.tap()
        label(item("rowCount"), contains: "240 von 240")
        item("resultGrid").coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
        expect(app.buttons["Fertig"].firstMatch, "the row")
        shot("row" + look)
        app.buttons["Fertig"].firstMatch.tap()
    }

    /// MariaDB, dark: the same, and a warning of the server.
    func test3MariaDB() throws {
        try launch("dark")
        open("Live MariaDB")
        trust()
        openDatabase()
        shot("tables-dark")
        browse("-dark")
        back()
        item("openQuery").tap()
        run("select ort, avg(umsatz) as schnitt from kunden group by ort order by 1; select cast('12x' as int) as zahl")
        label(item("querySummary"), contains: "2 Ergebnisse")
        shot("statements-dark")
        run("select * from gibtsnicht")
        problem("1146")
        shot("error-dark")
    }

    /// A refused stored password is asked for again; "Abbrechen" and "Erneut versuchen" do not send it once more; the right one is kept when wanted.
    func test4SignIn() throws {
        try launch("light")
        open("Live falsches Passwort")
        trust()
        expect(app.secureTextFields["credentialPassword"], "the sign-in")
        problem("Die Anmeldung wurde abgelehnt")
        XCTAssertEqual(app.textFields["credentialUser"].value as? String, "demo")
        shot("sign-in-refused")
        app.buttons["credentialCancel"].tap()
        problem("Abgebrochen.")
        shot("canceled")
        app.buttons["Erneut versuchen"].firstMatch.tap()
        expect(app.secureTextFields["credentialPassword"], "asked, not sent")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Die Anmeldung wurde abgelehnt'")).firstMatch.exists)
        signIn("auch-falsch")
        problem("Die Anmeldung wurde abgelehnt")
        signIn(password, remember: true)
        expect(item("database"), "the databases")
        item("closeBrowser").tap()
        open("Live falsches Passwort")
        expect(item("database"), "kept")
        item("closeBrowser").tap()

        open("Live ohne Passwort")
        expect(app.secureTextFields["credentialPassword"], "the sign-in")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Die Anmeldung wurde abgelehnt'")).firstMatch.exists)
        shot("sign-in")
        signIn(password)
        trust()
        expect(item("database"), "the databases")
        item("closeBrowser").tap()
        open("Live ohne Passwort")
        expect(app.secureTextFields["credentialPassword"], "not kept: nobody asked for that")
    }

    /// No TLS: what others can read is said before anything is sent; no is no.
    func test5Unencrypted() throws {
        try launch("dark")
        for name in ["Live PostgreSQL Klartext", "Live MariaDB Klartext"] {
            open(name)
            expect(item("unencryptedAllow"), "the question")
            label(item("unencryptedExposure"), contains: "mitlesen")
            XCTAssertTrue(item("unencryptedExposure").label.contains("dein Passwort aber nicht"), item("unencryptedExposure").label)
            shot("unencrypted" + (name.contains("Maria") ? "-mariadb" : ""))
            item("unencryptedCancel").tap()
            problem("Der Server bietet keine Verschlüsselung an.")
            app.buttons["Erneut versuchen"].firstMatch.tap()
            expect(item("unencryptedAllow"), "asked again")
            item("unencryptedAllow").tap()
            expect(item("database"), "the databases")
            XCTAssertTrue(item("databaseHeading").label.contains("Unverschlüsselt"), item("databaseHeading").label)
            openDatabase()
            XCTAssertFalse(item("unencryptedAllow").exists, "once while it is open")
            shot("tables-unencrypted")
            back()
            item("closeBrowser").tap()
        }
    }

    /// A long statement: stopped with its button; on while its page is left and the app is away; leaving the browser asks, and stops it on the server.
    func test6Stopping() throws {
        try launch("light")
        for (name, wait, change) in [("Live PostgreSQL", "select pg_sleep(60)", "select pg_sleep(20); update zaehler set n = n + 1"),
                                     ("Live MariaDB", "select sleep(60)", "do sleep(20); update zaehler set n = n + 1")] {
            open(name)
            trust()
            expect(item("database"), "the databases")
            item("openQuery").tap()
            run(wait)
            expect(item("stopQuery"), "Stopp", 5)
            shot("running")
            item("stopQuery").tap()
            problem("Gestoppt.", 15)
            shot("stopped")

            // left and back, the app away and back: it runs on and is there with its result
            run(wait.replacingOccurrences(of: "60", with: "8"))
            expect(item("stopQuery"), "Stopp", 5)
            back()
            expect(item("closeBrowser"), "the first page")
            XCUIDevice.shared.press(.home)
            sleep(2)
            app.activate()
            item("openQuery").tap()
            expect(item("querySummary"), "the result", 20)

            // leaving
            run("update zaehler set n = 0")
            label(item("querySummary"), contains: "1 Zeilen geändert")
            run(change)
            expect(item("stopQuery"), "Stopp", 5)
            back()
            item("closeBrowser").tap()
            expect(app.buttons["Abbrechen und schließen"].firstMatch, "the question", 5)
            shot("leaving")
            app.buttons["Abbrechen und schließen"].firstMatch.tap()
            XCTAssertTrue(item("closeBrowser").waitForNonExistence(timeout: 10))
            sleep(22)
            XCTAssertFalse(app.alerts.firstMatch.exists, "stopped for sure: nothing to say")
            open(name)
            expect(item("database"), "the databases")
            item("openQuery").tap()
            run("select 'n=' || n from zaehler".replacingOccurrences(of: "'n=' || n", with: name.contains("Maria") ? "concat('n=', n)" : "'n=' || n"))
            expect(app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'dbRow' AND label CONTAINS 'n=0'")).firstMatch, "it did not go on")
            back()
            item("closeBrowser").tap()
        }
    }

    /// SQL Server with its own certificate: the same way, a PRINT, an error with its line, stopping.
    func test7SQLServer() throws {
        try launch("light", live: "MATGATE_LIVE_MSSQL")
        open("Live SQL Server")
        trust()
        expect(item("database"), "the databases")
        shot("sqlserver-databases")
        openDatabase()
        browse("-sqlserver")
        back()
        item("openQuery").tap()
        run("print 'Hallo'; select ort, count(*) as anzahl from kunden group by ort order by 1")
        label(item("querySummary"), contains: "4 Zeilen")
        expect(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Hallo'")).firstMatch, "the PRINT")
        shot("sqlserver-statement")
        run("select 1;\nselect * from gibtsnicht")
        problem("Zeile 2")
        problem("208")
        shot("sqlserver-error")
        run("waitfor delay '00:01:00'")
        expect(item("stopQuery"), "Stopp", 5)
        item("stopQuery").tap()
        problem("Gestoppt.", 15)
    }
}
