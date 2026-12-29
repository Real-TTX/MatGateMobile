import CryptoKit
import Foundation
import MatFiles
import MatRemoteCore
import XCTest
@testable import MatSMB

/// The person at the device: answers with what it was given, one after the other, then nothing.
final class FakePerson: FileHost, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [Credentials]
    private var _requests: [CredentialRequest] = []
    var requests: [CredentialRequest] { lock.withLock { _requests } }

    init(_ answers: [Credentials] = []) { self.answers = answers }

    func credentials(_ request: CredentialRequest) async -> Credentials? {
        lock.withLock {
            _requests.append(request)
            return answers.isEmpty ? nil : answers.removeFirst()
        }
    }
    func passphrase(failed: Bool) async -> String? { nil }
    func trust(_ key: FileHostKey) async -> TrustDecision { .reject }
    func trust(_ certificate: CertificateInfo) async -> TrustDecision { .reject }
}

final class Numbers: @unchecked Sendable {
    private let lock = NSLock()
    private var _all: [Int64] = []
    var all: [Int64] { lock.withLock { _all } }
    func add(_ value: Int64) { lock.withLock { _all.append(value) } }
}

extension XCTestCase {
    func assertFails(_ kind: FileError.Kind, file: StaticString = #filePath, line: UInt = #line, _ work: () async throws -> Void) async {
        do {
            try await work()
            XCTFail("no error, \(kind) expected", file: file, line: line)
        } catch let error as FileError {
            XCTAssertEqual(error.kind, kind, error.message, file: file, line: line)
        } catch {
            XCTFail("\(error), \(kind) expected", file: file, line: line)
        }
    }

    /// A file of this many bytes with content that repeats nowhere.
    func bytes(_ count: Int) -> Data {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        var out = Data(capacity: count + 8)
        while out.count < count {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            withUnsafeBytes(of: state) { out.append(contentsOf: $0) }
        }
        return out.prefix(count)
    }
}

final class SMBPathTests: XCTestCase {
    func testTheRootOfAConnection() throws {
        for text in ["", "/", " ", "\\"] {
            let root = try SMBRoot(text, host: "nas")
            XCTAssertNil(root.share, text)
            XCTAssertEqual(try root.place("/"), SMBPlace(share: nil, parts: [], isRoot: true))
            XCTAssertEqual(try root.place("/Data"), SMBPlace(share: "Data", parts: [], isRoot: true))
            let file = try root.place("/Data/a b/c.txt")
            XCTAssertEqual(file.share, "Data")
            XCTAssertEqual(file.path, "a b\\c.txt")
            XCTAssertFalse(file.isRoot)
        }
        for text in ["Data/Fotos/2026", "/Data/Fotos/2026/", "Data\\Fotos\\2026", "\\\\NAS\\Data\\Fotos\\2026", "//nas/Data/Fotos/2026"] {
            let root = try SMBRoot(text, host: "nas")
            XCTAssertEqual(root.share, "Data", text)
            XCTAssertEqual(try root.place("/").path, "Fotos\\2026", text)
            XCTAssertTrue(try root.place("/").isRoot)
            XCTAssertEqual(try root.place("/ü.txt").path, "Fotos\\2026\\ü.txt")
            XCTAssertFalse(try root.place("/ü.txt").isRoot)
        }
        // a share called like the server, given without a slash in front, stays a share (as in Matgate)
        XCTAssertEqual(try SMBRoot("nas/Data", host: "nas").share, "nas")
        XCTAssertThrowsError(try SMBRoot("Data/../x", host: "nas"))
    }

    func testNamesNTFSCannotHave() throws {
        let root = try SMBRoot("Data", host: "nas")
        for name in ["a:b", "a<b", "a>b", "a\"b", "a|b", "a?", "*", "..\\..\\x", "a\nb"] {
            XCTAssertThrowsError(try root.place("/" + name), name) { XCTAssertEqual(($0 as? FileError)?.kind, .invalidName) }
        }
        for name in ["ends.", "ends ", String(repeating: "a", count: 256)] {
            XCTAssertNoThrow(try SMBName.check(name))
            XCTAssertThrowsError(try SMBName.checkNew(name), name) { XCTAssertEqual(($0 as? FileError)?.kind, .invalidName) }
        }
        for name in ["Grüße & Co.txt", "100 % #1 + 'x'.txt", ".profile", String(repeating: "ä", count: 255)] { XCTAssertNoThrow(try SMBName.checkNew(name)) }
    }

    func testNewNamesAreComposedAndFoldersStayAsTheyAre() throws {
        let place = try SMBRoot("Data", host: "nas").place("/Bu\u{308}ro/Gru\u{308}n.txt")
        XCTAssertTrue(place.composed.path.utf16.elementsEqual("Bu\u{308}ro\\Gr\u{FC}n.txt".utf16))
        XCTAssertFalse(place.isIdentical(place.composed))
    }

    func testTheNameCarriesTheDomain() {
        func accounts(_ user: String, _ domain: String = "") -> [String] {
            SMBLogin(userName: user, password: "x", domain: domain).accounts.map { $0.domain + "|" + $0.user }
        }
        XCTAssertEqual(accounts("demo"), ["|demo"])
        XCTAssertEqual(accounts("demo", "FIRMA"), ["FIRMA|demo"])
        XCTAssertEqual(accounts("FIRMA\\demo", "ANDERE"), ["FIRMA|demo"])
        XCTAssertEqual(accounts(".\\demo"), ["|demo"])
        XCTAssertEqual(accounts("demo@firma.de"), ["|demo@firma.de", "firma.de|demo"])
        XCTAssertEqual(accounts("demo@firma.de", "FIRMA"), ["FIRMA|demo@firma.de"])
        XCTAssertEqual(accounts("  "), ["|guest"])
        XCTAssertTrue(SMBLogin(userName: "", password: "", domain: "").isGuest)
    }

    func testStatusCodesInWords() {
        let kinds: [(UInt32, FileError.Kind)] = [
            (0xC000_006D, .signIn), (0xC000_0234, .signIn), (0xC000_0022, .denied), (0xC000_0121, .denied), (0xC000_0034, .notFound), (0xC000_00CC, .notFound),
            (0xC000_0035, .exists), (0xC000_007F, .full), (0xC000_0033, .invalidName), (0xC000_0043, .other), (0x8000_002D, .unsupported),
            (0xC000_0203, .network), (0xC123_4567, .other),
        ]
        for (status, kind) in kinds {
            XCTAssertEqual(SMBStatus.error(status).kind, kind)
            XCTAssertTrue(SMBStatus.error(status).message.contains(SMBStatus.hex(status)))
        }
        XCTAssertEqual(SMBStatus.hex(0x0005_0002), "0x00050002")
    }

    func testABrokenListOfSharesIsRefusedNotRead() throws {
        XCTAssertThrowsError(try SMBShareList.shares([]))
        XCTAssertThrowsError(try SMBShareList.shares([1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0x7F, 1, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0x7F]))
        let message = [UInt8](SMBShareList.request(server: "nas"))
        XCTAssertEqual(Int(message[8]) | Int(message[9]) << 8, message.count)
        XCTAssertEqual(message.count % 4, 0)
        XCTAssertEqual([UInt8](SMBShareList.bind()).count, 72)
    }

    func testAnAnswerThatIsNoSMBIsRefused() {
        XCTAssertThrowsError(try SMBDoor.check(Array("HTTP/1.1 400 Bad Request, and so on and on".utf8)))
        XCTAssertThrowsError(try SMBDoor.check([0xFF] + Array("SMB".utf8) + [UInt8](repeating: 0, count: 40))) {
            XCTAssertEqual(($0 as? FileError)?.kind, .unsupported)
        }
        XCTAssertThrowsError(try SMBDoor.check([0xFE] + Array("SMB".utf8) + [UInt8](repeating: 0, count: 70)))
    }

    func testTheGateLetsOneInAndForgetsTheCancelled() async throws {
        let gate = Gate()
        try await gate.enter()
        let cancelled = Task { try await gate.enter() }
        let next = Task { try await gate.enter() }
        try await Task.sleep(for: .milliseconds(50))
        cancelled.cancel()
        do { try await cancelled.value; XCTFail("cancelled") } catch { XCTAssertTrue(error is CancellationError) }
        gate.leave()
        try await next.value
        gate.close()
        do { try await gate.enter(); XCTFail("closed") } catch { XCTAssertEqual((error as? FileError)?.kind, .cancelled) }
    }
}

/// Against `FakeSMBServer`: the exchange itself, and what a real server does not do on demand.
final class SMBFileSystemTests: XCTestCase {
    private var server: FakeSMBServer!
    private var port = 0
    private var folder: URL!
    private var open: [SMBFileSystem] = []

    override func setUp() async throws {
        server = FakeSMBServer()
        server.add("Data")
        server.add("Data\\Büro")
        server.add("Data\\Büro\\Grüße & 100 % #1 + 'x'.txt", Data("hallo".utf8))
        server.add("Data\\leer.txt", Data())
        server.add("C$")
        server.add("Zwei")
        port = try await server.start()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("smb-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for files in open { files.close() }
        open = []
        server.stop()
        try? FileManager.default.removeItem(at: folder)
    }

    private func files(_ root: String = "Data", user: String = "demo", password: String = "x", domain: String = "",
                       _ limits: SMBServer.Limits = SMBServer.Limits()) -> SMBFileSystem {
        let files = SMBFileSystem(target: FileTarget(kind: .smb, host: "127.0.0.1", port: port, userName: user, password: password, domain: domain, rootPath: root),
                                  limits: limits)
        open.append(files)
        return files
    }

    private func connected(_ root: String = "Data", _ limits: SMBServer.Limits = SMBServer.Limits()) async throws -> SMBFileSystem {
        let files = files(root, limits)
        try await files.connect(host: FakePerson())
        return files
    }

    private func local(_ data: Data, _ name: String = "local") throws -> URL {
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    // MARK: - connecting

    func testTheSharesAndTwoOfThemAtOnce() async throws {
        server.shares = [("Data", 0), ("Zwei", 0), ("IPC$", 0x8000_0003), ("C$", 0x8000_0000), ("Printer", 1)]
        let files = try await connected("")
        XCTAssertTrue(files.capabilities.rootIsFixed)
        let shares = try await files.list("/")
        XCTAssertEqual(shares.map(\.path), ["/Data", "/Zwei", "/C$"])
        XCTAssertEqual(shares.map(\.isHidden), [false, false, true])
        XCTAssertTrue(shares.allSatisfy(\.isFolder))
        let entries = try await files.list("/Data/")
        XCTAssertEqual(Set(entries.map(\.path)), ["/Data/Büro", "/Data/leer.txt"])
        let two = try await files.list("/Zwei")
        XCTAssertTrue(two.isEmpty)
        // back in the first one, over the connection it still has
        _ = try await files.list("/Data/Büro")
        XCTAssertEqual(server.sessions, 3)
        await assertFails(.readOnly) { try await files.createFolder("/Neu") }
        await assertFails(.readOnly) { try await files.delete(shares[0]) }
        await assertFails(.unsupported) { try await files.move("/Data/leer.txt", to: "/Zwei/leer.txt") }
        await assertFails(.notFound) { _ = try await files.list("/Drei") }
    }

    func testHundredsOfSharesInSeveralPieces() async throws {
        server.shares = (1...300).map { ("Freigabe Nummer \($0)", 0) }
        let files = try await connected("")
        let shares = try await files.list("/")
        XCTAssertEqual(shares.count, 300)
        XCTAssertEqual(shares.last?.name, "Freigabe Nummer 300")
    }

    func testARootInAShare() async throws {
        let files = try await connected("\\\\127.0.0.1\\Data\\Büro")
        XCTAssertFalse(files.capabilities.rootIsFixed)
        let entries = try await files.list("/")
        XCTAssertEqual(entries.map(\.path), ["/Grüße & 100 % #1 + 'x'.txt"])
        XCTAssertEqual(entries.first?.size, 5)
        XCTAssertNotNil(entries.first?.modified)
        await assertFails(.notFound) { _ = try await self.connected("Data/Fehlt") }
        await assertFails(.notFound) { _ = try await self.connected("Data/leer.txt") }
        await assertFails(.notFound) { _ = try await self.connected("Drei") }
    }

    func testThePasswordIsAskedForThreeTimes() async throws {
        server.signIn = { _, _ in 0xC000_006D }
        let wrong = Credentials(userName: "demo", password: "nein")
        let person = FakePerson([wrong, wrong, wrong, wrong])
        await assertFails(.signIn) { try await self.files().connect(host: person) }
        XCTAssertEqual(person.requests.map(\.failed), [true, true, true])
        XCTAssertEqual(server.signIns.count, 4)

        let missing = FakePerson([Credentials(userName: "FIRMA\\anna", password: "x")])
        server.signIn = { user, domain in user == "anna" && domain == "FIRMA" ? 0 : 0xC000_006D }
        try await files(user: "", password: "").connect(host: missing)
        XCTAssertEqual(missing.requests.map(\.failed), [false])
        XCTAssertEqual(server.signIns.last, "FIRMA\\anna")

        await assertFails(.cancelled) { try await self.files(password: "").connect(host: FakePerson()) }
    }

    func testALockedAccountIsNotTriedAgain() async throws {
        server.signIn = { _, _ in 0xC000_0234 }
        let person = FakePerson([Credentials(userName: "demo", password: "x")])
        await assertFails(.signIn) { try await self.files().connect(host: person) }
        XCTAssertEqual(server.signIns.count, 1)
        XCTAssertTrue(person.requests.isEmpty)
    }

    func testAnAddressAsTheUserName() async throws {
        server.signIn = { user, domain in user == "demo" && domain == "firma.de" ? 0 : 0xC000_006D }
        let files = files("", user: "demo@firma.de")
        try await files.connect(host: FakePerson())
        // the other share takes the form that worked straight away
        _ = try await files.list("/Data")
        XCTAssertEqual(server.signIns, ["demo@firma.de", "firma.de\\demo", "firma.de\\demo"])
    }

    func testANameTheServerTakesForAGuest() async throws {
        server.sessionFlags = 1
        let person = FakePerson([Credentials(userName: "guest", password: "")])
        try await files(user: "tippfehler").connect(host: person)
        XCTAssertEqual(person.requests.map(\.failed), [true])
        XCTAssertEqual(server.signIns, ["tippfehler", "guest"])
        // the server's own list of what a guest may do counts from here on
        try await files(user: "demo", password: "").connect(host: FakePerson([Credentials(userName: "", password: "")]))
    }

    func testServersThatDemandWhatTheAppDoesNotHave() async throws {
        for kind in [FakeSMBServer.Kind.smb1Silent, .smb1Answer, .smb3Only] {
            server.kind = kind
            await assertFails(.unsupported) { _ = try await self.connected() }
        }
        server.kind = .web
        await assertFails(.other) { _ = try await self.connected() }
        server.kind = .smb2
        server.shareFlags = 0x8000
        await assertFails(.unsupported) { _ = try await self.connected() }
        server.shareFlags = 0
        server.sessionFlags = 4
        await assertFails(.unsupported) { _ = try await self.connected() }
        server.sessionFlags = 0
        server.signIn = { _, _ in 0xC000_0022 }
        await assertFails(.unsupported) { _ = try await self.connected() }
    }

    /// The path of the share has the address that answered, not the name; for "localhost" that is an IPv6 one.
    func testANameInsteadOfAnAddress() async throws {
        let files = SMBFileSystem(target: FileTarget(kind: .smb, host: "localhost", port: port, userName: "demo", password: "x", rootPath: "Data"))
        open.append(files)
        try await files.connect(host: FakePerson())
        let entries = try await files.list("/")
        XCTAssertEqual(entries.count, 2)
        let unknown = SMBFileSystem(target: FileTarget(kind: .smb, host: "gibt-es-nicht.invalid", port: port, userName: "demo", password: "x"))
        await assertFails(.network) { try await unknown.connect(host: FakePerson()) }
    }

    func testNobodyThere() async throws {
        server.stop()
        await assertFails(.network) { _ = try await self.connected() }
    }

    // MARK: - lost connections

    func testAnIdleConnectionClosedByTheServerIsOpenedAgain() async throws {
        let files = try await connected("")
        _ = try await files.list("/Data")
        server.dropAll()
        try await Task.sleep(for: .milliseconds(100))
        let entries = try await files.list("/Data")
        XCTAssertEqual(entries.count, 2)
        server.dropAll()
        try await files.createFolder("/Data/Neu")
        XCTAssertTrue(server.paths.contains("Data\\Neu"))
    }

    func testAnOldConnectionIsAskedFirst() async throws {
        var limits = SMBServer.Limits()
        limits.idle = .milliseconds(50)
        limits.echo = .milliseconds(200)
        let files = try await connected("Data", limits)
        let first = server.seen.last!.connection
        try await Task.sleep(for: .milliseconds(100))
        _ = try await files.list("/")
        XCTAssertTrue(server.seen.contains { $0.command == 13 })
        XCTAssertEqual(server.seen.last?.connection, first)
        // the device is in another network now: nothing comes back
        server.on = { $0.connection == first ? .hang : .answer }
        try await Task.sleep(for: .milliseconds(100))
        let entries = try await files.list("/")
        XCTAssertEqual(entries.count, 2)
        XCTAssertNotEqual(server.seen.last?.connection, first)
    }

    func testAServerThatNoLongerAnswers() async throws {
        var limits = SMBServer.Limits()
        limits.answer = .milliseconds(300)
        limits.list = .milliseconds(300)
        let files = try await connected("Data", limits)
        server.on = { $0.command == 14 ? .hang : .answer }
        await assertFails(.network) { _ = try await files.list("/") }
        server.on = { _ in .answer }
        let entries = try await files.list("/")
        XCTAssertEqual(entries.count, 2)
    }

    func testADownloadGoesOnWhereItBrokeOff() async throws {
        let data = bytes(3 << 20)
        server.add("Data\\groß.bin", data)
        let files = try await connected()
        var reads = 0
        server.on = { seen in
            guard seen.command == 8 else { return .answer }
            reads += 1
            return reads == 4 ? .drop : .answer
        }
        let url = folder.appendingPathComponent("groß.bin")
        let numbers = Numbers()
        try await files.download("/groß.bin", to: url) { numbers.add($0) }
        XCTAssertEqual(try Data(contentsOf: url), data)
        XCTAssertEqual(numbers.all, numbers.all.sorted())
        XCTAssertEqual(numbers.all.last, Int64(data.count))
    }

    func testAnUploadThatBreaksOffLeavesNothing() async throws {
        let files = try await connected()
        server.add("Data\\alt.bin", Data("alt".utf8))
        let source = try local(bytes(2 << 20))
        for path in ["/neu.bin", "/alt.bin"] {
            var writes = 0
            server.on = { seen in
                guard seen.command == 9 else { return .answer }
                writes += 1
                return writes == 3 ? .drop : .answer
            }
            await assertFails(.network) { try await files.upload(source, to: path, overwrite: true) { _ in } }
            server.on = { $0.command == 9 ? .status(0xC000_007F) : .answer }
            await assertFails(.full) { try await files.upload(source, to: path, overwrite: true) { _ in } }
            server.on = { _ in .answer }
            XCTAssertEqual(server.paths.filter { $0.hasPrefix("Data\\") }, ["Data\\Büro", "Data\\Büro\\Grüße & 100 % #1 + 'x'.txt", "Data\\alt.bin", "Data\\leer.txt"])
            XCTAssertEqual(server.data("Data\\alt.bin"), Data("alt".utf8))
        }
    }

    // MARK: - cancelling

    func testACancelledTransferEndsSoonAndTheConnectionIsUsable() async throws {
        let files = try await connected()
        server.add("Data\\groß.bin", bytes(1 << 20))
        let before = server.paths
        for command in [8, 9] {
            // the server says nothing more in the middle of the file
            var count = 0
            server.on = { seen in
                guard seen.command == command else { return .answer }
                count += 1
                return count == 2 ? .hang : .answer
            }
            let target = folder.appendingPathComponent("halb.bin"), source = try local(bytes(1 << 20))
            let begun = expectation(description: "begun")
            begun.assertForOverFulfill = false
            let transfer = Task {
                if command == 8 { try await files.download("/groß.bin", to: target) { _ in begun.fulfill() } } else {
                    try await files.upload(source, to: "/halb.bin", overwrite: false) { _ in begun.fulfill() }
                }
            }
            await fulfillment(of: [begun], timeout: 5)
            try await Task.sleep(for: .milliseconds(100))
            let start = ContinuousClock.now
            transfer.cancel()
            do { try await transfer.value; XCTFail("cancelled") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
            XCTAssertLessThan(start.duration(to: .now), .seconds(3))
            let entries = try await files.list("/")
            XCTAssertEqual(entries.count, 3)
            XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
            XCTAssertEqual(server.paths, before)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["local"])
    }

    func testACancelledCallDoesNotEndTheTransferOfAnother() async throws {
        let files = try await connected()
        let data = bytes(4 << 20)
        server.add("Data\\groß.bin", data)
        let connection = server.seen.last!.connection
        // The list is asked for in the middle of the file; its answer takes until long after it was cancelled.
        let asked = expectation(description: "asked"), begun = expectation(description: "begun")
        begun.assertForOverFulfill = false
        var slow = true
        server.on = { seen in
            if seen.command == 8 { Thread.sleep(forTimeInterval: 0.05) }
            if seen.command == 14, slow {
                slow = false
                asked.fulfill()
                Thread.sleep(forTimeInterval: 2)
            }
            return .answer
        }
        let url = folder.appendingPathComponent("groß.bin")
        let transfer = Task { try await files.download("/groß.bin", to: url) { _ in begun.fulfill() } }
        await fulfillment(of: [begun], timeout: 5)
        let list = Task { try await files.list("/") }
        await fulfillment(of: [asked], timeout: 5)
        let start = ContinuousClock.now
        list.cancel()
        do { _ = try await list.value; XCTFail("cancelled") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertLessThan(start.duration(to: .now), .seconds(1.8))
        try await transfer.value
        XCTAssertEqual(try Data(contentsOf: url), data)
        XCTAssertEqual(server.seen.last?.connection, connection)
    }

    func testClosingEndsWhatRuns() async throws {
        let files = try await connected()
        let asked = expectation(description: "asked")
        server.on = { seen in
            guard seen.command == 14 else { return .answer }
            asked.fulfill()
            return .hang
        }
        let list = Task { try await files.list("/") }
        await fulfillment(of: [asked], timeout: 5)
        files.close()
        await assertFails(.cancelled) { _ = try await list.value }
        await assertFails(.cancelled) { _ = try await files.list("/") }
    }

    // MARK: - files

    func testAFileThereAndBack() async throws {
        let files = try await connected()
        for (name, data) in [("Übung #1 100 % + 'a'.bin", bytes(5 << 20)), ("leer", Data())] {
            let numbers = Numbers()
            try await files.upload(try local(data), to: "/Büro/" + name, overwrite: false) { numbers.add($0) }
            XCTAssertEqual(server.data("Data\\Büro\\" + name), data)
            XCTAssertEqual(numbers.all.last, Int64(data.count))
            let url = folder.appendingPathComponent("back")
            try await files.download("/Büro/" + name, to: url) { _ in }
            XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: url)), SHA256.hash(data: data))
        }
        await assertFails(.notFound) { try await files.download("/fehlt", to: self.folder.appendingPathComponent("x")) { _ in } }
        await assertFails(.other) { try await files.download("/Büro", to: self.folder.appendingPathComponent("x")) { _ in } }
        await assertFails(.notFound) { try await files.upload(try self.local(Data()), to: "/fehlt/x", overwrite: false) { _ in } }
        await assertFails(.invalidName) { try await files.upload(try self.local(Data()), to: "/x.", overwrite: false) { _ in } }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("x").path))
    }

    func testAFileIsReplacedOnlyWhenAsked() async throws {
        let files = try await connected()
        let new = try local(Data("neu".utf8))
        await assertFails(.exists) { try await files.upload(new, to: "/leer.txt", overwrite: false) { _ in } }
        try await files.upload(new, to: "/LEER.txt", overwrite: true) { _ in }
        XCTAssertEqual(server.data("Data\\leer.txt"), Data("neu".utf8))
        await assertFails(.exists) { try await files.upload(new, to: "/Büro", overwrite: true) { _ in } }
        // the new one cannot take the place: the old one is back
        var renames = 0
        server.on = { seen in
            guard seen.command == 17 else { return .answer }
            renames += 1
            return renames == 2 ? .status(0xC000_0022) : .answer
        }
        await assertFails(.denied) { try await files.upload(try self.local(Data("anders".utf8)), to: "/leer.txt", overwrite: true) { _ in } }
        XCTAssertEqual(server.data("Data\\leer.txt"), Data("neu".utf8))
        XCTAssertEqual(server.paths.filter { $0.contains(".matgate") }, [])
    }

    // MARK: - an overwrite that breaks off

    /// Answers the rename of this number in its own way (a rename is one set info).
    private func atRename(_ number: Int, _ action: @escaping () -> FakeSMBServer.Action) {
        var renames = 0
        server.on = { seen in
            guard seen.command == 17 else { return .answer }
            renames += 1
            return renames == number ? action() : .answer
        }
    }

    private var hidden: [String] { server.paths.filter { $0.contains(".matgate") } }

    func testARenameWhoseAnswerIsLostIsSettled() async throws {
        var limits = SMBServer.Limits()
        limits.answer = .milliseconds(500)
        let files = try await connected("Data", limits)
        let source = try local(bytes(300_000))
        // not done, done, and no word at all; at the first and the second rename
        for number in 1...2 {
            for action in [FakeSMBServer.Action.drop, .lost, .hang] {
                server.on = { _ in .answer }
                server.add("Data\\alt.bin", Data("alt".utf8))
                atRename(number) { action }
                try await files.upload(source, to: "/alt.bin", overwrite: true) { _ in }
                XCTAssertEqual(server.data("Data\\alt.bin"), bytes(300_000), "\(number) \(action)")
                XCTAssertEqual(hidden, [], "\(number) \(action)")
            }
        }
        for (index, action) in [FakeSMBServer.Action.drop, .lost, .hang].enumerated() {
            atRename(1) { action }
            try await files.upload(source, to: "/neu\(index).bin", overwrite: false) { _ in }
            XCTAssertEqual(server.data("Data\\neu\(index).bin"), bytes(300_000), "\(action)")
            atRename(1) { action }
            try await files.move("/neu\(index).bin", to: "/da\(index).bin")
            atRename(1) { action }
            try await files.move("/da\(index).bin", to: "/DA\(index).bin")
            XCTAssertTrue(server.paths.contains("Data\\DA\(index).bin"), "\(action)")
        }
        XCTAssertEqual(hidden, [])
    }

    func testAReplacementNobodyCanEndKeepsAndNamesBothFiles() async throws {
        let source = try local(Data("neu".utf8))
        // the server is gone for good: before the first rename, after it, after the second
        for (number, action) in [(1, FakeSMBServer.Action.drop), (1, .lost), (2, .drop)] {
            server.on = { _ in .answer }
            server.add("Data\\alt.bin", Data("alt".utf8))
            let files = try await connected()
            var renames = 0
            server.on = { seen in
                if renames >= number { return .drop }
                guard seen.command == 17 else { return .answer }
                renames += 1
                return renames == number ? action : .answer
            }
            do {
                try await files.upload(source, to: "/alt.bin", overwrite: true) { _ in }
                XCTFail("no error")
            } catch let error as FileError {
                guard case .notReplaced(let old, let new)? = error.reason else { return XCTFail(error.message) }
                XCTAssertTrue(error.message.contains(old) && error.message.contains(new))
                XCTAssertEqual(server.data("Data\\" + new), Data("neu".utf8))
                let isMoved = server.data("Data\\alt.bin") == nil
                XCTAssertEqual(server.data("Data\\" + (isMoved ? old : "alt.bin")), Data("alt".utf8))
            }
            server.on = { _ in .answer }
            let again = try await connected()
            for name in hidden { try await again.delete(RemoteFile(name: "x", path: "/" + name.dropFirst(5), isFolder: false)) }
        }
    }

    func testTheOldFileComesBackOverANewConnection() async throws {
        let files = try await connected()
        server.add("Data\\alt.bin", Data("alt".utf8))
        // the new one may not take the place, and the answer to the way back gets lost
        for action in [FakeSMBServer.Action.drop, .lost] {
            var renames = 0
            server.on = { seen in
                guard seen.command == 17 else { return .answer }
                renames += 1
                return renames == 2 ? .status(0xC000_0022) : renames == 3 ? action : .answer
            }
            await assertFails(.denied) { try await files.upload(try self.local(Data("neu".utf8)), to: "/alt.bin", overwrite: true) { _ in } }
            XCTAssertEqual(server.data("Data\\alt.bin"), Data("alt".utf8))
            XCTAssertEqual(hidden, [])
        }
    }

    func testClosingDuringAnUploadLeavesNothing() async throws {
        server.add("Data\\alt.bin", Data("alt".utf8))
        let before = server.paths
        let source = try local(bytes(4 << 20))
        for (path, hangs) in [("/neu.bin", false), ("/alt.bin", false), ("/neu.bin", true), ("/alt.bin", true)] {
            server.on = { _ in .answer }
            let files = try await connected()
            let begun = expectation(description: "begun")
            var writes = 0
            server.on = { seen in
                guard seen.command == 9 else { return .answer }
                writes += 1
                if writes == 2 { begun.fulfill() }
                if hangs, writes == 2 { return .hang }
                Thread.sleep(forTimeInterval: 0.05)
                return .answer
            }
            let upload = Task { try await files.upload(source, to: path, overwrite: true) { _ in } }
            await fulfillment(of: [begun], timeout: 5)
            files.close()
            await assertFails(.cancelled) { try await upload.value }
            XCTAssertEqual(server.paths, before, "\(path) \(hangs)")
            XCTAssertEqual(server.data("Data\\alt.bin"), Data("alt".utf8))
            await assertFails(.cancelled) { _ = try await files.list("/") }
        }
    }

    func testClosingInTheMiddleOfAReplacementEndsIt() async throws {
        let source = try local(Data("neu".utf8))
        for number in 1...2 {
            for action in [FakeSMBServer.Action.answer, .drop, .lost] {
                server.on = { _ in .answer }
                server.add("Data\\alt.bin", Data("alt".utf8))
                let files = try await connected()
                atRename(number) {
                    files.close()
                    return action
                }
                try? await files.upload(source, to: "/alt.bin", overwrite: true) { _ in }
                XCTAssertEqual(server.data("Data\\alt.bin"), Data("neu".utf8), "\(number) \(action)")
                XCTAssertEqual(hidden, [], "\(number) \(action)")
                await assertFails(.cancelled) { _ = try await files.list("/") }
            }
        }
    }

    func testAFullDiskNeverCostsTheOldFile() async throws {
        let files = try await connected()
        server.add("Data\\alt.bin", Data("alt".utf8))
        let source = try local(Data("neu".utf8))
        // the neighbour is not made; not written; not finished
        for command in [5, 9, 6] {
            var isOpen = false, isFull = false
            server.on = { seen in
                if seen.command == 5 { isOpen = seen.path.contains(".matgate") }
                guard isOpen, seen.command == command, !isFull else { return .answer }
                isFull = true
                return .status(0xC000_007F)
            }
            await assertFails(.full) { try await files.upload(source, to: "/alt.bin", overwrite: true) { _ in } }
            XCTAssertEqual(server.data("Data\\alt.bin"), Data("alt".utf8), "\(command)")
            XCTAssertEqual(hidden, [], "\(command)")
        }
        // made, but the answer got lost
        var isLost = false
        server.on = { seen in
            guard seen.command == 5, seen.path.contains(".matgate"), !isLost else { return .answer }
            isLost = true
            return .lost
        }
        await assertFails(.network) { try await files.upload(source, to: "/alt.bin", overwrite: true) { _ in } }
        XCTAssertEqual(server.data("Data\\alt.bin"), Data("alt".utf8))
        XCTAssertEqual(hidden, [])
    }

    func testAnEntryThatIsAPathToAnotherFileIsNotDeleted() async throws {
        for path in ["Data\\Weg", "Data\\Weg\\sub"] { server.add(path) }
        for path in ["Data\\bleibt.txt", "Data\\Weg\\a.txt", "Data\\Weg\\sub\\b.txt"] { server.add(path, Data("x".utf8)) }
        let files = try await connected()
        let before = server.paths
        for name in ["..\\bleibt.txt", "sub\\b.txt", "sub\\\u{301}b.txt", "a.txt:strom", "../bleibt.txt"] {
            server.extraNames = [name]
            await assertFails(.invalidName) { try await files.delete(RemoteFile(name: "Weg", path: "/Weg", isFolder: true)) }
            XCTAssertEqual(server.paths, before, name)
            XCTAssertFalse(server.seen.contains { $0.command == 5 && $0.path.contains(name) }, name)
        }
        server.extraNames = []
        // a name no new file could have, but no path either: it goes with its folder
        server.add("Data\\Weg\\Icon\r", Data())
        try await files.delete(RemoteFile(name: "Weg", path: "/Weg", isFolder: true))
        XCTAssertFalse(server.paths.contains("Data\\Weg"))
    }

    func testClosingWaitsForASlowServerToRemoveTheHalfFile() async throws {
        let before = server.paths
        let source = try local(bytes(4 << 20))
        let files = try await connected()
        let begun = expectation(description: "begun")
        var writes = 0, isSlow = false
        server.on = { seen in
            if seen.command == 9 {
                writes += 1
                if writes == 2 { begun.fulfill() }
                Thread.sleep(forTimeInterval: 0.05)
            } else if seen.command == 5, writes > 0, !isSlow {
                // removing it takes longer than the upload waits for that
                isSlow = true
                Thread.sleep(forTimeInterval: 4)
            }
            return .answer
        }
        let upload = Task { try await files.upload(source, to: "/neu.bin", overwrite: true) { _ in } }
        await fulfillment(of: [begun], timeout: 5)
        files.close()
        await assertFails(.cancelled) { try await upload.value }
        for _ in 0..<50 where server.paths != before { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(isSlow)
        XCTAssertEqual(server.paths, before)
    }

    func testTheReasons() async throws {
        func reason(_ expected: FileError.Reason, line: UInt = #line, _ work: () async throws -> Void) async {
            do { try await work(); XCTFail("no error", line: line) } catch { XCTAssertEqual((error as? FileError)?.reason, expected, "\(error)", line: line) }
        }
        let files = try await connected("")
        let source = try local(Data())
        server.add("Data\\Verweis", target: "Data\\Büro")
        await reason(.betweenShares) { try await files.move("/Data/leer.txt", to: "/Zwei/leer.txt") }
        await reason(.intoItself) { try await files.move("/Data/Büro", to: "/Data/Büro/Büro") }
        await reason(.link) { try await files.move("/Data/Verweis", to: "/Data/Anders") }
        await reason(.isFolder) { try await files.upload(source, to: "/Data/Büro", overwrite: true) { _ in } }
        await reason(.isFolder) { try await files.download("/Data/Büro", to: self.folder.appendingPathComponent("x")) { _ in } }
        await reason(.localFile) { try await files.upload(self.folder.appendingPathComponent("fehlt"), to: "/Data/x", overwrite: true) { _ in } }
        for (kind, expected) in [(FakeSMBServer.Kind.smb1Answer, FileError.Reason.onlySMB1), (.smb3Only, .noCommonSMB), (.web, .noFileServer)] {
            server.kind = kind
            await reason(expected) { _ = try await self.connected() }
        }
        XCTAssertEqual(SMBStatus.error(0xC000_0043).reason, .openElsewhere)
        XCTAssertEqual(SMBStatus.error(0xC000_0101).reason, .folderNotEmpty)
        XCTAssertNil(SMBStatus.error(0xC123_4567).reason)
    }

    func testFoldersAndNames() async throws {
        let files = try await connected()
        try await files.createFolder("/Neu")
        await assertFails(.exists) { try await files.createFolder("/neu") }
        await assertFails(.exists) { try await files.createFolder("/leer.txt") }
        try await files.move("/Neu", to: "/Büro/Alt")
        try await files.move("/Büro/Alt", to: "/Büro/ALT")
        XCTAssertTrue(server.paths.contains("Data\\Büro\\ALT"))
        await assertFails(.exists) { try await files.move("/leer.txt", to: "/Büro/Alt") }
        await assertFails(.notFound) { try await files.move("/fehlt", to: "/da") }
        await assertFails(.invalidName) { try await files.move("/Büro", to: "/Büro/Büro") }
        await assertFails(.invalidName) { try await files.move("/leer.txt", to: "/a?.txt") }
        await assertFails(.invalidName) { _ = try await files.list("/../x") }
        // a decomposed name is written composed, as every other client does
        try await files.createFolder("/Gru\u{308}n")
        let names = try await files.list("/").map(\.name)
        XCTAssertTrue(names.contains { $0.utf16.elementsEqual("Gr\u{FC}n".utf16) })
    }

    func testDeletingGoesNotThroughLinks() async throws {
        server.add("Data\\Wichtig")
        server.add("Data\\Wichtig\\Brief.txt", Data("nicht löschen".utf8))
        server.add("Data\\Weg")
        server.add("Data\\Weg\\Unter")
        server.add("Data\\Weg\\Unter\\a.txt", Data("a".utf8))
        server.add("Data\\Weg\\Verweis", target: "Data\\Wichtig")
        server.add("Data\\Verweis", target: "Data\\Wichtig")
        let files = try await connected()
        let entries = try await files.list("/")
        let link = try XCTUnwrap(entries.first { $0.name == "Verweis" })
        XCTAssertTrue(link.isLink && link.isFolder)
        // a link is opened like a folder
        let through = try await files.list("/Verweis")
        XCTAssertEqual(through.map(\.name), ["Brief.txt"])
        await assertFails(.unsupported) { try await files.move("/Verweis", to: "/Anders") }
        try await files.delete(link)
        try await files.delete(try XCTUnwrap(entries.first { $0.name == "Weg" }))
        XCTAssertEqual(server.paths.filter { $0.hasPrefix("Data\\W") || $0.hasPrefix("Data\\V") }, ["Data\\Wichtig", "Data\\Wichtig\\Brief.txt"])
        await assertFails(.notFound) { try await files.delete(link) }
    }

    func testHiddenAndWriteProtected() async throws {
        server.add("Data\\desktop.ini", Data("x".utf8), attributes: 6)
        server.add("Data\\fest.txt", Data("x".utf8), attributes: 1)
        let files = try await connected()
        let entries = try await files.list("/")
        XCTAssertEqual(entries.first { $0.name == "desktop.ini" }?.isHidden, true)
        XCTAssertEqual(entries.first { $0.name == "fest.txt" }?.isHidden, false)
        await assertFails(.denied) { try await files.delete(RemoteFile(name: "fest.txt", path: "/fest.txt", isFolder: false)) }
        await assertFails(.denied) { try await files.upload(try self.local(Data()), to: "/fest.txt", overwrite: true) { _ in } }
        XCTAssertEqual(server.data("Data\\fest.txt"), Data("x".utf8))
    }

    func testManyCallsAtOnce() async throws {
        let files = try await connected("")
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<20 {
                group.addTask {
                    try await files.createFolder("/Data/Ordner \(index)")
                    _ = try await files.list(index % 2 == 0 ? "/Data" : "/Zwei")
                }
            }
            try await group.waitForAll()
        }
        let entries = try await files.list("/Data")
        XCTAssertEqual(entries.count, 22)
        XCTAssertEqual(server.sessions, 3)
    }

    func testAFolderOfTwentyThousandFiles() async throws {
        server.add("Data\\Viele")
        for index in 0..<20_000 { server.add("Data\\Viele\\Eine Datei mit Namen \(index).jpg", Data()) }
        let files = try await connected()
        let start = ContinuousClock.now
        let entries = try await files.list("/Viele")
        XCTAssertEqual(entries.count, 20_000)
        print("20000 names:", start.duration(to: .now))
    }
}
