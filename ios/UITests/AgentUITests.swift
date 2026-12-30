import XCTest

/// A computer with a MatGate agent from the first tap to its last service, on the invented Matgate (docs/MATGATE.md › 22). iPhone and iPad.
final class AgentUITests: XCTestCase {
    private var app: XCUIApplication!
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    override func setUpWithError() throws { continueAfterFailure = false }
    override func tearDown() { XCUIDevice.shared.orientation = .portrait }

    func testEveryServiceIsATapAway() {
        open("Müller Werkstatt")
        XCTAssertTrue(item("sessionScreen").waitForExistence(timeout: 15), "the first service is its screen")
        press("display")
        XCTAssertTrue(item("monitor").waitForExistence(timeout: 5))
        // the choice is kept on this device: an earlier run may have left the other one
        if item("scaleSlider").exists { fit("An Fenster anpassen", scale: false) }
        shot("agent-2-display")
        fit("PC anpassen", scale: true)
        sleep(1)
        shot("agent-2-fitted")
        fit("An Fenster anpassen", scale: false)
        item("monitor").tap()
        app.buttons["Alle Monitore"].firstMatch.tap()
        XCTAssertTrue(item("monitor").staticTexts["Alle Monitore"].waitForExistence(timeout: 5) || item("monitor").label.contains("Alle Monitore"))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap()
        sleep(1)

        press("agent.files")
        XCTAssertTrue(item("file-Notizen.txt").waitForExistence(timeout: 15), "its files")
        shot("agent-3-files")
        item("agent.terminal").tap()
        app.buttons["PowerShell"].firstMatch.tap()
        XCTAssertTrue(item("terminal").waitForExistence(timeout: 15), "its terminal")
        XCTAssertTrue(item("file-Notizen.txt").waitForNonExistence(timeout: 5), "the files are closed")
        sleep(2)
        shot("agent-4-terminal")
        press("agent.screen")
        XCTAssertTrue(item("sessionScreen").waitForExistence(timeout: 15), "back to the screen that ran on")
        press("agent.files")
        XCTAssertTrue(item("file-Notizen.txt").waitForExistence(timeout: 15))
        item("agent.screen").tap()
        XCTAssertTrue(item("sessionScreen").waitForExistence(timeout: 15))
    }

    /// Chooses a resolution in the display panel; the scale stands there only when the computer takes the size of this device.
    private func fit(_ choice: String, scale: Bool) {
        item("resolution").tap()
        app.buttons[choice].firstMatch.tap()
        XCTAssertTrue(scale ? item("scaleSlider").waitForExistence(timeout: 5) : item("scaleSlider").waitForNonExistence(timeout: 5), choice)
    }

    func testOneThatIsOffSaysSo() {
        open("Müller Kasse")
        let words = app.alerts.staticTexts["„Müller Kasse“ ist nicht verbunden. Ist der Computer an?"]
        XCTAssertTrue(words.waitForExistence(timeout: 10))
        shot("agent-5-off")
        app.alerts.buttons["OK"].tap()
        XCTAssertFalse(item("sessionScreen").exists)
    }

    /// The files at once, without its screen before them.
    func testTheMenuOfALongPress() {
        let row = find("Müller Werkstatt")
        row.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Dateien"].firstMatch.waitForExistence(timeout: 5))
        shot("agent-1-menu")
        app.buttons["Dateien"].firstMatch.tap()
        XCTAssertTrue(item("file-Notizen.txt").waitForExistence(timeout: 15))
        item("closeFiles").tap()
        XCTAssertTrue(row.waitForExistence(timeout: 10))
    }

    /// A real one on a throwaway Matgate: its picture, what is typed, its files, its shell. The pictures show nothing of the server.
    func testLive() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let name = environment["MATGATE_LIVE_AGENT"], !name.isEmpty, environment["MATGATE_TOKEN"]?.isEmpty == false else { throw XCTSkip("no throwaway Matgate") }
        app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE"]
        for key in ["MATGATE_SERVER", "MATGATE_TOKEN"] { app.launchEnvironment[key] = environment[key] }
        app.launchEnvironment["MATGATE_NAME"] = "Test"
        app.launch()
        if isPad {
            XCUIDevice.shared.orientation = .landscapeLeft
            XCTAssertTrue(item("sidebar.matgate").waitForExistence(timeout: 30))
            item("sidebar.matgate").tap()
        } else {
            XCTAssertTrue(app.tabBars.buttons["Verbindungen"].waitForExistence(timeout: 30))
            app.tabBars.buttons["Verbindungen"].tap()
        }
        let row = app.staticTexts[name].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        let screen = item("sessionScreen")
        XCTAssertTrue(screen.waitForExistence(timeout: 40))
        XCTAssertTrue(wait(30) { (screen.value as? String)?.contains("phase=live") == true && (screen.value as? String)?.contains("size=1280x800") == true }, "\(screen.value ?? "")")
        sleep(3)
        shot("live-agent-1-screen")
        press("bar.keyboard")
        sleep(2)
        app.typeText("Hallo Agent\n")
        sleep(2)
        XCTAssertTrue((screen.value as? String)?.contains("phase=live") == true, "one device at a time: iPhone and iPad after each other")
        shot("live-agent-2-typed")
        press("agent.files")
        XCTAssertTrue(app.staticTexts["Freigabe"].firstMatch.waitForExistence(timeout: 20))
        app.staticTexts["Freigabe"].firstMatch.tap()
        XCTAssertTrue(item("file-hallo.txt").waitForExistence(timeout: 20))
        shot("live-agent-3-files")
        item("agent.terminal").tap()
        let terminal = item("terminal")
        XCTAssertTrue(terminal.waitForExistence(timeout: 30))
        sleep(3)
        app.typeText("echo $((40+2))-agent; id -un\n")
        sleep(3)
        shot("live-agent-4-terminal")
        press("agent.screen")
        XCTAssertTrue(screen.waitForExistence(timeout: 20))
        XCTAssertTrue(wait(10) { (screen.value as? String)?.contains("phase=live") == true })
        shot("live-agent-5-back")
    }

    // MARK: helpers

    private func wait(_ seconds: Double, _ done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if done() { return true }; usleep(300_000) }
        return done()
    }

    private func find(_ name: String) -> XCUIElement {
        app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE"]
        for (name, value) in ["MATGATE_DEMO": "1", "MATGATE_NO_BROWSER": "1", "MATGATE_APPEARANCE": ProcessInfo.processInfo.environment["MATGATE_APPEARANCE"] ?? "light"] {
            app.launchEnvironment[name] = value
        }
        app.launch()
        if isPad {
            XCUIDevice.shared.orientation = .landscapeLeft
            XCTAssertTrue(item("sidebar.matgate").waitForExistence(timeout: 30))
            item("sidebar.matgate").tap()
            let folder = app.staticTexts["Kunden"].firstMatch
            XCTAssertTrue(folder.waitForExistence(timeout: 10))
            folder.tap()
        } else {
            XCTAssertTrue(app.tabBars.buttons["Verbindungen"].waitForExistence(timeout: 30))
            app.tabBars.buttons["Verbindungen"].tap()
            let field = app.searchFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            field.tap()
            field.typeText("Müller")
        }
        let row = app.buttons.matching(identifier: "connection").matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), name)
        return row
    }

    private func open(_ name: String) { find(name).tap() }

    private func item(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    /// A button of the unfolded bar, which folds by itself.
    private func press(_ id: String) {
        for _ in 0..<6 {
            let button = item(id)
            if button.exists, button.isHittable { return button.tap() }
            let menu = item("bar.menu")
            if menu.exists, menu.isHittable, !item("disconnect").exists { menu.tap() }
            _ = button.waitForExistence(timeout: 3)
        }
        shot("agent-no-\(id)")
        XCTFail("\(id) cannot be reached")
    }

    private func shot(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"], !folder.isEmpty else { return }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent((isPad ? "ipad-" : "") + name + ".png"))
    }
}
