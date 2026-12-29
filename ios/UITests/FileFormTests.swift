import XCTest

/// The file connections (SFTP, FTP, SMB, WebDAV) before their files open: the kinds on Home, the quick connection and the form, in both appearances.
final class FileFormTests: XCTestCase {
    private var app: XCUIApplication!

    private func item(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func shot(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"] else { return }
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        sleep(1)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(device)-files-\(name).png"))
    }

    private func launch(_ appearance: String) {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE"]
        app.launchEnvironment["MATGATE_DEMO"] = "1"
        app.launchEnvironment["MATGATE_APPEARANCE"] = appearance
        app.launch(for: self)
        // the iPad with its sidebar
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
    }

    private func choose(_ kind: String) {
        item("connectionProtocol").tap()
        // (an entry of a menu keeps no identifier)
        let choice = app.buttons[kind].firstMatch
        if !choice.waitForExistence(timeout: 5) { shot("no-choice"); return XCTFail(kind + "\n" + app.debugDescription) }
        choice.tap()
        XCTAssertTrue(choice.waitForNonExistence(timeout: 5))
    }

    /// Every kind has its button inside the screen, none over another, and asks for an address.
    func test1Home() {
        for appearance in ["dark", "light"] {
            launch(appearance)
            XCTAssertTrue(item("home.kind.webdav").waitForExistence(timeout: 30))
            let screen = app.windows.firstMatch.frame
            let frames = ["rdp", "ssh", "vnc", "sftp", "smb", "ftp", "webdav"].map { item("home.kind." + $0).frame }
            for (index, frame) in frames.enumerated() {
                XCTAssertGreaterThanOrEqual(frame.minX, screen.minX)
                XCTAssertLessThanOrEqual(frame.maxX, screen.maxX)
                for other in frames[(index + 1)...] { XCTAssertFalse(frame.insetBy(dx: 1, dy: 1).intersects(other.insetBy(dx: 1, dy: 1))) }
            }
            shot("home-\(appearance)")
        }
        item("home.kind.smb").tap()
        let address = app.textFields["quick.address"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        XCTAssertEqual(item("connectionProtocol").value as? String, "SMB")
        address.typeText("sftp://web01/var/www")
        XCTAssertEqual(item("connectionProtocol").value as? String, "SFTP", "the address says it")
        XCTAssertTrue(app.buttons["quick.connect"].isEnabled)
        shot("quick")
    }

    /// The form shows the fields of the kind chosen and no other's.
    func test2Form() {
        for appearance in ["light", "dark"] {
            launch(appearance)
            XCTAssertTrue(item("add").waitForExistence(timeout: 30))
            item("add").tap()
            XCTAssertTrue(item("connectionProtocol").waitForExistence(timeout: 10))
            XCTAssertFalse(item("connectionRootPath").exists, "RDP has no start folder")
            XCTAssertTrue(item("connectionDomain").exists)
            item("connectionProtocol").tap()
            sleep(1)
            XCTAssertTrue(app.buttons["WebDAV"].firstMatch.waitForExistence(timeout: 5))
            shot("kinds-\(appearance)")
            app.buttons["WebDAV"].firstMatch.tap()
            XCTAssertTrue(item("connectionRootPath").waitForExistence(timeout: 5))
            XCTAssertFalse(item("connectionDomain").exists)
            XCTAssertTrue(item("connectionPort").exists)
            item("connectionHost").tap()
            item("connectionHost").typeText("http://nas/dav")
            XCTAssertTrue(item("connectionPort").waitForNonExistence(timeout: 5), "the URL has its own port")
            shot("webdav-\(appearance)")
            choose("SMB")
            XCTAssertTrue(item("connectionDomain").waitForExistence(timeout: 5))
            shot("smb-\(appearance)")
            choose("SFTP")
            shot("sftp-\(appearance)")
            choose("FTP")
            let encryption = item("connectionEncryption")
            for _ in 0..<4 where !(encryption.exists && encryption.isHittable) { app.swipeUp(velocity: .slow) }
            encryption.tap()
            app.buttons["Aus"].firstMatch.tap()
            // (below the switch, which may stand at the end of the sheet)
            if !item("unencryptedHint").waitForExistence(timeout: 2) { app.swipeUp(velocity: .slow) }
            XCTAssertTrue(item("unencryptedHint").waitForExistence(timeout: 5))
            XCTAssertFalse(item("ignoreCertificate").exists, "no TLS, no certificate")
            shot("ftp-\(appearance)")
        }
    }

    /// A connection made here stands in the list with its badge; an address that is none is said below its field.
    func test3Save() {
        launch("light")
        XCTAssertTrue(item("add").waitForExistence(timeout: 30))
        item("add").tap()
        XCTAssertTrue(app.textFields["connectionName"].waitForExistence(timeout: 10))
        app.textFields["connectionName"].tap()
        app.textFields["connectionName"].typeText("Wolke")
        choose("WebDAV")
        item("connectionHost").tap()
        item("connectionHost").typeText("http://nas/dav?x")
        item("saveConnection").tap()
        XCTAssertTrue(item("formProblem").waitForExistence(timeout: 5))
        shot("refused")
        item("connectionHost").tap()
        item("connectionHost").typeText(XCUIKeyboardKey.delete.rawValue + XCUIKeyboardKey.delete.rawValue)
        item("saveConnection").tap()
        XCTAssertTrue(item("connectionHost").waitForNonExistence(timeout: 10))
        if app.tabBars.buttons["Verbindungen"].exists { app.tabBars.buttons["Verbindungen"].tap() } else { item("sidebar.own").tap() }
        let row = app.buttons.matching(identifier: "connection").matching(NSPredicate(format: "label CONTAINS 'Wolke'")).firstMatch
        _ = row.waitForExistence(timeout: 5)
        for _ in 0..<6 where !(row.exists && row.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(row.label.contains("Unverschlüsselt"), row.label)
        shot("library")
    }
}
