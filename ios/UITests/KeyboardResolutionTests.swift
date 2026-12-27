import MatTestSupport
import XCTest

/// The keyboard never changes the resolution of the computer (27.12.2026, the owner: "wenn ich die tastatur aufklappe aendert es etwas an der auflosung auf meinem
/// ipad"): the desktop ("fit to window") and, without "An Tastatur anpassen", the picture keep their size when it comes, while it is up and when it goes.
final class KeyboardResolutionTests: IPadScreenshotCase {
    override var prefix: String { "MATGATE_" }

    // on an iPhone too (the class of the package skips it there)
    override func setUpWithError() throws { continueAfterFailure = true }

    override func setUp() {
        super.setUp()
        _ = XCUIApplication.noWaitForCrashReports
    }

    func testTheDesktopKeepsItsSize() { keyboard(fit: false) }
    func testTheDesktopKeepsItsSizeWhenThePictureMakesRoom() { keyboard(fit: true) }

    private func keyboard(fit: Bool) {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE", "-screen.keyboardFit", fit ? "YES" : "NO"]
        app.launchEnvironment["MATGATE_DEMO"] = "1"
        app.launchEnvironment["MATGATE_NO_BROWSER"] = "1"
        app.launch(for: self)
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        expect(item(app, "connection"), in: app, "keyboard-size", timeout: 30)
        item(app, "connection").tap()
        let screen = item(app, "sessionScreen")
        expect(screen, in: app, "keyboard-size", timeout: 20)
        sleep(5)
        for (name, orientation) in [("across", UIDeviceOrientation.landscapeLeft), ("upright", .portrait)] {
            XCUIDevice.shared.orientation = orientation
            sleep(4)
            let desktop = size(screen), picture = screen.frame
            XCTAssertNotNil(desktop, "\(name): the size of the desktop in \(String(describing: screen.value))")
            item(app, "bar.keyboard").tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "\(name): the keyboard is up")
            sleep(3)
            shot(app, "keyboard-size-\(name)-\(fit ? "fit" : "over")")
            print("KEYBOARD \(name) fit=\(fit): desktop \(desktop ?? "-") → \(size(screen) ?? "-"), picture \(picture) → \(screen.frame)")
            XCTAssertEqual(size(screen), desktop, "\(name): the keyboard came")
            if fit {
                XCTAssertLessThan(screen.frame.height, picture.height - 100, "\(name): the picture makes room")
            } else {
                XCTAssertEqual(screen.frame, picture, "\(name): the picture stays")
            }
            item(app, "bar.keyboard").tap()
            sleep(3)
            XCTAssertEqual(size(screen), desktop, "\(name): the keyboard went")
            XCTAssertEqual(screen.frame, picture, "\(name): the picture as before")
        }

        // turned while the keyboard is up: at once the size it has without one
        item(app, "bar.keyboard").tap()
        sleep(2)
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(4)
        let turned = size(screen)
        item(app, "bar.keyboard").tap()
        sleep(3)
        XCTAssertEqual(size(screen), turned, "turned with the keyboard up")
    }

    /// "size=1376x1032" of the session's probe.
    private func size(_ screen: XCUIElement) -> String? {
        (screen.value as? String)?.split(separator: " ").first { $0.hasPrefix("size=") }.map(String.init)
    }
}
