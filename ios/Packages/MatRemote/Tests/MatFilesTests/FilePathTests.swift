import MatFiles
import XCTest

final class FilePathTests: XCTestCase {
    func testPathsAreNormalised() throws {
        XCTAssertEqual(try FilePath.normalized(""), "/")
        XCTAssertEqual(try FilePath.normalized("//a//b c/"), "/a/b c")
        XCTAssertEqual(FilePath.parent("/a/b"), "/a")
        XCTAssertEqual(FilePath.parent("/a"), "/")
        XCTAssertEqual(FilePath.parent("/"), "/")
        XCTAssertEqual(FilePath.join("/", "a"), "/a")
        XCTAssertEqual(FilePath.join("/a", "b"), "/a/b")
        XCTAssertTrue(FilePath.contains("/a", "/a/b"))
        XCTAssertFalse(FilePath.contains("/a", "/ab"))
    }

    func testNoPathLeadsOutOfTheRoot() {
        for path in ["..", "/a/../..", "/./a", "/a\r\nDELE b", "/a\0"] {
            XCTAssertThrowsError(try FilePath.normalized(path), path) { XCTAssertEqual(($0 as? FileError)?.kind, .invalidName) }
        }
    }
}
