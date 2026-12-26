import Foundation
import MatFiles
import NIOCore
import XCTest
@testable import MatSSH

final class SFTPWireTests: XCTestCase {
    func testAttributesComeBackAsWritten() throws {
        for attributes in [SFTPAttributes(), SFTPAttributes(size: 1 << 40), SFTPAttributes(mode: 0o100644),
                           SFTPAttributes(size: 5, uid: 1, gid: 2, mode: 0o040755, accessed: 3, modified: 4)] {
            var buffer = ByteBuffer()
            buffer.writeSFTPAttributes(attributes)
            XCTAssertEqual(try buffer.readSFTPAttributes(), attributes)
            XCTAssertEqual(buffer.readableBytes, 0)
        }
    }

    func testTheKindIsInTheMode() {
        XCTAssertEqual(SFTPAttributes(mode: 0o100600).kind, .file)
        XCTAssertEqual(SFTPAttributes(mode: 0o040700).kind, .folder)
        XCTAssertEqual(SFTPAttributes(mode: 0o120777).kind, .link)
        XCTAssertEqual(SFTPAttributes(mode: 0o010600).kind, .special)
        XCTAssertNil(SFTPAttributes(mode: 0o755).kind)
        XCTAssertNil(SFTPAttributes().kind)
        // servers without a type in the mode: the first letter of `ls -l`
        XCTAssertEqual(SFTPName(name: [1], longName: Array("drwxr-xr-x".utf8), attributes: SFTPAttributes()).kind, .folder)
        XCTAssertEqual(SFTPName(name: [1], longName: Array("lrwx".utf8), attributes: SFTPAttributes()).kind, .link)
        XCTAssertNil(SFTPName(name: [1], longName: [], attributes: SFTPAttributes()).kind)
        XCTAssertNil(SFTPAttributes(size: .max).fileSize)
        XCTAssertNil(SFTPAttributes(modified: 0).modifiedDate)
    }

    func testExtendedAttributesAreSkipped() throws {
        var buffer = ByteBuffer(integer: UInt32(0x8000_0001))
        buffer.writeInteger(UInt64(7))
        buffer.writeInteger(UInt32(1))
        buffer.writeSFTPString("acl@example")
        buffer.writeSFTPString("x")
        XCTAssertEqual(try buffer.readSFTPAttributes(), SFTPAttributes(size: 7))
        XCTAssertEqual(buffer.readableBytes, 0)
    }

    func testPacketsAreCutFromAnyPieces() throws {
        var stream = ByteBuffer()
        for body in [[1, 2, 3], [4], Array(repeating: 5, count: 70_000)] as [[UInt8]] { stream.writeSFTPString(body) }
        for step in [1, 3, 5000, 100_000] {
            var framer = SFTPFramer()
            var sizes: [Int] = []
            var rest = stream
            while rest.readableBytes > 0 {
                var piece = rest.readSlice(length: min(step, rest.readableBytes))!
                framer.append(&piece)
                while let packet = try framer.next() { sizes.append(packet.readableBytes) }
            }
            XCTAssertEqual(sizes, [3, 1, 70_000], "in pieces of \(step)")
        }
    }

    func testAnEndlessPacketIsRefusedAtItsLength() {
        for length in [0, UInt32(SFTP.maxPacket + 1), 0x7765_6C63, .max] as [UInt32] {
            var framer = SFTPFramer()
            var bytes = ByteBuffer(integer: length)
            framer.append(&bytes)
            XCTAssertThrowsError(try framer.next(), "\(length)") { XCTAssertTrue($0 is SFTPMalformed) }
        }
    }

    func testLengthsBeyondThePacketAreRefused() {
        func malformed(_ type: SFTP.Answer, _ bytes: [UInt8], line: UInt = #line) {
            var buffer = ByteBuffer(bytes: bytes)
            XCTAssertThrowsError(try buffer.readSFTPReply(type), line: line) { XCTAssertTrue($0 is SFTPMalformed, line: line) }
        }
        malformed(.handle, [0xFF, 0xFF, 0xFF, 0xFF, 1])
        malformed(.data, [0, 0, 0, 5, 1, 2])
        malformed(.name, [0xFF, 0xFF, 0xFF, 0xFF])
        malformed(.name, [0, 0, 0, 1, 0, 0, 0, 1])
        malformed(.attributes, [0, 0, 0, 1, 0])
        malformed(.attributes, [0x80, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF])
        malformed(.status, [0, 0])
    }

    func testAStatusWithAndWithoutWords() throws {
        var old = ByteBuffer(integer: UInt32(3))
        guard case .status(let short) = try old.readSFTPReply(.status) else { return XCTFail("no status") }
        XCTAssertEqual(short.error("/a"), FileError(.denied, "/a: Permission denied"))
        var new = ByteBuffer(integer: UInt32(2))
        new.writeSFTPString("Nicht da")
        new.writeSFTPString("de")
        guard case .status(let long) = try new.readSFTPReply(.status) else { return XCTFail("no status") }
        XCTAssertEqual(long.error("/ä"), FileError(.notFound, "/ä: Nicht da"))
    }

    func testStatusCodes() {
        let kinds: [UInt32: FileError.Kind] = [2: .notFound, 3: .denied, 4: .other, 5: .invalidName, 7: .network, 8: .unsupported, 10: .notFound, 11: .exists,
                                               12: .readOnly, 14: .full, 15: .full, 20: .invalidName, 99: .other]
        for (code, kind) in kinds { XCTAssertEqual(SFTPStatus(code: code, message: "").kind, kind, "\(code)") }
    }

    func testTheVersionAndItsExtensions() throws {
        var buffer = ByteBuffer(integer: UInt32(3))
        buffer.writeSFTPString(SFTP.posixRename)
        buffer.writeSFTPString("1")
        let (version, extensions) = try buffer.readSFTPVersion()
        XCTAssertEqual(version, 3)
        XCTAssertEqual(extensions, [SFTP.posixRename: "1"])
    }

    func testPaths() {
        func bytes(_ text: String) -> [UInt8] { Array(text.utf8) }
        XCTAssertEqual(SFTPFileSystem.join(bytes("/"), bytes("a")), bytes("/a"))
        XCTAssertEqual(SFTPFileSystem.join(bytes("/a"), bytes("ü b")), bytes("/a/ü b"))
        XCTAssertEqual(SFTPFileSystem.parent(bytes("/a/b")), bytes("/a"))
        XCTAssertEqual(SFTPFileSystem.parent(bytes("/a")), bytes("/"))
        XCTAssertEqual(SFTPFileSystem.parent(bytes("a")), bytes("."))
        for name in ["", ".", "..", "../x", "a/b", "a\0b"] { XCTAssertFalse(SFTPFileSystem.isEntry(bytes(name)), name) }
        for name in ["a", "...", ".x", "a\nb"] { XCTAssertTrue(SFTPFileSystem.isEntry(bytes(name)), name) }
        XCTAssertTrue(SFTPFileSystem.isEntry([0xFF, 0xFE]))
    }
}
