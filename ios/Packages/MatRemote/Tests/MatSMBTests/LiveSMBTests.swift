import CryptoKit
import Foundation
import MatFiles
import MatRemoteCore
import XCTest
@testable import MatSMB

/// Against a real Samba (docs/MATGATE.md › 19: the shares "Data" and "Zweite Freigabe", signing mandatory): `MATGATE_LIVE_FILES` = its host,
/// `MATGATE_LIVE_FILES_PASSWORD`; `MATGATE_LIVE_SMB_PORT` = another of the servers of `scripts/test-samba.sh`. Everything happens in the folder "mat-smb" and is gone afterwards.
final class LiveSMBTests: XCTestCase {
    private static let port = Int(ProcessInfo.processInfo.environment["MATGATE_LIVE_SMB_PORT"] ?? "") ?? 14864
    private var host = ""
    private var password = ""
    private var local: URL!
    private var files: SMBFileSystem!
    private let base = "/Data/mat-smb"

    override func setUp() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let host = environment["MATGATE_LIVE_FILES"], !host.isEmpty, let password = environment["MATGATE_LIVE_FILES_PASSWORD"], !password.isEmpty else {
            throw XCTSkip("MATGATE_LIVE_FILES or MATGATE_LIVE_FILES_PASSWORD not set")
        }
        self.host = host
        self.password = password
        local = FileManager.default.temporaryDirectory.appendingPathComponent("smb-live-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        files = make()
        try await files.connect(host: FakePerson())
        try await clear()
        try await files.createFolder(base)
    }

    override func tearDown() async throws {
        guard files != nil else { return }
        try await clear()
        files.close()
        try? FileManager.default.removeItem(at: local)
    }

    private func clear() async throws {
        for share in ["/Data", "/Zweite Freigabe"] {
            for entry in try await files.list(share) where entry.name == "mat-smb" { try await files.delete(entry) }
        }
    }

    private func make(_ root: String = "", user: String = "demo", password: String? = nil, domain: String = "",
                      _ limits: SMBServer.Limits = SMBServer.Limits()) -> SMBFileSystem {
        SMBFileSystem(target: FileTarget(kind: .smb, host: host, port: Self.port, userName: user, password: password ?? self.password, domain: domain,
                                         rootPath: root), limits: limits)
    }

    private func source(_ data: Data) throws -> URL {
        let url = local.appendingPathComponent("source")
        try data.write(to: url)
        return url
    }

    private func names(_ path: String) async throws -> [String] { try await files.list(path).map(\.name).sorted() }

    func testTheShares() async throws {
        let shares = try await files.list("/")
        XCTAssertEqual(Set(shares.map(\.name)), ["Data", "Zweite Freigabe"])
        XCTAssertTrue(files.capabilities.rootIsFixed)
        // two shares in turn, each over its own connection
        try await files.createFolder("/Zweite Freigabe/mat-smb")
        _ = try await files.list(base)
        await assertFails(.unsupported) { try await self.files.move(self.base, to: "/Zweite Freigabe/mat-smb/x") }
        await assertFails(.notFound) { _ = try await self.files.list("/Keine Freigabe") }
        await assertFails(.readOnly) { try await self.files.createFolder("/Neu") }
    }

    func testFilesThereAndBack() async throws {
        let folder = base + "/Büro & Größen"
        try await files.createFolder(folder)
        await assertFails(.exists) { try await self.files.createFolder(folder) }
        let cases = [("Grüße #1 100 % + 'neu'.txt", Data("hallo".utf8)), ("leer.txt", Data()), ("groß.bin", bytes(12_345_678))]
        for (name, data) in cases {
            let sent = Numbers(), received = Numbers()
            try await files.upload(try source(data), to: folder + "/" + name, overwrite: false) { sent.add($0) }
            let url = local.appendingPathComponent("back")
            try await files.download(folder + "/" + name, to: url) { received.add($0) }
            XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: url)), SHA256.hash(data: data), name)
            XCTAssertEqual(sent.all.last, Int64(data.count))
            XCTAssertEqual(received.all.last, Int64(data.count))
        }
        let entries = try await files.list(folder)
        XCTAssertEqual(entries.map(\.name).sorted(), cases.map(\.0).sorted())
        for entry in entries {
            XCTAssertEqual(entry.size, cases.first { $0.0 == entry.name }.map { Int64($0.1.count) })
            XCTAssertLessThan(abs(try XCTUnwrap(entry.modified).timeIntervalSinceNow), 600)
            XCTAssertFalse(entry.isHidden)
        }
        await assertFails(.notFound) { try await self.files.download(folder + "/fehlt", to: self.local.appendingPathComponent("x")) { _ in } }
        // with everything in it
        try await files.createFolder(folder + "/Unter")
        try await files.upload(try source(Data("x".utf8)), to: folder + "/Unter/x", overwrite: false) { _ in }
        try await files.delete(RemoteFile(name: "Büro & Größen", path: folder, isFolder: true))
        let left = try await names(base)
        XCTAssertEqual(left, [])
    }

    func testReplacingRenamingMoving() async throws {
        let path = base + "/a.txt"
        try await files.upload(try source(Data("alt".utf8)), to: path, overwrite: false) { _ in }
        await assertFails(.exists) { try await self.files.upload(try self.source(Data("neu".utf8)), to: path, overwrite: false) { _ in } }
        try await files.upload(try source(Data("neu".utf8)), to: path, overwrite: true) { _ in }
        let url = local.appendingPathComponent("back")
        try await files.download(path, to: url) { _ in }
        XCTAssertEqual(try Data(contentsOf: url), Data("neu".utf8))
        try await files.createFolder(base + "/Ordner")
        try await files.move(path, to: base + "/Ordner/ä 'b' + 50 %.txt")
        try await files.move(base + "/Ordner", to: base + "/ORDNER")
        let inside = try await names(base + "/ORDNER"), all = try await names(base)
        XCTAssertEqual(inside, ["ä 'b' + 50 %.txt"])
        XCTAssertEqual(all, ["ORDNER"])
        try await files.upload(try source(Data()), to: base + "/b", overwrite: false) { _ in }
        await assertFails(.exists) { try await self.files.move(self.base + "/b", to: self.base + "/ORDNER") }
        await assertFails(.notFound) { try await self.files.move(self.base + "/c", to: self.base + "/d") }
        await assertFails(.notFound) { try await self.files.move(self.base + "/b", to: self.base + "/fehlt/b") }
        await assertFails(.invalidName) { try await self.files.createFolder(self.base + "/a:b") }
    }

    func testARootInAShareAndDomains() async throws {
        try await files.upload(try source(Data("x".utf8)), to: base + "/x", overwrite: false) { _ in }
        for (root, user, domain) in [("Data/mat-smb", "demo", ""), ("\\Data\\mat-smb\\", "WORKGROUP\\demo", ""), ("data/MAT-SMB", "demo", "WORKGROUP"),
                                     ("Data/mat-smb", "demo@WORKGROUP", "")] {
            let other = make(root, user: user, domain: domain)
            defer { other.close() }
            try await other.connect(host: FakePerson())
            let entries = try await other.list("/")
            XCTAssertEqual(entries.map(\.path), ["/x"], "\(root) \(user)")
            XCTAssertFalse(other.capabilities.rootIsFixed)
        }
        await assertFails(.notFound) { try await self.make("Data/fehlt-ganz").connect(host: FakePerson()) }
        await assertFails(.notFound) { try await self.make("Fehlt").connect(host: FakePerson()) }
    }

    func testAWrongPassword() async throws {
        let person = FakePerson([Credentials(userName: "demo", password: "wieder falsch"), Credentials(userName: "demo", password: password)])
        let other = make(password: "falsch")
        defer { other.close() }
        try await other.connect(host: person)
        XCTAssertEqual(person.requests.map(\.failed), [true, true])
        let wrong = Credentials(userName: "demo", password: "falsch")
        await assertFails(.signIn) { try await self.make(password: "falsch").connect(host: FakePerson([wrong, wrong, wrong])) }
        await assertFails(.cancelled) { try await self.make(password: "").connect(host: FakePerson()) }
    }

    func testCancellingInTheMiddle() async throws {
        let data = bytes(25_000_000)
        let path = base + "/groß.bin"
        let source = try source(data)
        try await files.upload(source, to: path, overwrite: false) { _ in }
        for download in [true, false] {
            let begun = expectation(description: "begun")
            begun.assertForOverFulfill = false
            let files = files!, target = local.appendingPathComponent("halb"), second = base + "/halb.bin"
            let transfer = Task {
                if download { try await files.download(path, to: target) { _ in begun.fulfill() } } else {
                    try await files.upload(source, to: second, overwrite: false) { _ in begun.fulfill() }
                }
            }
            await fulfillment(of: [begun], timeout: 10)
            let start = ContinuousClock.now
            transfer.cancel()
            do { try await transfer.value; XCTFail("cancelled") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
            print("cancelled after", start.duration(to: .now))
            let left = try await names(base)
            XCTAssertEqual(left, ["groß.bin"])
            XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        }
    }

    /// The pieces of a transfer leave room for a folder in between, on the same connection.
    func testAFolderDuringATransferAndSpeed() async throws {
        let data = bytes(25_000_000), path = base + "/groß.bin", files = files!
        var start = ContinuousClock.now
        try await files.upload(try source(data), to: path, overwrite: false) { _ in }
        print("25 MB up:", start.duration(to: .now))
        start = .now
        let url = local.appendingPathComponent("back"), base = base
        async let transfer: Void = files.download(path, to: url) { _ in }
        for _ in 0..<5 { _ = try await files.list(base) }
        try await transfer
        print("25 MB down:", start.duration(to: .now))
        XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: url)), SHA256.hash(data: data))
    }
}
