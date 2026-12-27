import CryptoKit
import MatFiles
import MatKit
import MatRemoteCore
import XCTest
@testable import MatGate

/// `MatgateFiles` against a real TEST Matgate from 0.102.0 on, over its four kinds of file connections (`MATGATE_SERVER` + `MATGATE_TOKEN` of
/// `MATGATE_TEST_FILES=<host> node scripts/test-token.mjs <server> --seed`, and `MATGATE_LIVE_FILES`; skipped without).
final class LiveMatgateFilesTests: XCTestCase {
    private final class Quiet: FileHost {
        func credentials(_ request: CredentialRequest) async -> Credentials? { nil }
        func passphrase(failed: Bool) async -> String? { nil }
        func trust(_ key: FileHostKey) async -> TrustDecision { .reject }
        func trust(_ certificate: CertificateInfo) async -> TrustDecision { .reject }
    }

    private func kind(_ work: () async throws -> Void) async -> FileError.Kind? {
        do {
            try await work()
            return nil
        } catch { return (error as? FileError)?.kind }
    }

    func testSFTP() async throws { try await round("Test SFTP") }
    func testFTP() async throws { try await round("Test FTP") }
    func testSMB() async throws { try await round("Test SMB") }
    func testWebDAV() async throws { try await round("Test WebDAV") }

    private func round(_ name: String) async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MATGATE_SERVER"], let server = MatServer.normalize(address), environment["MATGATE_LIVE_FILES"] != nil,
              let token = environment["MATGATE_TOKEN"], !token.isEmpty else {
            throw XCTSkip("no test MatGate with files (MATGATE_SERVER, MATGATE_TOKEN, MATGATE_LIVE_FILES)")
        }
        let me = try await MatgateAPI(server: server, token: token).me()
        XCTAssertTrue(MatgateAccount.version(me.version ?? "", isAtLeast: [0, 102, 0]), me.version ?? "no version")
        guard case .changed(let library, _) = try await MatgateAPI(server: server, token: token).library(revision: nil) else { return XCTFail("no library") }
        let item = try XCTUnwrap(library.connections.first { $0.name == name }, name)
        let files = MatgateFiles(server: server, token: token, connection: item.id)
        defer { files.close() }
        try await files.connect(host: Quiet())

        let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: local) }
        let root = "/app-live-" + UUID().uuidString.prefix(8)
        try await files.createFolder(root)
        do {
            let odd = "Größe #1 (50 pct) + 'x' ß.txt"
            let bytes = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
            let source = local.appendingPathComponent("up")
            try bytes.write(to: source)
            let path = root + "/" + odd
            try await files.upload(source, to: path, overwrite: false) { _ in }
            let listed = try await files.list(root)
            XCTAssertEqual(listed.map(\.name), [odd])
            XCTAssertEqual(listed.first?.size, Int64(bytes.count))
            let again = await kind { try await files.upload(source, to: path, overwrite: false) { _ in } }
            XCTAssertEqual(again, .exists)

            let target = local.appendingPathComponent("down")
            try await files.download(path, to: target) { _ in }
            XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: target)), SHA256.hash(data: bytes), "the same bytes")

            try Data("kurz".utf8).write(to: source)
            try await files.upload(source, to: path, overwrite: true) { _ in }
            let replaced = try await files.list(root)
            XCTAssertEqual(replaced.first?.size, 4, "replaced")

            try await files.createFolder(root + "/Unterordner ä")
            try await files.move(path, to: root + "/Unterordner ä/neu.txt")
            let inside = try await files.list(root + "/Unterordner ä")
            XCTAssertEqual(inside.map(\.name), ["neu.txt"])
            let left = try await files.list(root)
            XCTAssertEqual(left.map(\.name), ["Unterordner ä"])
            let missing = await kind { _ = try await files.list(root + "/gibt es nicht") }
            XCTAssertNotNil(missing)
        } catch {
            XCTFail("\(name): \(error)")
        }
        let folder = try await files.list("/").first { "/" + $0.name == root }
        try await files.delete(try XCTUnwrap(folder))
        let after = try await files.list("/")
        XCTAssertFalse(after.contains { "/" + $0.name == root }, "gone")
    }
}
