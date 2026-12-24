import Foundation
import XCTest
@testable import MatRDP
import MatRemoteCore

/// The pieces of a file the remote desktop reads, and the sound's switch before a connection stands.
final class ClipboardFilesTests: XCTestCase {
    func testAFileIsReadPieceByPieceAndEndsWhereItEnds() {
        // a slice of a larger buffer: its indices do not begin at 0
        let data = Data([9, 9, 0, 1, 2, 3, 4, 5, 6, 7])[2...]
        XCTAssertEqual(RdpBackend.piece(of: data, offset: 0, count: 3), [0, 1, 2])
        XCTAssertEqual(RdpBackend.piece(of: data, offset: 6, count: 100), [6, 7])
        XCTAssertEqual(RdpBackend.piece(of: data, offset: 8, count: 1), [])
        XCTAssertEqual(RdpBackend.piece(of: data, offset: .max, count: 1), [])
        XCTAssertEqual(RdpBackend.piece(of: data, offset: -1, count: 1), [])
        XCTAssertEqual(RdpBackend.piece(of: data, offset: 0, count: 0), [])
        XCTAssertEqual(RdpBackend.piece(of: Data(count: RdpBackend.maxFilePiece + 5), offset: 0, count: .max).count, RdpBackend.maxFilePiece)
    }

    func testAFileOfASessionThatIsNotThereIsGone() async {
        let backend = RdpBackend(target: RdpBackend.Target(host: "192.0.2.1"), initialSize: PixelSize(width: 800, height: 600))
        let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try await backend.fetchFile(RemoteClipFile(token: "", index: 0, name: "a", size: 1), to: target)
            XCTFail("nothing to fetch")
        } catch {
            XCTAssertEqual(error as? ScreenError, .fileGone)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    }

    func testWithoutAConnectionThatAskedForSoundItNeedsANewOne() {
        let backend = RdpBackend(target: RdpBackend.Target(host: "192.0.2.1"), initialSize: PixelSize(width: 800, height: 600))
        XCTAssertTrue(backend.capabilities.isSuperset(of: [.sound, .clipboardFiles, .clipboardPictures]))
        XCTAssertFalse(backend.setSound(true))
        XCTAssertTrue(backend.setSound(false))
    }
}
