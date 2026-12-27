import CryptoKit
import MatRemoteCore
import XCTest
@testable import MatFiles

/// `FTPFileSystem` against the scripted server on the loopback.
final class FTPFileSystemTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ftp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func local(_ bytes: [UInt8]) throws -> URL {
        let url = folder.appendingPathComponent(UUID().uuidString)
        try Data(bytes).write(to: url)
        return url
    }

    private func make(_ server: FTPFakeServer, root: String = "", password: String = "geheim", plain: Bool = false) -> FTPFileSystem {
        FTPFileSystem(target: FileTarget(kind: .ftp, host: "127.0.0.1", port: server.port, userName: "demo", password: password, rootPath: root, ftpPlain: plain),
                      timing: .init(connect: 3, answer: 5, finish: 5))
    }

    private func fails(_ kind: FileError.Kind, _ reason: FileError.Reason? = nil, line: UInt = #line, _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("no error", line: line)
        } catch let error as FileError {
            XCTAssertEqual(error.kind, kind, error.message, line: line)
            if let reason { XCTAssertEqual(error.reason, reason, error.message, line: line) }
        } catch { XCTFail("\(error)", line: line) }
    }

    private static let odd = "Grüße #1 100% a+b 'x' [1]*"

    // MARK: every kind of listing

    func testEverythingWithEachListing() async throws {
        for style in [FTPFakeServer.Style.facts, .unix, .dos] {
            var options = FTPFakeServer.Options()
            options.style = style
            let server = try await FTPFakeServer(options)
            defer { server.stop() }
            let files = make(server)
            defer { files.close() }
            try await files.connect(host: FTPTestHost())
            XCTAssertTrue(files.capabilities.unencrypted)

            try await files.createFolder("/" + Self.odd)
            await fails(.exists) { try await files.createFolder("/" + Self.odd) }
            let path = "/\(Self.odd)/\(Self.odd).txt"
            let content = (0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) }
            let source = try local(content)
            let sent = Progress()
            try await files.upload(source, to: path, overwrite: false) { sent.add($0) }
            XCTAssertEqual(sent.last, 300_000)
            XCTAssertEqual(server.content(FTPFakeServer.key(path)), content)
            await fails(.exists) { try await files.upload(source, to: path, overwrite: false) { _ in } }
            let empty = try local([])
            try await files.upload(empty, to: "/\(Self.odd)/.leer", overwrite: false) { _ in }

            let entries = try await files.list("/" + Self.odd).sorted { $0.name < $1.name }
            XCTAssertEqual(entries.map(\.name), [".leer", Self.odd + ".txt"])
            XCTAssertEqual(entries.map(\.path), ["/\(Self.odd)/.leer", path])
            XCTAssertEqual(entries.map(\.size), [0, 300_000])
            XCTAssertEqual(entries.map(\.isHidden), [true, false])
            XCTAssertNotNil(entries[1].modified)

            let back = folder.appendingPathComponent("back")
            let got = Progress()
            try await files.download(path, to: back) { got.add($0) }
            XCTAssertEqual([UInt8](try Data(contentsOf: back)), content)
            XCTAssertEqual(got.last, 300_000)
            try await files.download("/\(Self.odd)/.leer", to: back) { _ in }
            XCTAssertEqual(try Data(contentsOf: back).count, 0)

            await fails(.notFound) { try await files.download("/nicht da", to: back) { _ in } }
            XCTAssertTrue(FileManager.default.fileExists(atPath: back.path), "a refused download leaves what is there")
            await fails(.notFound) { _ = try await files.list("/nicht da") }
            await fails(.notFound) { try await files.move("/nicht da", to: "/x") }
            await fails(.notFound) { try await files.delete(RemoteFile(name: "nicht da", path: "/nicht da", isFolder: false)) }
            await fails(.notFound) { try await files.upload(source, to: "/nicht da/x", overwrite: false) { _ in } }

            try await files.move(path, to: "/moved")
            await fails(.exists) { try await files.move("/moved", to: "/\(Self.odd)/.leer") }
            try await files.upload(empty, to: "/moved", overwrite: true) { _ in }
            XCTAssertEqual(server.content("/moved"), [])
            try await files.delete(RemoteFile(name: Self.odd, path: "/" + Self.odd, isFolder: true))
            XCTAssertEqual(server.paths, ["/", "/moved"])
            XCTAssertEqual(server.connected, 1, "all of it on one connection")
        }
    }

    // MARK: root, names, passive

    func testRoots() async throws {
        var options = FTPFakeServer.Options()
        options.home = "/home/demo"
        let server = try await FTPFakeServer(options)
        defer { server.stop() }
        for path in ["/home", "/home/demo", "/home/demo/sub", "/srv"] { server.put(path, .folder) }
        for (root, expected) in [("", "/home/demo/new"), ("sub", "/home/demo/sub/new"), ("sub/", "/home/demo/sub/new"), ("/srv", "/srv/new"), ("/", "/new"), ("\\srv", "/srv/new")] {
            let files = make(server, root: root)
            defer { files.close() }
            try await files.connect(host: FTPTestHost())
            try await files.createFolder("/new")
            XCTAssertNotNil(server[expected], root)
            try await files.delete(RemoteFile(name: "new", path: "/new", isFolder: true))
        }
        await fails(.notFound) { try await self.make(server, root: "/missing").connect(host: FTPTestHost()) }
        await fails(.invalidName) { try await self.make(server, root: "../x").connect(host: FTPTestHost()) }
    }

    func testNoWayOutAndNoSecondCommand() async throws {
        let server = try await FTPFakeServer()
        defer { server.stop() }
        let files = make(server)
        defer { files.close() }
        try await files.connect(host: FTPTestHost())
        for bad in ["/../x", "/a\r\nDELE x", "/a/./b"] {
            await fails(.invalidName) { _ = try await files.list(bad) }
            await fails(.invalidName) { try await files.createFolder(bad) }
            await fails(.invalidName) { try await files.move("/a", to: bad) }
        }
        await fails(.invalidName) { try await files.delete(RemoteFile(name: "", path: "/", isFolder: true)) }
        XCTAssertFalse(server.log.contains { $0.hasPrefix("DELE") })
    }

    func testANameInLatin1IsFoundAgain() async throws {
        let server = try await FTPFakeServer()
        defer { server.stop() }
        server.put("/Gr\u{FC}n", .folder)
        server.put("/Gr\u{FC}n/\u{E4}.txt", .file([1, 2, 3]))
        server.put(FTPFakeServer.key("/Blau ü"), .file([4]))
        let files = make(server)
        defer { files.close() }
        try await files.connect(host: FTPTestHost())
        let names = try await files.list("/").map(\.name).sorted()
        XCTAssertEqual(names, ["Blau ü", "Grün"])
        let inner = try await files.list("/Grün")
        XCTAssertEqual(inner.map(\.path), ["/Grün/ä.txt"])
        let back = folder.appendingPathComponent("back")
        try await files.download("/Grün/ä.txt", to: back) { _ in }
        XCTAssertEqual([UInt8](try Data(contentsOf: back)), [1, 2, 3])
        try await files.download("/Blau ü", to: back) { _ in }
        XCTAssertEqual([UInt8](try Data(contentsOf: back)), [4])
        try await files.delete(RemoteFile(name: "Grün", path: "/Grün", isFolder: true))
        XCTAssertEqual(server.paths.count, 2)
    }

    func testPasvWithTheAddressOfAnotherMachine() async throws {
        var options = FTPFakeServer.Options()
        options.extendedPassive = false
        let server = try await FTPFakeServer(options)
        defer { server.stop() }
        server.put("/a", .file([1]))
        let files = make(server)
        defer { files.close() }
        try await files.connect(host: FTPTestHost())
        let names = try await files.list("/").map(\.name)
        XCTAssertEqual(names, ["a"])
        XCTAssertEqual(server.log.filter { $0 == "EPSV" }.count, 1, "refused once, not asked again")
    }

    func testAServerThatTakesTheSwitchForAName() async throws {
        var options = FTPFakeServer.Options()
        options.ignoresHiddenSwitch = true
        let server = try await FTPFakeServer(options)
        defer { server.stop() }
        server.put("/a", .file([1]))
        let files = make(server)
        defer { files.close() }
        try await files.connect(host: FTPTestHost())
        _ = try await files.list("/")
        let names = try await files.list("/").map(\.name)
        XCTAssertEqual(names, ["a"])
        XCTAssertEqual(server.log.filter { $0 == "LIST -a" }.count, 1)
    }

    // MARK: links

    func testLinks() async throws {
        for (style, hidden) in [(FTPFakeServer.Style.unix, false), (.facts, false), (.facts, true)] {
            var options = FTPFakeServer.Options()
            options.style = style
            options.hidesLinks = hidden
            let server = try await FTPFakeServer(options)
            defer { server.stop() }
            server.put("/keep", .folder)
            server.put("/keep/file", .file([1]))
            server.put("/dir", .folder)
            server.put("/dir/inner", .folder)
            server.put("/dir/inner/link", .link("/keep"))
            server.put("/dir/link", .link("/keep/file"))
            let files = make(server)
            defer { files.close() }
            try await files.connect(host: FTPTestHost())
            let entries = try await files.list("/dir")
            XCTAssertEqual(entries.first { $0.name == "link" }?.isLink, !hidden)
            XCTAssertEqual(entries.first { $0.name == "link" }?.isFolder, false)
            let inner = try await files.list("/dir/inner")
            XCTAssertEqual(inner.map(\.isFolder), [true], "a link to a folder can be entered")
            let through = try await files.list("/dir/inner/link")
            XCTAssertEqual(through.map(\.name), ["file"])
            try await files.delete(RemoteFile(name: "dir", path: "/dir", isFolder: true))
            XCTAssertEqual(server.paths, ["/", "/keep", "/keep/file"], "never through a link")
        }
    }

    /// MLSD lists a link as the folder it leads to, and the account may not delete it: what it leads to stays as it is.
    func testALinkThatMayNotBeDeletedIsNotEmptied() async throws {
        for (answer, reason) in [("550 Permission denied.", nil), ("550 Remove operation failed.", FileError.Reason.link), ("550 Not a directory", .link)] {
            var options = FTPFakeServer.Options()
            options.style = .facts
            options.hidesLinks = true
            options.locked = ["/shared/link"]
            options.lockedAnswer = answer
            let server = try await FTPFakeServer(options)
            defer { server.stop() }
            server.put("/keep", .folder)
            server.put("/keep/file", .file([1]))
            server.put("/shared", .folder)
            server.put("/shared/link", .link("/keep"))
            let files = make(server)
            defer { files.close() }
            try await files.connect(host: FTPTestHost())
            let entry = try await files.list("/shared")[0]
            XCTAssertTrue(entry.isFolder && !entry.isLink)
            await fails(.denied, reason) { try await files.delete(entry) }
            await fails(.denied, reason) { try await files.delete(RemoteFile(name: "shared", path: "/shared", isFolder: true)) }
            XCTAssertEqual(server.content("/keep/file"), [1], answer)
            // Without LIST it cannot be told: nothing is deleted either.
            if answer.contains("operation") {
                server.options.answers = ["LIST": "502 No."]
                await fails(.denied) { try await files.delete(entry) }
                XCTAssertEqual(server.content("/keep/file"), [1])
            }
        }
    }

    func testAFolderThatMayNotBeDeletedIsNotEmptied() async throws {
        var options = FTPFakeServer.Options()
        options.locked = ["/dir"]
        let server = try await FTPFakeServer(options)
        defer { server.stop() }
        server.put("/dir", .folder)
        server.put("/dir/file", .file([1]))
        let files = make(server)
        defer { files.close() }
        try await files.connect(host: FTPTestHost())
        await fails(.denied) { try await files.delete(RemoteFile(name: "dir", path: "/dir", isFolder: true)) }
        XCTAssertEqual(server.content("/dir/file"), [1])
    }

    // MARK: sign-in

    func testAWrongPasswordIsAskedForThreeTimes() async throws {
        let server = try await FTPFakeServer()
        defer { server.stop() }
        let wrong = Credentials(userName: "demo", password: "falsch")
        let host = FTPTestHost([wrong, wrong, wrong, wrong])
        await fails(.signIn) { try await self.make(server, password: "falsch").connect(host: host) }
        XCTAssertEqual(host.requests.count, 3)
        XCTAssertTrue(host.requests.allSatisfy(\.failed))
        await fails(.cancelled) { try await self.make(server, password: "falsch").connect(host: FTPTestHost()) }
    }

    func testTheRightPasswordAfterTheServerLostItsPatience() async throws {
        let server = try await FTPFakeServer()
        defer { server.stop() }
        let host = FTPTestHost([Credentials(userName: "demo", password: "geheim")])
        host.before = { server.dropAll() }
        let files = make(server, password: "")
        defer { files.close() }
        try await files.connect(host: host)
        XCTAssertEqual(host.requests, [CredentialRequest(need: [.password], userName: "demo")])
        server.dropAll()
        _ = try await files.list("/")
        XCTAssertEqual(host.requests.count, 1, "opened again without asking")
    }

    // MARK: a dead connection, cancelling

    func testADroppedConnectionIsOpenedAgainOnce() async throws {
        let server = try await FTPFakeServer()
        defer { server.stop() }
        server.put("/a", .file([1]))
        let files = make(server)
        defer { files.close() }
        try await files.connect(host: FTPTestHost())
        server.dropAll()
        try await files.move("/a", to: "/b")
        XCTAssertEqual(server.paths, ["/", "/b"])
        server.dropAll()
        try await files.upload(try local([5]), to: "/c", overwrite: false) { _ in }
        XCTAssertEqual(server.content("/c"), [5])
        XCTAssertEqual(server.connected, 3)
        server.stop()
        await fails(.network) { _ = try await files.list("/") }
    }

    func testACancelledDownloadLeavesTheConnectionUsable() async throws {
        var options = FTPFakeServer.Options()
        options.stallsAfter = 1000
        let server = try await FTPFakeServer(options)
        defer { server.stop() }
        server.put("/big", .file([UInt8](repeating: 7, count: 100_000)))
        let files = make(server)
        defer { files.close() }
        try await files.connect(host: FTPTestHost())
        let back = folder.appendingPathComponent("back")
        let begun = expectation(description: "begun")
        begun.assertForOverFulfill = false
        let task = Task { try await files.download("/big", to: back) { _ in begun.fulfill() } }
        let waiting = Task { try await files.list("/") }
        await fulfillment(of: [begun], timeout: 5)
        let start = Date()
        task.cancel()
        do { try await task.value; XCTFail("not cancelled") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: back.path))
        let entries = try await waiting.value
        XCTAssertEqual(entries.map(\.name), ["big"])
    }

    func testACancelledUploadLeavesNoHalfFile() async throws {
        let server = try await FTPFakeServer()
        defer { server.stop() }
        let files = make(server)
        defer { files.close() }
        try await files.connect(host: FTPTestHost())
        let source = try local([UInt8](repeating: 1, count: 20_000_000))
        let begun = expectation(description: "begun")
        begun.assertForOverFulfill = false
        let task = Task { try await files.upload(source, to: "/half", overwrite: false) { _ in begun.fulfill() } }
        await fulfillment(of: [begun], timeout: 5)
        task.cancel()
        do { try await task.value; XCTFail("not cancelled") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        let entries = try await files.list("/")
        XCTAssertEqual(entries, [])
        XCTAssertEqual(server.paths, ["/"])
    }

    func testAFullServerIsSaidAndTheHalfDeleted() async throws {
        var options = FTPFakeServer.Options()
        options.fullAfter = 100_000
        let server = try await FTPFakeServer(options)
        defer { server.stop() }
        let files = make(server)
        defer { files.close() }
        try await files.connect(host: FTPTestHost())
        let source = try local([UInt8](repeating: 1, count: 20_000_000))
        await fails(.full) { try await files.upload(source, to: "/x", overwrite: false) { _ in } }
        _ = try await files.list("/")
        XCTAssertEqual(server.paths, ["/"])
    }

    /// A server without RMD (switched off) cannot delete the folder: its files stay too.
    func testAFolderIsNotEmptiedWithoutRMD() async throws {
        for style in [FTPFakeServer.Style.facts, .unix] {
            var options = FTPFakeServer.Options()
            options.style = style
            options.answers = ["RMD": "502 Command not implemented."]
            let server = try await FTPFakeServer(options)
            defer { server.stop() }
            server.put("/dir", .folder)
            server.put("/dir/file", .file([1]))
            let files = make(server)
            defer { files.close() }
            try await files.connect(host: FTPTestHost())
            await fails(.unsupported) { try await files.delete(RemoteFile(name: "dir", path: "/dir", isFolder: true)) }
            XCTAssertEqual(server.content("/dir/file"), [1])
        }
    }

    /// Only what this upload began is deleted after a failure, never the file that was there before.
    func testAFailedOverwriteDeletesNothing() async throws {
        for style in [FTPFakeServer.Style.facts, .unix] {
            var options = FTPFakeServer.Options()
            options.style = style
            options.fullAfter = 100_000
            options.swapsAtEnd = true
            let server = try await FTPFakeServer(options)
            defer { server.stop() }
            server.put("/report", .file([1, 2, 3]))
            let files = make(server)
            defer { files.close() }
            try await files.connect(host: FTPTestHost())
            let source = try local([UInt8](repeating: 1, count: 20_000_000))
            await fails(.full) { try await files.upload(source, to: "/report", overwrite: true) { _ in } }
            _ = try await files.list("/")
            XCTAssertEqual(server.content("/report"), [1, 2, 3])
            XCTAssertFalse(server.log.contains { $0.hasPrefix("DELE") })

            // with `overwrite`, but nothing was there: half a file goes as ever
            server.options.swapsAtEnd = false
            await fails(.full) { try await files.upload(source, to: "/new", overwrite: true) { _ in } }
            _ = try await files.list("/")
            XCTAssertEqual(server.paths, ["/", "/report"])
        }
    }

    /// The server says neither whether the file is there nor lists the folder: replaced as asked, and nothing deleted.
    func testAnOverwriteWhereTheServerDoesNotSayWhatIsThere() async throws {
        let server = try await FTPFakeServer()
        defer { server.stop() }
        server.put("/a", .file([1]))
        let files = make(server)
        defer { files.close() }
        try await files.connect(host: FTPTestHost())
        for size in ["550 Permission denied.", "550 No.", "500 What?"] {
            server.options.answers = ["LIST": "550 Permission denied.", "SIZE": size, "MDTM": size]
            server.options.fullAfter = nil
            try await files.upload(try local([5]), to: "/a", overwrite: true) { _ in }
            XCTAssertEqual(server.content("/a"), [5])
            server.options.fullAfter = 100_000
            await fails(.full) { try await files.upload(try self.local([UInt8](repeating: 1, count: 20_000_000)), to: "/a", overwrite: true) { _ in } }
        }
        server.options = FTPFakeServer.Options()
        _ = try await files.list("/")
        XCTAssertNotNil(server.content("/a"))
        XCTAssertFalse(server.log.contains { $0.hasPrefix("DELE") })
    }

    func testANameInOtherLettersIsThereOnWindows() async throws {
        var options = FTPFakeServer.Options()
        options.style = .dos
        options.ignoresCase = true
        let server = try await FTPFakeServer(options)
        defer { server.stop() }
        server.put("/Report.pdf", .file([1, 2]))
        let files = make(server)
        defer { files.close() }
        try await files.connect(host: FTPTestHost())
        await fails(.exists) { try await files.upload(try self.local([5]), to: "/report.pdf", overwrite: false) { _ in } }
        XCTAssertEqual(server.content("/Report.pdf"), [1, 2])
        XCTAssertFalse(server.log.contains { $0.hasPrefix("STOR") || $0.hasPrefix("DELE") })
        // without SIZE nobody knows whether it is the same file: replaced as asked, never deleted
        server.options.answers = ["SIZE": "500 What?"]
        server.options.fullAfter = 100_000
        await fails(.full) { try await files.upload(try self.local([UInt8](repeating: 1, count: 20_000_000)), to: "/report.pdf", overwrite: true) { _ in } }
        _ = try await files.list("/")
        XCTAssertNotNil(server.content("/Report.pdf"))
        XCTAssertFalse(server.log.contains { $0.hasPrefix("DELE") })
        server.options.answers = [:]
        // only the letters change: that is no other file
        try await files.move("/Report.pdf", to: "/report.pdf")
        XCTAssertEqual(server.paths, ["/", "/report.pdf"])
    }

    func testReasons() async throws {
        let server = try await FTPFakeServer()
        defer { server.stop() }
        server.put("/dir", .folder)
        let files = make(server)
        defer { files.close() }
        try await files.connect(host: FTPTestHost())
        await fails(.denied, .isFolder) { try await files.download("/dir", to: self.folder.appendingPathComponent("x")) { _ in } }
        await fails(.invalidName, .intoItself) { try await files.move("/dir", to: "/dir/b") }
        await fails(.other, .localFile) { try await files.upload(self.folder.appendingPathComponent("missing"), to: "/x", overwrite: false) { _ in } }
        server.put("/a", .file([1]))
        await fails(.other, .localFile) { try await files.download("/a", to: self.folder.appendingPathComponent("no/such/folder")) { _ in } }
    }

    func testClosing() async throws {
        var options = FTPFakeServer.Options()
        options.stallsAfter = 1000
        let server = try await FTPFakeServer(options)
        defer { server.stop() }
        server.put("/big", .file([UInt8](repeating: 7, count: 100_000)))
        let files = make(server)
        try await files.connect(host: FTPTestHost())
        let begun = expectation(description: "begun")
        let back = folder.appendingPathComponent("back")
        let task = Task { try await files.download("/big", to: back) { _ in begun.fulfill() } }
        await fulfillment(of: [begun], timeout: 5)
        files.close()
        await fails(.cancelled) { try await task.value }
        await fails(.cancelled) { _ = try await files.list("/") }
    }

    func testAnUnreachableServer() async throws {
        let server = try await FTPFakeServer()
        let port = server.port
        server.stop()
        let files = FTPFileSystem(target: FileTarget(kind: .ftp, host: "127.0.0.1", port: port, userName: "a", password: "b"), timing: .init(connect: 2, answer: 2, finish: 2))
        await fails(.network) { try await files.connect(host: FTPTestHost()) }
    }

    // MARK: TLS

    private func secure() -> FTPFakeServer.Options {
        var options = FTPFakeServer.Options()
        options.offersTLS = true
        return options
    }

    func testTLSWhenOffered() async throws {
        let server = try await FTPFakeServer(secure())
        defer { server.stop() }
        server.put("/a", .file([1, 2, 3]))
        let files = make(server)
        defer { files.close() }
        let host = FTPTestHost()
        try await files.connect(host: host)
        XCTAssertFalse(files.capabilities.unencrypted)
        let back = folder.appendingPathComponent("back")
        try await files.download("/a", to: back) { _ in }
        XCTAssertEqual([UInt8](try Data(contentsOf: back)), [1, 2, 3])
        let content = [UInt8](repeating: 9, count: 1_000_000)
        try await files.upload(try local(content), to: "/b", overwrite: false) { _ in }
        XCTAssertEqual(server.content("/b"), content)
        server.dropAll()
        _ = try await files.list("/")
        XCTAssertEqual(host.certificates.count, 1, "asked once")
        XCTAssertEqual(host.certificates.first?.sha256, "6f06bc2ab8ce873e51a727666bef88371bb4fc64b981fc8a2d1ccf38144e3c1b")
        XCTAssertEqual(host.certificates.first?.host, "127.0.0.1")
        XCTAssertEqual(server.log.first { $0.hasPrefix("USER") || $0.hasPrefix("AUTH") }, "AUTH TLS", "nothing of the sign-in in plaintext")
    }

    func testTLSWhenDemandedAndWhenSwitchedOff() async throws {
        var options = FTPFakeServer.Options()
        options.demandsTLS = true
        let server = try await FTPFakeServer(options)
        defer { server.stop() }
        let files = make(server)
        defer { files.close() }
        try await files.connect(host: FTPTestHost())
        XCTAssertFalse(files.capabilities.unencrypted)
        await fails(.unsupported, .needsTLS) { try await self.make(server, plain: true).connect(host: FTPTestHost()) }

        let offers = try await FTPFakeServer(secure())
        defer { offers.stop() }
        let plain = make(offers, plain: true)
        defer { plain.close() }
        try await plain.connect(host: FTPTestHost())
        XCTAssertTrue(plain.capabilities.unencrypted)
    }

    func testARefusedCertificate() async throws {
        let server = try await FTPFakeServer(secure())
        defer { server.stop() }
        await fails(.certificate) { try await self.make(server).connect(host: FTPTestHost(decision: .reject)) }
        XCTAssertFalse(server.log.contains { $0.hasPrefix("USER") })
    }

    func testNeverBackToPlaintext() async throws {
        var options = secure()
        options.refusesAuth = true
        let server = try await FTPFakeServer(options)
        defer { server.stop() }
        await fails(.unsupported) { try await self.make(server).connect(host: FTPTestHost()) }
        options.refusesAuth = false
        options.refusesProtection = true
        server.options = options
        await fails(.unsupported) { try await self.make(server).connect(host: FTPTestHost()) }
        XCTAssertFalse(server.log.contains { $0.hasPrefix("USER") })

        // offered at first, gone later (somebody in between): refused
        server.options = secure()
        let files = make(server)
        defer { files.close() }
        try await files.connect(host: FTPTestHost())
        options = FTPFakeServer.Options()
        options.refusesAuth = true
        server.options = options
        server.dropAll()
        await fails(.unsupported) { _ = try await files.list("/") }
    }

    func testASessionThatRanOutIsMadeAnew() async throws {
        let server = try await FTPFakeServer(secure())
        defer { server.stop() }
        server.put("/a", .file([1]))
        let files = make(server)
        defer { files.close() }
        try await files.connect(host: FTPTestHost())
        server.options.refusedSessions = 1
        let back = folder.appendingPathComponent("back")
        try await files.download("/a", to: back) { _ in }
        XCTAssertEqual(server.connected, 2)
        server.options.refusedSessions = 2
        await fails(.unsupported, .tlsFailed) { try await files.download("/a", to: back) { _ in } }
    }

    final class Progress: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int64 = 0
        func add(_ new: Int64) { lock.withLock { XCTAssertGreaterThanOrEqual(new, value); value = new } }
        var last: Int64 { lock.withLock { value } }
    }
}
