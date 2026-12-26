import MatTestSupport
import XCTest

/// The raw pictures of the App Store (`scripts/store-shots.sh`, on an iPhone Pro Max and an iPad Pro 13"): the same scenes in German and English against the demo
/// server of the App Review (invented data only; `MATGATE_SERVER` + `MATGATE_TOKEN`). `store/render.mjs` puts their headings above them.
final class StoreScreenshotTests: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }
    private var isEnglish: Bool { environment["SCREENSHOT_LANGUAGE"] == "en" }
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(environment["SCREENSHOT_CLASS"] == "StoreScreenshotTests", "the pictures of the App Store: only when asked for")
        // XCTest waits five minutes at the end of every UI test for crash reports that never come on the Mac mini
        let nothing: @convention(block) (AnyObject) -> Void = { _ in }
        if let method = class_getClassMethod(XCTestCase.self, NSSelectorFromString("waitForPendingCrashReports")) {
            method_setImplementation(method, imp_implementationWithBlock(nothing))
        }
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    private func text(_ german: String, _ english: String) -> String { isEnglish ? english : german }

    private func launch(_ variables: [String: String] = [:], look: String = "light", arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(\(environment["SCREENSHOT_LANGUAGE"] ?? "de"))", "-AppleLocale", environment["SCREENSHOT_LOCALE"] ?? "de_DE"] + arguments
        for (name, value) in environment where name.hasPrefix("MATGATE_") { app.launchEnvironment[name] = value }
        for (name, value) in variables { app.launchEnvironment[name] = value.isEmpty ? nil : value }
        app.launchEnvironment["MATGATE_APPEARANCE"] = look
        app.launchEnvironment["MATGATE_NO_BROWSER"] = "1"
        app.launch()
        return app
    }

    private func item(_ app: XCUIApplication, _ identifier: String, _ label: String? = nil) -> XCUIElement {
        let all = app.descendants(matching: .any).matching(identifier: identifier)
        return label.map { all.matching(NSPredicate(format: "label CONTAINS %@", $0)).firstMatch } ?? all.firstMatch
    }

    private func expect(_ element: XCUIElement, _ app: XCUIApplication, _ name: String, timeout: TimeInterval = 40) {
        guard !element.waitForExistence(timeout: timeout) else { return }
        shot(name + "-failed")
        if let folder = environment["SCREENSHOT_DIR"] { try? app.debugDescription.write(toFile: folder + "/\(name)-failed.txt", atomically: true, encoding: .utf8) }
        XCTFail("\(name): \(element) did not appear")
    }

    private func page(_ app: XCUIApplication, _ index: Int, _ name: String) {
        if isPad { item(app, "sidebar.\(name)").tap() } else { app.tabBars.buttons.element(boundBy: index).tap() }
    }

    private func shot(_ name: String) {
        guard let folder = environment["SCREENSHOT_DIR"], !folder.isEmpty else { return XCTFail("SCREENSHOT_DIR is missing") }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let file = URL(fileURLWithPath: folder).appendingPathComponent("store-\(isPad ? "ipad" : "iphone")-\(isEnglish ? "en" : "de")-\(name).png")
        XCTAssertNoThrow(try IPadScreenshotCase.upright(XCUIScreen.main.screenshot()).write(to: file), "the picture was not saved: is the disk full?")
    }

    /// The invented library, without the demo server.
    private let demo = ["MATGATE_DEMO": "1", "MATGATE_HOUR": "9", "MATGATE_SERVER": "", "MATGATE_TOKEN": ""]

    /// The remote desktop is there: the session is live and its picture is no longer one colour.
    private func waitForPicture(_ app: XCUIApplication, _ name: String) {
        let screen = item(app, "sessionScreen")
        expect(screen, app, name)
        for _ in 0..<40 {
            var values: [String: String] = [:]
            for part in (screen.value as? String ?? "").split(separator: " ") {
                let pair = part.split(separator: "=", maxSplits: 1)
                if pair.count == 2 { values[String(pair[0])] = String(pair[1]) }
            }
            if values["phase"] == "live", (Double(values["variety"] ?? "0") ?? 0) > 0.05 { return }
            sleep(1)
        }
        shot(name + "-failed")
        XCTFail("\(name): no picture – \(screen.value as? String ?? "no value")")
    }

    private func waitForText(_ app: XCUIApplication, _ words: String, _ name: String) {
        let terminal = item(app, "terminal")
        expect(terminal, app, name)
        for _ in 0..<25 {
            if let value = terminal.value as? String, value.contains(words) { return }
            sleep(1)
        }
        shot(name + "-failed")
        XCTFail("\(name): no \(words) – \(terminal.value as? String ?? "no value")")
    }

    private func open(_ app: XCUIApplication, _ connection: String, _ name: String) {
        page(app, 1, isPad ? "folder" : "matgate") // (the iPad shows the folders; the three connections lie in "Demo")
        let row = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", connection)).firstMatch
        expect(row, app, name)
        row.tap()
    }

    /// A real session of the demo server: Xfce over RDP.
    func test1Session() throws {
        let app = launch()
        if isPad {
            open(app, "(VNC)", "1-session")
            waitForPicture(app, "1-session")
            item(app, "toHome").tap()
            sleep(1)
        }
        open(app, "(RDP)", "1-session")
        waitForPicture(app, "1-session")
        sleep(14) // the programs of the desktop open
        shot("1-session")
        guard !isPad else { return }
        item(app, "bar.keyboard").tap()
        sleep(3)
        shot("5-keyboard")
    }

    func test2Home() throws {
        let app = launch(demo)
        expect(item(app, "connection"), app, "2-home")
        sleep(2)
        shot("2-home")
        page(app, 1, "own")
        expect(item(app, "connection"), app, "4-library")
        sleep(2)
        shot("4-library")
    }

    func test3Terminal() throws {
        let app = launch(demo, look: "dark")
        expect(item(app, "connection"), app, "3-terminal")
        page(app, 1, "own")
        let row = app.staticTexts[text("NAS-Konsole", "NAS console")].firstMatch
        for _ in 0..<4 where !(row.exists && row.isHittable) { app.swipeUp() }
        expect(row, app, "3-terminal")
        row.tap()
        expect(item(app, "certificateTrust"), app, "3-terminal")
        item(app, "certificateTrust").tap()
        waitForText(app, "demo@", "3-terminal")
        // (the introduction of a new iPhone's keyboard, when it comes in spite of store-shots.sh)
        let introduction = app.buttons[text("Fortfahren", "Continue")].firstMatch
        if introduction.waitForExistence(timeout: 3) { introduction.tap() }
        app.typeText("ls\n")
        app.typeText("df -h\n")
        app.typeText("uptime\n")
        waitForText(app, "12 days", "3-terminal")
        sleep(1)
        shot("3-terminal")
    }

    /// A database of a MatGate (invented answers).
    func test6Database() throws {
        let app = launch(demo)
        expect(item(app, "connection"), app, "6-database")
        page(app, 1, "matgate")
        let shop = app.staticTexts[text("Warenwirtschaft", "Stock control")].firstMatch
        for _ in 0..<6 where !(shop.exists && shop.isHittable) { app.swipeUp() }
        expect(shop, app, "6-database")
        shop.tap()
        for step in ["shop", text("kunden", "customers")] {
            expect(app.staticTexts[step].firstMatch, app, "6-database")
            app.staticTexts[step].firstMatch.tap()
        }
        expect(item(app, "dbRow"), app, "6-database")
        sleep(2)
        shot("6-database")
    }
}
