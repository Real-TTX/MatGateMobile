import XCTest
@testable import MatFiles

final class FTPListingTests: XCTestCase {
    private let now = FTPListing.moment("20261226120000")!

    private func unix(_ line: String) -> FTPListing.Entry? { FTPListing.unix(Array(line.utf8)[...], now: now) }
    private func dos(_ line: String) -> FTPListing.Entry? { FTPListing.dos(Array(line.utf8)[...]) }

    func testUnix() throws {
        let file = try XCTUnwrap(unix("-rw-r--r--    1 1000     1000         1234 Dec 24 18:05 Bericht für März.pdf"))
        XCTAssertEqual(file, FTPListing.Entry(name: "Bericht für März.pdf", size: 1234, modified: FTPListing.moment("20261224180500")))
        let folder = try XCTUnwrap(unix("drwxr-xr-x   12 root     wheel        4096 Mar  3  2019 100% #1 + 'x'"))
        XCTAssertEqual(folder, FTPListing.Entry(name: "100% #1 + 'x'", isFolder: true, modified: FTPListing.moment("20190303000000")))
    }

    func testSpacesOfANameAreKept() {
        XCTAssertEqual(unix("-rw-r--r-- 1 a b 1 Jan 1 2020   two before, two after  ")?.name, "  two before, two after  ")
    }

    func testTheYearIsTheOneThatIsNotInTheFuture() {
        XCTAssertEqual(unix("-rw-r--r-- 1 a b 1 Dec 27 02:00 x")?.modified, FTPListing.moment("20261227020000"), "a day of slack for the time zones")
        XCTAssertEqual(unix("-rw-r--r-- 1 a b 1 Dec 29 02:00 x")?.modified, FTPListing.moment("20251229020000"))
        XCTAssertEqual(unix("-rw-r--r-- 1 a b 1 Jan  2 02:00 x")?.modified, FTPListing.moment("20260102020000"))
    }

    func testUnixOddities() {
        XCTAssertEqual(unix("-rw-rw-r--+  1 Domain Users Some Group 77 26 Dec 10:00 x y")?.name, "x y")
        XCTAssertEqual(unix("-rw-rw-r--.  1 Domain Users 77 Dec 26 10:00 x y")?.size, 77)
        XCTAssertEqual(unix("drwxr-xr-x   folder        0 Dec 26 10:00 no link count")?.name, "no link count")
        XCTAssertEqual(unix("-rw-r--r-- 1 u g 5 2026-12-01 10:00 iso")?.modified, FTPListing.moment("20261201100000"))
        XCTAssertEqual(unix("-rw-r--r-- 1 u g 5 Dez 01 10:00 deutsch")?.modified, FTPListing.moment("20261201100000"))
        XCTAssertEqual(unix("-rw-r--r-- 1 u g 5 Xyz 01 10:00 unknown month")?.name, "unknown month")
        XCTAssertNil(unix("-rw-r--r-- 1 u g 5 Xyz 01 10:00 unknown month")?.modified)
        XCTAssertNil(unix("crw-rw-rw- 1 root root 1, 3 Dec 26 10:00 null")?.size)
        XCTAssertEqual(unix("-rwsr-sr-t 1 u g 99999999999 Dec 26 2020 big")?.size, 99_999_999_999)
        XCTAssertNil(unix("total 12"))
        XCTAssertNil(unix("-rw-r--r-- 1 u g 5 Dec 26 10:00"))
    }

    func testLinks() throws {
        let link = try XCTUnwrap(unix("lrwxrwxrwx 1 u g 9 Dec 26 2020 link -> ../target"))
        XCTAssertEqual(link.name, "link")
        XCTAssertTrue(link.isLink)
        XCTAssertFalse(link.isFolder)
        XCTAssertNil(link.size)
        XCTAssertEqual(unix("lrwxrwxrwx 1 u g 2 Dec 26 2020 a -> b -> cd")?.name, "a -> b", "the length of the target decides")
        XCTAssertEqual(unix("lrwxrwxrwx 1 u g 0 Dec 26 2020 a -> b")?.name, "a")
    }

    func testNumbersWithoutMeasure() {
        for size in ["9223372036854775807", "9223372036854775804", "99999999999999999999999"] {
            XCTAssertEqual(unix("lrwxrwxrwx 1 a b \(size) Dec 26 12:00 x -> y")?.name, "x")
        }
        XCTAssertEqual(unix("lrwxrwxrwx 1 a b 1 Dec 26 12:00 x -> y")?.name, "x")
    }

    func testDOS() throws {
        XCTAssertEqual(dos("12-24-26  06:05PM       <DIR>          Neuer Ordner"),
                       FTPListing.Entry(name: "Neuer Ordner", isFolder: true, modified: FTPListing.moment("20261224180500")))
        XCTAssertEqual(dos("12-24-2026  12:05AM                 1234 a  b.txt"),
                       FTPListing.Entry(name: "a  b.txt", size: 1234, modified: FTPListing.moment("20261224000500")))
        XCTAssertEqual(dos("01-02-99  12:05PM                 1 x")?.modified, FTPListing.moment("19990102120500"))
        XCTAssertEqual(dos("12-24-26  06:05PM    <JUNCTION>     data [D:\\data]")?.name, "data")
        XCTAssertNil(dos("something else entirely"))
    }

    func testFacts() throws {
        func facts(_ line: String) -> FTPListing.Entry? { FTPListing.facts(Array(line.utf8)[...]) }
        XCTAssertEqual(facts("Type=file;Size=12;Modify=20261224180500.123;UNIX.mode=0644;  Ü ; x"),
                       FTPListing.Entry(name: " Ü ; x", size: 12, modified: FTPListing.moment("20261224180500")))
        XCTAssertEqual(facts("type=dir;sizd=4096;modify=20261224180500; d")?.isFolder, true)
        XCTAssertNil(facts("type=cdir; /home"))
        XCTAssertNil(facts("type=pdir; .."))
        XCTAssertEqual(facts("type=OS.unix=slink:/etc; e")?.isLink, true)
        XCTAssertEqual(facts("type=OS.unix=symlink; e")?.isLink, true)
        XCTAssertNil(facts("not a line of facts"))
    }

    func testLatin1() {
        let line = Array("-rw-r--r-- 1 u g 5 Dec 26 2020 Gr".utf8) + [0xFC, 0xDF, 0x65]
        XCTAssertEqual(FTPListing.unix(line[...])?.name, "Grüße")
        XCTAssertEqual(FTPListing.unix(line[...])?.isLatin1, true)
        XCTAssertEqual(unix("-rw-r--r-- 1 u g 5 Dec 26 2020 Grüße")?.isLatin1, false)
    }

    func testAWholeListing() {
        let text = "total 4\r\n-rw-r--r-- 1 u g 5 Dec 26 2020 a\r\n\r\ndrwxr-xr-x 1 u g 5 Dec 26 2020 b\n"
        XCTAssertEqual(FTPListing.list(Array(text.utf8))?.map(\.name), ["a", "b"])
        XCTAssertEqual(FTPListing.list([]), [])
        XCTAssertEqual(FTPListing.list(Array("total 0\r\n".utf8)), [])
        XCTAssertNil(FTPListing.list(Array("+i8388621.48594,m825718503,r,s280,\tdjb.html\r\n".utf8)), "a listing of another kind is said, not shown as empty")
    }

    func testMoments() {
        XCTAssertNil(FTPListing.moment("2026"))
        XCTAssertNil(FTPListing.moment("20260230101010"))
        XCTAssertEqual(FTPListing.moment("19700101000010")?.timeIntervalSince1970, 10)
    }
}
