import MatTestSupport
import XCTest

/// Walks through MatGate on the iPhone and keeps a screenshot of every screen in `SCREENSHOT_DIR`: the first start on this device (`MATGATE_RESET`,
/// nothing kept), then the invented library of `MATGATE_DEMO` (folders, RDP and VNC, an SSH connection opening the invented shell, the invented Matgate
/// "Matgate Büro"), light and dark. No screen shows the address of a real server.
final class ScreenshotTests: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() {
        _ = XCUIApplication.noWaitForCrashReports
        continueAfterFailure = false
    }

    private func launch(reset: Bool = false, demo: Bool = false, appearance: String = "light", live: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(\(environment["SCREENSHOT_LANGUAGE"] ?? "de"))", "-AppleLocale", environment["SCREENSHOT_LOCALE"] ?? "de_DE"]
        if reset {
            app.launchEnvironment["MATGATE_RESET"] = "1"
        }
        if demo {
            app.launchEnvironment["MATGATE_DEMO"] = "1"
        }
        if live {
            // the throwaway targets and the test Matgate – only for the live tests (their screens are never for the docs)
            for (name, value) in environment where name.hasPrefix("MATGATE_LIVE_") || name == "MATGATE_SERVER" || name == "MATGATE_TOKEN" {
                app.launchEnvironment[name] = value
            }
        }
        if let render = environment["MATGATE_RENDER"] {
            app.launchEnvironment["MATGATE_RENDER"] = render
        }
        app.launchEnvironment["MATGATE_APPEARANCE"] = appearance
        app.launchEnvironment["MATGATE_NO_BROWSER"] = "1"
        // a test that failed while held across leaves the device that way
        XCUIDevice.shared.orientation = .portrait
        app.launch(for: self)
        // MatGate starts with Home; these tours begin in the library
        if demo || live {
            let library = app.tabBars.buttons["Verbindungen"].exists ? app.tabBars.buttons["Verbindungen"] : app.tabBars.buttons["Connections"]
            if library.waitForExistence(timeout: 30) { library.tap() }
        }
        return app
    }

    private func item(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func expect(_ element: XCUIElement, in app: XCUIApplication, _ name: String, timeout: TimeInterval = 15) {
        guard !element.waitForExistence(timeout: timeout) else { return }
        shot(app, name + "-failed")
        if let folder = environment["SCREENSHOT_DIR"] {
            try? app.debugDescription.write(toFile: folder + "/" + name + "-failed.txt", atomically: true, encoding: .utf8)
        }
        XCTFail("\(name): \(element) did not appear")
    }

    // MARK: - the first start

    /// Welcome, "Auf diesem Gerät loslegen", the empty library, the first connection through the form.
    func test1FirstStart() throws {
        let app = launch(reset: true)
        let start = app.buttons["startLocal"]
        expect(start, in: app, "01-welcome")
        XCTAssertTrue(app.buttons["signInMatgate"].exists, "MatGate is offered second")
        sleep(1)
        shot(app, "01-welcome")

        app.buttons["signInMatgate"].tap()
        expect(app.textFields["server"], in: app, "02-sign-in")
        sleep(1)
        shot(app, "02-sign-in")
        app.buttons["Abbrechen"].firstMatch.tap()

        start.tap()
        let first = item(app, "addFirstConnection")
        expect(first, in: app, "03-empty")
        sleep(1)
        shot(app, "03-empty")

        first.tap()
        let name = app.textFields["connectionName"]
        expect(name, in: app, "04-form")
        name.tap()
        name.typeText("Arbeitsplatz")
        let host = app.textFields["connectionHost"]
        host.tap()
        host.typeText("192.168.10.21")
        let user = app.textFields["connectionUser"]
        user.tap()
        user.typeText("anna")
        sleep(1)
        shot(app, "04-form")
        // a password typed is kept: the keychain switch goes on by itself (it was off and the password thrown away – 11.12.2026)
        let keep = app.switches["keepPassword"]
        XCTAssertEqual(keep.value as? String, "0", "off while no password is typed")
        let password = app.secureTextFields["connectionPassword"]
        password.tap()
        password.typeText("not-a-real-password")
        XCTAssertEqual(keep.value as? String, "1", "a typed password switches the keychain on")
        app.buttons["saveConnection"].tap()

        expect(item(app, "connection"), in: app, "05-first-connection")
        sleep(1)
        shot(app, "05-first-connection")
    }

    // MARK: - the library

    func test2Library() throws {
        tour(appearance: "light", suffix: "")
    }

    func test3LibraryDark() throws {
        tour(appearance: "dark", suffix: "-dark")
    }

    private func tour(appearance: String, suffix: String) {
        let app = launch(demo: true, appearance: appearance)
        expect(item(app, "connection"), in: app, "10-library\(suffix)")
        sleep(1)
        shot(app, "10-library\(suffix)")

        // the Matgate below the own library
        reach(app.staticTexts["MatGate Büro"].firstMatch, in: app)
        sleep(1)
        shot(app, "11-library-matgate\(suffix)")
        for _ in 0..<3 { app.swipeDown() }

        // a folder
        let office = app.descendants(matching: .any).matching(identifier: "folder").firstMatch
        reach(office, in: app)
        expect(office, in: app, "12-folder\(suffix)")
        office.tap()
        sleep(1)
        shot(app, "12-folder\(suffix)")
        office.tap()
        for _ in 0..<3 { app.swipeDown() }

        // the form of a connection of the folder (its context menu: Bearbeiten)
        item(app, "connection").press(forDuration: 1.2)
        let edit = app.buttons["Bearbeiten"].firstMatch
        expect(edit, in: app, "13-menu\(suffix)", timeout: 5)
        sleep(1)
        shot(app, "13-menu\(suffix)")
        edit.tap()
        expect(app.textFields["connectionName"], in: app, "14-form\(suffix)")
        sleep(1)
        shot(app, "14-form\(suffix)")
        app.swipeUp()
        sleep(1)
        shot(app, "15-form-session\(suffix)")
        app.buttons["cancelConnection"].tap()

        // a session of the invented desktop: full screen, the toolbar; "Zur Bibliothek" leaves it running
        item(app, "connection").tap()
        expect(item(app, "disconnect"), in: app, "16-session\(suffix)")
        waitForPicture(app, "16-session\(suffix)")
        controls(app)
        shot(app, "16-session\(suffix)")
        controls(app)
        item(app, "toLibrary").tap()
        app.tabBars.buttons["Sitzungen"].tap()
        expect(item(app, "session"), in: app, "17-sessions\(suffix)")
        sleep(1)
        shot(app, "17-sessions\(suffix)")

        // the settings
        app.tabBars.buttons["Einstellungen"].tap()
        expect(item(app, "appHeader"), in: app, "18-settings\(suffix)")
        sleep(1)
        shot(app, "18-settings\(suffix)")
        app.swipeUp()
        sleep(1)
        shot(app, "19-settings-more\(suffix)")

        // a search
        app.tabBars.buttons["Verbindungen"].tap()
        let back = app.navigationBars.buttons.firstMatch
        if back.exists && !app.searchFields.firstMatch.exists { back.tap() }
        app.swipeDown()
        let search = app.searchFields.firstMatch
        expect(search, in: app, "20-search\(suffix)")
        search.tap()
        search.typeText("pi")
        sleep(1)
        shot(app, "20-search\(suffix)")
    }

    // MARK: - sessions

    /// The invented desktop (`MATGATE_DEMO`): the picture comes, a tap and typed text change it, the keyboard with the key bar (both pages), the
    /// display menu, held across – light.
    func test4DemoSession() throws {
        demoSession(appearance: "light", suffix: "")
    }

    func test5DemoSessionDark() throws {
        demoSession(appearance: "dark", suffix: "-dark")
    }

    private func demoSession(appearance: String, suffix: String) {
        let app = launch(demo: true, appearance: appearance)
        let anna = app.staticTexts["Arbeitsplatz Anna"].firstMatch
        expect(anna, in: app, "30-session\(suffix)")
        anna.tap()
        let before = waitForPicture(app, "30-session\(suffix)")
        controls(app)
        sleep(1)
        shot(app, "30-session\(suffix)")

        // a tap on the picture is a click: the desktop draws a mark
        let screen = item(app, "sessionScreen")
        screen.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).tap()

        // the keyboard from the session bar (always there, never hidden); typed text appears in the invented window
        let bar = item(app, "sessionBar")
        expect(bar, in: app, "31-keyboard\(suffix)")
        item(app, "bar.keyboard").tap()
        if app.keyboards.firstMatch.waitForExistence(timeout: 5) {
            for key in ["h", "a", "l", "l", "o"] {
                app.keyboards.keys[key].firstMatch.tap()
            }
        } else {
            app.typeText("hallo")
        }
        sleep(2)
        let after = probe(screen)
        XCTAssertGreaterThan(Int(after["frames"] ?? "0") ?? 0, Int(before["frames"] ?? "0") ?? 0, "typing changed the picture")
        shot(app, "31-keyboard\(suffix)")

        // the wide bar: a sticky Ctrl until the next key, the function keys
        openKeys(app, "32-keys\(suffix)")
        let ctrl = item(app, "key.ctrl")
        ctrl.tap()
        XCTAssertTrue(ctrl.isSelected, "Ctrl stays down until the next key")
        item(app, "key.esc").tap()
        XCTAssertFalse(ctrl.isSelected, "and lets go after it")
        XCTAssertTrue(item(app, "key.f1").exists)
        sleep(1)
        shot(app, "32-keys\(suffix)")
        item(app, "panel.close").tap()
        XCTAssertTrue(item(app, "keyPanel").waitForNonExistence(timeout: 5))
        item(app, "bar.keyboard").tap()
        sleep(2)
        XCTAssertFalse(app.keyboards.firstMatch.exists, "the keyboard went")
        XCTAssertTrue(bar.exists, "the bar stays")

        // the display panel: quality, resolution (fit to window) with its scale, the whole picture
        let scaleBefore = probe(screen)["size"]?.split(separator: "x").compactMap { Int($0) } ?? []
        controls(app)
        item(app, "display").tap()
        let step100 = app.segmentedControls["scaleSteps"].buttons["100 %"].firstMatch
        XCTAssertTrue(step100.waitForExistence(timeout: 5), "the panel with the scale")
        sleep(1)
        shot(app, "33-display\(suffix)")
        // the scale (Matgate: 50 % on a phone): 100 % halves the desktop; the panel stays open meanwhile
        step100.tap()
        sleep(6)
        XCTAssertTrue(step100.exists, "the panel (and the bar) stays while it is open")
        shot(app, "33b-scale\(suffix)")
        let scaleAfter = probe(screen)["size"]?.split(separator: "x").compactMap { Int($0) } ?? []
        if scaleBefore.count == 2, scaleAfter.count == 2 {
            XCTAssertLessThan(scaleAfter[1], scaleBefore[1], "100 % is a smaller desktop than 50 %: \(scaleBefore) → \(scaleAfter)")
        }
        // back to 50 % (the scale is kept per connection: the next run starts there again), then the whole picture closes the panel
        app.segmentedControls["scaleSteps"].buttons["50 %"].firstMatch.tap()
        sleep(2)
        app.buttons["wholePicture"].firstMatch.tap()
        XCTAssertTrue(step100.waitForNonExistence(timeout: 5))

        // held across: the desktop follows the view
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        let across = probe(screen)
        XCTAssertEqual(across["phase"], "live")
        if let size = across["size"]?.split(separator: "x").compactMap({ Int($0) }), size.count == 2 {
            XCTAssertGreaterThan(size[0], size[1], "a desktop as wide as the view across: \(across["size"] ?? "")")
        }
        controls(app)
        shot(app, "34-session-across\(suffix)")
        // the display panel is taller than the phone held across: it scrolls, from its first line to its last
        let whole = app.buttons["wholePicture"].firstMatch
        for _ in 0..<3 where !whole.exists {
            controls(app) // the bar may have folded by itself while the picture was taken
            let display = item(app, "display")
            if display.exists, display.isHittable { display.tap() }
            _ = whole.waitForExistence(timeout: 5)
        }
        XCTAssertTrue(whole.exists, "the panel held across")
        sleep(1)
        XCTAssertTrue(item(app, "quality").isHittable, "its first line")
        shot(app, "34b-display-across\(suffix)")
        whole.tap()
        XCTAssertTrue(whole.waitForNonExistence(timeout: 5), "its last line")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)

        controls(app)
        item(app, "disconnect").tap()
        expect(item(app, "connection"), in: app, "35-after\(suffix)")
    }

    /// The safe area (11.12.2026) and the key bar on one line: the invented desktop inside the safe area (the default) – the size of "fit to
    /// window" leaves the Dynamic Island and the home indicator out –, the key bar scrolled to its end and its second page (every key one line
    /// high), then "Sicherer Bereich" off in the display panel: the picture and the desktop reach the edges; upright and across.
    func test12SafeArea() throws {
        let app = launch(demo: true, appearance: "light")
        let anna = app.staticTexts["Arbeitsplatz Anna"].firstMatch
        expect(anna, in: app, "36-safe-area")
        anna.tap()
        waitForPicture(app, "36-safe-area")
        let screen = item(app, "sessionScreen")
        controls(app)
        sleep(1)
        shot(app, "36-safe-area")
        let inside = size(probe(screen))

        // the wide bar on the smallest phone: every key one line
        openKeys(app, "37-keys")
        sleep(1)
        oneLine(app, ["esc", "tab", "ctrl", "alt", "win", "delete", "ctrl-c", "ctrl-v", "ctrl-alt-delete", "f1", "f10", "f12", "home", "pageup"])
        shot(app, "37-keys")
        item(app, "panel.close").tap()
        XCTAssertTrue(item(app, "keyPanel").waitForNonExistence(timeout: 5))

        // the whole screen
        safeArea(app, on: false)
        sleep(3)
        let whole = size(probe(screen))
        XCTAssertGreaterThan(whole.height, inside.height, "the desktop grew into the whole screen: \(inside) → \(whole)")
        controls(app)
        shot(app, "38-whole-screen")

        // across: the island's side and the home indicator
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        let wholeAcross = size(probe(screen))
        shot(app, "38b-whole-screen-across")
        safeArea(app, on: true)
        sleep(3)
        let insideAcross = size(probe(screen))
        XCTAssertGreaterThan(wholeAcross.width, insideAcross.width, "across, the safe area leaves the sides out: \(insideAcross) / \(wholeAcross)")
        controls(app)
        shot(app, "36b-safe-area-across")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        controls(app)
        let disconnect = item(app, "disconnect")
        if disconnect.waitForExistence(timeout: 3) && disconnect.isHittable { disconnect.tap() }
    }

    /// The numbers in the picture (11.12.2026, as Matgate's page and ThixGate): chosen in the display menu – large with the graph of the last
    /// minute in the top left corner, then small in the bottom right –, the chips of the status line; light and dark. The invented desktop has no
    /// latency or data rate: only the pictures shown a second (and the frames it sends).
    func test13Performance() throws {
        performance(appearance: "light", suffix: "")
    }

    func test14PerformanceDark() throws {
        performance(appearance: "dark", suffix: "-dark")
    }

    /// The session bar (21.12.2026, the owner: one bar, folded three half transparent buttons, over the picture or beside it): unfolded, folded by
    /// itself, the keyboard upright and across, the keys, "Anpassen", paste, the clipboard's card, dragged to the right and to the bottom, then beside
    /// the picture around the Dynamic Island, upright and across. The screens go to docs/images/session-bar.
    func test15SessionBar() throws {
        let app = launch(demo: true, appearance: "light")
        let anna = app.staticTexts["Arbeitsplatz Anna"].firstMatch
        expect(anna, in: app, "60-bar")
        anna.tap()
        waitForPicture(app, "60-bar")
        let bar = item(app, "sessionBar"), unfold = item(app, "bar.menu"), disconnect = item(app, "disconnect")
        controls(app)
        shot(app, "60-bar-unfolded")
        for id in ["toLibrary", "display", "disconnect", "bar.menu", "bar.keyboard", "bar.paste", "bar.keys", "bar.clipboard", "bar.pointer"] {
            if !item(app, id).isHittable { controls(app) } // on a busy Mac the bar folds itself while this list is gone through
            XCTAssertTrue(item(app, id).isHittable, "\(id) is in the unfolded bar")
        }
        // nobody uses it: unfold, the number of the open sessions, the keyboard and paste at the top, nothing else
        XCTAssertTrue(disconnect.waitForNonExistence(timeout: 12), "it folds itself")
        sleep(1)
        let window = app.windows.firstMatch.frame
        XCTAssertLessThan(bar.frame.maxY, window.height * 0.2, "the folded bar at the top: \(bar.frame) in \(window)")
        XCTAssertLessThan(bar.frame.width, 200, "four buttons: \(bar.frame)")
        for id in ["bar.menu", "switchSession", "bar.keyboard", "bar.paste"] { XCTAssertTrue(item(app, id).isHittable, id) }
        XCTAssertFalse(item(app, "bar.clipboard").exists)
        shot(app, "60b-bar-folded")

        // the keyboard comes and goes with its button, after every turn too
        item(app, "bar.keyboard").tap()
        sleep(2)
        for (orientation, name) in [(UIDeviceOrientation.portrait, "61-bar-keyboard"), (.landscapeLeft, "61b-bar-keyboard-across"),
                                    (.portrait, "61c-bar-keyboard-back")] {
            XCUIDevice.shared.orientation = orientation
            sleep(3)
            XCTAssertTrue(unfold.isHittable, "\(name): the bar is there")
            shot(app, name)
        }
        // upright again: an upright desktop - the size the engine said after turning reached the session (it was lost: the engines hold
        // their host weakly; 21.12.2026)
        let screen = item(app, "sessionScreen")
        func probed(_ key: String) -> (width: Int, height: Int) {
            let parts = (probe(screen)[key] ?? "0x0").split(separator: "x").compactMap { Int($0) }
            return parts.count == 2 ? (parts[0], parts[1]) : (0, 0)
        }
        XCTAssertGreaterThan(probed("size").height, probed("size").width, "upright again: an upright desktop (\(probe(screen)))")

        // the keys, a sticky Ctrl
        openKeys(app, "62-bar-keys")
        item(app, "key.ctrl").tap()
        sleep(1)
        shot(app, "62-bar-keys")
        item(app, "key.ctrl").tap()
        item(app, "panel.keyboard").tap()
        sleep(2)
        // the keyboard went: the panel back at the bottom, the picture as tall as before it came (SwiftUI kept the keyboard's height; 21.12.2026)
        XCTAssertGreaterThan(item(app, "keyPanel").frame.maxY, window.height * 0.9, "the panel at the bottom again: \(item(app, "keyPanel").frame)")
        XCTAssertGreaterThan(Double(probed("view").height), window.height * 0.85, "the picture as tall as before the keyboard (\(probe(screen)))")
        shot(app, "62b-bar-keys-without-keyboard")

        // "Anpassen": the two buttons and the keys
        item(app, "bar.customize").tap()
        expect(item(app, "customize.done"), in: app, "63-bar-customize", timeout: 5)
        sleep(1)
        shot(app, "63-bar-customize")
        item(app, "customize.done").tap()
        sleep(1)
        item(app, "panel.close").tap()
        XCTAssertTrue(item(app, "keyPanel").waitForNonExistence(timeout: 5))

        // paste: one tap, no question; the clipboard's card lists it
        UIPasteboard.general.string = "Mit einem Tipp"
        sleep(1)
        item(app, "bar.paste").tap()
        sleep(2)
        shot(app, "63b-pasted")
        // iOS says at the top "MatGate pasted from …", over the bar, and takes the taps meant for it until it goes
        sleep(5)
        controls(app)
        item(app, "bar.clipboard").tap()
        expect(item(app, "clipboardPanel"), in: app, "64-bar-clipboard", timeout: 5)
        XCTAssertTrue(app.staticTexts["Mit einem Tipp"].firstMatch.waitForExistence(timeout: 3), "the pasted text went to the computer")
        let field = item(app, "clip.text")
        field.tap()
        field.typeText("Hallo vom iPhone")
        item(app, "clip.toComputer").tap()
        sleep(1)
        shot(app, "64-bar-clipboard")
        item(app, "clip.close").tap()
        XCTAssertTrue(item(app, "clipboardPanel").waitForNonExistence(timeout: 5))
        sleep(1)
        if app.keyboards.firstMatch.exists { item(app, "bar.keyboard").tap() }

        // dragged to the right edge: upright there; and to the bottom, where it unfolds upwards
        func drag(_ x: CGFloat, _ y: CGFloat) {
            unfold.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1,
                thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)))
            sleep(2)
        }
        sleep(5)
        drag(0.97, 0.5)
        XCTAssertGreaterThan(bar.frame.height, bar.frame.width, "upright at a side: \(bar.frame)")
        XCTAssertGreaterThan(bar.frame.minX, window.width * 0.7, "at the right edge: \(bar.frame)")
        shot(app, "65-bar-right-edge")
        drag(0.5, 0.96)
        XCTAssertGreaterThan(bar.frame.minY, window.height * 0.75, "at the bottom: \(bar.frame)")
        controls(app)
        XCTAssertGreaterThan(disconnect.frame.minY, window.height * 0.7, "unfolded at the bottom too: \(disconnect.frame)")
        shot(app, "65b-bar-bottom")
        XCTAssertTrue(disconnect.waitForNonExistence(timeout: 12))
        drag(0.5, 0.08)

        // beside the picture: around the island – the picture keeps its size, nothing of it is covered; upright and across
        let over = probed("view")
        choose(app, "barPlacement", "Neben dem Bild")
        XCTAssertTrue(disconnect.waitForNonExistence(timeout: 12))
        sleep(1)
        let island = window.height > 800 // else a home button: a line of its own above the picture
        shot(app, "66-bar-beside")
        for id in ["bar.menu", "bar.keyboard", "bar.paste"] {
            XCTAssertLessThanOrEqual(item(app, id).frame.midY, screen.frame.minY, "\(id) is not over the picture: \(item(app, id).frame) / \(screen.frame)")
            XCTAssertTrue(item(app, id).isHittable, id)
        }
        if island { XCTAssertEqual(probed("view").height, over.height, "the picture gave nothing away") }
        item(app, "bar.keyboard").tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the button beside the island works")
        sleep(1)
        shot(app, "66b-bar-beside-keyboard")
        item(app, "bar.keyboard").tap()
        controls(app)
        shot(app, "66c-bar-beside-unfolded")
        XCTAssertTrue(disconnect.waitForNonExistence(timeout: 12))
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        shot(app, "67-bar-beside-across")
        let across = item(app, "bar.paste").frame
        XCTAssertTrue(island ? across.midX <= screen.frame.minX : across.midY <= screen.frame.minY, "across beside it too: \(item(app, "bar.paste").frame) / \(screen.frame)")
        controls(app)
        shot(app, "67b-bar-beside-across-unfolded")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        choose(app, "barPlacement", "Über dem Bild")
        controls(app)
        if disconnect.waitForExistence(timeout: 3) && disconnect.isHittable { disconnect.tap() }
    }

    /// Desk (20.12.2026, the owner: "Mach auch dass man von Mobile Desk verwenden kann"): the invented desk server "Support" of the demo as its own
    /// section of the library – Neue Verbindung, Warteschlange with its red count, Meine Computer, Einladungen –, its queue, an invitation, a new
    /// connection by Desk-ID and the session (the invented desktop) with the session bar. The screens go to docs/images/desk.
    func test18Desk() throws {
        let app = launch(demo: true, appearance: "light")
        expect(app.staticTexts["Arbeitsplatz Anna"].firstMatch, in: app, "70-desk-library")
        let queue = item(app, "desk.queue")
        for _ in 0..<6 where !(queue.exists && queue.isHittable) {
            app.swipeUp()
        }
        expect(queue, in: app, "70-desk-library", timeout: 10)
        sleep(1)
        shot(app, "70-desk-library")

        queue.tap()
        expect(app.staticTexts["Praxis Dr. Weber – Empfang"].firstMatch, in: app, "71-desk-queue", timeout: 10)
        sleep(1)
        shot(app, "71-desk-queue")
        app.navigationBars.buttons.firstMatch.tap()

        item(app, "desk.invites").tap()
        expect(item(app, "desk.invite.create"), in: app, "72-desk-invites", timeout: 5)
        item(app, "desk.invite.note").tap()
        item(app, "desk.invite.note").typeText("Drucker im Empfang")
        item(app, "desk.invite.create").tap()
        expect(app.staticTexts["R3MZ"].firstMatch, in: app, "72-desk-invites", timeout: 5)
        sleep(1)
        shot(app, "72-desk-invites")
        app.navigationBars.buttons.firstMatch.tap()

        item(app, "desk.connect").tap()
        let id = item(app, "desk.id")
        expect(id, in: app, "73-desk-connect", timeout: 5)
        id.tap()
        id.typeText("482913570")
        sleep(1)
        shot(app, "73-desk-connect")
        item(app, "desk.go").tap()
        waitForPicture(app, "74-desk-session")
        expect(item(app, "sessionBar"), in: app, "74-desk-session", timeout: 5)
        controls(app)
        sleep(1)
        shot(app, "74-desk-session")
        let disconnect = item(app, "disconnect")
        if disconnect.waitForExistence(timeout: 3) && disconnect.isHittable { disconnect.tap() }
    }

    private func performance(appearance: String, suffix: String) {
        let app = launch(demo: true, appearance: appearance)
        let anna = app.staticTexts["Arbeitsplatz Anna"].firstMatch
        expect(anna, in: app, "39-perf\(suffix)")
        anna.tap()
        waitForPicture(app, "39-perf\(suffix)")
        choose(app, "perfSize", "Groß (mit Graph)")
        let overlay = item(app, "perfOverlay")
        expect(overlay, in: app, "39-perf\(suffix)", timeout: 5)
        sleep(6)
        XCTAssertTrue(overlay.label.contains("fps"), "the numbers: \(overlay.label)")
        controls(app)
        XCTAssertTrue(item(app, "sessionStatus").label.contains("fps"), "the chips: \(item(app, "sessionStatus").label)")
        sleep(1)
        shot(app, "39-perf-large\(suffix)")
        choose(app, "perfSize", "Klein")
        choose(app, "perfCorner", "Unten rechts")
        sleep(2)
        shot(app, "39b-perf-small\(suffix)")
        XCUIDevice.shared.orientation = .landscapeLeft
        choose(app, "perfSize", "Mittel")
        sleep(3)
        shot(app, "39c-perf-medium-across\(suffix)")
        XCUIDevice.shared.orientation = .portrait
        sleep(1)
        choose(app, "perfCorner", "Oben links")
        choose(app, "perfSize", "Aus")
        XCTAssertTrue(overlay.waitForNonExistence(timeout: 3), "off: no numbers")
    }

    /// An option of a picker in the display menu.
    private func choose(_ app: XCUIApplication, _ picker: String, _ option: String) {
        let menu = item(app, picker)
        // the bar may just be hiding (after turning): once more when the panel did not come
        for _ in 0..<3 where !menu.exists {
            controls(app)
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

    private func size(_ values: [String: String]) -> (width: Int, height: Int) {
        let parts = (values["size"] ?? "").split(separator: "x").compactMap { Int($0) }
        return parts.count == 2 ? (parts[0], parts[1]) : (0, 0)
    }

    /// Keys of the bar on screen are one line high (a wrapped label made a key twice as high).
    private func oneLine(_ app: XCUIApplication, _ ids: [String]) {
        for id in ids {
            let key = item(app, "key." + id)
            guard key.exists else { continue }
            XCTAssertLessThan(key.frame.height, 50, "\(id) is one line: \(key.frame)")
        }
    }

    /// "Sicherer Bereich" in the display panel.
    private func safeArea(_ app: XCUIApplication, on: Bool) {
        controls(app)
        item(app, "display").tap()
        let toggle = app.switches["safeAreaToggle"].firstMatch
        expect(toggle, in: app, "safe-area-toggle", timeout: 5)
        if ((toggle.value as? String) == "1") != on {
            toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        }
        sleep(1)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap()
    }

    /// The throwaway TigerVNC as an own connection (`MATGATE_LIVE_VNC=10.10.238.204:14853`, `MATGATE_LIVE_VNC_PASSWORD`): a picture comes.
    func test6LiveVNC() throws {
        try XCTSkipIf((environment["MATGATE_LIVE_VNC"] ?? "").isEmpty, "MATGATE_LIVE_VNC is not set")
        let app = launch(demo: true, live: true)
        openConnection(app, "Live VNC")
        waitForPicture(app, "live-vnc", timeout: 40)
        controls(app)
        sleep(1)
        shot(app, "live-vnc")
        controls(app)
        item(app, "disconnect").tap()
    }

    /// The throwaway xrdp with TLS (`MATGATE_LIVE_RDP_TLS=10.10.238.204:14851`, `MATGATE_LIVE_RDP_USER`, `MATGATE_LIVE_RDP_PASSWORD`): the unknown
    /// certificate is asked for ("Nur diesmal"), then a picture. Needs the RDP engine (lane rdp-core): with the interface stub it ends at once.
    func test7LiveRDP() throws {
        try XCTSkipIf((environment["MATGATE_LIVE_RDP_TLS"] ?? "").isEmpty, "MATGATE_LIVE_RDP_TLS is not set")
        let app = launch(demo: true, live: true)
        openConnection(app, "Live RDP")
        let once = item(app, "certificateOnce")
        if once.waitForExistence(timeout: 20) {
            shot(app, "live-rdp-certificate")
            once.tap()
        }
        waitForPicture(app, "live-rdp", timeout: 40)
        controls(app)
        shot(app, "live-rdp")
        controls(app)
        item(app, "disconnect").tap()
    }

    /// The test Matgate (`MATGATE_SERVER`, `MATGATE_TOKEN`): "Test VNC" and "Test RDP" of its folder "Labor" through Matgate's screen socket.
    func test8Matgate() throws {
        try XCTSkipIf((environment["MATGATE_SERVER"] ?? "").isEmpty || (environment["MATGATE_TOKEN"] ?? "").isEmpty, "no test MatGate")
        let app = launch(demo: true, live: true)
        let lab = app.staticTexts["Labor"].firstMatch
        expect(lab, in: app, "live-matgate-library", timeout: 30)
        for _ in 0..<6 where !lab.isHittable { app.swipeUp() }
        lab.tap()
        for name in ["Test VNC", "Test RDP"] {
            let row = app.staticTexts[name].firstMatch
            expect(row, in: app, "live-matgate-\(name)")
            row.tap()
            let file = "live-matgate-" + name.lowercased().replacingOccurrences(of: " ", with: "-")
            waitForPicture(app, file, timeout: 45)
            controls(app)
            shot(app, file)
            controls(app)
            item(app, "toLibrary").tap()
        }
        // both run: the tab Sitzungen lists them
        app.tabBars.buttons["Sitzungen"].tap()
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "session").count, 2)
        shot(app, "live-matgate-sessions")
        for _ in 0..<2 {
            item(app, "session").tap()
            controls(app)
            item(app, "disconnect").tap()
            sleep(1)
        }
    }

    // MARK: - terminals (SSH)

    /// The invented shell of `MATGATE_DEMO` ("NAS-Konsole"): its invented host key asked first (Vertrauen), the greeting and the prompt, `ls`
    /// typed, Ctrl of the key bar and C (^C), the second page of the keys, the text size, held across (the server is told the new size); the
    /// form of an SSH connection with its key. Light library, the terminal dark.
    func test9Terminal() throws {
        let app = launch(demo: true)
        openConnection(app, "NAS-Konsole")
        let trust = item(app, "certificateTrust")
        expect(trust, in: app, "40-host-key")
        sleep(1)
        shot(app, "40-host-key")
        trust.tap()

        let terminal = item(app, "terminal")
        waitForTerminal(app, terminal, containing: "demo@werkstatt", "41-terminal")
        app.typeText("ls\n")
        waitForTerminal(app, terminal, containing: "projekte", "41-terminal")
        app.typeText("uptime\n")
        waitForTerminal(app, terminal, containing: "12 days", "41-terminal")
        sleep(1)
        shot(app, "41-terminal")

        item(app, "key.ctrl").tap()
        XCTAssertTrue(item(app, "key.ctrl").isSelected, "Ctrl stays down for the next key")
        app.typeText("c")
        waitForTerminal(app, terminal, containing: "^C", "42-ctrl-c")
        XCTAssertFalse(item(app, "key.ctrl").isSelected, "and lets go after it")
        item(app, "key.page").tap()
        expect(item(app, "key.f1"), in: app, "42-keys-page-2")
        sleep(1)
        shot(app, "42-keys-page-2")
        item(app, "key.page").tap()

        // the text size, in the unfolded bar
        controls(app)
        let columns = terminalProbe(terminal)["size"]
        item(app, "textLarger").tap()
        sleep(1)
        shot(app, "43-text-size")
        XCTAssertNotEqual(terminalProbe(terminal)["size"], columns, "larger letters: fewer of them")
        // and back: the tour keeps the default size
        item(app, "textSmaller").tap()
        sleep(1)
        XCTAssertEqual(terminalProbe(terminal)["size"], columns, "and back")

        // held across: more columns, the shell is told (the demo answers stty size)
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        expectSizeAnswer(app, terminal, command: "stty size", prefix: "", "44-across")
        shot(app, "44-across")
        XCUIDevice.shared.orientation = .portrait
        sleep(1)

        // exit: the shell ends, "Neu verbinden" brings a new one below a line
        app.typeText("exit\n")
        let reconnect = item(app, "reconnect")
        expect(reconnect, in: app, "45-ended")
        sleep(1)
        shot(app, "45-ended")
        reconnect.tap()
        waitForTerminal(app, terminal, containing: "Neue Verbindung", "45-reconnected")
        controls(app)
        item(app, "disconnect").tap()
        // a running shell is asked about
        shot(app, "45b-disconnect-question")
        app.alerts.buttons["Trennen"].tap()

        // the form of an SSH connection: the key section
        let row = app.staticTexts["NAS-Konsole"].firstMatch
        expect(row, in: app, "46-form")
        row.press(forDuration: 1.2)
        app.buttons["Bearbeiten"].firstMatch.tap()
        expect(app.textFields["connectionName"], in: app, "46-form")
        app.swipeUp()
        expect(item(app, "importKey"), in: app, "46-form")
        sleep(1)
        shot(app, "46-form-ssh")
        app.buttons["cancelConnection"].tap()
    }

    /// The throwaway SSH server (`MATGATE_LIVE_SSH=10.10.238.204:14854`, `MATGATE_LIVE_SSH_USER`, `MATGATE_LIVE_SSH_PASSWORD`): its host key asked
    /// ("Nur diesmal"), signed in with the saved password, a command, `stty size` as the terminal says, the size after turning, exit. Its screens
    /// show the test server: never for the docs.
    func test10LiveSSH() throws {
        try XCTSkipIf((environment["MATGATE_LIVE_SSH"] ?? "").isEmpty, "MATGATE_LIVE_SSH is not set")
        let app = launch(demo: true, live: true)
        openConnection(app, "Live SSH")
        let once = item(app, "certificateOnce")
        expect(once, in: app, "live-ssh-host-key", timeout: 30)
        shot(app, "live-ssh-host-key")
        once.tap()

        let terminal = item(app, "terminal")
        waitForTerminal(app, terminal, containing: "$", "live-ssh", timeout: 30)
        app.typeText("echo MATGATE-$((6*7))\n")
        waitForTerminal(app, terminal, containing: "MATGATE-42", "live-ssh")
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            sleep(2)
            expectSizeAnswer(app, terminal, command: "clear; echo SIZE $(stty size)", prefix: "SIZE ", "live-ssh-size-\(orientation.rawValue)")
        }
        XCUIDevice.shared.orientation = .portrait
        shot(app, "live-ssh")
        app.typeText("exit\n")
        expect(item(app, "reconnect"), in: app, "live-ssh-ended")
        XCTAssertTrue((item(app, "endReason").label).contains("beendet"), item(app, "endReason").label)
        controls(app)
        item(app, "disconnect").tap()
    }

    /// SSH through Matgate (docs/MATGATE.md › 16, Matgate ≥ 0.75.0): "Test SSH" of the test Matgate opens as a terminal ON Matgate – no sheet, the
    /// login is Matgate's –, a command, the size; "Test SSH ohne Passwort": Matgate asks in the terminal ("login as:", the password). Needs
    /// `MATGATE_SERVER` + `MATGATE_TOKEN` of a Matgate seeded with them (`test-token.mjs --seed`) and `MATGATE_LIVE_SSH_PASSWORD`.
    func test11MatgateSSH() throws {
        try XCTSkipIf((environment["MATGATE_SERVER"] ?? "").isEmpty || (environment["MATGATE_TOKEN"] ?? "").isEmpty, "no test MatGate")
        let password = try XCTUnwrap(environment["MATGATE_LIVE_SSH_PASSWORD"].flatMap { $0.isEmpty ? nil : $0 }, "MATGATE_LIVE_SSH_PASSWORD")
        let app = launch(demo: true, live: true)
        let lab = app.staticTexts["Labor"].firstMatch
        expect(lab, in: app, "live-matgate-ssh-library", timeout: 30)
        for _ in 0..<6 where !lab.isHittable { app.swipeUp() }
        lab.tap()

        let stored = app.staticTexts["Test SSH"].firstMatch
        expect(stored, in: app, "live-matgate-ssh-row")
        stored.tap()
        let terminal = item(app, "terminal")
        waitForTerminal(app, terminal, containing: "$", "live-matgate-ssh", timeout: 30)
        XCTAssertFalse(item(app, "certificateTrust").exists, "MatGate signs in: no host key asked here")
        app.typeText("echo VIA-MATGATE-$((6*7))\n")
        waitForTerminal(app, terminal, containing: "VIA-MATGATE-42", "live-matgate-ssh")
        expectSizeAnswer(app, terminal, command: "clear; echo SIZE $(stty size)", prefix: "SIZE ", "live-matgate-ssh-size")
        shot(app, "live-matgate-ssh")
        controls(app)
        item(app, "toLibrary").tap()

        let asking = app.staticTexts["Test SSH ohne Passwort"].firstMatch
        expect(asking, in: app, "live-matgate-ssh-ask-row")
        asking.tap()
        let second = item(app, "terminal")
        waitForTerminal(app, second, containing: "login as:", "live-matgate-ssh-ask", timeout: 30)
        app.typeText("demo\n")
        waitForTerminal(app, second, containing: "password:", "live-matgate-ssh-ask")
        app.typeText(password + "\n")
        waitForTerminal(app, second, containing: "$", "live-matgate-ssh-ask", timeout: 30)
        app.typeText("echo ASKED-$((6*7))\n")
        waitForTerminal(app, second, containing: "ASKED-42", "live-matgate-ssh-ask")
        shot(app, "live-matgate-ssh-ask")
        app.typeText("exit\n")
        expect(item(app, "reconnect"), in: app, "live-matgate-ssh-ended")
        controls(app)
        item(app, "disconnect").tap()

        app.tabBars.buttons["Sitzungen"].tap()
        item(app, "session").tap()
        controls(app)
        item(app, "disconnect").tap()
    }

    /// The DEBUG probe of the terminal: phase, size (columns x rows), text (the last lines).
    private func terminalProbe(_ terminal: XCUIElement) -> [String: String] {
        var values: [String: String] = [:]
        let value = terminal.value as? String ?? ""
        for part in value.split(separator: " ", maxSplits: 3) {
            let pair = part.split(separator: "=", maxSplits: 1)
            if pair.count == 2 { values[String(pair[0])] = String(pair[1]) }
        }
        if let range = value.range(of: "text=") { values["text"] = String(value[range.upperBound...]) }
        return values
    }

    /// The size reaches the shell: the probe's `sent` (what the engine was told last) is the terminal's size, and `stty size` ("rows columns")
    /// answers its columns. (Not its rows: XCUITest types with hardware key events, so iOS hides the on-screen keyboard while it types and the
    /// terminal is taller for that moment – the shell rightly says so.)
    // MARK: - databases and websites of a Matgate (docs/MATGATE.md › 17)

    /// The demo Matgate's database ("Warenwirtschaft", DemoData): its databases, the tables by schema, a table's rows, a row as a list, a statement
    /// and its result; its website ("Router-Verwaltung") in the web view. 50…55.
    func test16DataViews() throws {
        let app = launch(demo: true)
        // the demo Matgate's connections are below the own library
        expect(item(app, "connection"), in: app, "50-library")
        openConnection(app, "Warenwirtschaft")
        let database = item(app, "database")
        expect(database, in: app, "50-database")
        sleep(1)
        shot(app, "50-database")
        app.staticTexts["shop"].firstMatch.tap()
        let table = app.staticTexts["kunden"].firstMatch
        expect(table, in: app, "51-tables")
        sleep(1)
        shot(app, "51-tables")
        table.tap()
        let row = item(app, "dbRow")
        expect(row, in: app, "52-rows")
        XCTAssertTrue(item(app, "rowCount").label.contains("12"), item(app, "rowCount").label)
        sleep(1)
        shot(app, "52-rows")
        row.tap()
        let done = app.buttons["Fertig"].firstMatch
        expect(done, in: app, "53-row")
        sleep(1)
        shot(app, "53-row")
        done.tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        item(app, "openQuery").tap()
        let editor = item(app, "sqlEditor")
        expect(editor, in: app, "54-query")
        editor.tap()
        editor.typeText("select k.name, count(*) as bestellungen, sum(b.betrag) as umsatz\nfrom kunden k join bestellungen b on b.kunde_id = k.id\ngroup by k.name order by 3 desc")
        item(app, "runQuery").tap()
        expect(item(app, "querySummary"), in: app, "54-query")
        sleep(1)
        shot(app, "54-query")
        // back to the first page, where the browser closes
        for _ in 0..<2 { app.navigationBars.buttons.element(boundBy: 0).tap() }
        item(app, "closeBrowser").tap()
        openConnection(app, "Router-Verwaltung")
        let page = app.webViews.staticTexts["verbunden"].firstMatch
        expect(page, in: app, "55-website", timeout: 20)
        sleep(1)
        shot(app, "55-website")
        item(app, "closeBrowser").tap()
    }

    /// The test Matgate's databases and website (docs/MATGATE.md › 15, 17; the stack matgate-dbweb-test): PostgreSQL with its stored login – the
    /// tables, the 240 customers, a statement –, the one without a login (asked, typed, read), the website through Matgate with a link followed.
    func test17LiveData() throws {
        try XCTSkipIf((environment["MATGATE_SERVER"] ?? "").isEmpty || (environment["MATGATE_TOKEN"] ?? "").isEmpty, "no test MatGate")
        let app = launch(demo: true, live: true)
        let lab = app.staticTexts["Labor"].firstMatch
        expect(lab, in: app, "live-data-library", timeout: 30)
        for _ in 0..<6 where !lab.isHittable { app.swipeUp() }
        lab.tap()

        app.staticTexts["Test PostgreSQL"].firstMatch.tap()
        let shop = app.staticTexts["shop"].firstMatch
        expect(shop, in: app, "live-data-databases", timeout: 30)
        shot(app, "live-data-databases")
        shop.tap()
        let customers = app.staticTexts["kunden"].firstMatch
        expect(customers, in: app, "live-data-tables", timeout: 30)
        customers.tap()
        expect(item(app, "dbRow"), in: app, "live-data-rows", timeout: 30)
        XCTAssertTrue(item(app, "rowCount").label.contains("240"), item(app, "rowCount").label)
        shot(app, "live-data-rows")
        // the button is below the first 100 rows: the lazy grid makes it when it comes near
        let moreRows = item(app, "moreRows")
        for _ in 0..<30 where !(moreRows.exists && moreRows.isHittable) { item(app, "resultGrid").swipeUp(velocity: .fast) }
        moreRows.tap()
        let more = NSPredicate(format: "label CONTAINS '200'")
        expectation(for: more, evaluatedWith: item(app, "rowCount"))
        waitForExpectations(timeout: 20)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        item(app, "openQuery").tap()
        let editor = item(app, "sqlEditor")
        expect(editor, in: app, "live-data-query")
        editor.tap()
        editor.typeText("select count(*) as n from kunden; select ort, count(*) from kunden group by ort order by 1")
        item(app, "runQuery").tap()
        expect(item(app, "querySummary"), in: app, "live-data-query", timeout: 30)
        shot(app, "live-data-query")
        let count = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'dbRow' AND label CONTAINS '240'")).firstMatch
        expect(count, in: app, "live-data-query-count", timeout: 5)
        for _ in 0..<2 { app.navigationBars.buttons.element(boundBy: 0).tap() }
        item(app, "closeBrowser").tap()

        app.staticTexts["Test PostgreSQL ohne Passwort"].firstMatch.tap()
        let user = item(app, "dbUser")
        expect(user, in: app, "live-data-login", timeout: 30)
        user.tap()
        user.typeText("demo")
        let password = item(app, "dbPassword")
        password.tap()
        password.typeText(environment["MATGATE_LIVE_DB_PASSWORD"] ?? "demo-pg-pw")
        shot(app, "live-data-login")
        item(app, "dbSignIn").tap()
        expect(app.staticTexts["shop"].firstMatch, in: app, "live-data-signed-in", timeout: 30)
        // should the system still offer to save the password (it guesses from the fields): not now
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for later in [app.buttons["Später"], springboard.buttons["Später"]] where later.waitForExistence(timeout: 2) {
            later.tap()
        }
        // a dialog of the system that went away under the finger takes the first tap
        let close = item(app, "closeBrowser")
        for _ in 0..<3 where close.exists {
            close.tap()
            _ = close.waitForNonExistence(timeout: 3)
        }

        app.staticTexts["Test Website"].firstMatch.tap()
        let heading = app.webViews.staticTexts["Router-Verwaltung"].firstMatch
        if !heading.waitForExistence(timeout: 30) {
            XCTFail("the website did not show: " + (item(app, "website").value as? String ?? "-"))
        }
        shot(app, "live-data-website")
        app.webViews.links["Status"].firstMatch.tap()
        expect(app.webViews.staticTexts["WAN verbunden"].firstMatch, in: app, "live-data-website-link", timeout: 30)
        shot(app, "live-data-website-link")
        item(app, "closeBrowser").tap()
    }

    private func expectSizeAnswer(_ app: XCUIApplication, _ terminal: XCUIElement, command: String, prefix: String, _ name: String) {
        let end = Date().addingTimeInterval(20)
        var last = ""
        while Date() < end {
            app.typeText(command + "\n")
            sleep(2)
            let values = terminalProbe(terminal)
            last = terminal.value as? String ?? ""
            let size = (values["size"] ?? "0x0").split(separator: "x")
            guard size.count == 2, values["sent"] == values["size"], let text = values["text"] else { continue }
            if text.range(of: NSRegularExpression.escapedPattern(for: prefix) + "[0-9]+ \(size[0])\\b", options: .regularExpression) != nil { return }
        }
        shot(app, name + "-failed")
        XCTFail("\(name): the shell does not have the terminal's size – \(last)")
    }

    private func waitForTerminal(_ app: XCUIApplication, _ terminal: XCUIElement, containing text: String, _ name: String, timeout: TimeInterval = 15) {
        expect(terminal, in: app, name, timeout: 20)
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            let values = terminalProbe(terminal)
            if values["phase"] == "live", values["text"]?.contains(text) == true { return }
            usleep(300_000)
        }
        shot(app, name + "-failed")
        XCTFail("\(name): no \(text) – \(terminal.value as? String ?? "no value")")
    }

    /// Swipes until something of the list stands in the upper part of the page: a lazy list makes its rows only near the screen, and the last of them lie
    /// behind the bar at the bottom.
    private func reach(_ element: XCUIElement, in app: XCUIApplication) {
        let end = app.windows.firstMatch.frame.height * 0.7
        for _ in 0..<8 where !(element.exists && element.frame.maxY < end) { app.swipeUp(velocity: .slow) }
    }

    private func openConnection(_ app: XCUIApplication, _ name: String) {
        let row = app.staticTexts[name].firstMatch
        // a long list makes its rows only near the screen
        _ = row.waitForExistence(timeout: 3)
        for _ in 0..<8 where !(row.exists && row.isHittable) { app.swipeUp() }
        expect(row, in: app, "open-\(name)", timeout: 10)
        row.tap()
    }

    /// The DEBUG probe of the session's screen: phase, size, frames, variety.
    private func probe(_ screen: XCUIElement) -> [String: String] {
        var values: [String: String] = [:]
        for part in (screen.value as? String ?? "").split(separator: " ") {
            let pair = part.split(separator: "=", maxSplits: 1)
            if pair.count == 2 { values[String(pair[0])] = String(pair[1]) }
        }
        return values
    }

    /// Waits until the session is live and shows a picture (frames > 0, more than 5 % of it not one colour).
    @discardableResult
    private func waitForPicture(_ app: XCUIApplication, _ name: String, timeout: TimeInterval = 30) -> [String: String] {
        let screen = item(app, "sessionScreen")
        expect(screen, in: app, name, timeout: 20)
        let end = Date().addingTimeInterval(timeout)
        var values: [String: String] = [:]
        while Date() < end {
            values = probe(screen)
            if values["phase"] == "live", (Int(values["frames"] ?? "0") ?? 0) > 0, (Double(values["variety"] ?? "0") ?? 0) > 0.05 {
                return values
            }
            sleep(1)
        }
        shot(app, name + "-failed")
        XCTFail("\(name): no picture – \(screen.value as? String ?? "no value")")
        return values
    }

    /// The keys of the session bar, from the unfolded bar.
    private func openKeys(_ app: XCUIApplication, _ name: String) {
        controls(app)
        item(app, "bar.keys").tap()
        expect(item(app, "keyPanel"), in: app, name, timeout: 5)
    }

    /// The session bar folds itself, a desktop's and a terminal's: unfolds it.
    private func controls(_ app: XCUIApplication) {
        let disconnect = item(app, "disconnect"), unfold = item(app, "bar.menu")
        for _ in 0..<4 {
            if disconnect.exists {
                if disconnect.isHittable { return }
                // unfolded, but just being turned or folding: a tap on the arrow now would fold it
                sleep(1)
            } else if unfold.exists {
                unfold.tap()
                if disconnect.waitForExistence(timeout: 3) { return }
            } else {
                break
            }
        }
        let show = item(app, "showToolbar")
        if show.waitForExistence(timeout: 3) {
            show.tap()
            _ = disconnect.waitForExistence(timeout: 3)
        }
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        // held across, the screen comes as the upright panel: turned as a person sees it (IPadScreenshotCase.upright)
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
