import CryptoKit
import MatRemoteCore
import XCTest
@testable import MatFiles

/// `FTPFileSystem` against the throwaway servers (docs/MATGATE.md › 19): vsftpd without TLS, and vsftpd with TLS required that takes a data connection
/// only with the TLS session of the control connection. Runs with MATGATE_LIVE_FILES=<host> and MATGATE_LIVE_FILES_PASSWORD, else skips.
final class LiveFTPTests: XCTestCase {
    private static let plainPort = 14862, tlsPort = 14863
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("live-ftp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func target(_ port: Int, password: String? = nil) throws -> FileTarget {
        let environment = ProcessInfo.processInfo.environment
        guard let host = environment["MATGATE_LIVE_FILES"], let stored = environment["MATGATE_LIVE_FILES_PASSWORD"] else { throw XCTSkip("MATGATE_LIVE_FILES is not set") }
        return FileTarget(kind: .ftp, host: host, port: port, userName: "demo", password: password ?? stored)
    }

    private func fails(_ kind: FileError.Kind, line: UInt = #line, _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("no error", line: line)
        } catch let error as FileError {
            XCTAssertEqual(error.kind, kind, error.message, line: line)
        } catch { XCTFail("\(error)", line: line) }
    }

    func testPlain() async throws { try await everything(Self.plainPort) }
    func testTLSWithSessionReuse() async throws { try await everything(Self.tlsPort) }

    private func everything(_ port: Int) async throws {
        let files = FTPFileSystem(target: try target(port))
        defer { files.close() }
        let host = FTPTestHost()
        try await files.connect(host: host)
        XCTAssertEqual(files.capabilities, FileCapabilities(unencrypted: port == Self.plainPort))
        XCTAssertEqual(host.certificates.count, port == Self.plainPort ? 0 : 1)

        let lane = "/ftp-lane-\(port)-\(UUID().uuidString.prefix(8))"
        try await files.createFolder(lane)
        do {
            try await exercise(files, lane)
        } catch {
            try? await files.delete(RemoteFile(name: "", path: lane, isFolder: true))
            throw error
        }
        try await files.delete(RemoteFile(name: "", path: lane, isFolder: true))
        await fails(.notFound) { _ = try await files.list(lane) }
        XCTAssertEqual(host.certificates.count, port == Self.plainPort ? 0 : 1, "asked once for all connections")
        XCTAssertEqual(host.requests.count, 0)
    }

    private func exercise(_ files: FTPFileSystem, _ lane: String) async throws {
        let odd = "Grüße #1 100% a+b 'x' [1]*"
        let path = "\(lane)/\(odd).bin"
        var random = SystemRandomNumberGenerator()
        let content = Data((0..<1_000_000).flatMap { _ in withUnsafeBytes(of: random.next()) { Array($0) } }) // 8 MB
        let source = folder.appendingPathComponent("source"), back = folder.appendingPathComponent("back"), empty = folder.appendingPathComponent("empty")
        try content.write(to: source)
        try Data().write(to: empty)

        try await files.upload(source, to: path, overwrite: false) { _ in }
        try await files.download(path, to: back) { _ in }
        XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: back)).description, SHA256.hash(data: content).description)
        try await files.upload(empty, to: "\(lane)/.leer", overwrite: false) { _ in }
        try await files.createFolder("\(lane)/\(odd)")
        await fails(.exists) { try await files.createFolder("\(lane)/\(odd)") }
        await fails(.exists) { try await files.upload(empty, to: path, overwrite: false) { _ in } }

        let entries = try await files.list(lane).sorted { $0.name < $1.name }
        XCTAssertEqual(entries.map(\.name), [".leer", odd, "\(odd).bin"])
        XCTAssertEqual(entries.map(\.size), [0, nil, 8_000_000])
        XCTAssertEqual(entries.map(\.isFolder), [false, true, false])
        let age = abs(try XCTUnwrap(entries[2].modified).timeIntervalSinceNow)
        XCTAssertLessThan(age, 86400)

        await fails(.notFound) { try await files.download("\(lane)/fehlt", to: back) { _ in } }
        try await files.move(path, to: "\(lane)/\(odd)/ü.bin")
        await fails(.exists) { try await files.move("\(lane)/\(odd)/ü.bin", to: "\(lane)/.leer") }
        try await files.upload(empty, to: "\(lane)/\(odd)/ü.bin", overwrite: true) { _ in }
        let inner = try await files.list("\(lane)/\(odd)")
        XCTAssertEqual(inner.map(\.size), [0])

        // cancelled in the middle, both ways; then the same object goes on
        try await files.upload(source, to: "\(lane)/groß", overwrite: false) { _ in }
        for upload in [false, true] {
            let begun = expectation(description: "begun")
            begun.assertForOverFulfill = false
            let task = Task {
                if upload { try await files.upload(source, to: "\(lane)/halb", overwrite: false) { _ in begun.fulfill() } }
                else { try await files.download("\(lane)/groß", to: back) { _ in begun.fulfill() } }
            }
            await fulfillment(of: [begun], timeout: 20)
            task.cancel()
            do { try await task.value; XCTFail("not cancelled") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
            let names = Set(try await files.list(lane).map(\.name))
            XCTAssertEqual(names, [".leer", odd, "groß"], "no half file")
        }
        // side by side: one after another
        let lists = try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<5 { group.addTask { try await files.list(lane).count } }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        XCTAssertEqual(lists, [3, 3, 3, 3, 3])
    }

    func testAWrongPassword() async throws {
        let right = try target(Self.plainPort)
        let host = FTPTestHost([Credentials(userName: right.userName, password: right.password)])
        let files = FTPFileSystem(target: try target(Self.plainPort, password: "falsch"))
        defer { files.close() }
        try await files.connect(host: host)
        XCTAssertEqual(host.requests, [CredentialRequest(need: [.username, .password], userName: "demo", failed: true)])
    }

    func testARefusedCertificate() async throws {
        let files = FTPFileSystem(target: try target(Self.tlsPort))
        await fails(.certificate) { try await files.connect(host: FTPTestHost(decision: .reject)) }
    }

    func testPlainWhereTLSIsRequired() async throws {
        var target = try target(Self.tlsPort)
        target.ftpPlain = true
        await fails(.unsupported) { try await FTPFileSystem(target: target).connect(host: FTPTestHost()) }
    }
}
