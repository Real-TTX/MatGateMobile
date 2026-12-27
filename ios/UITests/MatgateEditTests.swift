import XCTest

/// The connections that live on a MatGate server, made, changed, moved and deleted from here (docs/MATGATE.md › 20) – on the invented Matgate of the demo.
final class MatgateEditTests: XCTestCase {
    private var app: XCUIApplication!
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private func item(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func row(_ name: String) -> XCUIElement {
        app.buttons.matching(identifier: "connection").matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
    }

    private func shot(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"] else { return }
        sleep(1)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(isPad ? "ipad" : "iphone")-edit-\(name).png"))
    }

    private func launch(_ appearance: String = "light") {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE"]
        app.launchEnvironment["MATGATE_DEMO"] = "1"
        app.launchEnvironment["MATGATE_APPEARANCE"] = appearance
        app.launch(for: self)
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        XCTAssertTrue(item("add").waitForExistence(timeout: 30))
    }

    /// The connections of the Matgate: its page on the iPad, its section on the phone.
    private func openServer() {
        if isPad { item("sidebar.matgate").tap() } else { app.tabBars.buttons["Verbindungen"].tap() }
        sleep(1)
    }

    private func reach(_ element: XCUIElement, up: Bool = false) {
        // (clear of the bar at the bottom)
        for _ in 0..<12 where !(element.exists && element.isHittable && element.frame.maxY < app.frame.maxY - 90) {
            if isPad {
                // (above the keyboard, which covers half of the screen; held at the end: no field is flung past)
                let (high, low) = (app.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.24)), app.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.44)))
                (up ? high : low).press(forDuration: 0.05, thenDragTo: up ? low : high, withVelocity: .slow, thenHoldForDuration: 0.3)
            } else if up {
                app.swipeDown(velocity: .slow)
            } else {
                app.swipeUp(velocity: .slow)
            }
        }
        if !(element.exists && element.isHittable) { shot("not-reached") }
        XCTAssertTrue(element.exists && element.isHittable, element.debugDescription)
    }

    private func type(_ text: String, into identifier: String) {
        reach(item(identifier))
        item(identifier).tap()
        item(identifier).typeText(text)
    }

    private func choose(_ picker: String, _ entry: String) {
        reach(item(picker))
        item(picker).tap()
        let choice = app.buttons[entry].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5), entry)
        sleep(1)
        // (the menu's entry: the sidebar behind the form may have a folder of the same name)
        (app.buttons.matching(NSPredicate(format: "label == %@", entry)).allElementsBoundByIndex.last { $0.isHittable } ?? choice).tap()
        sleep(1)
        // (iOS goes back to the field that was typed in)
        if !item(picker).exists { reach(item(picker)) }
        XCTAssertTrue((item(picker).label + (item(picker).value as? String ?? "")).contains(entry), item(picker).debugDescription)
    }

    private func formIsGone() {
        XCTAssertTrue(item("connectionName").waitForNonExistence(timeout: 10))
        sleep(1)
    }

    /// "+" at the server, a refusal at its field, a folder that is new; then changed, moved and deleted.
    func test1CreateEditMoveDelete() {
        launch()
        openServer()
        let add = item(isPad ? "add" : "matgate.add")
        reach(add)
        shot("1-server")
        add.tap()
        XCTAssertTrue(app.textFields["connectionName"].waitForExistence(timeout: 10))
        XCTAssertTrue(item("connectionPlace").label.contains("MatGate Büro"), item("connectionPlace").debugDescription)
        type("Testrechner", into: "connectionName")
        choose("connectionProtocol", "SSH")
        shot("2-new")
        item("saveConnection").tap()
        XCTAssertTrue(item("formProblem").waitForExistence(timeout: 5), "no address")
        shot("3-refused")
        type("test.intern", into: "connectionHost")
        type("anna", into: "connectionUser")
        type("pw-1234", into: "connectionPassword")
        XCTAssertTrue(item("importKey").exists)
        shot("4-login")
        choose("connectionFolder", "Neuer Ordner")
        type("Labor/Linux", into: "connectionNewFolder")
        XCTAssertTrue(item("connectionShared").exists)
        shot("5-folder")
        item("saveConnection").tap()
        formIsGone()

        // in its new folder
        if isPad {
            XCTAssertTrue(app.staticTexts["Labor"].firstMatch.waitForExistence(timeout: 5), "the sidebar has the folder")
            shot("6-sidebar")
            app.staticTexts["Labor"].firstMatch.tap()
            XCTAssertTrue(app.staticTexts["Linux"].firstMatch.waitForExistence(timeout: 5))
            app.staticTexts["Linux"].firstMatch.tap()
        }
        reach(row("Testrechner"))
        shot("6-list")

        // a long press: changed and moved
        row("Testrechner").press(forDuration: 1.2)
        let edit = app.buttons["Bearbeiten"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        shot("7-menu")
        edit.tap()
        XCTAssertTrue(app.textFields["connectionName"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.textFields["connectionHost"].value as? String, "test.intern")
        XCTAssertFalse(item("connectionPlace").exists, "it stays where it is")
        XCTAssertFalse(item("connectionProtocol").exists, "its kind is fixed")
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "value CONTAINS 'pw-1234'")).firstMatch.exists)
        type(" 2", into: "connectionName")
        reach(item("removePassword"))
        shot("8-edit")
        item("removePassword").tap()
        XCTAssertTrue(item("removePassword").waitForNonExistence(timeout: 5))
        choose("connectionFolder", "Kunden")
        shot("9-moved")
        item("saveConnection").tap()
        formIsGone()
        if isPad { app.staticTexts["Kunden"].firstMatch.tap() }
        reach(row("Testrechner 2"), up: !isPad)
        shot("10-list")

        // a swipe: the question, then gone
        row("Testrechner 2").swipeLeft()
        XCTAssertTrue(app.buttons["Bearbeiten"].firstMatch.waitForExistence(timeout: 5))
        shot("11-swipe")
        app.buttons["Löschen"].firstMatch.tap()
        let delete = app.alerts.buttons["Verbindung löschen"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        shot("12-question")
        delete.tap()
        XCTAssertTrue(row("Testrechner 2").waitForNonExistence(timeout: 5))
        XCTAssertTrue(row("Kunde Müller").exists)
        shot("13-gone")
    }

    /// The "+" of Home: the place is chosen in the form, and what was typed goes along.
    func test2AnotherPlace() {
        launch()
        item("add").tap()
        XCTAssertTrue(app.textFields["connectionName"].waitForExistence(timeout: 10))
        type("Router Lager", into: "connectionName")
        choose("connectionProtocol", "SSH")
        type("10.8.0.9", into: "connectionHost")
        type("2222", into: "connectionPort")
        type("root", into: "connectionUser")
        reach(item("connectionPlace"), up: true)
        shot("20-device")
        for place in ["MatGate Büro", "Dieses Gerät", "MatGate Büro"] {
            choose("connectionPlace", place)
            XCTAssertEqual(app.textFields["connectionName"].value as? String, "Router Lager", place)
            XCTAssertEqual(item("connectionProtocol").value as? String, "SSH", place)
            XCTAssertEqual(app.textFields["connectionHost"].value as? String, "10.8.0.9", place)
            XCTAssertEqual(app.textFields["connectionPort"].value as? String, "2222", place)
            XCTAssertEqual(app.textFields["connectionUser"].value as? String, "root", place)
            XCTAssertEqual(item("keepPassword").exists, place == "Dieses Gerät", "the keychain is this device's")
        }
        shot("21-server")
        item("saveConnection").tap()
        formIsGone()
        openServer()
        reach(row("Router Lager"))
        XCTAssertTrue(row("Router Lager").label.contains("10.8.0.9:2222"), row("Router Lager").label)
        shot("22-list")
    }

    /// What a server has beyond this device, and what is not the form's: the kinds, the stored credentials, the rights.
    func test3KindsAndRights() {
        for appearance in ["light", "dark"] {
            launch(appearance)
            openServer()
            let add = item(isPad ? "add" : "matgate.add")
            reach(add)
            add.tap()
            XCTAssertTrue(item("connectionProtocol").waitForExistence(timeout: 10))
            item("connectionProtocol").tap()
            XCTAssertTrue(app.buttons["PostgreSQL"].firstMatch.waitForExistence(timeout: 5))
            shot("30-kinds-\(appearance)")
            app.buttons["PostgreSQL"].firstMatch.tap()
            XCTAssertTrue(item("connectionDatabase").waitForExistence(timeout: 5))
            choose("connectionProtocol", "Website")
            XCTAssertTrue(item("connectionURL").waitForExistence(timeout: 5))
            XCTAssertFalse(item("connectionPort").exists)
            shot("31-website-\(appearance)")
            item("cancelConnection").tap()
            formIsGone()

            reach(row("Zentrale Ablage"))
            row("Zentrale Ablage").press(forDuration: 1.2)
            XCTAssertTrue(app.buttons["Bearbeiten"].firstMatch.waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["Löschen"].firstMatch.exists, "Edit is not Manage")
            app.buttons["Bearbeiten"].firstMatch.tap()
            XCTAssertTrue(item("connectionCredential").waitForExistence(timeout: 10))
            XCTAssertFalse(item("connectionPassword").exists)
            XCTAssertFalse(item("connectionUser").exists)
            shot("32-credential-\(appearance)")
            item("cancelConnection").tap()
            formIsGone()
        }
        // only watched: nothing to change
        reach(row("Empfang"))
        row("Empfang").press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Verbinden"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Bearbeiten"].firstMatch.exists)
        XCTAssertFalse(app.buttons["Löschen"].firstMatch.exists)
        shot("33-watch-only")
    }
}
