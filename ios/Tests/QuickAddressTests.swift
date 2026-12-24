import XCTest
@testable import MatGate

/// Home's field: an address as people type it, and what it finds.
final class QuickAddressTests: XCTestCase {
    private func read(_ text: String) -> QuickAddress? { QuickAddress(text) }

    func testAddresses() {
        XCTAssertEqual(read("ts01"), QuickAddress(host: "ts01"))
        XCTAssertEqual(read(" 10.0.0.5 "), QuickAddress(host: "10.0.0.5"))
        XCTAssertEqual(read("rdp://ts01:3390"), QuickAddress(host: "ts01", kind: .rdp, port: 3390))
        XCTAssertEqual(read("ssh root@web01"), QuickAddress(host: "web01", kind: .ssh, user: "root"))
        XCTAssertEqual(read("root@web01"), QuickAddress(host: "web01", kind: .ssh, user: "root"), "a user stands for SSH")
        XCTAssertEqual(read("10.0.0.5:22"), QuickAddress(host: "10.0.0.5", kind: .ssh, port: 22), "the port stands for the kind")
        XCTAssertEqual(read("10.0.0.5:5901"), QuickAddress(host: "10.0.0.5", kind: .vnc, port: 5901))
        XCTAssertEqual(read("10.0.0.5:3390"), QuickAddress(host: "10.0.0.5", port: 3390))
        XCTAssertEqual(read("[fe80::1]:5900"), QuickAddress(host: "fe80::1", kind: .vnc, port: 5900))
        XCTAssertEqual(read("fe80::1"), QuickAddress(host: "fe80::1"))
        XCTAssertEqual(read("vnc://pi.local/"), QuickAddress(host: "pi.local", kind: .vnc))
    }

    func testNoAddresses() {
        for text in ["", "  ", "two words", "https://nas.local/", "ts01:99999", "ts01:abc", "a b c", "ssh ", "rdp://", "hallo!"] {
            XCTAssertNil(read(text), text)
        }
        XCTAssertTrue(QuickAddress.looksLikeAddress("10.0.0.5"))
        XCTAssertTrue(QuickAddress.looksLikeAddress("rdp ts01"))
        XCTAssertFalse(QuickAddress.looksLikeAddress("Büro"))
        XCTAssertFalse(QuickAddress.looksLikeAddress("Kunde Müller"))
    }

    func testTheConnectionOfAnAddress() {
        let connection = QuickAddress(host: "ts01", port: 3389, user: "anna").connection(as: .rdp)
        XCTAssertEqual(connection.port, 0, "the default port is none")
        XCTAssertEqual(connection.userName, "anna")
        XCTAssertFalse(connection.ignoreCertificate, "the certificate is checked")
        XCTAssertEqual(QuickAddress(host: "ts01", port: 3390).connection(as: .rdp).port, 3390)
    }

    private func tree(_ term: String) -> LibraryTree {
        var data = LibraryData()
        for (name, host) in [("Terminalserver", "10.0.0.50"), ("Archiv", "archiv.local"), ("Server Archiv", "10.0.0.7")] {
            var connection = RemoteConnection()
            connection.name = name
            connection.host = host
            data.connections.append(connection)
        }
        return LibraryTree(library: data, accounts: [], matgate: [:], search: term)
    }

    private func hits(_ term: String) -> [String] { HomeHit.all(for: term, in: tree(term)).map { $0.isAddress ? $0.kind.label : $0.title } }

    func testWhatTheFieldFinds() {
        XCTAssertEqual(hits("archiv"), ["Archiv", "Server Archiv"], "the name itself comes first, and a word is no address")
        XCTAssertEqual(hits("10.0.0.5"), ["RDP", "Terminalserver", "SSH", "VNC"], "“Return” must not open the 10.0.0.50 of the list")
        XCTAssertEqual(hits("10.0.0.50"), ["Terminalserver", "RDP", "SSH", "VNC"], "the saved one is at exactly this address")
        XCTAssertEqual(hits("neuer-rechner"), ["RDP", "SSH", "VNC"], "nothing saved: it may be a computer's name")
        XCTAssertEqual(hits("root@web01"), ["SSH"])
        XCTAssertEqual(hits("gibt es nicht"), [])
    }

    @MainActor
    func testTheSameAddressShowsTheSessionThatRuns() {
        let model = AppModel(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), accountSecrets: MemorySecrets(),
                             vaultSecrets: MemorySecrets(), temporary: true, started: true)
        let address = QuickAddress(host: "127.0.0.1", port: 1)
        model.connect(to: address, as: .vnc)
        model.connect(to: address, as: .vnc)
        XCTAssertEqual(model.sessions.sessions.count, 1)
        let target = model.sessions.sessions[0].target
        XCTAssertEqual(target.quick, true, "nothing of it is kept")
        XCTAssertEqual(target.connectionID.flatMap(model.connection)?.host, "127.0.0.1")
        XCTAssertTrue(model.data.connections.isEmpty, "it is in no list")
        model.sessions.close(target.id)
    }

    func testFoldedGroups() {
        let folded = Folded.toggled("b", in: Folded.toggled("a", in: ""))
        XCTAssertTrue(Folded.contains("a", in: folded))
        XCTAssertFalse(Folded.contains("", in: folded))
        XCTAssertFalse(Folded.contains("a", in: Folded.toggled("a", in: folded)))
    }
}
