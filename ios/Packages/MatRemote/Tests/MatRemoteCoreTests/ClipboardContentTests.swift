import Foundation
import MatRemoteCore
import XCTest

/// Files and pictures of this device on their way to the other computer's clipboard.
final class ClipboardContentTests: XCTestCase {
    func testANameIsOnlyItsLastPartAndOneWindowsTakes() {
        XCTAssertEqual(ClipboardFile(name: "Bericht.pdf", data: Data()).name, "Bericht.pdf")
        XCTAssertEqual(ClipboardFile(name: "/private/var/x/Bericht.pdf", data: Data()).name, "Bericht.pdf")
        XCTAssertEqual(ClipboardFile(name: "..\\..\\Bericht.pdf", data: Data()).name, "Bericht.pdf")
        XCTAssertEqual(ClipboardFile(name: "Was? 12:30 <neu>\n.txt", data: Data()).name, "Was 1230 neu.txt")
        XCTAssertEqual(ClipboardFile(name: "", data: Data()).name, "Datei")
        XCTAssertEqual(ClipboardFile(name: "???", data: Data()).name, "Datei")
        let long = ClipboardFile(name: String(repeating: "ä🙂", count: 200) + ".docx", data: Data()).name
        XCTAssertLessThanOrEqual(long.utf16.count, 200)
        XCTAssertTrue(long.hasSuffix(".docx"))
    }

    /// CF_DIB: 40 bytes of header, then the pixels – the bottom row first, blue first, opaque.
    func testAPictureIsAWindowsBitmap() throws {
        let rgba: [UInt8] = [1, 2, 3, 0, 4, 5, 6, 255,   7, 8, 9, 10, 11, 12, 13, 14]
        let picture = try XCTUnwrap(ClipboardPicture(width: 2, height: 2, rgba: rgba, png: Data()))
        let dib = picture.dib()
        XCTAssertEqual(Array(dib[0..<16]), [40, 0, 0, 0, 2, 0, 0, 0, 2, 0, 0, 0, 1, 0, 32, 0])
        XCTAssertEqual(Array(dib[16..<40]), [0, 0, 0, 0, 16, 0, 0, 0] + [UInt8](repeating: 0, count: 16))
        XCTAssertEqual(Array(dib[40...]), [9, 8, 7, 255, 13, 12, 11, 255, 3, 2, 1, 255, 6, 5, 4, 255])
        XCTAssertNil(ClipboardPicture(width: 2, height: 2, rgba: [1, 2, 3], png: Data()))
        XCTAssertNil(ClipboardPicture(width: 0, height: 2, rgba: [], png: Data()))
    }

    /// What the other computer calls a file never leads out of the folder it is put in.
    func testAFileFromThereGetsAPlainName() {
        func name(_ name: String) -> String { RemoteClipFile(token: "t", index: 0, name: name, size: 1).fileName }
        XCTAssertEqual(name("Fotos\\Urlaub\\a.jpg"), "a.jpg")
        XCTAssertEqual(name("../../etc/passwd"), "passwd")
        XCTAssertEqual([name(".."), name("a/.."), name("."), name("")], ["Datei", "Datei", "Datei", "Datei"])
        XCTAssertEqual(RemoteClipFile(token: "t", index: 3, name: "Fotos\\a.jpg", size: 1).name, "Fotos/a.jpg")
    }
}
