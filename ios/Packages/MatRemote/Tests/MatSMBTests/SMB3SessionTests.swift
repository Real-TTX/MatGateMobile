import CryptoKit
import Foundation
import MatFiles
import MatRemoteCore
import XCTest
@testable import MatSMB

/// Whole sessions of every version against `FakeSMBServer`, and somebody in between who changes what goes over the line.
final class SMB3SessionTests: XCTestCase {
    private var server: FakeSMBServer!
    private var port = 0
    private var folder: URL!
    private var open: [SMBFileSystem] = []

    override func setUp() async throws {
        server = FakeSMBServer()
        server.add("Data")
        server.add("Data\\a.txt", Data("hallo".utf8))
        port = try await server.start()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("smb3-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for files in open { files.close() }
        open = []
        server.stop()
        try? FileManager.default.removeItem(at: folder)
    }

    private func connected(_ offer: SMBOffer = SMBOffer(), user: String = "demo", password: String = "x") async throws -> SMBFileSystem {
        let files = SMBFileSystem(target: FileTarget(kind: .smb, host: "127.0.0.1", port: port, userName: user, password: password, rootPath: "Data"),
                                  limits: SMBServer.Limits(), offer: offer)
        open.append(files)
        try await files.connect(host: FakePerson())
        return files
    }

    private struct Way { var dialect: SMBDialect; var cipher: SMBCipher?; var signing: SMBSigning }
    private var ways: [Way] {
        [Way(dialect: .smb202, signing: .hmacSHA256), Way(dialect: .smb210, signing: .hmacSHA256), Way(dialect: .smb300, signing: .aesCMAC),
         Way(dialect: .smb300, cipher: .aes128CCM, signing: .aesCMAC), Way(dialect: .smb302, signing: .aesCMAC), Way(dialect: .smb302, cipher: .aes128CCM, signing: .aesCMAC)]
            + SMBCipher.allCases.map { Way(dialect: .smb311, cipher: $0, signing: .aesGMAC) } + SMBSigning.allCases.map { Way(dialect: .smb311, signing: $0) }
    }

    private func take(_ way: Way) { server.dialect = way.dialect; server.cipher = way.cipher; server.signing = way.signing }

    func testEveryVersionCipherAndSignature() async throws {
        let data = bytes(1_500_000)
        let source = folder.appendingPathComponent("source"), back = folder.appendingPathComponent("back")
        try data.write(to: source)
        for way in ways {
            take(way)
            let files = try await connected()
            XCTAssertEqual(files.capabilities.unencrypted, way.cipher == nil, "\(way)")
            let before = server.sealed
            try await files.createFolder("/Neu")
            try await files.upload(source, to: "/Neu/groß.bin", overwrite: false) { _ in }
            try await files.upload(source, to: "/Neu/groß.bin", overwrite: true) { _ in }
            try await files.move("/Neu/groß.bin", to: "/Neu/b")
            try await files.download("/Neu/b", to: back) { _ in }
            XCTAssertEqual(try Data(contentsOf: back), data)
            let names = try await files.list("/Neu").map(\.name)
            XCTAssertEqual(names, ["b"])
            try await files.delete(RemoteFile(name: "Neu", path: "/Neu", isFolder: true))
            XCTAssertEqual(server.unprotected, [], "\(way)")
            XCTAssertEqual(server.sealed > before, way.cipher != nil, "\(way)")
        }
    }

    /// Without a demand for it SMB 2 is not signed, as ever; SMB 3 always is, or encrypted.
    func testWhatIsSignedWithoutADemand() async throws {
        server.requiresSigning = false
        for way in ways {
            take(way)
            let files = try await connected()
            let before = server.unprotected.count
            _ = try await files.list("/")
            XCTAssertEqual(server.unprotected.count > before, !way.dialect.isThree, "\(way)")
        }
    }

    // MARK: - somebody in between

    private func fails(_ reason: FileError.Reason?, _ what: String, line: UInt = #line, _ work: () async throws -> Void) async {
        do {
            try await work()
            XCTFail("no error: \(what)", line: line)
        } catch {
            XCTAssertEqual((error as? FileError)?.reason, reason, "\(what): \(error)", line: line)
        }
    }

    func testAChangedAnswerEndsTheConnection() async throws {
        for way in ways {
            take(way)
            let files = try await connected()
            for place in [0.0, 0.2, 0.5, 0.8, 1] {
                let first = server.seen.last!.connection
                var isChanged = false
                server.onTheWay = { seen, answer in
                    guard seen.command == 6, !isChanged else { return }
                    isChanged = true
                    // the mark itself is left: without it this is no answer at all
                    let index = 4 + Int(place * Double(answer.count - 5))
                    answer[index] ^= 0x10
                }
                do {
                    try await files.createFolder("/nichts/da")
                    XCTFail("no error")
                } catch {}
                // the answer to a CLOSE, changed on its way
                do {
                    _ = try await files.list("/")
                    XCTFail("\(way) \(place): taken for genuine")
                } catch {
                    XCTAssertTrue([.network, .other].contains((error as? FileError)?.kind), "\(way) \(place) \(error)")
                }
                XCTAssertTrue(isChanged)
                server.onTheWay = { _, _ in }
                let entries = try await files.list("/")
                XCTAssertEqual(entries.count, 1)
                XCTAssertNotEqual(server.seen.last?.connection, first, "a new connection")
            }
        }
    }

    /// Changes the answer to the `number`th rename.
    private func atRename(_ number: Int, _ change: @escaping (inout [UInt8]) -> Void) {
        var renames = 0, isHit = false
        server.on = { seen in
            guard seen.command == 17 else { return .answer }
            renames += 1
            isHit = renames == number
            return .answer
        }
        server.onTheWay = { _, answer in
            guard isHit else { return }
            isHit = false
            change(&answer)
        }
    }

    private var hidden: [String] { server.paths.filter { $0.contains(".matgate") } }

    /// Done, but its answer cannot be read: no "no" of the server. The mark, the length of the header, the command, the next message, the number, the
    /// signature or what is encrypted, and half an answer.
    func testAChangedAnswerToARenameIsSettled() async throws {
        let source = folder.appendingPathComponent("source")
        try Data("neu".utf8).write(to: source)
        let changes: [(String, (inout [UInt8]) -> Void)] = [0, 4, 12, 16, 20, 24, 60].map { place in ("byte \(place)", { $0[place] ^= 1 }) }
            + [("half", { $0 = Array($0.prefix(40)) }), ("nothing", { $0 = [] })]
        for way in ways {
            take(way)
            let files = try await connected()
            for (what, change) in changes {
                for number in 1...2 {
                    server.add("Data\\alt.bin", Data("alt".utf8))
                    atRename(number, change)
                    do { try await files.upload(source, to: "/alt.bin", overwrite: true) { _ in } } catch { XCTFail("\(way) \(what) \(number): \(error)") }
                    XCTAssertEqual(server.data("Data\\alt.bin"), Data("neu".utf8), "\(way) \(what) \(number)")
                    XCTAssertEqual(hidden, [], "\(way) \(what) \(number)")
                }
                atRename(1, change)
                do { try await files.move("/alt.bin", to: "/neu.bin") } catch { XCTFail("\(way) \(what): \(error)") }
                XCTAssertNotNil(server.data("Data\\neu.bin"), "\(way) \(what)")
                server.on = { _ in .answer }
                try await files.delete(RemoteFile(name: "neu.bin", path: "/neu.bin", isFolder: false))
            }
            server.onTheWay = { _, _ in }
        }
    }

    /// From the first rename on no answer can be read any more: both files stay, and the error names them.
    func testARenameNobodyCanSettleNamesBothFiles() async throws {
        let source = folder.appendingPathComponent("source")
        try Data("neu".utf8).write(to: source)
        for way in ways {
            take(way)
            server.add("Data\\alt.bin", Data("alt".utf8))
            let files = try await connected()
            var isBroken = false
            server.on = { seen in
                if seen.command == 17 { isBroken = true }
                return .answer
            }
            server.onTheWay = { _, answer in if isBroken { answer[0] ^= 1 } }
            do {
                try await files.upload(source, to: "/alt.bin", overwrite: true) { _ in }
                XCTFail("no error")
            } catch {
                if case .notReplaced(let old, let new)? = (error as? FileError)?.reason {
                    XCTAssertEqual(server.data("Data\\" + old), Data("alt".utf8), "\(way)")
                    XCTAssertEqual(server.data("Data\\" + new), Data("neu".utf8), "\(way)")
                } else { XCTFail("\(way): \(error)") }
            }
            server.on = { _ in .answer }
            server.onTheWay = { _, _ in }
            let again = try await connected()
            for name in hidden { try await again.delete(RemoteFile(name: "x", path: "/" + name.dropFirst(5), isFolder: false)) }
        }
    }

    /// The rename is done when the server says so, whatever it says of the file it closes afterwards.
    func testARenameIsDoneAlsoWhenTheCloseFails() async throws {
        let source = folder.appendingPathComponent("source")
        try Data("neu".utf8).write(to: source)
        take(ways[6])
        let files = try await connected()
        for number in 1...2 {
            server.add("Data\\alt.bin", Data("alt".utf8))
            var renames = 0, isNext = false
            server.on = { seen in
                if seen.command == 17 {
                    renames += 1
                    isNext = renames == number
                } else if seen.command == 6, isNext {
                    isNext = false
                    return .status(0xC000_007F)
                }
                return .answer
            }
            do { try await files.upload(source, to: "/alt.bin", overwrite: true) { _ in } } catch { XCTFail("\(number): \(error)") }
            XCTAssertEqual(server.data("Data\\alt.bin"), Data("neu".utf8), "\(number)")
            XCTAssertEqual(hidden, [], "\(number)")
        }
    }

    /// The neighbour of an upload was made, only the answer could not be read.
    func testAChangedAnswerToACreateLeavesNothing() async throws {
        let source = folder.appendingPathComponent("source")
        try Data("neu".utf8).write(to: source)
        for way in ways {
            take(way)
            let files = try await connected()
            for place in [0, 24] {
                var isHit = false, isDone = false
                server.on = { seen in
                    if seen.command == 5, seen.path.contains(".matgate"), !isDone { isHit = true }
                    return .answer
                }
                server.onTheWay = { _, answer in
                    guard isHit, !isDone else { return }
                    isDone = true
                    answer[place] ^= 1
                }
                do {
                    try await files.upload(source, to: "/a.txt", overwrite: true) { _ in }
                    XCTFail("no error")
                } catch {}
                XCTAssertEqual(server.data("Data\\a.txt"), Data("hallo".utf8), "\(way) \(place)")
                XCTAssertEqual(hidden, [], "\(way) \(place)")
            }
            server.on = { _ in .answer }
            server.onTheWay = { _, _ in }
        }
    }

    /// Servers may keep a client short, down to one credit: then everything goes one by one.
    func testAServerThatGrantsFewCredits() async throws {
        let data = bytes(400_000)
        let source = folder.appendingPathComponent("source"), back = folder.appendingPathComponent("back")
        try data.write(to: source)
        for way in ways {
            take(way)
            for grant in [1, 2, 3, 5, 17] {
                server.grant = grant
                do {
                    let files = try await connected()
                    try await files.createFolder("/Neu")
                    try await files.upload(source, to: "/Neu/a", overwrite: false) { _ in }
                    try await files.upload(source, to: "/Neu/a", overwrite: true) { _ in }
                    try await files.move("/Neu/a", to: "/Neu/b")
                    await assertFails(.notFound) { try await files.move("/Neu/a", to: "/Neu/c") }
                    await assertFails(.notFound) { _ = try await files.list("/fehlt") }
                    try await files.download("/Neu/b", to: back) { _ in }
                    XCTAssertEqual(try Data(contentsOf: back), data, "\(way) \(grant)")
                    let names = try await files.list("/Neu").map(\.name)
                    XCTAssertEqual(names, ["b"], "\(way) \(grant)")
                    try await files.delete(RemoteFile(name: "Neu", path: "/Neu", isFolder: true))
                } catch { XCTFail("\(way) \(grant): \(error)") }
                XCTAssertEqual(server.overdrawn, 0, "\(way) \(grant)")
            }
            server.grant = 256
        }
    }

    func testAnUnprotectedAnswerEndsTheConnection() async throws {
        for way in ways {
            take(way)
            let files = try await connected()
            server.forgetsToProtect = { $0.command == 14 }
            await fails(.notGenuine, "\(way)") { _ = try await files.list("/") }
            server.forgetsToProtect = { _ in false }
            _ = try await files.list("/")
            // so does an error nobody may invent
            server.forgetsToProtect = { $0.command == 5 }
            server.on = { $0.command == 5 ? .status(0xC000_0034) : .answer }
            await fails(.notGenuine, "\(way) error") { _ = try await files.list("/") }
            server.forgetsToProtect = { _ in false }
            server.on = { _ in .answer }
        }
    }

    /// A server that forgot the session cannot sign that any more: a new connection does it.
    func testAForgottenSessionIsSignedInAgain() async throws {
        for way in ways {
            take(way)
            let files = try await connected()
            let first = server.seen.last!.connection
            server.on = { $0.connection == first ? .status(0xC000_0203) : .answer }
            server.forgetsToProtect = { $0.connection == first }
            let entries = try await files.list("/")
            XCTAssertEqual(entries.count, 1, "\(way)")
            server.on = { _ in .answer }
            server.forgetsToProtect = { _ in false }
        }
    }

    /// Somebody struck SMB 3 out of the offer, or the encryption out of the answer: the question afterwards brings it to light.
    func testADowngradeIsNoticed() async throws {
        for way in ways where way.dialect != .smb311 {
            take(way)
            server.validation = le(0x44, 4) + [UInt8](repeating: 7, count: 16) + le(3, 2) + le(0x0302 + (way.dialect == .smb302 ? 15 : 0), 2)
            await fails(.notGenuine, "\(way)") { _ = try await self.connected() }
            server.validation = nil
            server.forgetsToProtect = { $0.command == 11 }
            await fails(.notGenuine, "\(way), not signed") { _ = try await self.connected() }
            // an older server that does not know the question says so with its signature
            server.validation = []
            await fails(.notGenuine, "\(way), unknown and not signed") { _ = try await self.connected() }
            server.forgetsToProtect = { _ in false }
            _ = try await connected()
            server.validation = nil
        }
        // who offers no SMB 3 has nothing to ask
        server.dialect = .smb210
        server.cipher = nil
        server.validation = [1]
        _ = try await connected(SMBOffer(dialects: [.smb202, .smb210]))
    }

    func testAChangedNegotiationOf311() async throws {
        for way in ways where way.dialect == .smb311 {
            take(way)
            // the salt of the hash, and what is reserved in the challenge: nothing a client would notice by itself
            for (command, place) in [(0, 145), (1, 104)] {
                server.onTheWay = { seen, answer in if seen.command == command, answer.count > place, answer.count > 100 { answer[place] ^= 1 } }
                await fails(.notGenuine, "\(way) \(command)") { _ = try await self.connected() }
            }
            server.onTheWay = { _, _ in }
            server.forgetsToProtect = { $0.command == 1 }
            await fails(.notGenuine, "\(way): the last answer of the sign-in has no signature") { _ = try await self.connected() }
            server.forgetsToProtect = { _ in false }
        }
    }

    /// "You are a guest" would switch every signature off.
    func testNobodyIsMadeAGuestUnasked() async throws {
        for way in ways {
            take(way)
            for flag: UInt8 in [1, 2] {
                server.onTheWay = { seen, answer in if seen.command == 1, answer.count < 100 { answer[66] = flag } }
                await assertFails(.cancelled) { _ = try await self.connected() } // asked for another name
            }
            server.onTheWay = { _, _ in }
        }
    }

    func testAGuestIsNotProtectedAndSaysSo() async throws {
        for way in ways {
            take(way)
            server.sessionFlags = 1
            let files = try await connected(user: "guest", password: "")
            XCTAssertTrue(files.capabilities.unencrypted)
            _ = try await files.list("/")
            // where encryption is demanded, a guest stays outside
            server.shareFlags = 0x8000
            await fails(.noCommonSMB, "\(way)") { _ = try await self.connected(user: "guest", password: "") }
            server.shareFlags = 0
        }
    }

    func testEncryptionDemandedByTheServerOrTheShare() async throws {
        for way in ways {
            take(way)
            for (session, share) in [(UInt16(4), UInt32(0)), (0, 0x8000)] {
                server.sessionFlags = session
                server.shareFlags = share
                if way.cipher != nil {
                    let files = try await connected()
                    XCTAssertFalse(files.capabilities.unencrypted)
                } else {
                    await fails(.noCommonSMB, "\(way)") { _ = try await self.connected() }
                }
            }
            server.sessionFlags = 0
            server.shareFlags = 0
        }
    }

    /// Whatever comes instead of an answer: an error, never a crash and never a wait without end.
    func testGarbageInsteadOfAnAnswer() async throws {
        var generator = SystemRandomNumberGenerator()
        for way in ways {
            take(way)
            for round in 0..<30 {
                var count = 0
                let hit = round % 8
                server.onTheWay = { _, answer in
                    count += 1
                    guard count == hit + 1 else { return }
                    switch round % 3 {
                    case 0: answer = (0..<Int.random(in: 0...200, using: &generator)).map { _ in .random(in: 0...255, using: &generator) }
                    case 1: answer = Array(answer.prefix(Int.random(in: 0..<answer.count, using: &generator)))
                    default: for _ in 0..<5 { answer[Int.random(in: answer.indices, using: &generator)] = .random(in: 0...255, using: &generator) }
                    }
                }
                do {
                    let files = try await connected()
                    _ = try await files.list("/")
                } catch { XCTAssertTrue(error is FileError || error is CancellationError, "\(error)") }
                for files in open { files.close() }
                open = []
            }
            server.onTheWay = { _, _ in }
        }
    }
}
