import CryptoKit
import Foundation
import MatFiles
import MatRemoteCore
import XCTest
@testable import MatSSH

/// Against a throwaway OpenSSH server (chrooted, only /data is writable): `MATGATE_LIVE_FILES` (its host), `MATGATE_LIVE_FILES_PASSWORD`, and for the
/// key `MATGATE_LIVE_FILES_KEY` (the path of a key file on this Mac). Works in a folder of its own and removes it.
final class LiveSFTPTests: XCTestCase {
    private static let port = 14861
    private var host = ""
    private var password = ""
    private var base = ""
    private var local: URL!
    private var files: SFTPFileSystem!

    override func setUp() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let host = environment["MATGATE_LIVE_FILES"], !host.isEmpty, let password = environment["MATGATE_LIVE_FILES_PASSWORD"] else {
            throw XCTSkip("MATGATE_LIVE_FILES or its password not set")
        }
        self.host = host
        self.password = password
        base = "/sftp-lane-\(UUID().uuidString.prefix(8))"
        local = FileManager.default.temporaryDirectory.appendingPathComponent("sftp-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        files = SFTPFileSystem(target: target())
        try await files.connect(host: FakeFileHost([]))
        try await files.createFolder(base)
    }

    override func tearDown() async throws {
        if let files {
            try? await files.delete(RemoteFile(name: "", path: base, isFolder: true))
            files.close()
        }
        if let local { try? FileManager.default.removeItem(at: local) }
    }

    private func target(password: String? = nil, root: String = "/data", key: String? = nil) -> FileTarget {
        FileTarget(kind: .sftp, host: host, port: Self.port, userName: "demo", password: password ?? self.password, rootPath: root, privateKey: key)
    }

    private func fails(_ kind: FileError.Kind, _ body: () async throws -> Void, line: UInt = #line) async {
        do {
            try await body()
            XCTFail("no error", line: line)
        } catch {
            XCTAssertEqual((error as? FileError)?.kind, kind, "\(error)", line: line)
        }
    }

    private func write(_ count: Int, _ name: String = "local") throws -> (URL, Data) {
        var data = Data(count: count)
        if count > 0 { data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, count) } }
        let url = local.appendingPathComponent(name)
        try data.write(to: url)
        return (url, data)
    }

    func testFilesBothWaysWithEveryName() async throws {
        let back = local.appendingPathComponent("back")
        for (name, count) in [("Übergröße & Maß.bin", 12_345_678), ("leer", 0), ("50% #1 + 'x' ä.txt", 1), ("  zwei  Leerzeichen ", 32768)] {
            let path = FilePath.join(base, name)
            let (url, data) = try write(count)
            let start = Date()
            try await files.upload(url, to: path, overwrite: false) { _ in }
            let middle = Date()
            try await files.download(path, to: back) { _ in }
            if count > 1_000_000 {
                print("up \(Int(Double(count) / middle.timeIntervalSince(start) / 1e6)) MB/s, down \(Int(Double(count) / Date().timeIntervalSince(middle) / 1e6)) MB/s")
            }
            XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: back)), SHA256.hash(data: data), name)
            let entry = try await files.list(base).first { $0.name == name }
            XCTAssertEqual(entry?.size, Int64(count), name)
            XCTAssertEqual(entry?.isFolder, false)
            XCTAssertLessThan(abs(entry?.modified?.timeIntervalSinceNow ?? .infinity), 600)
        }
    }

    func testOverwriting() async throws {
        let path = base + "/ä.bin"
        let (first, old) = try write(100_000, "old")
        let (second, new) = try write(3_000_000, "new")
        try await files.upload(first, to: path, overwrite: false) { _ in }
        await fails(.exists) { try await self.files.upload(second, to: path, overwrite: false) { _ in } }
        let back = local.appendingPathComponent("back")
        try await files.download(path, to: back) { _ in }
        XCTAssertEqual(try Data(contentsOf: back), old)
        try await files.upload(second, to: path, overwrite: true) { _ in }
        try await files.download(path, to: back) { _ in }
        XCTAssertEqual(try Data(contentsOf: back), new)
        let names = try await files.list(base).map(\.name)
        XCTAssertEqual(names, ["ä.bin"])
    }

    func testFoldersMovesAndDeletes() async throws {
        let (url, _) = try write(10)
        try await files.createFolder(base + "/Ordner ß")
        await fails(.exists) { try await self.files.createFolder(self.base + "/Ordner ß") }
        try await files.createFolder(base + "/Ordner ß/tief")
        for index in 0..<100 { try await files.upload(url, to: base + "/Ordner ß/tief/\(index)", overwrite: false) { _ in } }
        try await files.upload(url, to: base + "/a", overwrite: false) { _ in }
        try await files.upload(url, to: base + "/b", overwrite: false) { _ in }
        await fails(.exists) { try await self.files.move(self.base + "/a", to: self.base + "/b") }
        await fails(.exists) { try await self.files.move(self.base + "/a", to: self.base + "/Ordner ß") }
        try await files.move(base + "/a", to: base + "/Ordner ß/ä #")
        try await files.move(base + "/Ordner ß", to: base + "/Neu + alt")
        let entries = try await files.list(base)
        XCTAssertEqual(entries.map(\.name).sorted(), ["Neu + alt", "b"])
        let folder = try XCTUnwrap(entries.first { $0.isFolder })
        try await files.delete(folder)
        let rest = try await files.list(base).map(\.name)
        XCTAssertEqual(rest, ["b"])
        await fails(.notFound) { try await self.files.delete(folder) }
        await fails(.notFound) { try await self.files.download(self.base + "/fehlt", to: self.local.appendingPathComponent("x")) { _ in } }
        await fails(.notFound) { _ = try await self.files.list(self.base + "/fehlt") }
        await fails(.notFound) { try await self.files.upload(url, to: self.base + "/fehlt/x", overwrite: false) { _ in } }
    }

    func testALinkIsShownFollowedAndDeletedAlone() async throws {
        let (url, data) = try write(1000)
        try await files.createFolder(base + "/Ziel")
        try await files.upload(url, to: base + "/Ziel/a", overwrite: false) { _ in }
        try await files.createFolder(base + "/weg")
        // the file system makes no links; the session under it does (OpenSSH: target first, then the link)
        let connection = SSHConnection(login: SSHLogin(host: host, port: Self.port, userName: "demo", password: password))
        let host = HostBridge(FakeFileHost([]))
        let session = try await SFTPSession.open(connection, host: host, timeout: .seconds(10), silence: .seconds(10))
        defer { session.close() }
        for (target, link) in [("../Ziel", "/weg/zum Ordner"), ("Ziel/a", "/zur Datei"), ("nichts", "/ins Leere")] {
            let reply = try await session.send(.symlink) { $0.writeSFTPString(target); $0.writeSFTPString("/data" + self.base + link) }.get()
            guard case .status(let status) = reply else { return XCTFail("\(reply)") }
            XCTAssertEqual(status.code, 0)
        }
        let entries = try await files.list(base)
        let file = try XCTUnwrap(entries.first { $0.name == "zur Datei" })
        XCTAssertEqual(file, RemoteFile(name: "zur Datei", path: base + "/zur Datei", isFolder: false, isLink: true, size: 1000, modified: file.modified))
        XCTAssertEqual(entries.first { $0.name == "ins Leere" }?.isFolder, false)
        let folder = try await files.list(base + "/weg").first
        XCTAssertEqual(folder?.isFolder, true)
        XCTAssertEqual(folder?.isLink, true)
        let inside = try await files.list(base + "/weg/zum Ordner").map(\.name)
        XCTAssertEqual(inside, ["a"])
        // over the link: the file it leads to is replaced, the link stays
        let (other, new) = try write(2000, "other")
        try await files.upload(other, to: base + "/zur Datei", overwrite: true) { _ in }
        try await files.delete(RemoteFile(name: "weg", path: base + "/weg", isFolder: true))
        let back = local.appendingPathComponent("back")
        try await files.download(base + "/Ziel/a", to: back) { _ in }
        XCTAssertEqual(try Data(contentsOf: back), new)
        XCTAssertNotEqual(data, new)
        let still = try await files.list(base).first { $0.name == "zur Datei" }?.isLink
        XCTAssertEqual(still, true)
    }

    func testCancellingBothWaysKeepsTheConnection() async throws {
        let (url, _) = try write(25_000_000)
        let path = base + "/groß"
        let files = files!
        let up = Progress()
        let upload = Task { try await files.upload(url, to: path, overwrite: false) { up.add($0) } }
        while up.values.isEmpty { try await Task.sleep(nanoseconds: 1_000_000) }
        upload.cancel()
        let first = await upload.result
        XCTAssertThrowsError(try first.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        let names = try await files.list(base)
        XCTAssertEqual(names, [])

        try await files.upload(url, to: path, overwrite: false) { _ in }
        let down = Progress()
        let back = local.appendingPathComponent("back")
        let download = Task { try await files.download(path, to: back) { down.add($0) } }
        while down.values.isEmpty { try await Task.sleep(nanoseconds: 1_000_000) }
        download.cancel()
        let second = await download.result
        XCTAssertThrowsError(try second.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: back.path))
        let entry = try await files.list(base).first
        XCTAssertEqual(entry?.size, 25_000_000)
    }

    func testTheSignInAndTheRoot() async throws {
        let wrong = SFTPFileSystem(target: target(password: "wrong"))
        let host = FakeFileHost(["wrong too", password])
        try await wrong.connect(host: host)
        XCTAssertEqual(host.requests.map(\.failed), [true, true])
        XCTAssertEqual(host.keys.first?.algorithm, "ssh-ed25519")
        wrong.close()

        await fails(.signIn) { try await SFTPFileSystem(target: self.target(password: "wrong")).connect(host: FakeFileHost(["1", "2", "3"])) }
        await fails(.cancelled) { try await SFTPFileSystem(target: self.target(password: "")).connect(host: FakeFileHost([])) }
        await fails(.certificate) { try await SFTPFileSystem(target: self.target()).connect(host: FakeFileHost([], trust: .reject)) }
        await fails(.notFound) { try await SFTPFileSystem(target: self.target(root: "/fehlt")).connect(host: FakeFileHost([])) }

        let below = SFTPFileSystem(target: target(root: "/data" + base))
        try await below.connect(host: FakeFileHost([]))
        try await below.createFolder("/innen")
        let names = try await files.list(base).map(\.name)
        XCTAssertEqual(names, ["innen"])
        below.close()

        // the root of the chroot belongs to root: listed, not written
        let top = SFTPFileSystem(target: target(root: "/"))
        try await top.connect(host: FakeFileHost([]))
        let folders = try await top.list("/")
        XCTAssertEqual(folders.first { $0.name == "data" }?.isFolder, true)
        await fails(.denied) { try await top.createFolder("/verboten") }
        let (url, _) = try write(10)
        await fails(.denied) { try await top.upload(url, to: "/verboten", overwrite: false) { _ in } }
        top.close()

        // without a root: the home folder, wherever the server says it is
        let home = SFTPFileSystem(target: target(root: ""))
        try await home.connect(host: FakeFileHost([]))
        _ = try await home.list("/")
        home.close()
    }

    func testAKeySignsIn() async throws {
        guard let path = ProcessInfo.processInfo.environment["MATGATE_LIVE_FILES_KEY"] else { throw XCTSkip("MATGATE_LIVE_FILES_KEY not set") }
        let key = try String(contentsOfFile: (path as NSString).expandingTildeInPath, encoding: .utf8)
        let host = FakeFileHost([])
        let keyed = SFTPFileSystem(target: target(password: "", key: key))
        try await keyed.connect(host: host)
        _ = try await keyed.list("/")
        XCTAssertEqual(host.requests, [])
        keyed.close()
    }
}
