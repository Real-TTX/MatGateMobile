import Foundation
import MatRemoteCore
import NIOSSH
import Security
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

    // MARK: - RSA

    /// A key as a person has it in a file, and as the server knows it.
    private func rsaKey(_ bits: Int = 2048) throws -> (text: String, key: NIOSSHPrivateKey) {
        let made = try XCTUnwrap(SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: bits] as CFDictionary, nil))
        let der = try XCTUnwrap(SecKeyCopyExternalRepresentation(made, nil) as Data?)
        let text = "-----BEGIN RSA PRIVATE KEY-----\n\(der.base64EncodedString(options: .lineLength64Characters))\n-----END RSA PRIVATE KEY-----\n"
        return (text, try SSHPrivateKey(text: text).key)
    }

    func testAnRsaKeyAndAnRsaHostKey() async throws {
        let (user, host) = (try rsaKey(), try rsaKey())
        server.hostKeys = [host.key]
        server.userKey = user.key.publicKey
        let answers = Answers(passwords: [])
        let terminal = SSHTerminal(target: .init(host: "127.0.0.1", port: server.port, userName: "demo", privateKey: user.text))
        try await terminal.connect(host: answers, columns: 80, rows: 24)
        XCTAssertTrue(answers.requests.isEmpty)
        XCTAssertEqual(answers.hostKeys.map(\.algorithm), ["ssh-rsa"])
        XCTAssertEqual(answers.hostKeys.first?.algorithmName, "RSA")
        terminal.close()
    }

    func testAnRsaKeyTheServerDoesNotKnowFallsBackToThePassword() async throws {
        server.userKey = try rsaKey().key.publicKey
        let answers = Answers(passwords: ["right"])
        let terminal = SSHTerminal(target: .init(host: "127.0.0.1", port: server.port, userName: "demo", privateKey: try rsaKey().text))
        try await terminal.connect(host: answers, columns: 80, rows: 24)
        XCTAssertEqual(answers.requests.map(\.failed), [false])
        terminal.close()
    }

    /// A server that gets an RSA key besides the one it is known by is no changed server.
    func testAServerKnownByItsOtherKeyKeepsShowingIt() async throws {
        let first = Answers(passwords: [])
        let before = terminal(password: "right")
        try await before.connect(host: first, columns: 80, rows: 24)
        before.close()
        server.hostKeys = [try rsaKey().key] + server.hostKeys
        let second = Answers(passwords: [])
        let after = terminal(password: "right")
        try await after.connect(host: second, columns: 80, rows: 24)
        after.close()
        XCTAssertEqual(first.hostKeys, second.hostKeys)
        XCTAssertEqual(second.hostKeys.first?.algorithm, "ssh-ed25519")
    }

    /// The other way round: known by its RSA key (as the terminal or as SFTP keeps it), the server gets the others.
    func testAServerKnownByItsRsaKeyKeepsShowingIt() async throws {
        let rsa = try rsaKey().key
        server.hostKeys.append(rsa)
        for known in ["RSA", "ssh-rsa"] {
            let answers = Answers(passwords: [])
            let terminal = SSHTerminal(target: .init(host: "127.0.0.1", port: server.port, userName: "demo", password: "right", knownHostKey: known))
            try await terminal.connect(host: answers, columns: 80, rows: 24)
            terminal.close()
            XCTAssertEqual(answers.hostKeys, [SSHHostKey(host: "127.0.0.1", port: server.port, key: rsa.publicKey)], known)
        }
    }

    func testTheNamesOfTheAlgorithms() {
        for algorithm in ["ssh-ed25519", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521", "ssh-rsa", "ssh-other"] {
            let key = SSHHostKey(host: "h", port: 22, algorithm: algorithm, sha256: "", fingerprint: "", publicKey: "")
            XCTAssertEqual(SSHHostKey.algorithm(named: key.algorithmName), algorithm)
            XCTAssertEqual(SSHHostKey.algorithm(named: algorithm), algorithm)
        }
    }

    func testTheWordsForAHostKeyThatIsTooShort() {
        XCTAssertEqual(SSHConnection.describe(NIOSSHRSAKeyError.size(1024), host: "h", port: 22), "The server's RSA key has 1024 bits; 2048 to 8192 are supported.")
    }
}
