import Foundation
import XCTest
@testable import MatgateScreen
import MatRemoteCore

/// The desk mode of the screen backend against a fake socket – the handshake and the modes of MatGate Desktop's `MatgateScreen.Desk.cs`
/// (its DeskTests and DeskTests.Modes as the reference).
final class DeskScreenTests: XCTestCase {
    private func deskBackend(modeAware: Bool = true, wanted: String = DeskModes.control, host: RecordingHost = RecordingHost())
        -> (MatgateScreenBackend, FakeChannel, RecordingHost) {
        let channel = FakeChannel()
        let options = DeskOptions(session: "d0123456789abcdef0123456789abcdef", wantedMode: wanted, modeAware: modeAware)
        let url = DeskScreen.screenURL(server: URL(string: "https://desk.test")!, deskId: "123456789", session: options.session,
                                       fit: PixelSize(width: 1280, height: 720))
        return (MatgateScreenBackend(url: url, channel: channel, fit: PixelSize(width: 1280, height: 720), desk: options), channel, host)
    }

    func testTheDeskAddressNamesTheSessionAndTiles() {
        let url = DeskScreen.screenURL(server: URL(string: "https://desk.test/")!, deskId: "123 456 789", session: "dabc",
                                       fit: PixelSize(width: 1280, height: 720))
        XCTAssertEqual(url.absoluteString, "wss://desk.test/app/api/desk/123456789/screen?session=dabc&picture=tiles&fitWidth=1280&fitHeight=720")
        let plain = DeskScreen.screenURL(server: URL(string: "http://localhost:8080")!, deskId: "123456789", session: "d1", fit: .zero)
        XCTAssertEqual(plain.scheme, "ws")
        XCTAssertTrue(DeskOptions.newSession().hasPrefix("d"))
        XCTAssertEqual(DeskOptions.newSession().count, 33)
    }

    func testTheHandshakeAsksThePasswordThenWatchesAndAsksForControl() async throws {
        let host = RecordingHost(answer: Credentials(userName: "", password: "geheim", domain: ""))
        let (backend, channel, _) = deskBackend(wanted: DeskModes.view, host: host)
        channel.push(DeskOps.auth, ["session": "d0123456789abcdef0123456789abcdef", "passwordRequired": true])
        let connecting = Task { try await backend.connect(host: host) }

        // hello with the wish, then the password the person typed
        let sent = await channel.waitForSent(2)
        XCTAssertEqual(sent[0].op, DeskOps.hello)
        XCTAssertEqual(sent[0].data["session"], .string("d0123456789abcdef0123456789abcdef"))
        XCTAssertEqual(sent[0].data["mode"], .string("view"))
        XCTAssertEqual(sent[1].op, DeskOps.password)
        XCTAssertEqual(sent[1].data["password"], .string("geheim"))
        XCTAssertEqual(host.asked.first?.need, [.password])
        XCTAssertEqual(host.asked.first?.failed, false)

        // the person said yes – the host gives control, but view was asked for: view it is
        channel.push(DeskOps.accepted, ["session": "d0123456789abcdef0123456789abcdef", "mode": "control"])
        channel.push("screen.ready", ["width": 4, "height": 2])
        try await connecting.value
        XCTAssertEqual(backend.deskModeNow, DeskModes.view)
        XCTAssertTrue(backend.capabilities.contains(.watchOnly))
        _ = try await host.waitFor("the phase open") { $0 == .status(DeskScreen.phaseEvent, message: "open") }

        // watching: no input, no Ctrl+Alt+Del
        backend.send(.move(x: 1, y: 1))
        backend.secureAttention()
        XCTAssertTrue(backend.canRequestControl)
        XCTAssertTrue(backend.requestControl())
        XCTAssertFalse(backend.requestControl(), "one request at a time")
        let afterRequest = await channel.waitForSent(3)
        XCTAssertEqual(afterRequest.map(\.op), [DeskOps.hello, DeskOps.password, DeskOps.requestControl])

        // "control" that is no answer is not believed; "granted" is
        channel.push(DeskOps.mode, ["mode": "control", "reason": "revoked"])
        _ = try await host.waitFor("revoked") { $0 == .status(DeskScreen.modeEvent, message: "view:revoked") }
        XCTAssertEqual(backend.deskModeNow, DeskModes.view)
        XCTAssertTrue(backend.requestControl())
        channel.push(DeskOps.mode, ["mode": "control", "reason": "granted"])
        _ = try await host.waitFor("granted") { $0 == .status(DeskScreen.modeEvent, message: "control:granted") }
        XCTAssertEqual(backend.deskModeNow, DeskModes.control)
        XCTAssertFalse(backend.capabilities.contains(.watchOnly))
        backend.send(.move(x: 2, y: 3))
        let input = await channel.waitForSent(5)
        XCTAssertEqual(input.last?.op, "screen.input")

        // never resized, no quality, no clipboard on a desk
        backend.resize(to: PixelSize(width: 800, height: 600))
        backend.setQuality(.low)
        backend.setClipboard("x", paste: true)
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(channel.messages.count, 5)
        backend.close()
    }

    func testAServerWithoutModesGetsThePlainHelloAndNoPasswordIsAsked() async throws {
        let host = RecordingHost()
        let (backend, channel, _) = deskBackend(modeAware: false, host: host)
        channel.push(DeskOps.auth, ["passwordRequired": false])
        channel.push(DeskOps.accepted, ["mode": "view"])
        channel.push("screen.ready", ["width": 4, "height": 2])
        try await backend.connect(host: host)
        XCTAssertNil(channel.messages[0].data["mode"])
        XCTAssertTrue(host.asked.isEmpty)
        XCTAssertEqual(backend.deskModeNow, DeskModes.control, "without modes a session controls")
        XCTAssertFalse(backend.canRequestControl)
        backend.close()
    }

    func testADeniedSessionEndsWithItsReasonAndIsNotTriedAgain() async throws {
        let (backend, channel, host) = deskBackend()
        channel.push(DeskOps.denied, ["reason": "declined"])
        do {
            try await backend.connect(host: host)
            XCTFail("connected")
        } catch let error as ScreenError {
            XCTAssertEqual(error.kind, .logonFailure)
            XCTAssertEqual(error.message, "desk.denied.declined")
        }
        let reason = await backend.run()
        XCTAssertEqual(reason, .authFailed("desk.denied.declined"))
        XCTAssertFalse(ReconnectPolicy.mayRetry(reason))
    }

    func testAPasswordNotGivenClosesTheSession() async throws {
        let host = RecordingHost(answer: nil)
        let (backend, channel, _) = deskBackend(host: host)
        channel.push(DeskOps.auth, ["passwordRequired": true])
        do {
            try await backend.connect(host: host)
            XCTFail("connected")
        } catch let error as ScreenError {
            XCTAssertEqual(error.kind, .cancelled)
        }
        XCTAssertEqual(MatgateScreenBackend.endReason(for: ScreenError(.cancelled, "")), .userClosed)
    }

    func testTheServersWordsBecomeCodes() {
        XCTAssertEqual(DeskScreen.errorCode("The connection to the host was lost."), "desk.denied.gone")
        XCTAssertEqual(DeskScreen.errorCode("This host does not share its screen."), "desk.error.noscreen")
        XCTAssertEqual(DeskScreen.errorCode("Something else."), "Something else.")
        XCTAssertEqual(DeskModes.normalize("VIEW"), "view")
        XCTAssertEqual(DeskModes.normalize(nil), "control")
    }
}
