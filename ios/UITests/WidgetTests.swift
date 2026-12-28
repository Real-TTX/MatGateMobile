import XCTest

/// The widgets in their sizes (`MATGATE_WIDGET_GALLERY`), a picture of each look, and a tap on one of them.
final class WidgetGalleryTests: XCTestCase {
    private func start(_ more: [String: String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE"]
        app.launchEnvironment = ["MATGATE_DEMO": "1", "MATGATE_NO_BROWSER": "1"].merging(more) { $1 }
        app.launch(for: self)
        return app
    }

    func testGallery() {
        for look in ["light", "dark"] {
            let app = start(["MATGATE_APPEARANCE": look, "MATGATE_WIDGET_GALLERY": "1"])
            XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "widgetGallery").firstMatch.waitForExistence(timeout: 20))
            guard let folder = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"], !folder.isEmpty else { continue }
            sleep(1)
            for part in ["1", "2"] {
                try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("widgets-\(look)-\(part).png"))
                app.swipeUp()
                sleep(1)
            }
        }
    }

    /// A tap on the invented desktop's tile: its session opens.
    func testATapConnects() {
        let app = start([:])
        let anna = app.buttons.matching(identifier: "connection").matching(NSPredicate(format: "label CONTAINS 'Arbeitsplatz Anna'")).firstMatch
        XCTAssertTrue(anna.waitForExistence(timeout: 30))
        app.open(URL(string: "matgate://open?id=local:22222222-0000-4000-8000-000000000001")!)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "session").firstMatch.waitForExistence(timeout: 20))
    }
}
