import Foundation
import MatRemoteCore
import XCTest
@testable import MatgateScreen

/// The screen and the terminals of a computer with a MatGate agent (Matgate `/app/api/agent/{id}/…`, docs/MATGATE.md › 22).
final class AgentScreenTests: XCTestCase {
    /// 2 × 1 pixels: red, and green half transparent (a PNG made by hand).
    static let cursor = [UInt8](Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGP4z8Dwn+E/QwMAEHkDfiHA/Y0AAAAASUVORK5CYII=")!)
    static let monitors: ScreenJSON = .array([.object(["index": 0, "width": 1920, "height": 1080, "primary": true]), .object(["index": 1, "width": 1280, "height": 1024])])

    private func connected(_ ready: [String: ScreenJSON] = [:], options: AgentOptions = AgentOptions(), fit: PixelSize = .zero) async throws -> (MatgateScreenBackend, FakeChannel, RecordingHost) {
        let channel = FakeChannel()
        let host = RecordingHost()
        let url = AgentScreen.screenURL(server: URL(string: "https://matgate.test")!, connection: "x", quality: .auto, fit: fit)
        let backend = MatgateScreenBackend(url: url, channel: channel, fit: fit, agent: options, token: "t")
        channel.push("screen.ready", ["width": 4, "height": 2, "session": "s", "clipFetch": true].merging(ready) { $1 })
        try await backend.connect(host: host)
        return (backend, channel, host)
    }

    func testTheAddresses() {
        XCTAssertEqual(AgentScreen.screenURL(server: URL(string: "https://matgate.test/")!, connection: "a/b", quality: .low).absoluteString,
                       "wss://matgate.test/app/api/agent/a%2Fb/screen?quality=low&resolution=native&picture=h264")
        XCTAssertEqual(AgentScreen.screenURL(server: URL(string: "https://matgate.test/")!, connection: "x", quality: .auto, fit: PixelSize(width: 860, height: 1720)).absoluteString,
                       "wss://matgate.test/app/api/agent/x/screen?quality=auto&resolution=auto&picture=h264&fitWidth=860&fitHeight=1720")
        XCTAssertEqual(MatgateTerminal.terminalURL(server: URL(string: "http://matgate.test/base")!, connection: "x", plugin: "power shell&a=b", session: "abc12345", columns: 80,
                                                   rows: 24).absoluteString,
                       "ws://matgate.test/base/app/api/agent/x/terminal?cols=80&rows=24&session=abc12345&plugin=power%20shell%26a%3Db")
    }

    func testWhatAnAgentTakes() async throws {
        let (backend, channel, _) = try await connected(options: AgentOptions(secureAttention: true))
        XCTAssertEqual(backend.capabilities, [.canResize, .liveQuality, .sound, .clipboardText, .clipboardFiles, .clipboardPictures, .secureAttention])
        backend.send(.button(.left, down: true))
        XCTAssertEqual(channel.messages.last?.data["d"], .bool(true), "an agent takes nothing but true and false")
        backend.close()

        let (watching, _, _) = try await connected(["watchOnly": true, "input": "blocked"])
        XCTAssertEqual(watching.capabilities, [.liveQuality, .sound, .watchOnly])
        watching.close()
    }

    func testItsComputerTakesTheSizeOfTheViewAndGetsItsOwnBack() async throws {
        let (backend, channel, _) = try await connected()
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(channel.messages.isEmpty, "it keeps its size until it is asked: \(channel.messages)")
        backend.resize(to: PixelSize(width: 860, height: 1720))
        let first = await channel.waitForSent(1)
        XCTAssertEqual(first, [ScreenMessage(op: "screen.config", data: ["resolution": "auto", "fitWidth": 860, "fitHeight": 1720, "fitUser": .bool(true)])])
        backend.resize(to: PixelSize(width: 1720, height: 860))
        backend.keepOwnSize()
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(channel.messages.dropFirst().map(\.data), [["resolution": "native", "fitUser": .bool(true)]], "the size that waited is not sent any more")
        backend.resize(to: PixelSize(width: 860, height: 1720))
        let again = await channel.waitForSent(3)
        XCTAssertEqual(again.last?.data["fitWidth"], 860, "the same size as before counts again")
        backend.close()

        let (fitted, quiet, _) = try await connected(fit: PixelSize(width: 860, height: 1720))
        fitted.resize(to: PixelSize(width: 860, height: 1720))
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(quiet.messages.isEmpty, "the address said it")
        fitted.close()
    }

    func testThePointerIsAPng() async throws {
        let (backend, channel, host) = try await connected()
        channel.push("screen.cursor", ["x": 1, "y": 9], payload: Self.cursor)
        channel.push("screen.cursor", ["x": 0, "y": 0], payload: [1, 2, 3])
        let first = try await host.waitFor("the pointer") { if case .cursor(.some) = $0 { return true } else { return false } }
        guard case .cursor(let image?) = first else { return XCTFail("no pointer") }
        XCTAssertEqual([image.width, image.height, image.hotX, image.hotY], [2, 1, 1, 0])
        XCTAssertEqual(image.rgba, [255, 0, 0, 255, 0, 255, 0, 128])
        _ = try await host.waitFor("the plain arrow") { $0 == .cursor(nil) }
        backend.close()
    }

    func testTheMonitorsAndTheChoiceOfOne() async throws {
        let (backend, channel, host) = try await connected(["monitors": Self.monitors, "monitor": 0, "allMonitors": true])
        let list = [ScreenMonitors.Monitor(index: 0, width: 1920, height: 1080), ScreenMonitors.Monitor(index: 1, width: 1280, height: 1024)]
        _ = try await host.waitFor("the monitors") { $0 == .monitors(ScreenMonitors(list: list, shown: 0, offersAll: true)) }
        backend.showMonitor(ScreenMonitors.all)
        XCTAssertEqual(channel.messages.last?.op, "screen.config")
        XCTAssertEqual(channel.messages.last?.data, ["monitor": -2])
        channel.push("screen.monitor", ["width": 6, "height": 2, "monitors": Self.monitors, "monitor": -2, "allMonitors": true])
        _ = try await host.waitFor("all of them") { $0 == .monitors(ScreenMonitors(list: list, shown: -2, offersAll: true)) }
        XCTAssertEqual(backend.framebuffer.size, PixelSize(width: 6, height: 2))
        backend.close()
    }

    func testAMacThatDoesNotLetItsAgentTypeSaysSo() async throws {
        let (backend, _, host) = try await connected(["input": "blocked"])
        _ = try await host.waitFor("the word") { $0 == .status(AgentScreen.inputBlocked, message: nil) }
        backend.close()
    }
}
