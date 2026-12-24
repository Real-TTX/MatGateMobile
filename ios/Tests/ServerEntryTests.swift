import XCTest
@testable import MatGate

/// The settings' one list of servers (`ServerEntry`): both parts of a server by its address.
final class ServerEntryTests: XCTestCase {
    private func matgate(_ name: String, _ url: String, version: String = "0.97.0", person: String? = "Anna") -> MatgateAccount {
        var account = MatgateAccount(name: name, serverUrl: url)
        account.lastVersion = version
        account.displayName = person ?? ""
        account.deviceId = person == nil ? nil : "device"
        return account
    }

    private func desk(_ name: String, _ url: String, kind: String, person: String? = "Anna") -> DeskAccount {
        DeskAccount(name: name, serverUrl: url, kind: kind, version: "0.9.0", displayName: person ?? "", deviceId: person == nil ? nil : "device")
    }

    func testBothPartsOfAnAddressAreOneServer() {
        let gate = matgate("Büro", "https://Gate.example.com/"), support = desk("gate.example.com", "https://gate.example.com", kind: "matgate")
        let other = desk("Support", "https://desk.example.com", kind: "matdesk")
        let servers = ServerEntry.all(matgates: [gate], desks: [other, support])
        XCTAssertEqual(servers.map(\.name), ["Büro", "Support"], "by name, the MatGate's name for both parts")
        XCTAssertEqual(servers[0].desk?.id, support.id)
        XCTAssertEqual(servers[0].people, "Anna", "the same person once")
        XCTAssertNil(servers[1].matgate)
        XCTAssertFalse(servers[1].isMatgate, "a MatDesk keeps no connections")
    }

    func testWhatAServerOffers() {
        XCTAssertTrue(ServerEntry(matgate: matgate("a", "https://a", version: "0.66.0-ci.3")).hasDesk)
        XCTAssertFalse(ServerEntry(matgate: matgate("a", "https://a", version: "0.65.2")).hasDesk, "too old for remote support")
        XCTAssertFalse(ServerEntry(matgate: matgate("a", "https://a", version: "")).hasDesk, "not known")
        let half = ServerEntry(desk: desk("a", "https://a", kind: "matgate", person: nil))
        XCTAssertTrue(half.isMatgate, "set up for remote support only: its connections are offered")
        XCTAssertFalse(half.isSignedIn)
        XCTAssertEqual(half.people, "")
        XCTAssertEqual(ServerEntry(address: "https://new.example.com").serverUrl, "https://new.example.com")
    }

    func testTheIdStaysWhenAPartComes() {
        let gate = matgate("a", "https://a.example.com")
        let before = ServerEntry.all(matgates: [gate], desks: [])[0].id
        let after = ServerEntry.all(matgates: [gate], desks: [desk("a", "https://a.example.com", kind: "matgate")])[0].id
        XCTAssertEqual(before, after)
    }
}
