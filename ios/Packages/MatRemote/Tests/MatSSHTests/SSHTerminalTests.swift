import Foundation
import MatRemoteCore
import XCTest
@testable import MatSSH

/// `SSHTerminal` against `FakeSSHServer` on the loopback: the sign-in, the host key and the end, which it shares with SFTP (`SSHConnection`).
final class SSHTerminalTests: XCTestCase {
    private var server: FakeSSHServer!

    override func setUp() async throws {
        server = FakeSSHServer()
        try await server.start()
    }

    override func tearDown() async throws { await server.stop() }

    private func terminal(user: String = "demo", password: String = "") -> SSHTerminal {
        SSHTerminal(target: .init(host: "127.0.0.1", port: server.port, userName: user, password: password))
    }

    private func fails(_ kind: ScreenError.Kind, _ terminal: SSHTerminal, _ host: Answers, line: UInt = #line) async {
        do {
            try await terminal.connect(host: host, columns: 80, rows: 24)
            XCTFail("connected", line: line)
        } catch {
            XCTAssertEqual((error as? ScreenError)?.kind, kind, "\(error)", line: line)
        }
    }

    func testAShellFromTheSignInToItsExit() async throws {
        let answers = Answers(passwords: ["wrong", "right"], user: "demo")
        let terminal = terminal(user: "")
        let output = Output()
        terminal.onOutput = { output.append($0) }
        try await terminal.connect(host: answers, columns: 100, rows: 30)
        XCTAssertEqual(terminal.signedInAs, "demo")
        XCTAssertEqual(answers.requests.map(\.need), [[.username, .password], [.password]])
        XCTAssertEqual(answers.requests.map(\.failed), [false, true])
        XCTAssertEqual(answers.hostKeys.count, 1)
        terminal.send(Array("ä?".utf8))
        for _ in 0..<200 where !output.text.contains("ä?") { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(output.text, "welcome\nä?")
        terminal.send(Array("exit 3\n".utf8))
        let reason = await terminal.run()
        XCTAssertEqual(reason, .remoteClosed("exit 3"))
    }

    func testHowItEnds() async throws {
        let closing = terminal(password: "right")
        let before = await closing.run()
        XCTAssertEqual(before, .error("Not connected."))
        try await closing.connect(host: Answers(passwords: []), columns: 80, rows: 24)
        closing.close()
        let closed = await closing.run()
        XCTAssertEqual(closed, .userClosed)
        await fails(.cancelled, closing, Answers(passwords: []))

        let broken = terminal(password: "right")
        try await broken.connect(host: Answers(passwords: []), columns: 80, rows: 24)
        await server.drop()
        let reason = await broken.run()
        guard case .network = reason else { return XCTFail("\(reason)") }
    }

    func testHowConnectingFails() async throws {
        let refused = Answers(passwords: ["1", "2", "3"])
        await fails(.logonFailure, terminal(password: "stored"), refused)
        XCTAssertEqual(refused.requests.map(\.failed), [true, true, true])
        await fails(.cancelled, terminal(), Answers(passwords: []))
        let distrustful = Answers(passwords: ["right"], trust: .reject)
        await fails(.certificate, terminal(), distrustful)
        XCTAssertTrue(distrustful.requests.isEmpty)
        await server.stop()
        await fails(.network, terminal(), Answers(passwords: []))
    }
}
