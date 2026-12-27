import XCTest
@testable import MatDatabase

final class SqlServerTypeTests: XCTestCase {
    private func text(_ token: UInt8, _ bytes: [UInt8], scale: Int = 0) -> String? {
        try? SqlServerType(token: token, layout: .byte, scale: scale).text(bytes, count: bytes.count)
    }

    func testNumbers() {
        XCTAssertEqual(text(0x26, [255]), "255")
        XCTAssertEqual(text(0x26, [0, 0x80]), "-32768")
        XCTAssertEqual(text(0x26, [0, 0, 0, 0, 0, 0, 0, 0x80]), "-9223372036854775808")
        XCTAssertNil(text(0x26, [1, 2, 3]))
        XCTAssertEqual(text(0x68, [1]), "true")
        XCTAssertEqual(text(0x6E, [0, 0, 0, 0x80, 0, 0, 0, 0]), "-922337203685477.5808")
        XCTAssertEqual(text(0x6E, [0xFF, 0xFF, 0xFF, 0xFF]), "-0.0001")
        XCTAssertEqual(text(0x6A, [1, 5, 0, 0, 0], scale: 3), "0.005")
        XCTAssertEqual(text(0x6A, [0, 0x15, 0xCD, 0x5B, 7], scale: 0), "-123456789")
        XCTAssertEqual(text(0x6A, [1] + [UInt8](repeating: 0xFF, count: 16), scale: 38), "3.40282366920938463463374607431768211455")
        XCTAssertEqual(text(0x6A, [1, 0, 0, 0, 0], scale: 2), "0.00")
    }

    func testDates() {
        XCTAssertEqual(text(0x28, [0, 0, 0]), "0001-01-01")
        XCTAssertEqual(text(0x28, [0xDA, 0xB9, 0x37]), "9999-12-31")
        XCTAssertNil(text(0x28, [0xDB, 0xB9, 0x37]))
        XCTAssertEqual(text(0x6F, [0, 0, 0, 0, 1, 0, 0, 0]), "1900-01-01 00:00:00.003")
        XCTAssertEqual(text(0x6F, [0, 0, 0, 0, 2, 0, 0, 0]), "1900-01-01 00:00:00.007")
        XCTAssertEqual(text(0x6F, [0, 0, 0, 0]), "1900-01-01")
        XCTAssertNil(text(0x6F, [0, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF]))
        XCTAssertNil(text(0x29, [0xFF, 0xFF, 0xFF, 0xFF, 0xFF], scale: 7))
        // 23:30 UTC and an hour more: the next day there.
        XCTAssertEqual(text(0x2B, [0x78, 0x4A, 1, 0, 0, 0, 60, 0], scale: 0), "0001-01-02 00:30:00+01:00")
    }

    func testTextAndBinary() {
        XCTAssertEqual(text(0xA5, []), "0x")
        XCTAssertEqual(text(0xA5, [0xAB]), "0xAB")
        XCTAssertEqual(text(0xF1, [0xFF, 0xFE, 0x3C, 0]), "<")
        XCTAssertEqual(text(0x24, Array(0...15)), "03020100-0504-0706-0809-0a0b0c0d0e0f")
        XCTAssertEqual(SqlServerCodePage(collation: [9, 4, 0xD0, 0, 0x34]), .windows(1252))
        XCTAssertEqual(SqlServerCodePage(collation: [0x19, 4, 0xD0, 0, 0]), .windows(1251))
        XCTAssertEqual(SqlServerCodePage(collation: [9, 4, 0xD0, 4, 0]), .utf8)
        XCTAssertEqual(SqlServerCodePage.windows(1252).text([0x80, 0x81, 0x41]), "€\u{81}A")
        XCTAssertEqual(SqlServerCodePage.windows(1251).text([0xCF, 0xF0]), "Пр")
        XCTAssertEqual(SqlServerCodePage.windows(932).text([0x93, 0xFA, 0x41, 0x96]), "日A\u{FFFD}")
        // What the system's own tables lack (all of it in LiveSqlServerTests).
        XCTAssertEqual(SqlServerCodePage.windows(936).text([0xBC, 0xDB, 0xB8, 0xF1, 0x20, 0x80, 0x31, 0x30, 0x30]), "价格 €100")
        XCTAssertEqual(SqlServerCodePage.windows(949).text([0xA2, 0xE6, 0xA2, 0xE7, 0xB0, 0xA1]), "€®가")
        XCTAssertEqual(SqlServerCodePage.windows(950).text([0xA3, 0xE1, 0xA1, 0xF3, 0xA2, 0xCC, 0xF9, 0xF9, 0xA4, 0xA4]).unicodeScalars.map(\.value),
                       [0x20AC, 0x2299, 0x5341, 0x2550, 0x4E2D])
        // No character: one mark for the two, and what is plain behind a lone first byte stays.
        XCTAssertEqual(SqlServerCodePage.windows(950).text([0x81, 0x40, 0x41, 0x81, 0x31, 0, 0xA4]), "\u{FFFD}A\u{FFFD}1\0\u{FFFD}")
        XCTAssertEqual(try SqlServerType.variant([0xA7, 7, 9, 4, 0xD0, 0, 0x34, 10, 0, 0x41]), "A")
        XCTAssertThrowsError(try SqlServerType.variant([0xA7, 9, 1]))
    }
}
