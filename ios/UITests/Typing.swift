import XCTest

extension XCUIElement {
    /// Everything in a field replaced. The simulator ignores the first Cmd+A of an app now and then: what was there stayed, and the new text stood before it
    /// (28.12.2026) – so it is sent until the field is empty. Not the menu of a long press: with something on the clipboard, "select all" is on its second page.
    func replaceText(with text: String, file: StaticString = #filePath, line: UInt = #line) {
        tap()
        for attempt in 0..<10 where !(value as? String ?? "").isEmpty {
            if attempt > 0 { usleep(500_000) }
            typeKey("a", modifierFlags: .command)
            typeText(XCUIKeyboardKey.delete.rawValue)
        }
        typeText(text)
        XCTAssertEqual(value as? String, text, "as it was typed: nothing left of before, no other quotes, no other dashes", file: file, line: line)
    }
}

extension XCUIApplication {
    /// iOS asks whether to keep a password that was typed, sometimes, some seconds later, over everything: "Später". Without `timeout` only a look.
    func declineSavingThePassword(timeout: TimeInterval = 0) {
        let end = Date().addingTimeInterval(timeout)
        repeat {
            for host in [self, XCUIApplication(bundleIdentifier: "com.apple.springboard")] {
                let later = host.buttons["Später"].firstMatch
                if later.exists { return later.tap() }
            }
        } while Date() < end
    }
}
