import XCTest
@testable import MatGate

final class KnownHostsTests: XCTestCase {
    private func folder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MatGateTests-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private let fingerprint = "3F:A1:00:7C:" + String(repeating: "AB", count: 28)

    func testTrustOnFirstUseThenAChangeIsNoticed() {
        let hosts = KnownHosts(folder: folder())
        XCTAssertEqual(hosts.verdict(host: "PC.local", port: 3389, sha256: fingerprint), .unknown)
        hosts.trust(host: "PC.local", port: 3389, sha256: fingerprint, subject: "CN=pc")
        XCTAssertEqual(hosts.verdict(host: "pc.local", port: 3389, sha256: fingerprint.lowercased().replacingOccurrences(of: ":", with: "")), .known,
                       "the host in any case, the fingerprint with or without colons")
        XCTAssertEqual(hosts.verdict(host: "pc.local", port: 3390, sha256: fingerprint), .unknown, "another port is another host")
        let other = String(repeating: "cd", count: 32)
        XCTAssertEqual(hosts.verdict(host: "pc.local", port: 3389, sha256: other), .changed(previous: KnownHosts.normalized(fingerprint)))
    }

    func testTheFileIsReadAgainAndEntriesCanBeForgotten() {
        let place = folder()
        let hosts = KnownHosts(folder: place)
        hosts.trust(host: "fe80::1", port: 5900, sha256: fingerprint)
        hosts.trust(host: "a.local", port: 3389, sha256: fingerprint)
        let again = KnownHosts(folder: place)
        XCTAssertEqual(again.all().map(\.key), ["[fe80::1]:5900", "a.local:3389"].sorted())
        XCTAssertEqual(again.verdict(host: "[fe80::1]", port: 5900, sha256: fingerprint), .known)
        again.forget("a.local:3389")
        XCTAssertEqual(KnownHosts(folder: place).all().count, 1)
        again.forgetAll()
        XCTAssertTrue(KnownHosts(folder: place).all().isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: place.appendingPathComponent("known-hosts.json").path))
    }

    /// What is remembered of a server is shown and can be forgotten, also when nobody was asked about its certificate.
    func testAServerThatWasOnlyEncryptedCanBeForgotten() {
        let place = folder()
        let hosts = KnownHosts(folder: place)
        hosts.sawEncryption(host: "DB.local", port: 5432)
        hosts.sawEncryption(host: "b.local", port: 3306)
        hosts.trust(host: "b.local", port: 3306, sha256: fingerprint)
        XCTAssertEqual(hosts.encryptedOnly(), ["db.local:5432"], "the other one stands with its certificate")
        hosts.forget("db.local:5432")
        XCTAssertFalse(hosts.wasEncrypted(host: "db.local", port: 5432))
        XCTAssertEqual(hosts.encryptedOnly(), [])
        hosts.sawEncryption(host: "db.local", port: 5432)
        hosts.forgetAll()
        XCTAssertEqual(KnownHosts(folder: place).encryptedOnly(), [])
        XCTAssertFalse(KnownHosts(folder: place).wasEncrypted(host: "b.local", port: 3306))
    }

    func testTheFingerprintInPairs() {
        XCTAssertEqual(KnownHosts.display("3fa1007c"), "3F:A1:00:7C")
    }

    func testTheVaultKeepsAPasswordPerConnection() {
        let secrets = MemorySecrets()
        let vault = Vault(secrets: secrets)
        let id = UUID()
        XCTAssertFalse(vault.hasPassword(id))
        vault.setPassword("geheim", for: id)
        XCTAssertEqual(secrets.read("conn:" + id.uuidString.lowercased()), "geheim")
        XCTAssertEqual(vault.password(for: id), "geheim")
        vault.forget(id)
        XCTAssertNil(vault.password(for: id))
    }

    /// The keychains of MatGate never let a secret leave this device (docs/MATGATE.md › 9).
    func testTheKeychainsStayOnThisDevice() {
        XCTAssertEqual(AppGroup.vaultKeychain.service, "info.schmoldt.matgate.vault")
        XCTAssertEqual(AppGroup.vaultKeychain.accessible, .afterFirstUnlockThisDeviceOnly)
        XCTAssertEqual(AppGroup.matgateKeychain.service, "info.schmoldt.matgate.matgate")
        XCTAssertEqual(AppGroup.matgateKeychain.accessible, .afterFirstUnlockThisDeviceOnly)
        XCTAssertEqual(AppGroup.matgateKeychain.accessGroup, "group.info.schmoldt.matgate")
    }

    /// What is no SHA-256 fingerprint is never trusted and never matches: an empty one would otherwise have matched an entry that normalised to
    /// empty too.
    func testOnlyAFingerprintIsTrustedOrKnown() {
        let hosts = KnownHosts(folder: folder())
        XCTAssertFalse(hosts.trust(host: "pc.local", port: 3389, sha256: ""))
        XCTAssertFalse(hosts.trust(host: "pc.local", port: 3389, sha256: "zz:zz"))
        XCTAssertFalse(hosts.trust(host: "pc.local", port: 3389, sha256: String(repeating: "ab", count: 20)), "SHA-1 length")
        XCTAssertTrue(hosts.all().isEmpty)

        XCTAssertTrue(hosts.trust(host: "pc.local", port: 3389, sha256: fingerprint))
        XCTAssertEqual(hosts.verdict(host: "pc.local", port: 3389, sha256: ""), .changed(previous: KnownHosts.normalized(fingerprint)))
        XCTAssertEqual(hosts.verdict(host: "pc.local", port: 3389, sha256: fingerprint + "zz"), .changed(previous: KnownHosts.normalized(fingerprint)))
    }

    func testWhatAnEntrySaidOfItself() {
        let hosts = KnownHosts(folder: folder())
        XCTAssertNil(hosts.subject(host: "nas.local", port: 22, scheme: "ssh"))
        hosts.trust(host: "NAS.local", port: 22, sha256: fingerprint, subject: "RSA", scheme: "ssh")
        XCTAssertEqual(hosts.subject(host: "nas.local", port: 22, scheme: "ssh"), "RSA")
        XCTAssertNil(hosts.subject(host: "nas.local", port: 22), "a host key is no certificate")
        XCTAssertNil(hosts.subject(host: "nas.local", port: 2222, scheme: "ssh"))
        hosts.trust(host: "nas.local", port: 22, sha256: fingerprint, scheme: "ssh")
        XCTAssertNil(hosts.subject(host: "nas.local", port: 22, scheme: "ssh"), "nothing said")
    }

    /// Sessions trust certificates at the same time: every one is in the file afterwards.
    func testTrustingFromManyThreadsKeepsEveryEntry() {
        let place = folder()
        let hosts = KnownHosts(folder: place)
        DispatchQueue.concurrentPerform(iterations: 40) { index in
            hosts.trust(host: "pc\(index).local", port: 3389, sha256: fingerprint)
        }
        XCTAssertEqual(KnownHosts(folder: place).all().count, 40)
    }
}
