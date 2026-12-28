import Foundation
import MatRemoteCore
import XCTest
@testable import MatgateScreen

/// "screen.video": pictures of Matgate's own encoder (Mat.Remote H264Encoder with OpenH264, made on 28.12.2026). 64 x 48, four fields of 32 x 24:
/// red, green / blue, light grey; the second picture makes the first field yellow.
final class VideoPictureTests: XCTestCase {
    static let key = [UInt8](Data(base64Encoded: "AAAAAWdCwBWMjUI5NQENBgeEQjUAAAABaM48gAAAAAFluAAEAAAJ4jFAAEM+OAAIDccAAQjpOIxQABCijgACAvHAAESGT/+P8EkUAA/4gAAgqgACBwhAABBEAAEClNcP8MA4JIoAAgSeEAAcADAsZCAAMgACAOBu2psXXTi5v7A=")!)
    static let delta = [UInt8](Data(base64Encoded: "AAAAAWHgAEAAvkCfG4oAAg/RwABCNjgAGsT3wSxQABBCigACCFFAAEEKKAAIIUUAAQQooAAghRQABBCigACCFEAAEBcAB0IAAIFIAAgGqIWz8kA=")!)
    static let ready: [String: ScreenJSON] = ["width": 64, "height": 48, "colours": 32, "picture": "h264"]

    private func check(_ framebuffer: Framebuffer, x: Int, y: Int, _ blue: Int, _ green: Int, _ red: Int, line: UInt = #line) {
        let (size, bytes) = framebuffer.snapshot()
        let at = (y * size.width + x) * 4
        guard at + 2 < bytes.count else { return XCTFail("no pixel", line: line) }
        for (value, wanted) in zip(bytes[at..<(at + 3)], [blue, green, red]) {
            XCTAssertEqual(Double(value), Double(wanted), accuracy: 14, "\(x),\(y): \(Array(bytes[at..<(at + 3)]))", line: line)
        }
    }

    func testTheUnitsOfAnnexB() {
        XCTAssertEqual(VideoPicture.units([0, 0, 0, 1, 0x67, 5, 0, 0, 1, 0x68, 6, 7, 0, 0, 0, 1, 0x65]), [4..<6, 9..<12, 16..<17])
        XCTAssertEqual(VideoPicture.units([]), [])
        XCTAssertEqual(VideoPicture.units([0, 0, 1]), [])
        XCTAssertEqual(VideoPicture.units([1, 2, 3, 4]), [])
    }

    func testAKeyPictureAndWhatChangedInTheRightColours() {
        let framebuffer = Framebuffer()
        framebuffer.resize(PixelSize(width: 64, height: 48))
        let video = VideoPicture()
        // Nothing to start from yet.
        XCTAssertEqual(video.decode(Self.delta, width: 64, height: 48, into: framebuffer), .needsKey)
        XCTAssertEqual(video.decode(Self.key, width: 64, height: 48, into: framebuffer), .shown)
        check(framebuffer, x: 10, y: 10, 0, 0, 200)
        check(framebuffer, x: 50, y: 10, 0, 200, 0)
        check(framebuffer, x: 10, y: 40, 200, 0, 0)
        check(framebuffer, x: 50, y: 40, 200, 200, 200)
        XCTAssertEqual(video.decode(Self.delta, width: 64, height: 48, into: framebuffer), .shown)
        check(framebuffer, x: 10, y: 10, 0, 200, 200)
        check(framebuffer, x: 50, y: 40, 200, 200, 200)
        // Broken data asks for a key picture, and one brings the picture back.
        video.reset()
        XCTAssertEqual(video.decode([1, 2, 3], width: 64, height: 48, into: framebuffer), .needsKey)
        XCTAssertEqual(video.decode(Self.key, width: 64, height: 48, into: framebuffer), .shown)
        check(framebuffer, x: 10, y: 10, 0, 0, 200)
    }

    func testAPictureMadeSmallerFillsTheDesktop() {
        let framebuffer = Framebuffer()
        framebuffer.resize(PixelSize(width: 128, height: 96))
        XCTAssertEqual(VideoPicture().decode(Self.key, width: 64, height: 48, into: framebuffer), .shown)
        check(framebuffer, x: 20, y: 20, 0, 0, 200)
        check(framebuffer, x: 110, y: 85, 200, 200, 200)
    }

    func testASessionShowsTheVideoAndAcknowledgesEveryPicture() async throws {
        let (backend, channel, _) = try await connectedBackend(ready: Self.ready)
        // A picture that needs one before it: acknowledged, and a key picture asked for.
        channel.push("screen.video", ["seq": 1, "key": false, "width": 64, "height": 48], payload: Self.delta)
        let first = await channel.waitForSent(2)
        XCTAssertEqual(first.map(\.op), ["screen.key", "screen.ack"])
        channel.push("screen.video", ["seq": 2, "key": true, "width": 64, "height": 48], payload: Self.key)
        channel.push("screen.video", ["seq": 3, "key": false, "width": 64, "height": 48], payload: Self.delta)
        let sent = await channel.waitForSent(4)
        XCTAssertEqual(sent[2], ScreenMessage(op: "screen.ack", data: ["seq": 2]))
        XCTAssertEqual(sent[3], ScreenMessage(op: "screen.ack", data: ["seq": 3]))
        check(backend.framebuffer, x: 10, y: 10, 0, 200, 200)
        backend.close()
    }

    func testVideoBeforeScreenReadyStays() async throws {
        let channel = FakeChannel()
        let backend = MatgateScreenBackend(url: URL(string: "ws://matgate.test/x")!, channel: channel)
        let connecting = Task { try await backend.connect(host: RecordingHost()) }
        channel.push("screen.monitor", ["monitor": 0, "width": 64, "height": 48, "videoWidth": 64, "videoHeight": 48])
        channel.push("screen.video", ["seq": 1, "key": true, "width": 64, "height": 48], payload: Self.key)
        _ = await channel.waitForSent(1)
        channel.push("screen.ready", ["width": 65, "height": 49, "picture": "h264"])
        try await connecting.value
        XCTAssertEqual(backend.framebuffer.size, PixelSize(width: 64, height: 48))
        check(backend.framebuffer, x: 10, y: 10, 0, 0, 200)
        backend.close()
    }
}
