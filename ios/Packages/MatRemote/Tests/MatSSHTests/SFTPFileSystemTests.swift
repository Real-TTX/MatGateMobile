import CryptoKit
import Foundation
import MatFiles
import MatRemoteCore
import NIOCore
import XCTest
@testable import MatSSH

/// `SFTPFileSystem` against `FakeSSHServer`: the whole way over a real SSH connection on the loopback.
final class SFTPFileSystemTests: XCTestCase {
    private var server: FakeSSHServer!
    private var tree: FakeTree { server.tree }
    private var local: URL!
    private var open: [SFTPFileSystem] = []

    override func setUp() async throws {
        server = FakeSSHServer()
        try await server.start()
        local = FileManager.default.temporaryDirectory.appendingPathComponent("sftp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        open.forEach { $0.close() }
        await server.stop()
        try? FileManager.default.removeItem(at: local)
    }

    private func files(root: String = "", password: String = "right", silence: TimeAmount = .seconds(30), grace: TimeAmount = .seconds(4)) -> SFTPFileSystem {
        let files = SFTPFileSystem(target: FileTarget(kind: .sftp, host: "127.0.0.1", port: server.port, userName: "demo", password: password, rootPath: root),
                                   connectTimeout: .seconds(5), silence: silence, grace: grace)
        open.append(files)
        return files
    }

    private func connected(root: String = "", silence: TimeAmount = .seconds(30), grace: TimeAmount = .seconds(4)) async throws -> SFTPFileSystem {
        let files = files(root: root, silence: silence, grace: grace)
        try await files.connect(host: FakeFileHost())
        return files
    }

    private func fails(_ kind: FileError.Kind, _ body: () async throws -> Void, line: UInt = #line) async {
        do {
            try await body()
            XCTFail("no error", line: line)
        } catch let error as FileError {
            XCTAssertEqual(error.kind, kind, error.message, line: line)
        } catch {
            XCTFail("\(error)", line: line)
        }
    }

    private func write(_ data: Data, _ name: String = "local") throws -> URL {
        let url = local.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private static func noise(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        var data = Data(capacity: count + 8)
        while data.count < count { withUnsafeBytes(of: generator.next()) { data.append(contentsOf: $0) } }
        return data.prefix(count)
    }

    private func until(_ what: String, line: UInt = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), what, line: line)
    }

    // MARK: - connecting

    func testTheHomeFolderAndTheSignIn() async throws {
        tree.file("/home/demo/a.txt", Data("abc".utf8))
        let host = FakeFileHost(["wrong", "right"])
        let files = files(password: "stored")
        try await files.connect(host: host)
        XCTAssertEqual(server.passwordsSeen, ["stored", "wrong", "right"])
        XCTAssertEqual(host.requests.map(\.failed), [true, true])
        XCTAssertEqual(host.keys.count, 1)
        XCTAssertEqual(host.keys.first?.algorithm, "ssh-ed25519")
        XCTAssertEqual(host.keys.first?.port, server.port)
        XCTAssertEqual(host.keys.first?.sha256.count, 64)
        XCTAssertEqual(files.capabilities, FileCapabilities())
        let list = try await files.list("/")
        XCTAssertEqual(list, [RemoteFile(name: "a.txt", path: "/a.txt", isFolder: false, size: 3, modified: Date(timeIntervalSince1970: 1_700_000_000))])
    }

    func testTheRoot() async throws {
        tree.folder("/home/demo/Büro"); tree.folder("/home/demo/Büro/2026"); tree.file("/home/demo/Büro/2026/x"); tree.folder("/srv"); tree.file("/srv/y")
        for (root, name) in [("Büro/2026", "x"), ("Büro\\2026/", "x"), ("/srv", "y"), ("/srv/", "y"), ("/", "home")] {
            let files = try await connected(root: root)
            let names = try await files.list("/").map(\.name)
            XCTAssertTrue(names.contains(name), "\(root): \(names)")
        }
        let missing = files(root: "/nirgends")
        await fails(.notFound) { try await missing.connect(host: FakeFileHost()) }
    }

    func testHowConnectingFails() async throws {
        await fails(.signIn) { try await self.files(password: "x").connect(host: FakeFileHost(["1", "2", "3"])) }
        await fails(.cancelled) { try await self.files(password: "").connect(host: FakeFileHost([])) }
        await fails(.certificate) { try await self.files().connect(host: FakeFileHost(trust: .reject)) }
        server.noSFTP = true
        await fails(.unsupported) { try await self.files().connect(host: FakeFileHost()) }
        server.noSFTP = false
        server.greeting = Array("Welcome to this server!\n".utf8)
        await fails(.other) { try await self.files().connect(host: FakeFileHost()) }
        server.greeting = nil
        tree.version = 2
        await fails(.unsupported) { try await self.files().connect(host: FakeFileHost()) }
        await fails(.network) { _ = try await self.files().list("/") }
        await server.stop()
        await fails(.network) { try await self.files().connect(host: FakeFileHost()) }
    }

    func testAServerThatNeverSaysHello() async throws {
        // takes the connection and stays silent
        let listener = try Socket()
        defer { listener.close() }
        let files = SFTPFileSystem(target: FileTarget(kind: .sftp, host: "127.0.0.1", port: listener.port, userName: "demo"),
                                   connectTimeout: .milliseconds(500), silence: .milliseconds(500), grace: .seconds(1))
        await fails(.network) { try await files.connect(host: FakeFileHost()) }

        // cancelled while it waits
        let patient = SFTPFileSystem(target: FileTarget(kind: .sftp, host: "127.0.0.1", port: listener.port, userName: "demo"))
        let task = Task { try await patient.connect(host: FakeFileHost()) }
        try await Task.sleep(nanoseconds: 300_000_000)
        let start = Date()
        task.cancel()
        let result = await task.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    // MARK: - listing

    func testNamesLinksAndWhatIsNoName() async throws {
        let names = ["Ärger mit Umlauten.txt", "a b  c", "50% #1 + 'x'", ".profile", "日本", "e\u{301}"]
        for name in names { tree.file("/home/demo/" + name, Data(count: 7)) }
        tree.folder("/home/demo/Ordner")
        tree.link("/home/demo/zum Ordner", to: "Ordner")
        tree.link("/home/demo/zur Datei", to: "/home/demo/a b  c")
        tree.link("/home/demo/ins Leere", to: "nichts")
        tree.put(Array("/home/demo/".utf8) + [0x66, 0xFC, 0x72], .init(node: .file(Data()), mode: 0o644))
        tree.extraNames = [Array("../../etc".utf8), Array("a/b".utf8), []]
        let files = try await connected()
        let list = try await files.list("/")
        let byName = Dictionary(uniqueKeysWithValues: list.map { ($0.name, $0) })
        XCTAssertEqual(list.count, names.count + 5)
        for name in names {
            XCTAssertEqual(byName[name]?.path, "/" + name)
            XCTAssertEqual(byName[name]?.size, 7)
        }
        XCTAssertEqual(byName[".profile"]?.isHidden, true)
        XCTAssertEqual(byName["Ordner"]?.isFolder, true)
        XCTAssertNil(byName["Ordner"]?.size)
        XCTAssertEqual(byName["zum Ordner"]?.isFolder, true)
        XCTAssertEqual(byName["zum Ordner"]?.isLink, true)
        XCTAssertEqual(byName["zur Datei"]?.isFolder, false)
        XCTAssertEqual(byName["zur Datei"]?.size, 7)
        XCTAssertEqual(byName["ins Leere"]?.isFolder, false)
        XCTAssertNil(byName["ins Leere"]?.size)
        XCTAssertNotNil(byName["f\u{FFFD}r"])
        await fails(.notFound) { _ = try await files.list("/fehlt") }
        await fails(.invalidName) { _ = try await files.list("/../etc") }
    }

    // MARK: - download

    func testDownloadsAreExactWhateverTheServerSends() async throws {
        let big = Self.noise(3_000_001)
        tree.file("/home/demo/groß", big)
        tree.file("/home/demo/leer")
        tree.file("/home/demo/genau", big.prefix(SFTPFileSystem.blockSize * 2))
        let files = try await connected()
        for (limit, reversed) in [(Int.max, false), (Int.max, true), (10_000, false), (10_000, true)] {
            tree.readLimit = limit
            tree.reversed = reversed
            let url = local.appendingPathComponent("groß")
            let progress = Progress()
            try await files.download("/groß", to: url) { progress.add($0) }
            XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: url)), SHA256.hash(data: big), "limit \(limit), reversed \(reversed)")
            XCTAssertEqual(progress.values.last, 3_000_001)
            XCTAssertEqual(progress.values, progress.values.sorted())
        }
        let url = local.appendingPathComponent("leer")
        try await files.download("/leer", to: url) { _ in }
        XCTAssertEqual(try Data(contentsOf: url), Data())
        try await files.download("/genau", to: url) { _ in }
        XCTAssertEqual(try Data(contentsOf: url).count, SFTPFileSystem.blockSize * 2)
    }

    func testAFailedDownloadLeavesWhatWasThere() async throws {
        tree.folder("/home/demo/Ordner")
        tree.put(Array("/home/demo/rohr".utf8), .init(node: .pipe, mode: 0o644))
        tree.file("/home/demo/a", Self.noise(500_000))
        let files = try await connected()
        let url = try write(Data("alt".utf8))
        await fails(.notFound) { try await files.download("/fehlt", to: url) { _ in } }
        await fails(.other) { try await files.download("/Ordner", to: url) { _ in } }
        await fails(.unsupported) { try await files.download("/rohr", to: url) { _ in } }
        tree.before = { $0.type == .read && $0.offset > 200_000 ? .status(4) : nil }
        await fails(.other) { try await files.download("/a", to: url) { _ in } }
        XCTAssertEqual(try Data(contentsOf: url), Data("alt".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: local.path), ["local"])
    }

    func testADownloadGoesOnWhereTheConnectionBroke() async throws {
        let data = Self.noise(2_000_000)
        tree.file("/home/demo/a", data)
        let files = try await connected()
        let broken = Switch()
        tree.before = { $0.type == .read && $0.offset > 1_000_000 && broken.flip() ? .hangUp : nil }
        let url = local.appendingPathComponent("a")
        try await files.download("/a", to: url) { _ in }
        XCTAssertEqual(try Data(contentsOf: url), data)
        XCTAssertEqual(server.connections, 2)
        XCTAssertEqual(tree.calls.filter { $0.type == .read && $0.offset == 0 }.count, 1, "begun again")
    }

    func testCancellingADownload() async throws {
        tree.file("/home/demo/a", Self.noise(4_000_000))
        let files = try await connected()
        let url = local.appendingPathComponent("a")
        let progress = Progress()
        let task = Task { try await files.download("/a", to: url) { progress.add($0); usleep(5000) } }
        try await until("bytes came") { !progress.values.isEmpty }
        task.cancel()
        let result = await task.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: local.path), [])
        let list = try await files.list("/")
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(server.connections, 1, "the connection was not kept")
    }

    // MARK: - upload

    func testUploadsAreExact() async throws {
        let files = try await connected()
        for count in [0, 1, SFTPFileSystem.blockSize, 3_000_001] {
            let data = Self.noise(count)
            let progress = Progress()
            try await files.upload(try write(data), to: "/Süß & 50% #\(count)", overwrite: false) { progress.add($0) }
            XCTAssertEqual(tree.data("/home/demo/Süß & 50% #\(count)"), data)
            XCTAssertEqual(progress.values.last, Int64(count))
        }
        await fails(.notFound) { try await files.upload(try self.write(Data()), to: "/fehlt/a", overwrite: false) { _ in } }
        await fails(.denied) { try await files.upload(try self.write(Data()), to: "/", overwrite: true) { _ in } }
        await fails(.other) { try await files.upload(self.local, to: "/a", overwrite: true) { _ in } }
    }

    func testAnUploadOverAFile() async throws {
        let (old, new) = (Data("alt".utf8), Self.noise(100_000))
        for extensions in [tree.extensions, [:]] {
            tree.extensions = extensions
            tree.file("/home/demo/a", old, mode: 0o4640)
            tree.file("/home/demo/ziel", old)
            tree.link("/home/demo/link", to: "ziel")
            tree.folder("/home/demo/Ordner")
            let files = try await connected()
            let url = try write(new)
            await fails(.exists) { try await files.upload(url, to: "/a", overwrite: false) { _ in } }
            XCTAssertEqual(tree.data("/home/demo/a"), old)
            await fails(.exists) { try await files.upload(url, to: "/Ordner", overwrite: true) { _ in } }
            try await files.upload(url, to: "/a", overwrite: true) { _ in }
            XCTAssertEqual(tree.data("/home/demo/a"), new)
            XCTAssertEqual(tree.mode("/home/demo/a"), 0o4640)
            // through the link, which stays
            try await files.upload(url, to: "/link", overwrite: true) { _ in }
            XCTAssertEqual(tree.data("/home/demo/ziel"), new)
            XCTAssertEqual(tree.below, ["Ordner", "a", "link", "ziel"])
        }
    }

    func testABrokenUploadKeepsTheOldFile() async throws {
        tree.file("/home/demo/a", Data("alt".utf8))
        let files = try await connected()
        let url = try write(Self.noise(500_000))
        tree.before = { $0.type == .write && $0.offset > 200_000 ? .status(4) : nil }
        await fails(.other) { try await files.upload(url, to: "/a", overwrite: true) { _ in } }
        await fails(.other) { try await files.upload(url, to: "/neu", overwrite: false) { _ in } }
        tree.available = 0
        await fails(.full) { try await files.upload(url, to: "/a", overwrite: true) { _ in } }
        await fails(.full) { try await files.upload(url, to: "/neu", overwrite: false) { _ in } }
        XCTAssertEqual(tree.data("/home/demo/a"), Data("alt".utf8))
        XCTAssertEqual(tree.below, ["a"])
    }

    func testAFolderThatTakesNoNewNamesIsWrittenInPlace() async throws {
        let files = try await connected()
        let new = Self.noise(100_000)
        let url = try write(new)
        // no new names at all; then a sticky folder that takes them but lets nobody replace the file
        for refused in [SFTP.Request.open, .extended] {
            tree.file("/home/demo/a", Data("alt".utf8))
            tree.before = { call in
                let isNew = String(decoding: call.path, as: UTF8.self).contains(".matgate-")
                return call.type == refused && isNew ? .status(3) : nil
            }
            try await files.upload(url, to: "/a", overwrite: true) { _ in }
            XCTAssertEqual(tree.data("/home/demo/a"), new)
            XCTAssertEqual(tree.below, ["a"], "\(refused)")
        }
        tree.before = { $0.type == .open ? .status(3) : nil }
        await fails(.denied) { try await files.upload(url, to: "/neu", overwrite: false) { _ in } }
        await fails(.denied) { try await files.upload(url, to: "/a", overwrite: true) { _ in } }
    }

    func testCancellingAnUploadLeavesNothing() async throws {
        let files = try await connected()
        let url = try write(Self.noise(8_000_000))
        let progress = Progress()
        let task = Task { try await files.upload(url, to: "/neu", overwrite: false) { progress.add($0); usleep(5000) } }
        try await until("bytes went") { !progress.values.isEmpty }
        task.cancel()
        let result = await task.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        XCTAssertEqual(tree.below, [])
        try await files.upload(url, to: "/neu", overwrite: false) { _ in }
        XCTAssertEqual(tree.data("/home/demo/neu")?.count, 8_000_000)
        XCTAssertEqual(server.connections, 1, "the connection was not kept")
    }

    func testAnUploadWhoseConnectionBreaksIsNotRepeatedButRemoved() async throws {
        let files = try await connected()
        let broken = Switch()
        tree.before = { $0.type == .write && $0.offset > 200_000 && broken.flip() ? .hangUp : nil }
        let url = try write(Self.noise(1_000_000))
        await fails(.network) { try await files.upload(url, to: "/neu", overwrite: false) { _ in } }
        XCTAssertEqual(tree.below, [])
        XCTAssertEqual(tree.calls.filter { $0.type == .write && $0.offset == 0 }.count, 1)
    }

    // MARK: - folders, delete, move

    func testAFolderIsMadeOnce() async throws {
        let files = try await connected()
        try await files.createFolder("/Neuer Ordner Ü")
        XCTAssertEqual(tree.below, ["Neuer Ordner Ü"])
        await fails(.exists) { try await files.createFolder("/Neuer Ordner Ü") }
        await fails(.notFound) { try await files.createFolder("/fehlt/a") }
        await fails(.invalidName) { try await files.createFolder("/a\nb") }
    }

    func testDeletingAFolderNeverFollowsALink() async throws {
        tree.folder("/srv"); tree.file("/srv/wichtig")
        tree.folder("/home/demo/weg"); tree.folder("/home/demo/weg/tief"); tree.folder("/home/demo/weg/tief/er")
        for index in 0..<150 { tree.file("/home/demo/weg/tief/Datei \(index)") }
        tree.put(Array("/home/demo/weg/".utf8) + [0xFF], .init(node: .file(Data()), mode: 0o644))
        tree.link("/home/demo/weg/tief/link", to: "/srv")
        tree.link("/home/demo/link", to: "/srv")
        tree.extraNames = [Array("../../../srv".utf8), Array("/srv".utf8)]
        let files = try await connected()
        let list = try await files.list("/")
        try await files.delete(try XCTUnwrap(list.first { $0.name == "weg" }))
        // the listing says "a folder" for a link to one: only the link goes
        let link = try XCTUnwrap(list.first { $0.name == "link" })
        XCTAssertTrue(link.isFolder)
        try await files.delete(link)
        XCTAssertEqual(tree.paths, ["/", "/home", "/home/demo", "/srv", "/srv/wichtig"])
        await fails(.notFound) { try await files.delete(link) }
        await fails(.denied) { try await files.delete(RemoteFile(name: "", path: "/", isFolder: true)) }
    }

    func testADeleteThatIsRefusedSaysSo() async throws {
        tree.folder("/home/demo/weg"); tree.file("/home/demo/weg/a"); tree.file("/home/demo/weg/b")
        tree.before = { $0.type == .remove && $0.path.last == UInt8(ascii: "a") ? .status(3) : nil }
        let files = try await connected()
        await fails(.denied) { try await files.delete(RemoteFile(name: "weg", path: "/weg", isFolder: true)) }
        XCTAssertEqual(tree.below, ["weg", "weg/a"])
    }

    func testMovingNeverReplaces() async throws {
        tree.file("/home/demo/a", Data("a".utf8)); tree.file("/home/demo/b", Data("b".utf8)); tree.folder("/home/demo/Ordner")
        let files = try await connected()
        await fails(.exists) { try await files.move("/a", to: "/b") }
        await fails(.exists) { try await files.move("/a", to: "/Ordner") }
        await fails(.notFound) { try await files.move("/fehlt", to: "/c") }
        await fails(.other) { try await files.move("/Ordner", to: "/Ordner/tiefer") }
        await fails(.denied) { try await files.move("/", to: "/c") }
        try await files.move("/a", to: "/Ordner/ä")
        try await files.move("/Ordner", to: "/Ordner 2")
        XCTAssertEqual(tree.below, ["Ordner 2", "Ordner 2/ä", "b"])
        XCTAssertFalse(tree.calls.contains { $0.type == .extended }, "a rename that replaces was used")
    }

    func testAnotherCaseOfTheSameName() async throws {
        tree.foldsCase = true
        tree.file("/home/demo/Bericht", Data("a".utf8))
        let files = try await connected()
        try await files.move("/Bericht", to: "/bericht")
        XCTAssertEqual(tree.below, ["bericht"])
        tree.foldsCase = false
        tree.file("/home/demo/Bericht", Data("b".utf8))
        await fails(.exists) { try await files.move("/Bericht", to: "/bericht") }
        XCTAssertEqual(tree.data("/home/demo/bericht"), Data("a".utf8))
    }

    // MARK: - the connection

    func testADroppedConnectionComesBackWithoutQuestions() async throws {
        let files = files(password: "")
        let host = FakeFileHost(["right"])
        try await files.connect(host: host)
        tree.file("/home/demo/a", Data("x".utf8))
        for round in 2...3 {
            await server.drop()
            async let one = files.list("/")
            async let two = files.list("/")
            let (first, second) = try await (one, two)
            XCTAssertEqual(first.count, 1)
            XCTAssertEqual(second.count, 1)
            XCTAssertEqual(server.connections, round)
        }
        await server.drop()
        try await files.upload(try write(Data("neu".utf8)), to: "/neu", overwrite: false) { _ in }
        await server.drop()
        try await files.createFolder("/Ordner")
        XCTAssertEqual(tree.below, ["Ordner", "a", "neu"])
        XCTAssertEqual(host.requests.count, 1)
        XCTAssertEqual(host.keys.count, 1)
    }

    func testAChangedServerIsNotTrustedAgain() async throws {
        let files = files()
        let host = FakeFileHost()
        try await files.connect(host: host)
        server.newHostKey()
        host.decision = .reject
        await server.drop()
        await fails(.certificate) { _ = try await files.list("/") }
        XCTAssertEqual(host.keys.count, 2)
        host.decision = .trustOnce
        server.password = "changed"
        await fails(.signIn) { _ = try await files.list("/") }
        XCTAssertEqual(host.requests.count, 0)
    }

    func testAServerThatStopsAnswering() async throws {
        tree.file("/home/demo/a", Data("x".utf8))
        let files = try await connected(silence: .milliseconds(500), grace: .milliseconds(300))
        let silent = Switch()
        tree.before = { $0.type == .opendir && silent.flip() ? .silence : nil }
        // given up after a while, then a new connection answers
        let list = try await files.list("/")
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(server.connections, 2)

        // cancelled in the middle of the silence: ends at once, and the next call works
        let patient = try await connected(grace: .milliseconds(300))
        let again = Switch()
        tree.before = { $0.type == .opendir && again.flip() ? .silence : nil }
        let start = Date()
        let task = Task { try await patient.list("/") }
        try await until("asked") { again.isFlipped }
        task.cancel()
        let result = await task.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        let next = try await patient.list("/")
        XCTAssertEqual(next.count, 1)
    }

    func testClosingEndsWhatRunsAndRemovesAHalfFile() async throws {
        tree.before = { $0.type == .readdir ? .silence : nil }
        let files = try await connected()
        let listing = Task { try await files.list("/") }
        try await until("asked") { self.tree.calls.contains { $0.type == .readdir } }
        files.close()
        await fails(.cancelled) { _ = try await listing.value }
        await fails(.cancelled) { _ = try await files.list("/") }

        let second = try await connected()
        let progress = Progress()
        let url = try write(Self.noise(8_000_000))
        let upload = Task { try await second.upload(url, to: "/neu", overwrite: false) { progress.add($0); usleep(5000) } }
        try await until("bytes went") { !progress.values.isEmpty }
        second.close()
        await fails(.cancelled) { try await upload.value }
        XCTAssertEqual(tree.below, [])
    }

    func testManyAtOnce() async throws {
        let data = Self.noise(700_000)
        tree.file("/home/demo/a", data)
        let files = try await connected()
        let folder = local!
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<8 {
                group.addTask {
                    let url = folder.appendingPathComponent("a\(index)")
                    try await files.download("/a", to: url) { _ in }
                    try await files.upload(url, to: "/b\(index)", overwrite: false) { _ in }
                    _ = try await files.list("/")
                }
            }
            try await group.waitForAll()
        }
        for index in 0..<8 { XCTAssertEqual(tree.data("/home/demo/b\(index)"), data) }
        XCTAssertEqual(server.connections, 1)
    }
}

/// True once.
final class Switch: @unchecked Sendable {
    private let lock = NSLock()
    private var flipped = false
    var isFlipped: Bool { lock.withLock { flipped } }
    func flip() -> Bool { lock.withLock { defer { flipped = true }; return !flipped } }
}

final class Progress: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Int64] = []
    var values: [Int64] { lock.withLock { all } }
    func add(_ value: Int64) { lock.withLock { all.append(value) } }
}

/// A TCP port that takes connections and says nothing.
private final class Socket {
    private let descriptor: Int32
    private(set) var port = 0

    init() throws {
        descriptor = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, length) == 0 && listen(descriptor, 8) == 0 && getsockname(descriptor, $0, &length) == 0 }
        }
        guard result else { throw FileError(.other, "no socket") }
        port = Int(UInt16(bigEndian: address.sin_port))
    }

    func close() { Darwin.close(descriptor) }
}
