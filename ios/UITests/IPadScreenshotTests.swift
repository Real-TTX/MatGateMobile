import MatTestSupport
import XCTest

/// The iPad's layout with the invented library (`MATGATE_DEMO=1`; `SCREENSHOT_CLASS=IPadScreenshotTests`, on the simulator "MatGate iPad Pro 13 (M5)"):
/// the sidebar (Offene Sitzungen, Favoriten, Auf diesem Gerät with its folders, the Matgate) beside a level of the library, a session over the whole screen,
/// the settings as a sheet – held across and upright, light and dark – and a narrow window with the tabs of the phone (`MATGATE_NARROW=1`).
final class IPadScreenshotTests: IPadScreenshotCase {
    override var prefix: String { "MATGATE_" }

    override func setUp() {
        super.setUp()
        _ = XCUIApplication.noWaitForCrashReports
    }

    private func launchDemo(_ look: String, narrow: Bool = false) -> XCUIApplication {
        launch(look, narrow: narrow, extra: ["MATGATE_DEMO": "1", "MATGATE_NO_BROWSER": "1"])
    }

    func test1Light() throws {
        tour("light")
    }

    func test2Dark() throws {
        tour("dark")
    }

    func test3Narrow() throws {
        let app = launchDemo("light", narrow: true)
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 30), "a narrow window shows the tabs")
        XCTAssertFalse(item(app, "sidebar.own").exists)
        XCTAssertTrue(item(app, "connection").waitForExistence(timeout: 30))
        sleep(1)
        shot(app, "ipad-30-narrow")

        // a session in a narrow window: the phone's full screen
        item(app, "connection").tap()
        waitForPicture(app, "ipad-31-narrow-session")
        let disconnect = item(app, "disconnect")
        if !disconnect.exists || !disconnect.isHittable { item(app, "bar.menu").tap() }
        sleep(1)
        shot(app, "ipad-31-narrow-session")
        disconnect.tap()
    }

    /// A terminal (the invented shell of "NAS-Konsole") beside a desktop session: the tab strip shows both, held across and upright – the
    /// terminal's columns follow the window – light and dark.
    func test4Terminal() throws {
        for look in ["light", "dark"] {
            let app = launchDemo(look)
            XCUIDevice.shared.orientation = .landscapeLeft
            expect(item(app, "sidebar.own"), in: app, "ipad-40-terminal-\(look)", timeout: 30)
            item(app, "sidebar.own").tap()
            // a desktop first, then the terminal: two tabs
            expect(item(app, "connection"), in: app, "ipad-40-terminal-\(look)")
            item(app, "connection").tap()
            waitForPicture(app, "ipad-40-terminal-\(look)")
            home(app)
            item(app, "sidebar.own").tap()
            let row = app.staticTexts["NAS-Konsole"].firstMatch
            expect(row, in: app, "ipad-40-terminal-\(look)")
            row.tap()
            let trust = item(app, "certificateTrust")
            expect(trust, in: app, "ipad-40-terminal-\(look)")
            trust.tap()
            let terminal = item(app, "terminal")
            waitForText(app, terminal, "demo@werkstatt", "ipad-40-terminal-\(look)")
            app.typeText("ls\n")
            waitForText(app, terminal, "projekte", "ipad-40-terminal-\(look)")
            XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "sessionTab").count, 2, "a desktop and a terminal")
            let across = terminal.value as? String ?? ""
            sleep(1)
            shot(app, "ipad-40-terminal-across-\(look)")
            XCUIDevice.shared.orientation = .portrait
            sleep(2)
            XCTAssertNotEqual(terminal.value as? String ?? "", across, "upright: another size")
            // with a hardware keyboard too, which leaves only the row of keys: the terminal ends where that begins
            let keys = item(app, "keyBar")
            let below = keys.exists ? keys.frame.minY : app.windows.firstMatch.frame.maxY
            print("TERMINAL \(look) upright: \(terminal.frame), keys \(keys.exists ? keys.frame : .zero), keyboard \(app.keyboards.firstMatch.exists), \((terminal.value as? String ?? "").prefix(60))")
            XCTAssertEqual(terminal.frame.maxY, below, accuracy: 30, "upright: the terminal reaches the row of keys")
            shot(app, "ipad-41-terminal-upright-\(look)")
            app.terminate()
        }
    }

    private func waitForText(_ app: XCUIApplication, _ terminal: XCUIElement, _ text: String, _ name: String, timeout: TimeInterval = 20) {
        expect(terminal, in: app, name, timeout: 20)
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if let value = terminal.value as? String, value.hasPrefix("phase=live"), value.contains(text) { return }
            sleep(1)
        }
        shot(app, name + "-failed")
        XCTFail("\(name): no \(text) – \(terminal.value as? String ?? "no value")")
    }

    /// The key bar's two rows (every key one line high) and the picture under the keyboard: it is not shrunk by the keyboard's height (it
    /// resized an "auto" desktop each time; the 20 points the split view then gives the home indicator still go – docs/MATGATE.md › 8) (11.12.2026).
    func test5SafeArea() throws {
        let app = launchDemo("light")
        XCUIDevice.shared.orientation = .landscapeLeft
        expect(item(app, "connection"), in: app, "ipad-40-keybar", timeout: 30)
        item(app, "connection").tap()
        waitForPicture(app, "ipad-40-keybar")
        let screen = item(app, "sessionScreen")
        sleep(3)
        let before = screen.frame.height
        item(app, "bar.keyboard").tap()
        let bar = item(app, "sessionBar")
        expect(bar, in: app, "ipad-40-keybar")
        sleep(2)
        XCTAssertGreaterThanOrEqual(screen.frame.height, before - 24, "the keyboard does not shrink the picture: \(before) → \(screen.frame.height)")
        // the bar lifts itself above the keyboard (the session page leaves SwiftUI's keyboard area out; 21.12.2026)
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            XCTAssertLessThanOrEqual(bar.frame.maxY, keyboard.frame.minY + 1, "the bar is not behind the keyboard: \(bar.frame) / \(keyboard.frame)")
        }
        item(app, "bar.keys").tap()
        expect(item(app, "keyPanel"), in: app, "ipad-40-keybar", timeout: 5)
        sleep(1)
        for id in ["esc", "tab", "ctrl", "alt", "win", "delete", "ctrl-c", "ctrl-v", "ctrl-alt-delete", "f1", "f12", "home", "pageup", "printscreen", "altgr"] {
            let key = item(app, "key." + id)
            guard key.exists else { continue }
            XCTAssertLessThan(key.frame.height, 50, "\(id) is one line: \(key.frame)")
        }
        shot(app, "ipad-40-keybar")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        shot(app, "ipad-40b-keybar-upright")
        item(app, "panel.close").tap()
        item(app, "bar.keyboard").tap()
        sleep(2)
        // the keyboard went: the picture as tall as before it came (SwiftUI kept the keyboard's height; 21.12.2026)
        XCTAssertGreaterThan(screen.frame.height, app.windows.firstMatch.frame.height * 0.75, "the picture full height without the keyboard: \(screen.frame)")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(1)
        item(app, "disconnect").tap()
    }

    /// The numbers in the picture on the iPad: large with the graph, then medium in the bottom right corner; light and dark (11.12.2026).
    /// The demo Matgate's database and website on the iPad, held across: full screen over the split view, the grid of a table with room for its
    /// columns, the web view (docs/MATGATE.md › 17).
    func test8DataViews() throws {
        let app = launchDemo("light")
        XCUIDevice.shared.orientation = .landscapeLeft
        let matgate = item(app, "sidebar.matgate")
        expect(matgate, in: app, "ipad-60-database", timeout: 30)
        matgate.tap()
        let shop = app.staticTexts["Warenwirtschaft"].firstMatch
        expect(shop, in: app, "ipad-60-database")
        shop.tap()
        expect(app.staticTexts["shop"].firstMatch, in: app, "ipad-60-database")
        app.staticTexts["shop"].firstMatch.tap()
        expect(app.staticTexts["kunden"].firstMatch, in: app, "ipad-60-database")
        app.staticTexts["kunden"].firstMatch.tap()
        expect(item(app, "dbRow"), in: app, "ipad-60-database")
        sleep(1)
        shot(app, "ipad-60-database")
        for _ in 0..<2 { app.navigationBars.buttons.element(boundBy: 0).tap() }
        item(app, "closeBrowser").tap()
        let router = app.staticTexts["Router-Verwaltung"].firstMatch
        expect(router, in: app, "ipad-61-website")
        router.tap()
        expect(app.webViews.staticTexts["verbunden"].firstMatch, in: app, "ipad-61-website", timeout: 20)
        sleep(1)
        shot(app, "ipad-61-website")
        item(app, "closeBrowser").tap()
        XCUIDevice.shared.orientation = .portrait
    }

    func test6Performance() throws {
        performance("light")
    }

    func test7PerformanceDark() throws {
        performance("dark")
    }

    private func performance(_ look: String) {
        let app = launchDemo(look)
        XCUIDevice.shared.orientation = .landscapeLeft
        expect(item(app, "connection"), in: app, "ipad-50-perf-\(look)", timeout: 30)
        item(app, "connection").tap()
        waitForPicture(app, "ipad-50-perf-\(look)")
        choose(app, "perfSize", "Groß")
        let overlay = item(app, "perfOverlay")
        expect(overlay, in: app, "ipad-50-perf-\(look)", timeout: 5)
        sleep(6)
        XCTAssertTrue(overlay.label.contains("fps"), "the numbers: \(overlay.label)")
        shot(app, "ipad-50-perf-large-\(look)")
        choose(app, "perfSize", "Mittel")
        choose(app, "perfCorner", "Unten rechts")
        XCUIDevice.shared.orientation = .portrait
        sleep(3)
        shot(app, "ipad-51-perf-medium-upright-\(look)")
        XCUIDevice.shared.orientation = .landscapeLeft
        choose(app, "perfCorner", "Oben links")
        choose(app, "perfSize", "Aus")
        item(app, "disconnect").tap()
    }

    private func choose(_ app: XCUIApplication, _ picker: String, _ option: String) {
        let menu = item(app, picker)
        // just turned, the line is still changing and the panel may not come: once more
        for _ in 0..<3 where !menu.exists {
            if !item(app, "display").exists && item(app, "bar.menu").exists { item(app, "bar.menu").tap() }
            item(app, "display").tap()
            _ = menu.waitForExistence(timeout: 3)
        }
        expect(menu, in: app, "menu-" + picker, timeout: 2)
        menu.tap()
        let choice = app.buttons[option].firstMatch
        expect(choice, in: app, "menu-" + option, timeout: 5)
        choice.tap()
        sleep(1)
        // the panel closes with a tap beside it
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap()
        sleep(1)
    }

    /// From a session back to Home, where the sidebar is.
    private func home(_ app: XCUIApplication) {
        item(app, "toHome").tap()
        XCTAssertTrue(item(app, "sidebar.session").waitForExistence(timeout: 5), "the session goes on, it is in the sidebar")
        sleep(1)
    }

    /// Waits until the session is live and shows a picture (the DEBUG probe of its screen: frames > 0, more than 5 % not one colour).
    private func waitForPicture(_ app: XCUIApplication, _ name: String, timeout: TimeInterval = 30) {
        let screen = item(app, "sessionScreen")
        expect(screen, in: app, name, timeout: 20)
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            var values: [String: String] = [:]
            for part in (screen.value as? String ?? "").split(separator: " ") {
                let pair = part.split(separator: "=", maxSplits: 1)
                if pair.count == 2 { values[String(pair[0])] = String(pair[1]) }
            }
            if values["phase"] == "live", (Int(values["frames"] ?? "0") ?? 0) > 0, (Double(values["variety"] ?? "0") ?? 0) > 0.05 {
                return
            }
            sleep(1)
        }
        shot(app, name + "-failed")
        XCTFail("\(name): no picture – \(screen.value as? String ?? "no value")")
    }

    private func tour(_ look: String) {
        let app = launchDemo(look)
        XCUIDevice.shared.orientation = .landscapeLeft
        expect(item(app, "sidebar.own"), in: app, "ipad-01-library-across-\(look)", timeout: 30)
        expect(item(app, "connection"), in: app, "ipad-01-library-across-\(look)")
        sleep(1)
        expectReadable(app, "ipad-01-library-across-\(look)")
        shot(app, "ipad-01-library-across-\(look)")

        // a folder of this device from the sidebar
        let office = app.staticTexts["Büro"].firstMatch
        expect(office, in: app, "ipad-02-folder-across-\(look)")
        office.tap()
        sleep(1)
        shot(app, "ipad-02-folder-across-\(look)")

        // the Matgate
        let matgate = item(app, "sidebar.matgate")
        expect(matgate, in: app, "ipad-03-matgate-across-\(look)")
        matgate.tap()
        sleep(1)
        shot(app, "ipad-03-matgate-across-\(look)")

        // a session, then upright
        item(app, "sidebar.own").tap()
        expect(item(app, "connection"), in: app, "ipad-04-session-across-\(look)")
        item(app, "connection").tap()
        expect(item(app, "disconnect"), in: app, "ipad-04-session-across-\(look)")
        XCTAssertFalse(item(app, "sidebar.home").exists && item(app, "sidebar.home").isHittable, "the session has the whole screen")
        waitForPicture(app, "ipad-04-session-across-\(look)")
        sleep(1)
        shot(app, "ipad-04-session-across-\(look)")

        // Home and back by the sidebar, then a second session from the favourites: the tab strip above the session shows both
        home(app)
        item(app, "sidebar.session").tap()
        expect(item(app, "disconnect"), in: app, "ipad-04-session-again-\(look)")
        home(app)
        item(app, "sidebar.favorite").tap()
        expect(item(app, "sessionTabs"), in: app, "ipad-04c-tabs-\(look)")
        waitForPicture(app, "ipad-04c-tabs-\(look)")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "sessionTab").count, 2, "two tabs")
        sleep(1)
        shot(app, "ipad-04c-tabs-\(look)")
        // the other tab, then this one ends ("Trennen")
        app.descendants(matching: .any).matching(identifier: "sessionTab").element(boundBy: 0).tap()
        sleep(1)
        app.descendants(matching: .any).matching(identifier: "sessionTab").element(boundBy: 1).tap()
        sleep(1)
        item(app, "disconnect").tap()
        sleep(1)
        // its end leads to Home; the first connection again: its running session shows (the second open once left the folder on screen)
        expect(item(app, "sidebar.own"), in: app, "ipad-04b-reopen-\(look)")
        item(app, "sidebar.own").tap()
        expect(item(app, "connection"), in: app, "ipad-04b-reopen-\(look)")
        item(app, "connection").tap()
        expect(item(app, "disconnect"), in: app, "ipad-04b-reopen-\(look)")
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(item(app, "sessionTabs").waitForExistence(timeout: 10), "the line folds by itself")
        sleep(1)
        if app.windows.firstMatch.frame.width >= 860 {
            // a 13-inch iPad has room for everything upright as well (`padWide`): nothing folds
            XCTAssertTrue(item(app, "disconnect").exists, "tabs and actions in one line")
            XCTAssertFalse(item(app, "bar.menu").exists, "nothing to unfold")
            shot(app, "ipad-05-session-upright-\(look)")
        } else {
            // turned upright the line folds by itself: the tabs with the keyboard and paste
            XCTAssertTrue(item(app, "disconnect").waitForNonExistence(timeout: 3), "the actions are away")
            shot(app, "ipad-05-session-upright-\(look)")
            // the one line changes: the actions in the place of the tabs, the picture keeps its height
            let height = item(app, "sessionScreen").frame.height
            item(app, "bar.menu").tap()
            XCTAssertTrue(item(app, "disconnect").waitForExistence(timeout: 3), "the actions of the changed line")
            XCTAssertFalse(item(app, "sessionTabs").exists, "in the place of the tabs")
            sleep(1)
            shot(app, "ipad-05b-session-upright-actions-\(look)")
            XCTAssertEqual(item(app, "sessionScreen").frame.height, height, "the picture stays as it is")
        }
        item(app, "disconnect").tap()
        XCTAssertTrue(item(app, "sessionScreen").waitForNonExistence(timeout: 5), "Trennen ends it")
        sleep(1)
        shot(app, "ipad-06-library-upright-\(look)")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)

        // the settings: a sheet of a form's size
        item(app, "sidebar.settings").tap()
        expect(item(app, "appHeader"), in: app, "ipad-07-settings-across-\(look)")
        sleep(1)
        shot(app, "ipad-07-settings-across-\(look)")
    }
}
