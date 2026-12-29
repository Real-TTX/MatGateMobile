import XCTest

/// Every button of the session bar is pressed and has to do what it says (22.12.2026, the owner: "die Buttons funktionieren teilweise nicht – check nochmal alle
/// Buttons"): folded and unfolded, over the picture and beside it, upright and across, with the keyboard up, and touched beside the middle as a finger does.
/// The tour of the pictures (`test15SessionBar`) only asked whether most of them could be reached.
final class BarButtonsTests: XCTestCase {
    private var app: XCUIApplication!
    private var where_ = ""

    override func setUpWithError() throws {
        _ = XCUIApplication.noWaitForCrashReports
        continueAfterFailure = true
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        try XCTSkipIf(name.contains("Pad") != pad, pad ? "the iPhone's bar" : "the iPad's line")
    }

    override func tearDown() { XCUIDevice.shared.orientation = .portrait }

    func testOverUpright() { every("over", .portrait) }
    func testOverAcross() { every("over", .landscapeLeft) }
    func testBesideUpright() { every("beside", .portrait) }
    func testBesideAcross() { every("beside", .landscapeLeft) }
    func testBesideAcrossTheOtherWay() { every("beside", .landscapeRight) }

    /// Two sessions: the number is in the folded bar, their cards stay open as long as they are looked at, switch, and end one with its x.
    func testTheCardsOfTheSessions() {
        open("over", .portrait)
        unfold()
        item("toLibrary").tap()
        // back on Home, where the session was opened; the second connection is in the library
        if app.tabBars.buttons["Verbindungen"].waitForExistence(timeout: 5) { app.tabBars.buttons["Verbindungen"].tap() }
        let second = app.staticTexts["Laptop Ben"].firstMatch
        for _ in 0..<6 where !(second.exists && second.isHittable) { app.swipeUp() }
        guard second.waitForExistence(timeout: 5) else { return XCTFail("no second connection: \(app.staticTexts.allElementsBoundByIndex.prefix(40).map(\.label))") }
        second.tap()
        until("the second session is live", 20) { self.probe("phase") == "live" }
        let number = item("switchSession")
        guard number.waitForExistence(timeout: 3) else { return XCTFail("no number of the sessions in the folded bar") }
        check("the number") { number.value as? String == "2" }
        // beside the symbol, inside the button
        touch(number, dx: 0, dy: 13)
        let cards = app.buttons.matching(identifier: "session")
        let anna = cards.matching(NSPredicate(format: "label == 'Arbeitsplatz Anna'")).firstMatch
        let ben = cards.matching(NSPredicate(format: "label == 'Laptop Ben'")).firstMatch
        check("the cards open when the number is touched beside its symbol") { anna.exists && cards.count == 2 }
        if !anna.exists { number.tap() }
        check("the one on screen is marked") { ben.isSelected && !anna.isSelected }
        sleep(7)
        check("the cards are still open after seven seconds") { anna.exists && anna.isHittable }
        shot("cards")
        anna.tap()
        check("the cards go") { !self.item("sessions.close").exists }
        number.tap()
        check("it switched to the other session") { anna.isSelected }
        // the x of the one on screen: its neighbour takes its place, the cards stay
        app.buttons.matching(identifier: "closeSession").element(boundBy: 0).tap()
        check("one is left, shown now") { cards.count == 1 && ben.isSelected }
        item("sessions.close").tap()
        check("the session behind them is the other one") { number.exists && number.isHittable && number.value as? String == "1" }
    }

    /// A terminal's bar: the same places, its own actions (24.12.2026).
    func testTheTerminalsBar() {
        open("beside", .portrait)
        unfold()
        item("toLibrary").tap()
        if app.tabBars.buttons["Verbindungen"].waitForExistence(timeout: 5) { app.tabBars.buttons["Verbindungen"].tap() }
        let row = app.staticTexts["NAS-Konsole"].firstMatch
        for _ in 0..<6 where !(row.exists && row.isHittable) { app.swipeUp() }
        guard row.waitForExistence(timeout: 5) else { return XCTFail("no terminal in the demo library") }
        row.tap()
        let trust = app.buttons["Vertrauen"].firstMatch
        if trust.waitForExistence(timeout: 15) { trust.tap() }
        let terminal = item("terminal")
        func value(_ key: String) -> String {
            let all = terminal.value as? String ?? ""
            guard let start = all.range(of: key + "=") else { return "" }
            return key == "text" ? String(all[start.upperBound...]) : String(all[start.upperBound...].prefix { $0 != " " })
        }
        until("the terminal is live", 20) { value("text").contains("demo@werkstatt") }

        // the keyboard goes and comes; the terminal has its room
        let keyboard = app.keyboards.firstMatch
        check("the keyboard is up in a terminal") { keyboard.exists }
        let small = value("size")
        touch(item("bar.keyboard"), dx: 0, dy: 14)
        check("the keyboard goes") { !keyboard.exists }
        check("the terminal grows into its room") { value("size") != small }
        // while the keyboard goes, the terminal passes sizes in between: the one it keeps counts
        var size = value("size")
        until("the terminal keeps its size", 10) {
            sleep(1)
            let now = value("size")
            defer { size = now }
            return now == size
        }

        UIPasteboard.general.string = "echo eingefuegt"
        touch(item("bar.paste"), dx: 0, dy: 12)
        check("paste types what is on the clipboard") { value("text").contains("echo eingefuegt") }

        unfold()
        item("textLarger").tap()
        check("larger letters") { value("size") != size }
        item("textSmaller").tap()
        check("and as before (\(size), now \(value("size")))") { value("size") == size }
        check("the bar is still unfolded after them") { self.item("disconnect").exists }
        item("bar.keys").tap()
        check("the keys without the keyboard") { self.item("key.esc").exists && !keyboard.exists }
        unfold()
        item("bar.keys").tap()
        check("the keys go") { !self.item("key.esc").exists }

        unfold()
        sleep(10)
        check("unused it folds itself") { !self.item("disconnect").exists }
        let sessions = item("switchSession")
        check("the number of the open sessions, folded") { sessions.isHittable && sessions.value as? String == "2" }
        if sessions.exists { sessions.tap() }
        check("their cards open") { self.app.buttons.matching(identifier: "session").count == 2 }
        sleep(2)
        shot("terminal-cards")
        // the desktop in front: the terminal behind it still has its lines
        let cards = app.buttons.matching(identifier: "session")
        cards.matching(NSPredicate(format: "label == 'Arbeitsplatz Anna'")).firstMatch.tap()
        sleep(2)
        item("switchSession").tap()
        sleep(3)
        shot("terminal-cards-behind")
        cards.matching(NSPredicate(format: "label == 'NAS-Konsole'")).firstMatch.tap()
        check("back in the terminal") { terminal.isHittable }
        unfold()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).tap()
        check("a touch on the terminal folds it") { !self.item("disconnect").exists }

        // that touch brought the keyboard too: one tap on its button sends it away
        check("a touch on the lines brings the keyboard") { keyboard.exists }
        item("bar.keyboard").tap()
        check("one tap sends it away again") { !keyboard.exists }

        // held across: in the strip beside the island, with and without the keyboard
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        shot("terminal-across")
        for id in ["bar.menu", "switchSession", "bar.keyboard", "bar.paste"] { check("across: \(id)") { self.item(id).isHittable } }
        item("bar.keyboard").tap()
        sleep(2)
        for id in ["bar.menu", "bar.keyboard", "bar.paste"] {
            check("across, above the keyboard: \(id)") { self.item(id).isHittable && self.item(id).frame.maxY <= keyboard.frame.minY }
        }
        shot("terminal-across-keyboard")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        unfold()
        item("disconnect").tap()
        let end = app.alerts.buttons["Trennen"]
        check("a running shell is asked about") { end.exists }
        if end.exists { end.tap() }
        // ("terminal" is also the name of the symbol in the library's row)
        check("disconnected: the library") { !self.item("sessionStatus").exists && self.app.tabBars.buttons["Verbindungen"].isHittable }
    }

    /// Every key of the panel is pressed; the sticky ones stay down until the next key.
    func testEveryKey() {
        open("over", .portrait)
        press("bar.keys")
        usleep(700_000)
        let keys = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'key.'"))
        var ids: [String] = []
        for _ in 0..<4 {
            for key in keys.allElementsBoundByIndex where !ids.contains(key.identifier) {
                guard key.isHittable, key.frame.maxY < app.windows.firstMatch.frame.maxY - 34 else { continue }
                ids.append(key.identifier)
                let before = number("keys"), attention = number("attention")
                key.tap()
                check("the key \(key.identifier) is pressed", 3) { self.number("keys") == before + 1 }
                if key.identifier == "key.ctrl-alt-delete" { check("… and goes out as Strg+Alt+Entf") { self.number("attention") == attention + 1 } }
                if key.identifier == "key.ctrl" { check("… and stays down") { self.number("sticky") == 1 } }
                if key.identifier == "key.alt" { check("… and stays down too") { self.number("sticky") == 2 } }
            }
            item("keyPanel").swipeUp()
            usleep(600_000)
        }
        check("all the keys were there: \(ids.count)") { ids.count >= 29 }
        item("panel.keyboard").tap()
        check("the panel's keyboard button opens the keyboard") { self.keyboard }
        usleep(700_000)
        check("… and the panel is above it", 1) { self.reachable("panel.keyboard") && self.reachable("panel.close") }
        shot("keys-keyboard")
        item("panel.keyboard").tap()
        check("… and sends it away") { !self.keyboard }
        usleep(700_000)
        item("bar.customize").tap()
        check("Anpassen opens") { self.item("customize.done").exists }
        usleep(700_000)
        item("customize.done").tap()
        check("Fertig closes it") { !self.item("customize.done").exists }
        usleep(700_000)
        item("panel.close").tap()
        check("the panel closes") { !self.item("keyPanel").exists }
        // at once, while the panel still comes up
        press("bar.keys")
        _ = item("panel.close").waitForExistence(timeout: 3)
        item("panel.close").tap()
        check("the X works at once too") { !self.item("keyPanel").exists }
    }

    /// Every key of the row on the keyboard is pressed, and its last button sends the keyboard away.
    func testEveryKeyOnTheKeyboard() {
        open("beside", .portrait)
        item("bar.keyboard").tap()
        check("Tastatur opens the keyboard") { self.keyboard }
        sleep(1)
        let keys = app.descendants(matching: .button).matching(NSPredicate(format: "identifier BEGINSWITH 'keyRow.' AND identifier != 'keyRow.hideKeyboard'"))
        let row = app.scrollViews.containing(.button, identifier: "keyRow.esc").firstMatch
        var ids: [String] = []
        for _ in 0..<14 {
            for key in keys.allElementsBoundByIndex where !ids.contains(key.identifier) {
                guard key.isHittable, key.frame.minX >= row.frame.minX - 2, key.frame.maxX <= row.frame.maxX + 2 else { continue }
                ids.append(key.identifier)
                let before = number("keys"), attention = number("attention")
                key.tap()
                check("the key \(key.identifier) is pressed", 3) { self.number("keys") == before + 1 }
                if key.identifier == "keyRow.ctrl-alt-delete" { check("… and goes out as Strg+Alt+Entf") { self.number("attention") == attention + 1 } }
                if key.identifier == "keyRow.ctrl" { check("… and stays down") { self.number("sticky") == 1 } }
                if key.identifier == "keyRow.alt" { check("… and stays down too") { self.number("sticky") == 2 } }
            }
            if ids.count == keys.count { break }
            // half a row, held at the end: a swipe runs on and jumps over keys
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
                .press(forDuration: 0.05, thenDragTo: row.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 0.3)
            usleep(400_000)
        }
        check("all the keys were there: \(ids.count) of \(keys.count)") { ids.count >= 29 && ids.count == keys.count }
        item("keyRow.hideKeyboard").tap()
        check("the row's last button sends the keyboard away") { !self.keyboard }
        check("… and the row with it") { !self.item("keyRow.esc").exists }
    }

    /// Every button of the clipboard's card.
    func testTheClipboardCard() {
        open("beside", .portrait)
        UIPasteboard.general.string = "aus der Zwischenablage"
        press("bar.clipboard")
        usleep(700_000)
        shot("clipboard")
        item("clip.paste").tap()
        check("Einfügen in the card fills the field") { (self.item("clip.text").value as? String)?.contains("aus der") == true }
        var before = number("history")
        item("clip.toComputer").tap()
        check("Zum PC sends it") { self.number("history") == before + 1 }
        check("… and the card closes") { !self.item("clipboardPanel").exists }
        // another text: the same one is kept only once
        press("bar.clipboard")
        usleep(700_000)
        check("what was sent is in the list") { self.item("clip.item").exists }
        item("clip.item").tap()
        check("a touch on it: into the field again") { (self.item("clip.text").value as? String)?.contains("aus der") == true }
        UIPasteboard.general.string = "zum Tippen"
        sleep(1)
        item("clip.paste").tap()
        check("Einfügen takes the new text") { (self.item("clip.text").value as? String)?.contains("zum Tippen") == true }
        before = number("history")
        if !item("clip.type").isHittable { item("clipboardPanel").swipeUp(); usleep(600_000) }
        item("clip.type").tap()
        check("Als Tastendrücke eintippen types it") { self.number("history") == before + 1 }
        check("… and closes the card") { !self.item("clipboardPanel").exists }

        // a picture: it stands where the text would, and goes as a picture or as a file
        UIPasteboard.general.image = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 200)).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 320, height: 200))
        }
        sleep(1)
        press("bar.clipboard")
        usleep(700_000)
        item("clip.paste").tap()
        check("a copied picture is shown") { self.item("clip.picture").exists && !self.item("clip.text").exists }
        check("… and the card grew with it: the last texts are in sight") { self.item("clip.item").isHittable }
        check("… cannot be typed") { !self.item("clip.type").isEnabled }
        shot("clipboard-picture")
        item("clip.dropPicture").tap()
        check("… and can be taken out") { self.item("clip.text").exists }
        item("clip.paste").tap()
        check("(the picture again)") { self.item("clip.picture").exists }
        if !item("clip.asFile").isHittable { item("clipboardPanel").swipeUp(); usleep(600_000) }
        item("clip.asFile").tap()
        check("Als Datei says what went") { self.item("bar.said").exists }
        check("… and closes the card") { !self.item("clipboardPanel").exists }

        press("bar.clipboard")
        usleep(700_000)
        if !item("clip.pickFile").isHittable { item("clipboardPanel").swipeUp(); usleep(600_000) }
        item("clip.pickFile").tap()
        check("Datei wählen opens the files of this device", 10) { self.app.navigationBars.buttons["Abbrechen"].exists || self.app.buttons["Abbrechen"].exists || self.app.buttons["Cancel"].exists }
        shot("clipboard-files")
        for name in ["Abbrechen", "Cancel"] where app.buttons[name].firstMatch.exists { app.buttons[name].firstMatch.tap(); break }
        sleep(1)
        if item("clip.close").exists { item("clip.close").tap() }
        check("the card closes") { !self.item("clipboardPanel").exists }
    }

    /// A picture copied in another app and one touch on the bar's paste button (27.12.2026: from WhatsApp nothing happened) – what lies there is only a JPEG.
    func testThePasteButtonTakesAPicture() {
        open("beside", .portrait)
        let jpeg = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 200)).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 320, height: 200))
        }.jpegData(compressionQuality: 0.9)!
        UIPasteboard.general.setData(jpeg, forPasteboardType: "public.jpeg")
        sleep(1)
        let history = number("history")
        item("bar.paste").tap()
        check("the picture is pasted, and said") { self.item("bar.said").exists }
        shot("paste-picture")
        XCTAssertEqual(number("history"), history, "no text went")
        // and text as before
        UIPasteboard.general.string = "danach ein Text"
        sleep(3)
        item("bar.paste").tap()
        check("text still goes") { self.number("history") == history + 1 }
    }

    /// Large letters: iOS drew an empty square instead of its paste button, whose symbol had no room in the bar (28.12.2026).
    func testThePasteButtonWithLargeLetters() { pasteWithLargeLetters() }
    func testPadPasteButtonWithLargeLetters() { pasteWithLargeLetters() }

    private func pasteWithLargeLetters() {
        open("beside", .portrait, letters: "UICTContentSizeCategoryAccessibilityM")
        UIPasteboard.general.string = "mit großer Schrift"
        sleep(1)
        let history = number("history")
        check("the paste button has its symbol") { self.colours(self.item("bar.paste").screenshot().image) > 2 }
        shot("paste-large-letters")
        item("bar.paste").tap()
        check("it sends the text") { self.number("history") == history + 1 }
    }

    /// How many shades of grey, of eight, the inner part of a picture has: an empty square has one, a symbol on its ground more.
    private func colours(_ image: UIImage) -> Int {
        guard let picture = image.cgImage else { return 0 }
        let side = 48
        var grey = [UInt8](repeating: 0, count: side * side)
        guard let context = CGContext(data: &grey, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return 0 }
        context.draw(picture, in: CGRect(x: 0, y: 0, width: side, height: side))
        let inner = (12..<36).flatMap { y in (12..<36).map { Int(grey[y * side + $0]) / 32 } }
        return Set(inner).count
    }

    /// The way back: a picture, a photo as a file, documents – what the invented desktop copies after each text it gets.
    func testWhatWasCopiedOnTheComputer() {
        open("beside", .portrait, more: ["MATGATE_DEMO_COPIES": "1"])
        func next(_ text: String) {
            UIPasteboard.general.string = text
            press("bar.clipboard")
            usleep(700_000)
            item("clip.paste").tap()
            check("\(text) is in the field") { (self.item("clip.text").value as? String)?.contains(text) == true }
            item("clip.toComputer").tap()
            check("… and went") { !self.item("clipboardPanel").exists }
            sleep(1)
        }
        /// The card's own paste button says what lies on this device's clipboard (the tests may not read it).
        func aPictureLiesHere(_ how: String) {
            press("bar.clipboard")
            usleep(700_000)
            item("clip.paste").tap()
            check(how) { self.item("clip.picture").exists }
            item("clip.dropPicture").tap()
        }
        next("eins")
        aPictureLiesHere("a copied picture is on this device's clipboard")
        check("… and in the list") { self.item("clip.remotePicture").exists }
        shot("from-pc-picture")
        UIPasteboard.general.string = "x"
        item("clip.remotePicture").tap()
        check("a touch on it closes the card") { !self.item("clipboardPanel").exists }
        aPictureLiesHere("… and it is on the clipboard again")
        item("clip.close").tap()

        next("zwei")
        UIPasteboard.general.string = "x"
        press("bar.clipboard")
        usleep(700_000)
        check("a photo as a file is in the list") { self.item("clip.remoteFile").exists }
        item("clip.toDevice").tap()
        check("Aufs iPhone brings it", 8) { !self.item("clipboardPanel").exists }
        aPictureLiesHere("… as a picture")
        item("clip.close").tap()

        next("drei")
        press("bar.clipboard")
        usleep(700_000)
        check("several files: one by one") { self.app.descendants(matching: .any).matching(identifier: "clip.remoteFile").count >= 3 && !self.item("clip.toDevice").isEnabled }
        shot("from-pc-files")
        item("clip.remoteFile").tap()
        let sheet = app.otherElements["ActivityListView"]
        check("a touch opens iOS's own sheet", 15) { sheet.exists }
        sleep(1)
        shot("from-pc-share")
        for close in [app.buttons["header.closeButton"], app.navigationBars.buttons["Schließen"], app.buttons["Schließen"], app.buttons["Close"]] where close.exists { close.firstMatch.tap(); break }
        check("… and both are gone after it", 8) { !sheet.exists && !self.item("clipboardPanel").exists }
    }

    /// Every line of the display's panel, in the order of Matgate's page.
    func testTheDisplayPanel() {
        open("beside", .portrait)
        press("display")
        let lines = ["resolution", "scaleSlider", "scaleSteps", "quality", "perfSize", "barPlacement", "soundToggle", "safeAreaToggle", "keyboardFitToggle", "wholePicture"]
        check("all of its lines are there") { lines.allSatisfy { self.item($0).exists } }
        usleep(700_000)
        shot("display")
        let tops = lines.map { item($0).frame.midY }
        check("… one below the other: \(tops.map { Int($0) })") { tops == tops.sorted() }
        for id in ["soundToggle", "keyboardFitToggle"] {
            let line = app.switches[id].firstMatch
            check("\(id) is off") { line.value as? String == "0" }
            line.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            check("\(id) switches on") { line.value as? String == "1" }
        }
        item("wholePicture").tap()
        check("Ganzes Bild closes the panel") { !self.item("wholePicture").exists }
        // the picture makes room for the keyboard now
        let before = item("sessionScreen").frame
        fold()
        item("bar.keyboard").tap()
        check("the keyboard is up") { self.keyboard }
        sleep(1)
        shot("keyboard-fit")
        let keyboardTop = app.keyboards.firstMatch.frame.minY
        check("the picture ends above the keyboard: \(Int(before.maxY)) → \(Int(item("sessionScreen").frame.maxY)), \(Int(keyboardTop))") {
            self.item("sessionScreen").frame.maxY <= keyboardTop + 1 && self.item("sessionScreen").frame.minY == before.minY
        }
        item("bar.keyboard").tap()
        check("… and is whole again without it") { !self.keyboard && self.item("sessionScreen").frame == before }
    }

    /// The iPad's one line: across everything is in it, upright the arrow changes it.
    func testPadAcross() { pad(.landscapeLeft) }
    func testPadUpright() { pad(.portrait) }

    private func pad(_ orientation: UIDeviceOrientation) {
        open("beside", orientation)
        unfold()
        shot("pad")
        item("bar.keyboard").tap()
        check("Tastatur opens the keyboard") { self.keyboard }
        sleep(1)
        check("Tastatur can be reached while the keyboard is up", 1) { self.reachable("bar.keyboard") }
        item("bar.keyboard").tap()
        check("Tastatur sends the keyboard away") { !self.keyboard }
        UIPasteboard.general.string = "Mit einem Tipp"
        sleep(1)
        let before = number("history")
        item("bar.paste").tap()
        check("Einfügen sends the text") { self.number("history") == before + 1 }
        sleep(5)
        for (button, panel, close) in [("bar.keys", "keyPanel", "panel.close"), ("bar.clipboard", "clipboardPanel", "clip.close")] {
            press(button)
            check("\(button) opens \(panel)") { self.item(panel).exists }
            usleep(700_000)
            item(close).tap()
            check("\(close) closes it") { !self.item(panel).exists }
        }
        let mode = probe("pointer")
        press("bar.pointer")
        check("Maus/Touch changes the pointer") { self.probe("pointer") != mode }
        let attention = number("attention")
        press("bar.secureAttention")
        check("Strg+Alt+Entf goes out") { self.number("attention") == attention + 1 }
        press("display")
        check("Anzeige opens its panel") { self.item("quality").exists }
        usleep(700_000)
        shot("pad-display")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap()
        sleep(1)
        press("disconnect")
        check("Trennen ends the session") { !self.item("sessionScreen").exists }
    }

    // MARK: - the round

    private func every(_ placement: String, _ orientation: UIDeviceOrientation) {
        open(placement, orientation)

        // folded: the keyboard comes, and its button is still there to send it away
        fold()
        shot("folded")
        check("the number of the open sessions can be reached") { self.reachable("switchSession") }
        item("bar.keyboard").tap()
        check("Tastatur opens the keyboard") { self.keyboard }
        sleep(1)
        shot("keyboard")
        for id in ["bar.menu", "bar.keyboard", "bar.paste"] {
            check("\(id) can be reached while the keyboard is up", 1) { self.reachable(id) }
        }
        if reachable("bar.keyboard") { item("bar.keyboard").tap() }
        check("Tastatur sends the keyboard away") { !self.keyboard }
        if keyboard { app.terminate(); open(placement, orientation); fold() }

        // paste, and the next button right after it
        UIPasteboard.general.string = "Mit einem Tipp"
        sleep(1)
        var before = number("history")
        item("bar.paste").tap()
        check("Einfügen sends the text") { self.number("history") == before + 1 }
        item("bar.menu").tap()
        // iOS's own notice ("MatGate eingesetzt aus …") comes up to five seconds after the paste, lies over a bar at the top for about 2.5 and takes the
        // touch: once more when it is gone. Beside the picture nothing covers the bar, the first touch has to do.
        if placement == "over", !wait(4, { self.item("disconnect").exists }) { sleep(3); item("bar.menu").tap() }
        check("the arrow unfolds right after Einfügen") { self.item("disconnect").exists }
        sleep(6)

        // the actions of the unfolded bar
        unfold()
        shot("unfolded")
        press("bar.keys")
        check("Tasten opens the keys") { self.item("keyPanel").exists }
        usleep(700_000) // the panel is still coming up
        if item("panel.close").exists { item("panel.close").tap() }
        check("the keys close") { !self.item("keyPanel").exists }
        press("bar.clipboard")
        check("Zwischenablage opens its card") { self.item("clipboardPanel").exists }
        usleep(700_000)
        if item("clip.close").exists { item("clip.close").tap() }
        check("the card closes") { !self.item("clipboardPanel").exists }
        var mode = probe("pointer")
        press("bar.pointer")
        check("Maus/Touch changes the pointer") { self.probe("pointer") != mode }
        let attention = number("attention")
        press("bar.secureAttention")
        check("Strg+Alt+Entf goes out") { self.number("attention") == attention + 1 }
        fold()
        item("sessionScreen").pinch(withScale: 4, velocity: 4)
        print("PINCH \(where_) \(item("sessionScreen").value as? String ?? "")")
        check("(the picture is zoomed)") { (Double(self.probe("zoom")) ?? 1) > 1.2 }
        press("bar.wholePicture")
        check("Ganzes Bild shows it whole again") { self.probe("zoom") == "1.00" }
        press("display")
        check("Anzeige opens its panel") { self.item("quality").exists || self.item("scaleSlider").exists }
        sleep(6)
        check("the panel is still open after six seconds", 1) { self.item("quality").exists || self.item("scaleSlider").exists }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap()
        sleep(1)

        // a finger does not hit the middle: 14 points beside it, 17 above and below
        fold()
        for (dx, dy) in [(-14, 0), (14, 0), (0, -17), (0, 17)] as [(CGFloat, CGFloat)] {
            touch(item("bar.keyboard"), dx: dx, dy: dy)
            check("Tastatur touched at \(Int(dx)),\(Int(dy)) opens the keyboard") { self.keyboard }
            if keyboard {
                if reachable("bar.keyboard") { item("bar.keyboard").tap() } else { app.terminate(); open(placement, orientation); fold() }
                _ = wait(3) { !self.keyboard }
            }
            before = number("history")
            UIPasteboard.general.string = "Rand \(dx) \(dy)"
            sleep(1)
            touch(item("bar.paste"), dx: dx, dy: dy)
            check("Einfügen touched at \(Int(dx)),\(Int(dy)) sends the text") { self.number("history") == before + 1 }
            sleep(5)
            unfold()
            mode = probe("pointer")
            touch(item("bar.pointer"), dx: dx, dy: dy)
            check("Maus/Touch touched at \(Int(dx)),\(Int(dy)) changes the pointer") { self.probe("pointer") != mode }
            fold()
        }

        press("toLibrary")
        check("Zur Bibliothek leaves the session") { !self.item("sessionScreen").exists }
        let anna = app.staticTexts["Arbeitsplatz Anna"].firstMatch
        if anna.waitForExistence(timeout: 5) { anna.tap() }
        _ = item("sessionScreen").waitForExistence(timeout: 10)
        press("disconnect")
        check("Trennen ends the session") { !self.item("sessionScreen").exists }
    }

    // MARK: - tools

    private func shot(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"], !folder.isEmpty else { return }
        let file = (where_ + "-" + name).replacingOccurrences(of: " ", with: "-") + ".png"
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(file))
    }

    private func open(_ placement: String, _ orientation: UIDeviceOrientation, more: [String: String] = [:], letters: String? = nil) {
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE", "-sessionBar.placement", placement]
        if let letters { app.launchArguments += ["-UIPreferredContentSizeCategoryName", letters] }
        app.launchEnvironment["MATGATE_DEMO"] = "1"
        app.launchEnvironment.merge(more) { $1 }
        app.launch(for: self)
        let anna = app.staticTexts["Arbeitsplatz Anna"].firstMatch
        XCTAssertTrue(anna.waitForExistence(timeout: 30), "the library")
        anna.tap()
        until("the session is live", 30) { self.probe("phase") == "live" }
        XCUIDevice.shared.orientation = orientation
        where_ = placement + (orientation == .portrait ? " upright" : orientation == .landscapeLeft ? " across" : " across the other way")
        sleep(2)
    }

    private func item(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    private func probe(_ key: String) -> String {
        let screen = item("sessionScreen")
        guard screen.exists else { return "" }
        for part in (screen.value as? String ?? "").split(separator: " ") {
            let pair = part.split(separator: "=", maxSplits: 1)
            if pair.count == 2, pair[0] == key { return String(pair[1]) }
        }
        return ""
    }

    private func number(_ key: String) -> Int { Int(probe(key)) ?? -1 }

    private var keyboard: Bool {
        let keys = app.keyboards.firstMatch
        return keys.exists && keys.frame.minY < app.windows.firstMatch.frame.height - 60
    }

    /// Where the keyboard begins, with the row of keys on top of it (`KeyboardKeyRow`), which is no part of the keyboard's own frame.
    private var keyboardTop: CGFloat {
        let row = item("keyRow.hideKeyboard"), top = app.keyboards.firstMatch.frame.minY
        return row.exists ? min(top, row.frame.minY) : top
    }

    /// Not only "hittable": all of it above the keyboard and its row of keys, which XCUITest does not see as something in front.
    private func reachable(_ id: String) -> Bool {
        let button = item(id)
        guard button.exists, button.isHittable else { return false }
        guard keyboard else { return true }
        print("ROOM \(where_) | \(id) ends at \(Int(button.frame.maxY)), the keyboard begins at \(Int(keyboardTop))")
        return button.frame.maxY <= keyboardTop + 1
    }

    private func touch(_ element: XCUIElement, dx: CGFloat, dy: CGFloat) {
        guard element.exists else { return XCTFail("\(where_): \(element) is not there") }
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: dx, dy: dy)).tap()
    }

    private func press(_ id: String) {
        for _ in 0..<3 {
            unfold()
            let button = item(id)
            if button.exists && button.isHittable { button.tap(); return }
        }
        XCTFail("\(where_): \(id) cannot be reached")
        print("BUTTON \(where_) | \(id) | NOT REACHED")
    }

    private func unfold() {
        for _ in 0..<4 {
            if item("disconnect").exists && item("disconnect").isHittable { return }
            if item("disconnect").exists { sleep(1); continue }
            if item("bar.menu").exists { item("bar.menu").tap() }
            _ = item("disconnect").waitForExistence(timeout: 3)
        }
    }

    private func fold() { _ = wait(12) { !self.item("disconnect").exists }; usleep(400_000) }

    private func wait(_ seconds: Double, _ done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        repeat { if done() { return true }; usleep(150_000) } while Date() < end
        return done()
    }

    private func until(_ what: String, _ seconds: Double, _ done: () -> Bool) { XCTAssertTrue(wait(seconds, done), "\(where_): \(what)") }

    private func check(_ what: String, _ seconds: Double = 4, _ done: () -> Bool) {
        let good = wait(seconds, done)
        print("BUTTON \(where_) | \(what) | \(good ? "ok" : "FAILS")")
        XCTAssertTrue(good, "\(where_): \(what)")
    }
}
