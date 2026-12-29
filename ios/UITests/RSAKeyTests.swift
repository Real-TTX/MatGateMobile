import XCTest

/// An RSA key pasted into the form opens a terminal on a throwaway server with an RSA host key alone (docs/MATGATE.md › 16): `MATGATE_LIVE_RSA` (its host),
/// `MATGATE_LIVE_RSA_KEYS` (the whole path of the folder with the test keys on the Mac). Skipped without them.
final class RSAKeyTests: XCTestCase {
    private var app: XCUIApplication!
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private func item(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func shot(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"] else { return }
        sleep(1)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(isPad ? "ipad" : "iphone")-rsa-\(name).png"))
    }

    private func reach(_ element: XCUIElement) {
        for _ in 0..<8 where !(element.exists && element.isHittable && element.frame.maxY < app.frame.maxY - 90) { app.swipeUp(velocity: .slow) }
        if !(element.exists && element.isHittable) { shot("not-reached") }
        XCTAssertTrue(element.exists && element.isHittable, element.debugDescription)
    }

    override func setUp() {
        continueAfterFailure = false
        _ = XCUIApplication.noWaitForCrashReports
    }

    func testAPastedKeyOpensATerminal() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let host = environment["MATGATE_LIVE_RSA"], !host.isEmpty, let folder = environment["MATGATE_LIVE_RSA_KEYS"] else {
            throw XCTSkip("MATGATE_LIVE_RSA or its keys not set")
        }
        for (name, passphrase) in [("id_rsa8192", nil), ("id_rsa4096_pass", "test-passphrase")] as [(String, String?)] {
            app = XCUIApplication()
            app.launchArguments = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE"]
            app.launchEnvironment = ["MATGATE_DEMO": "1", "MATGATE_LIVE_SSH": host + ":14888"]
            app.launch(for: self)
            UIPasteboard.general.string = try String(contentsOfFile: folder + "/" + name, encoding: .utf8)
            if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
            XCTAssertTrue(item("add").waitForExistence(timeout: 30))
            if isPad { item("sidebar.own").tap() } else { app.tabBars.buttons["Verbindungen"].tap() }
            let row = app.buttons.matching(identifier: "connection").matching(NSPredicate(format: "label CONTAINS 'Live SSH'")).firstMatch
            _ = row.waitForExistence(timeout: 5)
            reach(row)
            row.press(forDuration: 1.2)
            XCTAssertTrue(app.buttons["Bearbeiten"].firstMatch.waitForExistence(timeout: 5))
            app.buttons["Bearbeiten"].firstMatch.tap()
            XCTAssertTrue(app.textFields["connectionName"].waitForExistence(timeout: 10))
            reach(item("pasteKey"))
            item("pasteKey").tap()
            XCTAssertTrue(item("connectionKeyName").waitForExistence(timeout: 5))
            XCTAssertFalse(item("keyProblem").exists)
            shot("form-" + name)
            item("saveConnection").tap()
            XCTAssertTrue(app.textFields["connectionName"].waitForNonExistence(timeout: 10))

            reach(row)
            row.tap()
            let once = item("certificateOnce")
            XCTAssertTrue(once.waitForExistence(timeout: 30))
            XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'RSA'")).firstMatch.exists)
            shot("hostkey-" + name)
            once.tap()
            if let passphrase {
                XCTAssertTrue(item("passphrase").waitForExistence(timeout: 10))
                item("passphrase").typeText(passphrase)
                item("passphraseSend").tap()
            }
            // (no password is asked: the key signs in)
            let terminal = item("terminal")
            XCTAssertTrue(terminal.waitForExistence(timeout: 20))
            let live = NSPredicate(format: "value CONTAINS 'phase=live' AND value CONTAINS '$'")
            wait(for: [expectation(for: live, evaluatedWith: terminal)], timeout: 30)
            app.typeText("echo RSA-$((6*7))\n")
            wait(for: [expectation(for: NSPredicate(format: "value CONTAINS 'RSA-42'"), evaluatedWith: terminal)], timeout: 15)
            shot("terminal-" + name)
        }
        UIPasteboard.general.items = []
    }
}
