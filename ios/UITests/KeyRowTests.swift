import MatTestSupport
import XCTest

/// The keys on top of the on-screen keyboard of a desktop session (`KeyboardKeyRow`; the owner, 22.12.2026): there with the keyboard, upright and across, over
/// the picture and with the bar beside it, on the iPhone and the iPad; they press, Strg waits for the next key; gone with the keyboard, and when switched off.
final class KeyRowTests: XCTestCase {
    private var app: XCUIApplication!
    private var environment: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() { continueAfterFailure = false }

    override func tearDown() { XCUIDevice.shared.orientation = .portrait }

    func testKeysOnTheKeyboard() { tour("over", appearance: "light") }
    func testKeysOnTheKeyboardDark() { tour("beside", appearance: "dark") }

    func testSwitchedOff() {
        open(["-keyboard.keysAtKeyboard", "NO"], appearance: "light")
        item("bar.keyboard").tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keyboard")
        sleep(1)
        XCTAssertFalse(item("keyRow.esc").exists, "switched off: the keyboard alone")
    }

    /// The picture stays where it is when the keyboard comes, also when the phone is turned with the keyboard up: held across a bar higher than what the
    /// keyboard leaves pushed the whole page up (22.12.2026).
    func testThePageStaysPut() throws { try stays([]) }
    func testThePageStaysPutWithoutTheKeys() throws { try stays(["-keyboard.keysAtKeyboard", "NO"]) }

    private func stays(_ arguments: [String]) throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the phone's bar")
        open(["-sessionBar.placement", "beside"] + arguments, appearance: "dark")
        let screen = item("sessionScreen"), unfold = item("bar.menu"), keyboard = app.keyboards.firstMatch
        let upright = screen.frame
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        let across = screen.frame
        XCUIDevice.shared.orientation = .portrait
        sleep(3)
        item("bar.keyboard").tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "the keyboard")
        sleep(1)
        let uprightTyping = screen.frame
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        let acrossTyping = screen.frame
        XCTAssertGreaterThanOrEqual(unfold.frame.minY, 0, "the bar's first button is whole")
        XCTAssertEqual(uprightTyping, upright, "upright")
        XCTAssertEqual(acrossTyping, across, "across")
    }

    private func tour(_ placement: String, appearance: String) {
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        let name = "68-keys-at-keyboard-\(placement)" + (pad ? "-ipad" : "")
        open(["-sessionBar.placement", placement], appearance: appearance)
        XCTAssertFalse(item("keyRow.esc").exists, "no keyboard, no keys")
        item("bar.keyboard").tap()
        let escape = item("keyRow.esc"), control = item("keyRow.ctrl"), hide = item("keyRow.hideKeyboard")
        XCTAssertTrue(escape.waitForExistence(timeout: 5), "the keys come with the keyboard")
        sleep(1)
        for (orientation, suffix) in [(UIDeviceOrientation.portrait, ""), (.landscapeLeft, "-across"), (.portrait, "-back")] {
            XCUIDevice.shared.orientation = orientation
            sleep(3)
            for id in ["keyRow.esc", "keyRow.tab", "keyRow.ctrl", "keyRow.alt", "keyRow.hideKeyboard", "bar.keyboard"] {
                XCTAssertTrue(item(id).isHittable, "\(id) \(suffix)")
            }
            // the row lies right on the keyboard, it covers none of its keys
            let keyboard = app.keyboards.firstMatch.frame
            XCTAssertLessThanOrEqual(escape.frame.maxY, keyboard.minY + 60, "on top of the keyboard: \(escape.frame) \(keyboard)")
            // Strg waits, the next key takes it along
            control.tap()
            wait("Strg is down \(suffix)") { control.isSelected }
            if suffix != "-back" { shot(name + suffix) }
            item("keyRow.tab").tap()
            wait("Tab took Strg along \(suffix)") { !control.isSelected }
        }
        // a letter of the keyboard takes it along too
        control.tap()
        wait("Strg is down") { control.isSelected }
        app.typeText("c")
        wait("the letter took Strg along") { !control.isSelected }
        // the keys further right: the row scrolls
        let last = item("keyRow.f12")
        for _ in 0..<8 where !last.isHittable { item("keyRow.esc").exists ? app.scrollViews.containing(.button, identifier: "keyRow.esc").firstMatch.swipeLeft() : () }
        XCTAssertTrue(last.isHittable, "F12 is reached by scrolling")
        last.tap()
        hide.tap()
        wait("the keys go with the keyboard") { !escape.exists }
        wait("the bar stays") { self.item("bar.keyboard").isHittable }
    }

    private func open(_ arguments: [String], appearance: String) {
        app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(\(environment["SCREENSHOT_LANGUAGE"] ?? "de"))", "-AppleLocale", environment["SCREENSHOT_LOCALE"] ?? "de_DE"]
            + arguments
        app.launchEnvironment["MATGATE_DEMO"] = "1"
        app.launchEnvironment["MATGATE_APPEARANCE"] = appearance
        app.launchEnvironment["MATGATE_NO_BROWSER"] = "1"
        XCUIDevice.shared.orientation = .portrait
        app.launch(for: self)
        let anna = app.staticTexts["Arbeitsplatz Anna"].firstMatch
        XCTAssertTrue(anna.waitForExistence(timeout: 20), "the library")
        anna.tap()
        let screen = item("sessionScreen")
        XCTAssertTrue(screen.waitForExistence(timeout: 20), "the session")
        wait("the session is live", 30) { (screen.value as? String ?? "").contains("phase=live") }
        XCTAssertTrue(item("bar.keyboard").waitForExistence(timeout: 10), "the keyboard's button")
    }

    private func item(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func wait(_ what: String, _ seconds: TimeInterval = 5, _ test: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !test() {
            if Date() > end { return XCTFail(what) }
            usleep(200_000)
        }
    }

    private func shot(_ name: String) {
        let across = XCUIDevice.shared.orientation.isLandscape
        let screenshot = across ? XCUIScreen.main.screenshot() : app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = environment["SCREENSHOT_DIR"], !dir.isEmpty {
            let data = across ? IPadScreenshotCase.upright(screenshot) : screenshot.pngRepresentation
            try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }
}
