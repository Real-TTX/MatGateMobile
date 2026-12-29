import XCTest

/// The files of a connection (docs/MATGATE.md › 19) on the invented tree: `MATGATE_FILES_DEMO` opens the browser at the start.
final class FilesTests: XCTestCase {
    private var app: XCUIApplication!
    private var narrows = false
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private func item(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func file(_ name: String) -> XCUIElement { item("file-" + name) }

    private func shot(_ name: String) {
        sleep(1)
        guard let folder = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(isPad ? "ipad" : "iphone")-files-\(name).png"))
    }

    private func launch(_ appearance: String = "light", slow: Bool = false, asks: Bool = false) {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE", "-files.sort", "name", "-files.sort.reversed", "NO", "-files.hidden", "NO"]
        app.launchEnvironment["MATGATE_DEMO"] = "1"
        app.launchEnvironment["MATGATE_FILES_DEMO"] = "1"
        if appearance == "dark" { app.launchEnvironment["MATGATE_FILES_PLAIN"] = "1" }
        if slow { app.launchEnvironment["MATGATE_FILES_SLOW"] = "1" }
        if asks { app.launchEnvironment["MATGATE_FILES_ASKS"] = "1" }
        if narrows { app.launchEnvironment["MATGATE_NARROW"] = "upright" }
        app.launchEnvironment["MATGATE_APPEARANCE"] = appearance
        app.launch(for: self)
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        XCTAssertTrue(file("Notizen.txt").waitForExistence(timeout: 30), "the first folder")
    }

    private func menu(_ row: XCUIElement, _ entry: String) {
        row.press(forDuration: 1.2)
        let button = app.buttons[entry].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), entry)
        button.tap()
    }

    private func type(name: String) {
        let field = app.textFields["fileName"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the field is ready for typing")
        field.typeText(name)
    }

    /// In and out of folders, a picture, a PDF, a configuration file and one nothing can show.
    func test1FoldersAndPreviews() {
        launch()
        XCTAssertFalse(file(".profile").exists, "hidden files are hidden")
        // the first row stands below the bar and the field
        let first = file("Dokumente")
        XCTAssertGreaterThanOrEqual(first.frame.minY, app.searchFields.firstMatch.frame.maxY - 1)
        XCTAssertGreaterThanOrEqual(first.frame.minY, item("closeFiles").frame.maxY - 1)
        shot("01-root")

        file("Fotos").tap()
        XCTAssertTrue(file("Berge am Morgen.jpg").waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Fotos"].exists)
        shot("02-folder")
        file("Berge am Morgen.jpg").tap()
        XCTAssertTrue(item("previewDone").waitForExistence(timeout: 10))
        sleep(2)
        shot("03-picture")
        item("previewDone").tap()
        XCTAssertTrue(file("Berge am Morgen.jpg").waitForExistence(timeout: 5))
        // back with the finger
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)))
        XCTAssertTrue(file("Notizen.txt").waitForExistence(timeout: 5))

        file("Dokumente").tap()
        XCTAssertTrue(file("Angebot 2026-118.pdf").waitForExistence(timeout: 5))
        file("Angebot 2026-118.pdf").tap()
        XCTAssertTrue(item("previewDone").waitForExistence(timeout: 10))
        sleep(2)
        shot("04-pdf")
        item("previewDone").tap()
        app.navigationBars.buttons.firstMatch.tap()

        XCTAssertTrue(file("Website").waitForExistence(timeout: 5))
        file("Website").tap()
        XCTAssertTrue(file("server.conf").waitForExistence(timeout: 5))
        file("server.conf").tap()
        XCTAssertTrue(item("previewDone").waitForExistence(timeout: 10))
        sleep(2)
        shot("05-text")
        item("previewDone").tap()
        app.navigationBars.buttons.firstMatch.tap()

        XCTAssertTrue(file("Backup.vbk").waitForExistence(timeout: 5))
        file("Backup.vbk").tap()
        XCTAssertTrue(item("previewSave").waitForExistence(timeout: 10), "a kind nothing can show")
        shot("06-no-preview")
        item("previewDone").tap()

        item("closeFiles").tap()
        XCTAssertTrue(item("closeFiles").waitForNonExistence(timeout: 5), "back in the library")
    }

    /// New folder, rename (the name without its extension is selected), a name that is taken, delete.
    func test2NewFolderRenameDelete() {
        launch()
        item("filesAdd").tap()
        XCTAssertTrue(item("filesNewFolder").waitForExistence(timeout: 5))
        shot("10-add")
        item("filesNewFolder").tap()
        type(name: "Notizen.txt")
        app.buttons["fileNameSend"].tap()
        XCTAssertTrue(item("fileNameProblem").waitForExistence(timeout: 5), "the name is taken")
        shot("11-name-taken")
        app.textFields["fileName"].typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 11) + "Übergabe #2")
        app.buttons["fileNameSend"].tap()
        XCTAssertTrue(file("Übergabe #2").waitForExistence(timeout: 5))

        menu(file("Notizen.txt"), "Umbenennen")
        let field = app.textFields["fileName"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        sleep(1)
        shot("12-rename")
        field.typeText("Router")
        XCTAssertEqual(field.value as? String, "Router.txt", "only the part before the extension was selected")
        app.buttons["fileNameSend"].tap()
        XCTAssertTrue(file("Router.txt").waitForExistence(timeout: 5))
        XCTAssertFalse(file("Notizen.txt").exists)

        file("Router.txt").press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Löschen"].firstMatch.waitForExistence(timeout: 5))
        shot("13-menu")
        app.buttons["Löschen"].firstMatch.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
        shot("14-delete")
        app.alerts.buttons["Abbrechen"].tap()
        XCTAssertTrue(file("Router.txt").exists)
        menu(file("Router.txt"), "Löschen")
        app.alerts.buttons["Löschen"].tap()
        XCTAssertTrue(file("Router.txt").waitForNonExistence(timeout: 5))

        menu(file("Backup.vbk"), "Info")
        XCTAssertTrue(item("fileInfoDone").waitForExistence(timeout: 5))
        shot("15-info")
        item("fileInfoDone").tap()
    }

    /// Several files: moved into a folder; the field finds; the order turns round.
    func test3SelectMoveAndSearch() {
        launch()
        item("filesMore").tap()
        XCTAssertTrue(item("filesSelect").waitForExistence(timeout: 5))
        shot("20-more")
        item("filesSelect").tap()
        XCTAssertTrue(item("filesSelectDone").waitForExistence(timeout: 5))
        XCTAssertFalse(item("filesDelete").isEnabled, "nothing is chosen yet")
        file("Notizen.txt").tap()
        file("Einkauf #1 (50 %) + Rest.txt").tap()
        XCTAssertTrue(app.navigationBars["2 ausgewählt"].waitForExistence(timeout: 5))
        shot("21-select")
        item("filesMove").tap()
        XCTAssertTrue(item("folder-Dokumente").waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["chooserSend"].isEnabled, "they are here already")
        shot("22-chooser")
        item("folder-Dokumente").tap()
        XCTAssertTrue(item("folder-Verträge").waitForExistence(timeout: 5))
        app.buttons["chooserSend"].tap()
        XCTAssertTrue(file("Notizen.txt").waitForNonExistence(timeout: 5))
        file("Dokumente").tap()
        XCTAssertTrue(file("Notizen.txt").waitForExistence(timeout: 5))
        XCTAssertTrue(file("Einkauf #1 (50 %) + Rest.txt").exists)

        let field = app.searchFields.firstMatch
        field.tap()
        field.typeText("ange")
        XCTAssertTrue(file("Notizen.txt").waitForNonExistence(timeout: 5))
        XCTAssertTrue(file("Angebot 2026-118.pdf").exists)
        field.typeText("xyz")
        shot("23-search-nothing")
    }

    /// The same name in the folder it goes to: asked, both kept.
    func test4CopyAndConflict() {
        launch()
        menu(file("Notizen.txt"), "Kopieren…")
        XCTAssertTrue(item("folder-Dokumente").waitForExistence(timeout: 5))
        item("folder-Dokumente").tap()
        app.buttons["chooserSend"].tap()
        XCTAssertTrue(item("chooserSend").waitForNonExistence(timeout: 5))
        menu(file("Notizen.txt"), "Kopieren…")
        item("folder-Dokumente").tap()
        app.buttons["chooserSend"].tap()
        XCTAssertTrue(item("conflictKeepBoth").waitForExistence(timeout: 5))
        shot("30-conflict")
        item("conflictKeepBoth").tap()
        XCTAssertTrue(item("conflictKeepBoth").waitForNonExistence(timeout: 5))
        file("Dokumente").tap()
        XCTAssertTrue(file("Notizen 2.txt").waitForExistence(timeout: 5))
        XCTAssertTrue(file("Notizen.txt").exists)
    }

    /// A file that takes its time: how far it is, the list, stopped – and closing asks.
    func test5Progress() {
        launch(slow: true)
        file("Backup.vbk").tap()
        XCTAssertTrue(item("filesTransfers").waitForExistence(timeout: 3))
        shot("40-progress")
        item("filesTransfers").tap()
        XCTAssertTrue(item("transfersDone").waitForExistence(timeout: 3))
        shot("41-transfers")
        item("transfersDone").tap()
        item("transferStop").tap()
        XCTAssertTrue(item("filesTransfers").waitForNonExistence(timeout: 3))
        XCTAssertFalse(app.alerts.firstMatch.exists, "stopping is no failure")

        file("Backup.vbk").tap()
        XCTAssertTrue(item("filesTransfers").waitForExistence(timeout: 3))
        item("closeFiles").tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 3))
        app.alerts.buttons["Abbrechen"].tap()
        XCTAssertTrue(item("previewDone").waitForExistence(timeout: 20), "it went on")
        item("previewDone").tap()
    }

    /// The share sheet and the choice of a folder of Files come up.
    func test6ShareAndSave() {
        launch()
        menu(file("Notizen.txt"), "Teilen")
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 15) || app.collectionViews.cells.firstMatch.waitForExistence(timeout: 5))
        sleep(2)
        shot("50-share")
    }

    /// Whoever watches the download in the list still gets the share sheet at its end.
    func test8ShareWhileTheListIsOpen() {
        launch(slow: true)
        menu(file("Backup.vbk"), "Teilen")
        XCTAssertTrue(item("filesTransfers").waitForExistence(timeout: 5))
        item("filesTransfers").tap()
        XCTAssertTrue(item("transfersDone").waitForExistence(timeout: 3))
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 25), "the share sheet")
        shot("51-share-after-list")
    }

    /// Two names that are taken, one question after the other.
    func test9TwoQuestions() {
        launch()
        for round in 1...2 {
            item("filesMore").tap()
            XCTAssertTrue(item("filesSelect").waitForExistence(timeout: 5))
            item("filesSelect").tap()
            file("Notizen.txt").tap()
            file("Backup.vbk").tap()
            item("filesCopy").tap()
            XCTAssertTrue(item("folder-Dokumente").waitForExistence(timeout: 5))
            item("folder-Dokumente").tap()
            app.buttons["chooserSend"].tap()
            XCTAssertTrue(item("chooserSend").waitForNonExistence(timeout: 5))
            guard round == 2 else { continue }
            XCTAssertTrue(app.staticTexts["Für alle"].waitForExistence(timeout: 5) || app.switches["conflictAll"].exists)
            item("conflictKeepBoth").tap()
            XCTAssertTrue(app.switches["conflictAll"].waitForNonExistence(timeout: 5), "the last question")
            XCTAssertTrue(item("conflictKeepBoth").waitForExistence(timeout: 5), "the second question")
            item("conflictKeepBoth").tap()
            XCTAssertTrue(item("conflictKeepBoth").waitForNonExistence(timeout: 5))
        }
        file("Dokumente").tap()
        XCTAssertTrue(file("Notizen 2.txt").waitForExistence(timeout: 5))
        XCTAssertTrue(file("Backup 2.vbk").exists)
    }

    /// Messages and questions that come at once: each is seen, none closes another.
    func test12MessagesAndQuestions() {
        launch(asks: true)
        XCTAssertTrue(app.alerts["Nachricht 1"].waitForExistence(timeout: 10))
        XCTAssertFalse(item("conflictSkip").exists)
        app.alerts.buttons["OK"].tap()
        let first = app.staticTexts["Frage 1"], second = app.staticTexts["Frage 2"]
        XCTAssertTrue(first.waitForExistence(timeout: 10), "the first question after the message")
        sleep(1)
        shot("80-question")
        // put away with the finger: that answers this one only
        app.navigationBars["Name schon vergeben"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
        XCTAssertTrue(second.waitForExistence(timeout: 10), "the second question")
        sleep(5)
        XCTAssertTrue(second.exists, "a message does not close it")
        item("conflictSkip").tap()
        XCTAssertTrue(app.alerts["Nachricht 3"].waitForExistence(timeout: 10), "what came meanwhile")
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertTrue(item("closeFiles").isHittable)
    }

    /// The sheet of the quick connection makes room for the files.
    func test10QuickConnection() {
        launch()
        item("closeFiles").tap()
        XCTAssertTrue(item("home.kind.sftp").waitForExistence(timeout: 10))
        item("home.kind.sftp").tap()
        XCTAssertTrue(app.textFields["quick.address"].waitForExistence(timeout: 5))
        app.textFields["quick.address"].typeText("sftp://web01/var")
        app.buttons["quick.connect"].tap()
        XCTAssertTrue(file("Notizen.txt").waitForExistence(timeout: 10), "the files after the sheet")
        item("closeFiles").tap()
        XCTAssertTrue(item("closeFiles").waitForNonExistence(timeout: 5))
    }

    /// The iPad's window becomes narrow and wide again (`MATGATE_NARROW=upright`): the folder that is open and the file on its way stay.
    func test11TheWindowChangesItsWidth() throws {
        guard isPad else { throw XCTSkip("the iPad's") }
        narrows = true
        launch(slow: true)
        file("Dokumente").tap()
        XCTAssertTrue(file("Preisliste.csv").waitForExistence(timeout: 5))
        file("Preisliste.csv").tap()
        XCTAssertTrue(item("filesTransfers").waitForExistence(timeout: 3))
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        XCTAssertTrue(item("filesTransfers").exists, "it goes on")
        XCTAssertTrue(app.navigationBars["Dokumente"].exists, "still in the folder")
        shot("70-narrow")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(item("previewDone").waitForExistence(timeout: 20), "and arrives")
        item("previewDone").tap()
        XCTAssertTrue(file("Preisliste.csv").waitForExistence(timeout: 5))
        item("closeFiles").firstMatch.tap()
    }

    func test7Dark() {
        launch("dark")
        XCTAssertTrue(item("filesUnencrypted").exists)
        shot("60-root-dark")
        file("Fotos").tap()
        XCTAssertTrue(file("Berge am Morgen.jpg").waitForExistence(timeout: 5))
        shot("61-folder-dark")
        item("filesMore").tap()
        XCTAssertTrue(item("filesSelect").waitForExistence(timeout: 5))
        item("filesSelect").tap()
        file("Haus am See.jpg").tap()
        shot("62-select-dark")
    }

    /// The throwaway file servers (`MATGATE_LIVE_FILES`, `_PASSWORD`; docs/MATGATE.md › 19) with the real engines: each of the four own connections opened from
    /// the library, its host key or certificate allowed once, a folder made, entered and deleted.
    func testLive() throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipIf((environment["MATGATE_LIVE_FILES"] ?? "").isEmpty, "MATGATE_LIVE_FILES is not set")
        continueAfterFailure = false
        for (name, asks) in [("Live SFTP", true), ("Live FTP", false), ("Live SMB", false), ("Live WebDAV", true)] {
            app = XCUIApplication()
            app.launchArguments = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE", "-files.sort", "name", "-files.sort.reversed", "NO"]
            app.launchEnvironment["MATGATE_DEMO"] = "1"
            for (key, value) in environment where key.hasPrefix("MATGATE_LIVE_FILES") { app.launchEnvironment[key] = value }
            app.launch(for: self)
            let library = app.tabBars.buttons["Verbindungen"]
            if isPad {
                XCUIDevice.shared.orientation = .landscapeLeft
                XCTAssertTrue(item("sidebar.own").waitForExistence(timeout: 30))
                item("sidebar.own").tap()
            } else if library.waitForExistence(timeout: 20) { library.tap() }
            let row = app.staticTexts[name].firstMatch
            _ = row.waitForExistence(timeout: 5)
            for _ in 0..<8 where !(row.exists && row.isHittable) { app.swipeUp() }
            row.tap()
            if asks {
                let once = item("certificateOnce")
                XCTAssertTrue(once.waitForExistence(timeout: 20), "\(name): the key or certificate is asked")
                shot("live-\(name)-trust")
                once.tap()
            }
            if name == "Live SMB" {
                XCTAssertTrue(file("Data").waitForExistence(timeout: 20), "the shares")
                file("Data").tap()
                XCTAssertTrue(app.navigationBars["Data"].waitForExistence(timeout: 10))
            }
            let add = item("filesAdd")
            XCTAssertTrue(add.waitForExistence(timeout: 20), name)
            let folder = "Größe \(Int.random(in: 1000...9999))"
            add.tap()
            item("filesNewFolder").tap()
            type(name: folder)
            app.buttons["fileNameSend"].tap()
            XCTAssertTrue(file(folder).waitForExistence(timeout: 15), "\(name): the new folder")
            shot("live-\(name)")
            file(folder).tap()
            XCTAssertTrue(app.navigationBars[folder].waitForExistence(timeout: 10))
            app.navigationBars.buttons.firstMatch.tap()
            XCTAssertTrue(file(folder).waitForExistence(timeout: 10))
            menu(file(folder), "Löschen")
            app.alerts.buttons["Löschen"].firstMatch.tap()
            XCTAssertTrue(file(folder).waitForNonExistence(timeout: 15), "\(name): deleted")
            item("closeFiles").tap()
            XCTAssertTrue(item("closeFiles").waitForNonExistence(timeout: 5))
        }
    }
}
