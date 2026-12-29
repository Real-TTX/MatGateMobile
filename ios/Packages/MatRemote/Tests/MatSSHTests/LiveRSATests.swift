import Foundation
import MatFiles
import MatRemoteCore
import XCTest
@testable import MatSSH

/// RSA against throwaway OpenSSH servers (docs/MATGATE.md › 16): `MATGATE_LIVE_RSA` (their host), `MATGATE_LIVE_RSA_KEYS` (the folder with the test keys on
/// this Mac), the password in `MATGATE_LIVE_RSA_PASSWORD`. Every sign-in is tried with a terminal and with SFTP.
final class LiveRSATests: XCTestCase {
    private enum Port {
        /// The current OpenSSH: every host key; user keys only as rsa-sha2-256; an RSA host key alone; that one only as rsa-sha2-256; one of 1024 bits.
        static let current = 14886, sha256User = 14887, rsaHost = 14888, sha256Host = 14889, shortHost = 14890
        /// OpenSSH 7.7 with an RSA host key alone. OpenSSH 6.8, whose only RSA signature is SHA-1.
        static let old = 14891, ancient = 14894
    }

    private var host = ""
    private var password = ""
    private var keys: URL!

    override func setUpWithError() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let host = environment["MATGATE_LIVE_RSA"], !host.isEmpty, let password = environment["MATGATE_LIVE_RSA_PASSWORD"],
              let folder = environment["MATGATE_LIVE_RSA_KEYS"] else { throw XCTSkip("MATGATE_LIVE_RSA, its password or its keys not set") }
        self.host = host
        self.password = password
        keys = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath)
    }

    private func key(_ name: String) throws -> String { try String(contentsOf: keys.appendingPathComponent(name), encoding: .utf8) }

    /// A command in the terminal; what the host was asked.
    @discardableResult
    private func terminal(_ port: Int, key name: String?, passphrase: String? = nil, passwords: [String] = [], known: String? = nil, line: UInt = #line) async throws -> Answers {
        let answers = Answers(passwords: passwords)
        let terminal = SSHTerminal(target: .init(host: host, port: port, userName: "demo", privateKey: try name.map(key), passphrase: passphrase, knownHostKey: known))
        let output = Output()
        terminal.onOutput = { output.append($0) }
        try await terminal.connect(host: answers, columns: 80, rows: 24)
        let running = Task { await terminal.run() }
        terminal.send(Array("echo RSA-$((40+2))\n".utf8))
        for _ in 0..<100 where !output.text.contains("RSA-42") { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(output.text.contains("RSA-42"), "\(port) \(name ?? "")", line: line)
        terminal.close()
        _ = await running.value
        return answers
    }

    /// A file written and read again over SFTP.
    private func sftp(_ port: Int, key name: String, passphrase: String? = nil, line: UInt = #line) async throws {
        var target = FileTarget(kind: .sftp, host: host, port: port, userName: "demo", password: "", rootPath: "/tmp", privateKey: try key(name))
        target.passphrase = passphrase
        let files = SFTPFileSystem(target: target)
        try await files.connect(host: FakeFileHost([]))
        let (local, back) = (FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { for url in [local, back] { try? FileManager.default.removeItem(at: url) } }
        let data = Data("RSA \(name)".utf8)
        try data.write(to: local)
        let path = "/matgate-\(UUID().uuidString)"
        try await files.upload(local, to: path, overwrite: false) { _ in }
        try await files.download(path, to: back) { _ in }
        try await files.delete(RemoteFile(name: "", path: path, isFolder: false))
        XCTAssertEqual(try Data(contentsOf: back), data, "\(port) \(name)", line: line)
        files.close()
    }

    func testKeysOfEverySizeAndFormat() async throws {
        for (name, passphrase) in [("id_rsa2048", nil), ("id_rsa3072", nil), ("id_rsa4096", nil), ("id_rsa8192", nil), ("id_rsa4096_pass", "test-passphrase"),
                                   ("id_rsa_pem", nil), ("id_rsa_pkcs8", nil)] as [(String, String?)] {
            let answers = try await terminal(Port.current, key: name, passphrase: passphrase)
            XCTAssertTrue(answers.requests.isEmpty, name)
            XCTAssertEqual(answers.hostKeys.map(\.algorithm), ["ssh-ed25519"], name)
            try await sftp(Port.current, key: name, passphrase: passphrase)
        }
    }

    func testServersThatTakeOneAlgorithmOnlyAndRsaHostKeys() async throws {
        for (port, algorithm) in [(Port.sha256User, "ssh-ed25519"), (Port.rsaHost, "ssh-rsa"), (Port.sha256Host, "ssh-rsa"), (Port.old, "ssh-rsa")] {
            let answers = try await terminal(port, key: "id_rsa4096")
            XCTAssertTrue(answers.requests.isEmpty, "\(port)")
            XCTAssertEqual(answers.hostKeys.map(\.algorithm), [algorithm], "\(port)")
            try await sftp(port, key: "id_rsa4096")
        }
    }

    /// A server with every host key shows the one it is known by.
    func testTheHostKeyTheServerIsKnownBy() async throws {
        for (known, algorithm) in [("RSA", "ssh-rsa"), ("ssh-rsa", "ssh-rsa"), ("ECDSA P-256", "ecdsa-sha2-nistp256"), ("Ed25519", "ssh-ed25519"), ("ECDSA P-521", "ssh-ed25519")] {
            let answers = try await terminal(Port.current, key: "id_rsa2048", known: known)
            XCTAssertEqual(answers.hostKeys.map(\.algorithm), [algorithm], known)
        }
    }

    /// The fingerprint as `ssh-keyscan` and `ssh-keygen -l` have it.
    func testTheFingerprintOfAnRsaHostKey() async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", "ssh-keyscan -t rsa -p \(Port.rsaHost) \(host) 2>/dev/null | ssh-keygen -lf -"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let listed = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let shown = try await terminal(Port.rsaHost, key: "id_rsa2048").hostKeys.first?.fingerprint
        XCTAssertEqual(shown, listed.split(separator: " ").dropFirst().first.map(String.init))
    }

    func testAKeyTheServerDoesNotKnowFallsBackToThePassword() async throws {
        let answers = try await terminal(Port.current, key: "id_rsa_stranger", passwords: [password])
        XCTAssertEqual(answers.requests.map(\.failed), [false])
    }

    /// OpenSSH before 7.2 has RSA with SHA-1 only: MatGate does not sign that way, the password still does.
    func testAServerWithSHA1Only() async throws {
        let answers = try await terminal(Port.ancient, key: "id_rsa2048", passwords: [password])
        XCTAssertEqual(answers.requests.count, 1)
        XCTAssertEqual(answers.hostKeys.first?.algorithm.hasPrefix("ecdsa"), true)
    }

    func testAHostKeyThatIsTooShort() async throws {
        let answers = Answers(passwords: [password])
        do {
            try await SSHTerminal(target: .init(host: host, port: Port.shortHost, userName: "demo")).connect(host: answers, columns: 80, rows: 24)
            XCTFail("connected")
        } catch let error as ScreenError {
            XCTAssertEqual(error.message, "The server's RSA key has 1024 bits; 2048 to 8192 are supported.")
        }
        XCTAssertTrue(answers.hostKeys.isEmpty)
        XCTAssertTrue(answers.requests.isEmpty)
    }
}
