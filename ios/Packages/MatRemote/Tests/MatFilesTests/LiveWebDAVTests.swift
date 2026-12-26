@testable import MatFiles
import MatRemoteCore
import XCTest

/// Against the throwaway servers (docs/MATGATE.md › 19): Apache with Digest, nginx with TLS and Basic in front of Apache, Apache with Basic.
/// `MATGATE_LIVE_FILES` (the host) and `MATGATE_LIVE_FILES_PASSWORD`.
final class LiveWebDAVTests: XCTestCase {
    static let user = "demo"
    static let names = ["Grüße & Küsse.txt", "a b  c.txt", "100% #1.txt", "a+b;c.txt", "it's?.txt", "%41 日本 🎉.txt"]

    private func server(_ name: String) throws -> (host: String, password: String) {
        let environment = ProcessInfo.processInfo.environment
        guard let host = environment["MATGATE_LIVE_FILES"], !host.isEmpty, let password = environment["MATGATE_LIVE_FILES_PASSWORD"] else {
            throw XCTSkip("MATGATE_LIVE_FILES and MATGATE_LIVE_FILES_PASSWORD not set")
        }
        return (name.replacingOccurrences(of: "HOST", with: host), password)
    }

    func testDigest() async throws { try await round("http://HOST:14865") }
    func testTLSAndBasic() async throws { try await round("https://HOST:14866") }
    func testBasic() async throws { try await round("http://HOST:14867") }

    private func round(_ url: String) async throws {
        let (address, password) = try server(url)
        let isTLS = url.hasPrefix("https")
        let host = WebDAVTestHost([Credentials(userName: Self.user, password: "wrong"), Credentials(userName: Self.user, password: password)],
                                  trust: .trustOnce)
        let files = WebDAVFileSystem(target: FileTarget(kind: .webdav, host: address, userName: Self.user, password: "stale"))
        defer { files.close() }
        try await files.connect(host: host)
        XCTAssertEqual(host.requests.map(\.failed), [true, true])
        XCTAssertEqual(host.certificates.count, isTLS ? 1 : 0)
        if isTLS { XCTAssertFalse(host.certificates[0].systemTrusted); XCTAssertEqual(host.certificates[0].sha256.count, 64) }
        XCTAssertEqual(files.capabilities.unencrypted, !isTLS)

        let base = "/lane-dav ü+#\(Int.random(in: 1000...9999))"
        try await files.createFolder(base)
        do { try await work(files, base) } catch { XCTFail("\(error)") }
        try await files.delete(RemoteFile(name: FilePath.name(base), path: base, isFolder: true))
        await assertWebDAVError(.notFound) { try await files.list(base) }
        let rest = try await files.list("/")
        XCTAssertFalse(rest.contains { $0.path == base })
        XCTAssertEqual(host.certificates.count, isTLS ? 1 : 0, "asked once")
    }

    private func work(_ files: WebDAVFileSystem, _ base: String) async throws {
        await assertWebDAVError(.exists) { try await files.createFolder(base) }
        await assertWebDAVError(.notFound) { try await files.createFolder(base + "/fehlt/x") }
        var list = try await files.list(base)
        XCTAssertTrue(list.isEmpty)

        let small = try WebDAVFiles.make(Data("Hallo".utf8)), empty = try WebDAVFiles.make(Data())
        let big = WebDAVFiles.random(5_000_003)
        let bigFile = try WebDAVFiles.make(big)
        let back = WebDAVFiles.missing()
        defer { [small, empty, bigFile, back].forEach { try? FileManager.default.removeItem(at: $0) } }

        for name in Self.names { try await files.upload(small, to: base + "/" + name, overwrite: false) { _ in } }
        list = try await files.list(base)
        XCTAssertEqual(Set(list.map(\.name)), Set(Self.names))
        XCTAssertTrue(list.allSatisfy { $0.size == 5 && !$0.isFolder && abs($0.modified?.timeIntervalSinceNow ?? 9999) < 600 })
        for file in list {
            try await files.download(file.path, to: back) { _ in }
            XCTAssertEqual(try Data(contentsOf: back), Data("Hallo".utf8), file.name)
        }

        try await files.upload(empty, to: base + "/leer", overwrite: false) { _ in }
        try await files.download(base + "/leer", to: back) { _ in }
        XCTAssertEqual(try Data(contentsOf: back), Data())

        let sent = WebDAVBytes(), received = WebDAVBytes()
        try await files.upload(bigFile, to: base + "/groß.tar.gz", overwrite: false) { sent.add($0) }
        try await files.download(base + "/groß.tar.gz", to: back) { received.add($0) }
        XCTAssertEqual(WebDAVFiles.hash(try Data(contentsOf: back)), WebDAVFiles.hash(big))
        XCTAssertEqual(sent.values.last, 5_000_003)
        XCTAssertEqual(received.values.last, 5_000_003)
        XCTAssertGreaterThan(received.values.count, 2)

        await assertWebDAVError(.exists) { try await files.upload(small, to: base + "/leer", overwrite: false) { _ in } }
        try await files.upload(small, to: base + "/leer", overwrite: true) { _ in }
        try await files.download(base + "/leer", to: back) { _ in }
        XCTAssertEqual(try Data(contentsOf: back), Data("Hallo".utf8))
        await assertWebDAVError(.notFound) { try await files.download(base + "/nichts", to: back) { _ in } }
        await assertWebDAVError(.notFound) { try await files.upload(small, to: base + "/fehlt/x", overwrite: false) { _ in } }

        try await files.createFolder(base + "/Ordner +1")
        try await files.move(base + "/leer", to: base + "/Ordner +1/nicht leer #.txt")
        try await files.move(base + "/Ordner +1", to: base + "/Örtchen %")
        list = try await files.list(base + "/Örtchen %")
        XCTAssertEqual(list.map(\.path), [base + "/Örtchen %/nicht leer #.txt"])
        await assertWebDAVError(.exists) { try await files.move(base + "/" + Self.names[0], to: base + "/" + Self.names[1]) }
        await assertWebDAVError(.exists) { try await files.move(base + "/" + Self.names[0], to: base + "/Örtchen %") }

        try await cancelled(files, base)
        try await files.delete(RemoteFile(name: "Örtchen %", path: base + "/Örtchen %", isFolder: true))
        try await files.delete(RemoteFile(name: Self.names[2], path: base + "/" + Self.names[2], isFolder: false))
        list = try await files.list(base)
        XCTAssertEqual(Set(list.map(\.name)), Set(Self.names).subtracting([Self.names[2]]).union(["groß.tar.gz"]))

        // the server ends an idle connection (Apache after 5 s, nginx after 75)
        try await Task.sleep(for: .seconds(7))
        _ = try await files.list(base)
    }

    /// An upload and a download stopped half-way; then the connection works on, and nothing half is left.
    private func cancelled(_ files: WebDAVFileSystem, _ base: String) async throws {
        let source = try WebDAVFiles.make(WebDAVFiles.random(25_000_000))
        let back = WebDAVFiles.missing()
        defer { [source, back].forEach { try? FileManager.default.removeItem(at: $0) } }
        for isUpload in [true, false] {
            let path = isUpload ? base + "/abgebrochen" : base + "/groß.tar.gz"
            let (begun, signal) = AsyncStream<Void>.makeStream()
            let task = Task {
                if isUpload { try await files.upload(source, to: path, overwrite: false) { if $0 > 0 { signal.yield() } } }
                else { try await files.download(path, to: back) { if $0 > 0 { signal.yield() } } }
            }
            for await _ in begun { break }
            task.cancel()
            let start = ContinuousClock.now
            do { try await task.value; print("not cancelled in time (upload: \(isUpload))") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
            XCTAssertLessThan(ContinuousClock.now - start, .seconds(6))
            let list = try await files.list(base)
            if isUpload { XCTAssertFalse(list.contains { $0.name == "abgebrochen" }) }
        }
    }

    func testTheCertificateRefusedOrIgnored() async throws {
        let (address, password) = try server("https://HOST:14866")
        let refusing = WebDAVTestHost(trust: .reject)
        let target = FileTarget(kind: .webdav, host: address, userName: Self.user, password: password)
        await assertWebDAVError(.certificate) { try await WebDAVFileSystem(target: target).connect(host: refusing) }
        XCTAssertEqual(refusing.certificates.count, 1)
        XCTAssertTrue(refusing.requests.isEmpty, "no password before the certificate")
        var ignoring = target
        ignoring.ignoreCertificate = true
        let files = WebDAVFileSystem(target: ignoring)
        try await files.connect(host: refusing)
        files.close()
        XCTAssertEqual(refusing.certificates.count, 1)
    }

    func testARootBelowAndThreeWrongPasswords() async throws {
        let (address, password) = try server("http://HOST:14867")
        let missing = FileTarget(kind: .webdav, host: address, userName: Self.user, password: password, rootPath: "/gibt es nicht")
        await assertWebDAVError(.notFound) { try await WebDAVFileSystem(target: missing).connect(host: WebDAVTestHost()) }
        let host = WebDAVTestHost(Array(repeating: Credentials(userName: Self.user, password: "wrong"), count: 5))
        await assertWebDAVError(.signIn) {
            try await WebDAVFileSystem(target: FileTarget(kind: .webdav, host: address, userName: Self.user)).connect(host: host)
        }
        XCTAssertEqual(host.requests.count, 3)
    }
}
