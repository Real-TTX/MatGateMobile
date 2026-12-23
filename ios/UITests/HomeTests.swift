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

    private func launch(_ appearance: String) {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE"]
        app.launchEnvironment["MATGATE_DEMO"] = "1"
        app.launchEnvironment["MATGATE_APPEARANCE"] = appearance
        app.launchEnvironment["MATGATE_NO_BROWSER"] = "1"
        app.launch()
    }

    /// Home is first: favourites and what was used last as tiles; the long press offers the actions of that tile; a tap opens it.
    func test1Home() {
        launch("light")
        let anna = app.buttons.matching(identifier: "connection").matching(NSPredicate(format: "label CONTAINS 'Arbeitsplatz Anna'")).firstMatch
        XCTAssertTrue(anna.waitForExistence(timeout: 30), "a favourite")
        XCTAssertTrue(app.staticTexts["Zuletzt verwendet"].exists)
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
    }
}
