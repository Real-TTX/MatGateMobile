import CryptoKit
import Foundation
import MatFiles
import MatRemoteCore
import Network
import XCTest
@testable import MatSMB

/// Against the Sambas of `scripts/test-samba.sh`, each with rules of its own: `MATGATE_LIVE_SMB3` = their host, `MATGATE_LIVE_FILES_PASSWORD`.
/// (The whole suite over one of them: `LiveSMBTests` with `MATGATE_LIVE_SMB_PORT`.)
final class LiveSMB3Tests: XCTestCase {
    private var host = ""
    private var password = ""

    override func setUp() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let host = environment["MATGATE_LIVE_SMB3"], !host.isEmpty, let password = environment["MATGATE_LIVE_FILES_PASSWORD"], !password.isEmpty else {
            throw XCTSkip("MATGATE_LIVE_SMB3 or MATGATE_LIVE_FILES_PASSWORD not set")
        }
        self.host = host
        self.password = password
    }

    private func session(_ port: Int, _ offer: SMBOffer = SMBOffer(), user: String = "demo") async throws -> (session: SMBSession, agreed: SMBAgreed, flags: SMBSessionFlags) {
        let stream = try await NetworkTransport.connect(host: host, port: port)
        let session = SMBSession(stream: stream, host: host, address: host, offer: offer)
        let agreed = try await session.negotiate()
        return (session, agreed, try await session.signIn(user: user, password: user == "demo" ? password : "", domain: ""))
    }

    func testWhatIsChosen() async throws {
        let rules: [(port: Int, dialect: SMBDialect, cipher: SMBCipher?, signing: SMBSigning, isDemanded: Bool)] = [
            (14860, .smb210, nil, .hmacSHA256, false), (14861, .smb300, .aes128CCM, .aesCMAC, false), (14862, .smb302, .aes128CCM, .aesCMAC, false),
            (14863, .smb311, .aes128GCM, .aesGMAC, false), (14864, .smb311, .aes128GCM, .aesGMAC, true), (14865, .smb311, .aes128GCM, .aesGMAC, false),
            (14866, .smb210, nil, .hmacSHA256, false), (14867, .smb311, nil, .aesGMAC, false), (14868, .smb311, nil, .aesCMAC, false),
            (14869, .smb311, nil, .hmacSHA256, false), (14870, .smb300, nil, .aesCMAC, false), (14871, .smb311, .aes128CCM, .aesGMAC, true),
            (14872, .smb311, .aes256CCM, .aesGMAC, true), (14873, .smb311, .aes256GCM, .aesGMAC, true),
        ]
        for rule in rules {
            let (session, agreed, flags) = try await session(rule.port)
            defer { session.disconnect() }
            XCTAssertEqual(agreed.dialect, rule.dialect, "\(rule.port)")
            XCTAssertEqual(agreed.cipher, rule.cipher, "\(rule.port)")
            XCTAssertEqual(agreed.signing, rule.signing, "\(rule.port)")
            XCTAssertEqual(session.isEncrypted, rule.cipher != nil, "\(rule.port)")
            XCTAssertEqual(flags.contains(.encryptData), rule.isDemanded, "\(rule.port)")
            _ = try await session.openShare("Data")
            let entries = try await session.list(path: "")
            XCTAssertTrue(entries.contains { $0.name == "." })
            try await session.echo()
        }
    }

    func testAShareThatDemandsEncryption() async throws {
        let (session, _, _) = try await session(14865)
        defer { session.disconnect() }
        let tree = try await session.openShare("Zweite Freigabe")
        XCTAssertTrue(tree.demandsEncryption)
        _ = try await session.list(path: "")
        // the same server without SMB 3 in the offer
        let old = SMBFileSystem(target: target(14865, "Zweite Freigabe"), limits: SMBServer.Limits(), offer: SMBOffer(dialects: [.smb202, .smb210]))
        do {
            try await old.connect(host: FakePerson())
            XCTFail("let in without encryption")
        } catch { XCTAssertEqual((error as? FileError)?.kind, .denied, "\(error)") }
    }

    func testEveryDialectWithOneServer() async throws {
        for dialect in SMBDialect.allCases {
            let (session, agreed, _) = try await session(14878, SMBOffer(dialects: [dialect]))
            XCTAssertEqual(agreed.dialect, dialect)
            _ = try await session.openShare("Data")
            _ = try await session.list(path: "")
            session.disconnect()
        }
    }

    func testAGuest() async throws {
        let files = SMBFileSystem(target: FileTarget(kind: .smb, host: host, port: 14874, userName: "guest", rootPath: "Data"))
        defer { files.close() }
        try await files.connect(host: FakePerson())
        _ = try await files.list("/")
        XCTAssertTrue(files.capabilities.unencrypted)
        // a name it does not know is no sign-in
        let other = SMBFileSystem(target: FileTarget(kind: .smb, host: host, port: 14874, userName: "tippfehler", password: "x", rootPath: "Data"))
        await assertFails(.cancelled) { try await other.connect(host: FakePerson()) }
    }

    private func target(_ port: Int, _ root: String) -> FileTarget {
        FileTarget(kind: .smb, host: host, port: port, userName: "demo", password: password, rootPath: root)
    }

    func testManySmallFiles() async throws {
        let files = SMBFileSystem(target: target(14875, "Data"))
        defer { files.close() }
        try await files.connect(host: FakePerson())
        let folder = "/viele-ä"
        try await files.createFolder(folder)
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), back = source.appendingPathExtension("back")
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: back) }
        let start = ContinuousClock.now
        for index in 0..<300 {
            try Data("Datei \(index)".utf8).write(to: source)
            try await files.upload(source, to: folder + "/Größe \(index).txt", overwrite: false) { _ in }
        }
        print("300 small files up:", start.duration(to: .now))
        let entries = try await files.list(folder)
        XCTAssertEqual(entries.count, 300)
        for index in [0, 150, 299] {
            try await files.download(folder + "/Größe \(index).txt", to: back) { _ in }
            XCTAssertEqual(try Data(contentsOf: back), Data("Datei \(index)".utf8))
        }
        try await files.delete(RemoteFile(name: "viele-ä", path: folder, isFolder: true))
    }

    /// Sambas that let a client have one and three credits: everything goes in small pieces, and still goes.
    func testAServerThatGrantsFewCredits() async throws {
        let data = bytes(2_000_000)
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), back = source.appendingPathExtension("back")
        try data.write(to: source)
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: back) }
        for port in [14879, 14895] {
            let (session, _, _) = try await session(port)
            _ = try await session.openShare("Data")
            print("long: \(port) takes \(session.maxWriteSize) bytes at once")
            XCTAssertLessThanOrEqual(session.maxWriteSize, 2 << 16)
            session.disconnect()
            let files = SMBFileSystem(target: target(port, "Data"))
            defer { files.close() }
            try await files.connect(host: FakePerson())
            try await files.createFolder("/wenig")
            for index in 0..<200 { try await files.createFolder("/wenig/Ordner mit einem langen Namen \(index)") }
            try await files.upload(source, to: "/wenig/a", overwrite: false) { _ in }
            try await files.upload(source, to: "/wenig/a", overwrite: true) { _ in }
            try await files.move("/wenig/a", to: "/wenig/b")
            try await files.download("/wenig/b", to: back) { _ in }
            XCTAssertEqual(try Data(contentsOf: back), data)
            let entries = try await files.list("/wenig")
            XCTAssertEqual(entries.count, 201)
            try await files.delete(RemoteFile(name: "wenig", path: "/wenig", isFolder: true))
        }
    }

    /// Behind the first 4 GB of a file (it has a hole, so the server stores only the end), and 20,000 requests over one connection.
    func testFarBehindInAFileAndALongSession() async throws {
        let offset: UInt64 = 5 << 30, piece = bytes(1_000_000)
        for port in [14875, 14878] {
            let (session, _, _) = try await session(port)
            defer { session.disconnect() }
            _ = try await session.openShare("Data")
            let file = try await session.create(desiredAccess: [.readData, .writeData, .delete], fileAttributes: [.normal], shareAccess: [.read, .write, .delete],
                                                createDisposition: .create, createOptions: [.nonDirectoryFile, .deleteOnClose], name: "loch.bin").id
            var done = 0
            while done < piece.count { done += try await session.write(data: piece.dropFirst(done), fileID: file, offset: offset + UInt64(done)) }
            let size = try await session.list(path: "").first { $0.name == "loch.bin" }?.size
            XCTAssertEqual(size, offset + UInt64(piece.count))
            var back = Data()
            while back.count < piece.count {
                let next = try await session.read(fileID: file, offset: offset + UInt64(back.count), length: piece.count - back.count)
                guard !next.isEmpty else { break }
                back += next
            }
            XCTAssertEqual(back, piece)
            let start = ContinuousClock.now
            for index in 0..<20_000 {
                let at = index * 40
                let next = try await session.read(fileID: file, offset: offset + UInt64(at), length: 40)
                guard next == piece[at..<at + 40] else { return XCTFail("\(port), request \(index)") }
            }
            print("long: 20000 requests to \(port) in", start.duration(to: .now))
            try await session.close(fileID: file)
        }
    }

    /// The line breaks in the middle: a download goes on over a new connection (with new keys), an upload ends and leaves nothing.
    func testADroppedConnection() async throws {
        let line = CutLine(host: host, port: 14864)
        let port = try await line.start()
        defer { line.stop() }
        var here = target(port, "Data")
        here.host = "127.0.0.1"
        let files = SMBFileSystem(target: here)
        defer { files.close() }
        try await files.connect(host: FakePerson())
        XCTAssertFalse(files.capabilities.unencrypted)
        let data = bytes(12_000_000)
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), back = source.appendingPathExtension("back")
        try data.write(to: source)
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: back) }
        try await files.upload(source, to: "/schnitt.bin", overwrite: false) { _ in }
        line.cut(after: 5_000_000)
        try await files.download("/schnitt.bin", to: back) { _ in }
        XCTAssertEqual(try Data(contentsOf: back), data)
        XCTAssertEqual(line.cuts, 1)
        line.cut(after: 5_000_000)
        await assertFails(.network) { try await files.upload(source, to: "/schnitt2.bin", overwrite: false) { _ in } }
        XCTAssertEqual(line.cuts, 2)
        let names = try await files.list("/").map(\.name)
        XCTAssertEqual(names.filter { $0.hasPrefix("schnitt") || $0.hasPrefix(".matgate") }, ["schnitt.bin"])
        try await files.delete(RemoteFile(name: "schnitt.bin", path: "/schnitt.bin", isFolder: false))
    }

    /// 130 MB there and back, over the same server and line: encrypted with either cipher, signed, and SMB 2.1 as it was before.
    func testALargeFileAndTheSpeed() async throws {
        let data = bytes(130_000_000), digest = SHA256.hash(data: data)
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), back = source.appendingPathExtension("back")
        try data.write(to: source)
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: back) }
        for round in 1...2 {
            for (port, what) in [(14875, "3.1.1, AES-128-GCM"), (14877, "3.1.1, AES-128-CCM"), (14878, "3.1.1, signed (GMAC)"), (14876, "2.1, neither")] {
                let files = SMBFileSystem(target: target(port, "Data"))
                defer { files.close() }
                try await files.connect(host: FakePerson())
                var start = ContinuousClock.now
                try await files.upload(source, to: "/groß.bin", overwrite: false) { _ in }
                let up = start.duration(to: .now)
                start = .now
                try await files.download("/groß.bin", to: back) { _ in }
                let down = start.duration(to: .now)
                XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: back)), digest, what)
                print("speed \(round), \(what): up \(Int(130 / up.seconds)) MB/s, down \(Int(130 / down.seconds)) MB/s")
                try await files.delete(RemoteFile(name: "groß.bin", path: "/groß.bin", isFolder: false))
            }
        }
    }
}

private extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}

/// Passes a connection on, and cuts it after so many bytes.
private final class CutLine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "cut-line")
    private let host: String
    private let port: Int
    private var listener: NWListener?
    private var left: Int?
    private var _cuts = 0
    var cuts: Int { queue.sync { _cuts } }

    init(host: String, port: Int) { self.host = host; self.port = port }

    func cut(after bytes: Int) { queue.sync { left = bytes } }
    func stop() { listener?.cancel() }

    func start() async throws -> Int {
        let listener = try NWListener(using: .tcp, on: .any)
        self.listener = listener
        listener.newConnectionHandler = { [self] near in
            let far = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: UInt16(port))!, using: .tcp)
            near.start(queue: queue)
            far.start(queue: queue)
            pass(near, far)
            pass(far, near)
        }
        return try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                guard case .ready = state else { return }
                listener.stateUpdateHandler = nil
                continuation.resume(returning: Int(listener.port!.rawValue))
            }
            listener.start(queue: queue)
        }
    }

    private func pass(_ from: NWConnection, _ to: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [self] data, _, isComplete, error in
            guard let data, error == nil else {
                from.cancel()
                to.cancel()
                return
            }
            if let rest = left {
                left = rest - data.count
                if rest < data.count {
                    left = nil
                    _cuts += 1
                    from.cancel()
                    to.cancel()
                    return
                }
            }
            to.send(content: data, completion: .contentProcessed { _ in if !isComplete { self.pass(from, to) } })
        }
    }
}
