import XCTest

/// What fills the screen is turned there and back twice, with the keyboard and the bar unfolded and without: every turn comes to rest, and what was there is
/// there again. A terminal turned back upright could hang for good (28.12.2026) – when it does depends on what the keyboard does at that moment;
/// `SessionPageTests` makes it happen every time.
final class TurnTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        _ = XCUIApplication.noWaitForCrashReports
    }

    override func tearDown() { XCUIDevice.shared.orientation = .portrait }

    func testATerminalWithTheKeyboard() { terminal(keyboard: true) }
    func testATerminalWithoutTheKeyboard() { terminal(keyboard: false) }

    /// Only the row of keys at the bottom, as with a hardware keyboard: held across and turned upright the terminal kept its height on an iPad, and a quarter of the
    /// screen stayed empty (28.12.2026).
    func testATerminalWithOnlyItsKeys() { terminal(keyboard: false, keys: true) }

    private func terminal(keyboard: Bool, keys: Bool = false) {
        open("NAS-Konsole", ["-keyboard.keyBarAlways", keys ? "YES" : "NO"])
        XCTAssertTrue(item("certificateTrust").waitForExistence(timeout: 15), "the host key")
        item("certificateTrust").tap()
        XCTAssertTrue(wait { self.probe("terminal", "phase") == "live" && self.keyboardIsUp }, "a shell with its keyboard")
        if !keyboard {
            item(phone ? "bar.keyboard" : "keyboard").tap()
            XCTAssertTrue(wait { !self.keyboardIsUp }, "the keyboard is away")
        }
        if keys { XCTAssertTrue(wait { self.item("keyBar").exists }, "the row of keys") }
        thereAndBack("terminal", keyboard: keyboard) { () -> String? in
            guard self.item("terminal").frame.minY >= 0 else { return nil }
            if keys, self.item("keyBar").exists {
                guard abs(self.item("keyBar").frame.minY - self.item("terminal").frame.maxY) < 30 else { return nil }
            }
            // the shell was told where it ended
            return self.probe("terminal", "size") == self.probe("terminal", "sent") ? self.probe("terminal", "size") : nil
        }
    }

    /// The bar beside the picture, as a terminal's: only that one is placed by the safe area.
    func testADesktopWithTheKeyboard() {
        open("Arbeitsplatz Anna", ["-sessionBar.placement", "beside"])
        XCTAssertTrue(wait { self.probe("sessionScreen", "phase") == "live" }, "a desktop")
        item("bar.keyboard").tap()
        XCTAssertTrue(wait { self.keyboardIsUp }, "the keyboard is up")
        thereAndBack("sessionScreen", keyboard: true) { self.probe("sessionScreen", "size") }
    }

    func testFilesADatabaseAndAWebsite() {
        open("Netzlaufwerk")
        XCTAssertTrue(item("closeFiles").waitForExistence(timeout: 15), "the files")
        for _ in 0..<2 { turn(.landscapeLeft, "closeFiles"); turn(.portrait, "closeFiles") }

        open("Warenwirtschaft", server: true)
        XCTAssertTrue(item("database").waitForExistence(timeout: 15), "the databases")
        item("database").tap()
        XCTAssertTrue(item("openQuery").waitForExistence(timeout: 15), "the tables")
        item("openQuery").tap()
        XCTAssertTrue(item("sqlEditor").waitForExistence(timeout: 15), "a query")
        item("sqlEditor").tap()
        for _ in 0..<2 { turn(.landscapeLeft, "sqlEditor"); turn(.portrait, "sqlEditor") }

        open("Router-Verwaltung", server: true)
        XCTAssertTrue(item("website").waitForExistence(timeout: 15), "the website")
        for _ in 0..<2 { turn(.landscapeLeft, "website"); turn(.portrait, "website") }
    }

    // MARK: - turning

    /// `size` of the session, nil while it is not settled.
    private func thereAndBack(_ id: String, keyboard: Bool, size: () -> String?) {
        var sizes: [Bool: String] = [:]
        for round in 0..<2 {
            for across in [false, true] {
                // unfolded the bar needs the most room; it folds itself after a while
                if phone && !item("toLibrary").exists { item("bar.menu").tap() }
                turn(across ? .landscapeLeft : .portrait, id)
                let name = "\(across ? "across" : "upright") \(round)"
                XCTAssertTrue(wait { self.keyboardIsUp == keyboard }, "\(name): the keyboard as it was")
                sleep(1)
                XCTAssertTrue(wait { size() != nil }, "\(name): the other side knows the size: \(item(id).value as? String ?? "")")
                if let before = sizes[across] { XCTAssertTrue(wait(5) { size() == before }, "\(name): \(size() ?? "-"), before \(before)") }
                sizes[across] = size()
                print("TURN \(item("keyBar").exists ? item("keyBar").frame : .zero) \(id) keyboard=\(keyboard) \(name): \(size() ?? "-") \(item(id).frame) in \(app.frame)")
                if phone {
                    for button in ["bar.menu", "bar.keyboard"] { XCTAssertTrue(item(button).isHittable, "\(name): \(button) can be pressed") }
                }
            }
        }
        turn(.portrait, id)
    }

    /// XCUITest waits without end for an app caught in its layout: it is ended then, which is the failure. Not before 75 s: now and then XCUITest misses the end of
    /// an animation and goes on after 60 s by itself, while the app does nothing (seen on the iPad, 28.12.2026).
    private func turn(_ orientation: UIDeviceOrientation, _ id: String) {
        let pid = (app.value(forKey: "processID") as? NSNumber)?.int32Value ?? 0
        let hung = DispatchWorkItem { if pid > 0 { kill(pid, SIGKILL) } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 75, execute: hung)
        XCUIDevice.shared.orientation = orientation
        let alive = app.state == .runningForeground && item(id).waitForExistence(timeout: 5)
        hung.cancel()
        XCTAssertTrue(alive, "\(id): the app hung when it was turned")
    }

    // MARK: - the app

    /// A connection of the demo: of this device, or of its MatGate server.
    private func open(_ name: String, _ arguments: [String] = [], server: Bool = false) {
        // an iPad held across shows the sidebar by itself
        XCUIDevice.shared.orientation = phone ? .portrait : .landscapeLeft
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE"] + arguments
        app.launchEnvironment["MATGATE_DEMO"] = "1"
        app.launchEnvironment["MATGATE_NO_BROWSER"] = "1"
        app.launch(for: self)
        let library = phone ? app.tabBars.buttons["Verbindungen"].firstMatch : item(server ? "sidebar.matgate" : "sidebar.own")
        XCTAssertTrue(library.waitForExistence(timeout: 30), "the app has started")
        library.tap()
        XCTAssertTrue(item("connection").waitForExistence(timeout: 15), "the library")
        // a long list makes its rows only near the screen
        let row = app.staticTexts[name].firstMatch
        _ = row.waitForExistence(timeout: 2)
        for _ in 0..<8 where !(row.exists && row.isHittable) { app.swipeUp() }
        row.tap()
    }

    private var phone: Bool { UIDevice.current.userInterfaceIdiom == .phone }
    private var keyboardIsUp: Bool { app.keyboards.firstMatch.exists }
    private func item(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    private func probe(_ id: String, _ key: String) -> String {
        let value = item(id).value as? String ?? ""
        return value.split(separator: " ").first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) } ?? ""
    }

    private func wait(_ seconds: TimeInterval = 15, for condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return true }
            usleep(200_000)
        }
        return false
    }
}
