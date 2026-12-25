import MatTestSupport
import XCTest

/// How much of the iPad's height the frame of a session takes, held across and upright: one line (`BarStrip.lineHeight`) and nothing else – no status bar, no bar
/// of the page, no sidebar (25.12.2026, the owner: "iPad-Ansicht ist blöd, fehlt viel Platz in der Höhe"). Its first button leads back to Home.
final class PadHeightTests: IPadScreenshotCase {
    override var prefix: String { "MATGATE_" }

    override func setUp() {
        super.setUp()
        _ = XCUIApplication.noWaitForCrashReports
    }

    func test1Session() throws {
        let app = launch("light", extra: ["MATGATE_DEMO": "1", "MATGATE_NO_BROWSER": "1"])
        XCUIDevice.shared.orientation = .landscapeLeft
        expect(item(app, "connection"), in: app, "pad-1-home-across", timeout: 30)
        sleep(1)
        shot(app, "pad-1-home-across")
        item(app, "connection").tap()
        expect(item(app, "sessionScreen"), in: app, "pad-2-session-across", timeout: 20)
        sleep(4)
        shot(app, "pad-2-session-across")
        measure(app, "across")
        XCUIDevice.shared.orientation = .portrait
        sleep(3)
        shot(app, "pad-3-session-upright")
        measure(app, "upright")
        // back to Home: the bar of the page and the sidebar are there again, the session goes on
        item(app, "toHome").tap()
        XCTAssertTrue(item(app, "add").waitForExistence(timeout: 5), "Home with its bar")
        sleep(1)
        shot(app, "pad-4-home-upright")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(item(app, "sidebar.home").waitForExistence(timeout: 5), "the sidebar is back")
        XCTAssertTrue(item(app, "sidebar.session").exists, "the session goes on")
        sleep(1)
        shot(app, "pad-5-home-open")
    }

    /// A terminal has the same line.
    func test2Terminal() throws {
        let app = launch("dark", extra: ["MATGATE_DEMO": "1", "MATGATE_NO_BROWSER": "1"])
        XCUIDevice.shared.orientation = .landscapeLeft
        expect(item(app, "sidebar.own"), in: app, "pad-6-terminal", timeout: 30)
        item(app, "sidebar.own").tap()
        expect(item(app, "connection"), in: app, "pad-6-list")
        sleep(1)
        shot(app, "pad-6-list")
        app.staticTexts["NAS-Konsole"].firstMatch.tap()
        expect(item(app, "certificateTrust"), in: app, "pad-7-terminal")
        item(app, "certificateTrust").tap()
        expect(item(app, "terminal"), in: app, "pad-7-terminal", timeout: 20)
        sleep(2)
        shot(app, "pad-7-terminal")
        XCTAssertLessThanOrEqual(item(app, "terminal").frame.minY, 52, "one line above the terminal")
    }

    private func measure(_ app: XCUIApplication, _ name: String) {
        let window = app.windows.firstMatch.frame, screen = item(app, "sessionScreen").frame
        print("PADHEIGHT \(name): window \(window.size), picture \(screen), above \(screen.minY), below \(window.maxY - screen.maxY)")
        XCTAssertLessThanOrEqual(screen.minY, 52, "\(name): one line above the picture")
        XCTAssertEqual(screen.maxY, window.maxY, accuracy: 1, "\(name): the picture reaches the lower edge")
        XCTAssertEqual(screen.width, window.width, accuracy: 1, "\(name): and is as wide as the screen")
    }
}
