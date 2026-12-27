import MatKit
import XCTest
@testable import MatGate

/// Changing connections on a real TEST Matgate from 0.103 on (`MATGATE_SERVER` + `MATGATE_TOKEN` as for `LiveMatgateAPITests`; skipped without): every kind
/// comes back as it was sent, password and key are set, kept and removed, and what is refused names its field.
final class LiveMatgateEditTests: XCTestCase {
    private let secret = "Pa55 wort-äöü "

    private func signedIn() async throws -> (accounts: MatgateAccounts, id: UUID) {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MATGATE_SERVER"], let server = MatServer.normalize(address), let token = environment["MATGATE_TOKEN"], !token.isEmpty else {
            throw XCTSkip("no test MatGate (MATGATE_SERVER + MATGATE_TOKEN)")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MatGateLiveEdit-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let accounts = MatgateAccounts(folder: folder, secrets: MemorySecrets())
        let account = try await accounts.signIn(server: server, token: token, accountName: nil, version: "")
        _ = try await accounts.refresh(account.id)
        return (accounts, account.id)
    }

    private func item(_ name: String, _ accounts: MatgateAccounts, _ id: UUID) async throws -> MatgateConnectionItem {
        let library = try await accounts.refresh(id)
        return try XCTUnwrap(library.connections.first { $0.name == name }, name)
    }

    func testEveryKindComesBackAsItWasSent() async throws {
        let (accounts, id) = try await signedIn()
        for kind: RemoteProtocol in [.rdp, .vnc, .ssh, .sftp, .ftp, .smb, .webdav, .website] + RemoteProtocol.databases {
            var draft = MatgateDraft()
            draft.name = "Live \(kind.matgateName) \(UUID().uuidString.prefix(6))"
            draft.kind = kind
            draft.folder = "Live/Äpfel"
            draft.notes = "Zeile 1\nZeile 2"
            draft.ignoreCertificate = MatgateDraft.ignoresCertificate(kind)
            draft.password = secret
            if kind.isWebsite { draft.url = "https://intranet.example.com/a" } else { draft.host = "host.example.com"; draft.port = "4711" }
            if kind.hasUser { draft.userName = "anna" }
            if kind.isFiles { draft.rootPath = "/daten" }
            if kind.isDatabase { draft.database = "shop" }
            try await accounts.save(draft.change(from: nil, login: true), as: nil, on: id)

            let made = try await item(draft.name, accounts, id)
            var expected = draft
            expected.password = ""
            var back = MatgateDraft(made)
            if kind.isWebsite { back.host = ""; back.port = "" }
            // where there is no certificate the switch is not sent and stays as Matgate has it
            if !kind.hasCertificate { back.ignoreCertificate = expected.ignoreCertificate }
            XCTAssertEqual(back, expected, kind.matgateName)
            XCTAssertTrue(made.hasPassword, kind.matgateName)
            try await accounts.delete(made.id, on: id)
            let after = try await accounts.refresh(id)
            XCTAssertFalse(after.connections.contains { $0.id == made.id }, kind.matgateName)
        }
    }

    func testPasswordAndKeyAreSetKeptAndRemoved() async throws {
        let (accounts, id) = try await signedIn()
        var draft = MatgateDraft()
        draft.name = "Live login \(UUID().uuidString.prefix(6))"
        draft.kind = .ssh
        draft.host = "host.example.com"
        draft.password = secret
        draft.key = .set("-----BEGIN OPENSSH PRIVATE KEY-----\nbm90IGEgcmVhbCBrZXk=\n-----END OPENSSH PRIVATE KEY-----\n")
        try await accounts.save(draft.change(from: nil, login: true), as: nil, on: id)
        var made = try await item(draft.name, accounts, id)
        XCTAssertTrue(made.hasPassword && made.hasPrivateKey && made.hasStoredLogin)

        var renamed = MatgateDraft(made)
        renamed.name += " neu"
        renamed.folder = "Live/Anders"
        try await accounts.save(renamed.change(from: made, login: true), as: made.id, on: id)
        made = try await item(renamed.name, accounts, id)
        XCTAssertEqual(made.folder, "Live/Anders")
        XCTAssertEqual(made.host, "host.example.com")
        XCTAssertTrue(made.hasPassword && made.hasPrivateKey, "an ordinary change keeps the login")

        var without = MatgateDraft(made)
        without.removesPassword = true
        without.key = .remove
        try await accounts.save(without.change(from: made, login: true), as: made.id, on: id)
        made = try await item(renamed.name, accounts, id)
        XCTAssertFalse(made.hasPassword || made.hasPrivateKey || made.hasStoredLogin)
        try await accounts.delete(made.id, on: id)
    }

    func testWhatIsRefusedNamesItsField() async throws {
        let (accounts, id) = try await signedIn()
        func refused(_ change: MatgateConnectionChange) async -> MatgateRefusal? {
            do { try await accounts.save(change, as: nil, on: id); return nil } catch { return error as? MatgateRefusal }
        }
        let noName = await refused(MatgateConnectionChange(protocolName: "rdp", host: "a"))
        XCTAssertEqual(noName, MatgateRefusal(status: 400, code: "required", field: "name"))
        let noHost = await refused(MatgateConnectionChange(name: "a", protocolName: "rdp"))
        XCTAssertEqual(noHost, MatgateRefusal(status: 400, code: "required", field: "host"))
        let badKey = await refused(MatgateConnectionChange(name: "a", protocolName: "ssh", host: "a", privateKey: "no key"))
        XCTAssertEqual(badKey, MatgateRefusal(status: 400, code: "invalid", field: "privateKey"))
        let long = await refused(MatgateConnectionChange(name: "a", protocolName: "ssh", host: "a", password: String(repeating: "x", count: 1025)))
        XCTAssertEqual(long, MatgateRefusal(status: 400, code: "too_long", field: "password"))
    }
}
