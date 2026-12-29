import XCTest

/// Light and dark as a person switches them on the device or in the settings – not with `MATGATE_APPEARANCE`, which hides whatever a page sets for itself
/// (owner, 24.12.2026: "Dark Bright Theme ist noch nicht gut umgesetzt": the session was always dark). The brightness is measured on the picture of the
/// screen: the bar beside the picture, its card, the panels, the keyboard, a sheet, the terminal's bar, and the library after it.
final class AppearanceTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        _ = XCUIApplication.noWaitForCrashReports
        continueAfterFailure = true
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the iPhone's bar")
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        XCUIDevice.shared.appearance = .light
    }

    func testLightBeside() { beside(dark: false) }
    func testDarkBeside() { beside(dark: true) }
    func testLightAcross() { across(dark: false) }
    func testDarkAcross() { across(dark: true) }
    func testLightOver() { over(dark: false) }
    func testDarkOver() { over(dark: true) }
    func testLightTerminal() { terminal(dark: false) }
    func testDarkTerminal() { terminal(dark: true) }

    /// The bar around the island, folded and unfolded, its panels, and back in the library.
    private func beside(dark: Bool) {
        launch(dark: dark, placement: "beside")
        session()
        shot("02-beside")
        expect(dark, below("bar.menu"), "the bar beside the picture")
        unfold()
        shot("03-beside-unfolded")
        expect(dark, below("toLibrary"), "the unfolded bar")
        item("display").tap()
        sleep(1)
        shot("04-display")
        let first = item("resolution"), whole = item("wholePicture")
        let panel = app.popovers.firstMatch.exists ? app.popovers.firstMatch.frame : app.windows.firstMatch.frame
        XCTAssertTrue(first.frame.minY > panel.minY && whole.frame.maxY < panel.maxY, "all of the panel is in sight: \(first.frame) \(whole.frame) in \(panel)")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.96)).tap()
        sleep(1)
        for (button, panel, close, name) in [("bar.keys", "keyPanel", "panel.close", "05-keys"), ("bar.clipboard", "clipboardPanel", "clip.close", "06-clipboard")] {
            unfold()
            item(button).tap()
            XCTAssertTrue(item(panel).waitForExistence(timeout: 5))
            sleep(1)
            shot(name)
            expect(dark, below(close), panel)
            item(close).tap()
            sleep(1)
        }
        item("bar.keyboard").tap()
        sleep(2)
        shot("07-keyboard")
        expect(dark, app.keyboards.firstMatch.frame, "the keyboard")
        item("bar.keyboard").tap()
        sleep(1)
        unfold()
        item("toLibrary").tap()
        usleep(600_000)
        shot("10-back")
        expect(dark, top, "the library after the session")
    }

    private func across(dark: Bool) {
        launch(dark: dark, placement: "beside")
        session()
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        fold()
        shot("08-across")
        unfold()
        shot("09-across-unfolded")
    }

    private func over(dark: Bool) {
        launch(dark: dark, placement: "over")
        session()
        shot("20-over")
        unfold()
        shot("21-over-unfolded")
        expect(dark, below("toLibrary"), "the unfolded bar over the picture")
        guard !dark else { return }
        // switched on the device while the session runs, and back
        XCUIDevice.shared.appearance = .dark
        sleep(2)
        unfold()
        shot("22-over-switched")
        expect(true, below("toLibrary"), "the bar after the device went dark")
    }

    /// The pages, the choice in the settings, the sheet of a host key and the terminal's bar.
    private func terminal(dark: Bool) {
        launch(dark: dark, placement: "beside")
        shot("01-home")
        app.tabBars.buttons["Verbindungen"].tap()
        sleep(1)
        shot("12-connections")
        let console = app.descendants(matching: .any).matching(identifier: "connection").matching(NSPredicate(format: "label CONTAINS 'NAS-Konsole'")).firstMatch
        for _ in 0..<6 where !(console.exists && console.isHittable) { app.swipeUp(velocity: .slow) }
        console.tap()
        let trust = app.buttons["Vertrauen"].firstMatch
        XCTAssertTrue(trust.waitForExistence(timeout: 15), "the host key is asked for")
        sleep(1)
        shot("16-host-key")
        expect(dark, CGRect(x: 20, y: app.windows.firstMatch.frame.maxY - 80, width: 40, height: 40), "the sheet")
        trust.tap()
        sleep(3)
        shot("17-terminal")
        expect(dark, below("bar.menu"), "the terminal's bar")
        unfold()
        shot("18-terminal-unfolded")
        expect(dark, below("toLibrary"), "the terminal's unfolded bar")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        shot("19-terminal-across")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        unfold()
        item("toLibrary").tap()
        sleep(1)
        app.tabBars.buttons["Sitzungen"].tap()
        sleep(1)
        shot("13-sessions")
        app.tabBars.buttons["Einstellungen"].tap()
        sleep(1)
        shot("14-settings")
        // the other one, chosen in the app; then as the device again
        choose(dark ? "Hell" : "Dunkel")
        shot("15-settings-chosen")
        expect(!dark, top, "chosen in the settings")
        choose("Wie das Gerät")
        expect(dark, top, "as the device again")
    }

    // MARK: - tools

    private func choose(_ appearance: String) {
        let picker = item("appearance")
        for _ in 0..<4 where !(picker.exists && picker.isHittable && picker.frame.maxY < app.tabBars.firstMatch.frame.minY) { app.swipeUp(velocity: .slow) }
        picker.tap()
        let choice = app.buttons[appearance].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5), appearance)
        choice.tap()
        sleep(2)
    }

    private func item(_ identifier: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: identifier).firstMatch }

    private func shot(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(prefix)-\(name).png"))
    }

    private var prefix = "light"

    private func launch(dark: Bool, placement: String) {
        prefix = dark ? "dark" : "light"
        XCUIDevice.shared.orientation = .portrait
        XCUIDevice.shared.appearance = dark ? .dark : .light
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE", "-sessionBar.placement", placement]
        app.launchEnvironment["MATGATE_DEMO"] = "1"
        app.launchEnvironment["MATGATE_NO_BROWSER"] = "1"
        app.launch(for: self)
        XCTAssertTrue(item("connection").waitForExistence(timeout: 30))
        sleep(1)
        expect(dark, top, "the library (a simulator that does not switch: start it anew)")
    }

    private func session() {
        item("connection").tap()
        XCTAssertTrue(item("sessionScreen").waitForExistence(timeout: 20))
        sleep(3)
        fold()
    }

    /// Unfolded anew, with all of its eight seconds: a bar that is still open may be just about to fold.
    private func unfold() {
        fold()
        item("bar.menu").tap()
        XCTAssertTrue(item("disconnect").waitForExistence(timeout: 5))
        sleep(1)
    }

    /// It folds itself after eight seconds: waited for – a tap on the arrow in that very moment would unfold it again.
    private func fold() {
        XCTAssertTrue(item("disconnect").waitForNonExistence(timeout: 14), "the bar folds itself")
        sleep(1)
    }

    /// The ground at the lower left corner of a button's place, clear of its symbol.
    private func below(_ identifier: String) -> CGRect {
        let frame = item(identifier).frame
        return CGRect(x: frame.minX + 1, y: frame.maxY - 5, width: 6, height: 4)
    }

    /// The ground of a page beside the clock.
    private var top: CGRect { CGRect(x: 4, y: 100, width: 10, height: 40) }

    private func expect(_ dark: Bool, _ frame: CGRect, _ what: String) {
        let value = brightness(frame)
        XCTAssertTrue(dark ? value < 0.35 : value > 0.6, "\(what) is \(dark ? "dark" : "light"): \(String(format: "%.2f", value)) at \(frame)")
    }

    /// 0 black … 1 white: the mean of a part of the screen (upright).
    private func brightness(_ frame: CGRect) -> Double {
        let image = XCUIScreen.main.screenshot().image
        guard let picture = image.cgImage else { return -1 }
        let scale = CGFloat(picture.width) / app.windows.firstMatch.frame.width
        let part = CGRect(x: frame.minX * scale, y: frame.minY * scale, width: frame.width * scale, height: frame.height * scale).integral
        guard let cut = picture.cropping(to: part) else { return -1 }
        var pixel: [UInt8] = [0, 0, 0, 0]
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.interpolationQuality = .medium
        context?.draw(cut, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (0.299 * Double(pixel[0]) + 0.587 * Double(pixel[1]) + 0.114 * Double(pixel[2])) / 255
    }
}
