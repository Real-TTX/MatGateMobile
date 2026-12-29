import XCTest
@testable import MatDatabase

/// The expected texts are .NET's (`DatabaseGateway.Text`: `ToString(null, InvariantCulture)` and its formats), written down from their rules.
final class DbTextTests: XCTestCase {
    func testALongTextIsCut() {
        let whole = String(repeating: "x", count: 4000)
        XCTAssertEqual(DbText.cell(whole), whole)
        XCTAssertEqual(DbText.cell(whole + "y"), whole + "…")
        XCTAssertEqual(DbText.cell(DbText.cell(whole + "y")), whole + "…", "cut again, nothing changes")
        // 4000 UTF-16 units, not characters or bytes.
        XCTAssertEqual(DbText.cell(String(repeating: "ä", count: 4000)).utf16.count, 4000)
        XCTAssertEqual(DbText.cell(String(repeating: "😀", count: 2001)), String(repeating: "😀", count: 2000) + "…")
        // The cut would fall into the pair: the whole character goes.
        XCTAssertEqual(DbText.cell("x" + String(repeating: "😀", count: 2000)), "x" + String(repeating: "😀", count: 1999) + "…")
    }

    func testTheStartOfALongValueIsEnough() {
        for letter in ["x", "ä", "€", "😀"] {
            let bytes = Array(String(repeating: letter, count: 20_000).utf8)
            XCTAssertEqual(DbText.cell(utf8: bytes.prefix(DatabaseLimits.cellBytes), more: true), DbText.cell(utf8: bytes), letter)
        }
        XCTAssertEqual(DbText.cell(utf8: Array("ab".utf8), more: true), "ab…")
        XCTAssertEqual(DbText.cell(utf8: [0x61, 0xFF, 0x62] as [UInt8]), "a\u{FFFD}b")
        XCTAssertEqual(DbText.cell(utf16: Array("Grüße 😀".utf16)), "Grüße 😀")
        XCTAssertEqual(DbText.cell(utf16: [0xD83D] as [UInt16]), "\u{FFFD}")
    }

    func testBinary() {
        XCTAssertEqual(DbText.binary([0x00, 0xAB, 0x0F] as [UInt8], count: 3), "0x00AB0F")
        XCTAssertEqual(DbText.binary([] as [UInt8], count: 0), "0x")
        let long = [UInt8](repeating: 0xFF, count: 64)
        XCTAssertEqual(DbText.binary(long, count: 64), "0x" + String(repeating: "FF", count: 64))
        XCTAssertEqual(DbText.binary(long, count: 65), "0x" + String(repeating: "FF", count: 64) + "…")
    }

    func testDates() {
        let noon = 12 * 3600 * DbText.ticksPerSecond
        XCTAssertEqual(DbText.dateTime(year: 2026, month: 12, day: 7), "2026-12-07")
        XCTAssertEqual(DbText.dateTime(year: 2026, month: 12, day: 7, ticks: noon), "2026-12-07 12:00:00")
        XCTAssertEqual(DbText.dateTime(year: 1, month: 1, day: 1, ticks: noon + 1_230_000), "0001-01-01 12:00:00.123")
        XCTAssertEqual(DbText.dateTime(year: 2026, month: 12, day: 7, ticks: noon + 1), "2026-12-07 12:00:00.0000001")
        XCTAssertEqual(DbText.dateTime(year: 2026, month: 12, day: 7, offsetMinutes: 60), "2026-12-07 00:00:00+01:00")
        XCTAssertEqual(DbText.dateTime(year: 2026, month: 12, day: 7, ticks: noon, offsetMinutes: -210), "2026-12-07 12:00:00-03:30")
    }

    func testSpans() {
        XCTAssertEqual(DbText.timeSpan(ticks: 0), "00:00:00")
        XCTAssertEqual(DbText.timeSpan(ticks: 37_800 * DbText.ticksPerSecond), "10:30:00")
        XCTAssertEqual(DbText.timeSpan(ticks: 5_000_000), "00:00:00.5000000")
        XCTAssertEqual(DbText.timeSpan(ticks: -(838 * 3600 + 59 * 60 + 59) * DbText.ticksPerSecond), "-34.22:59:59")
        XCTAssertTrue(DbText.timeSpan(ticks: .min).hasPrefix("-10675199.02:48:05"))
    }

    func testNumbers() {
        let doubles: [(Double, String)] = [
            (0, "0"), (-0.0, "-0"), (1, "1"), (-1.5, "-1.5"), (0.1, "0.1"), (100, "100"), (0.0001, "0.0001"), (0.00001, "1E-05"), (1.5e-7, "1.5E-07"),
            (123_456_789_012_345, "123456789012345"), (1e14, "100000000000000"), (1e16, "10000000000000000"), (1e17, "1E+17"), (1.2345678901234568e17, "1.2345678901234568E+17"),
            (1e100, "1E+100"), (.nan, "NaN"), (.infinity, "Infinity"), (-.infinity, "-Infinity"), (.greatestFiniteMagnitude, "1.7976931348623157E+308"),
            (12.5, "12.5"), (0.30000000000000004, "0.30000000000000004"),
        ]
        for (value, text) in doubles { XCTAssertEqual(DbText.number(value), text) }
        let floats: [(Float, String)] = [(0.1, "0.1"), (1_000_000, "1000000"), (16_777_216, "16777216"), (1e8, "100000000"), (2_147_483_648, "2.1474836E+09"), (3.4028235e38, "3.4028235E+38")]
        for (value, text) in floats { XCTAssertEqual(DbText.number(value), text) }
    }
}
