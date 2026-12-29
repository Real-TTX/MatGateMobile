@testable import MatGate
import XCTest

/// What the widgets show and what a tap on them opens.
@MainActor
final class WidgetTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func connection(_ name: String, _ kind: RemoteProtocol = .rdp, favorite: Bool = false, used: TimeInterval? = nil) -> RemoteConnection {
        var connection = RemoteConnection()
        connection.id = UUID()
        connection.name = name
        connection.protocolKind = kind
        connection.host = "192.0.2.17"
        connection.userName = "anna"
        connection.isFavorite = favorite
        connection.lastUsed = used.map { NetDate(Date().addingTimeInterval(-$0)) }
        return connection
    }

    private func model(_ connections: [RemoteConnection]) async throws -> AppModel {
        let model = AppModel(folder: folder, accountSecrets: MemorySecrets(), vaultSecrets: MemorySecrets(), temporary: true, started: true)
        var data = LibraryData()
        data.connections = connections
        try await model.library.replace(data)
        return model
    }

    func testFavouritesThenTheLastUsedThenTheOthers() async throws {
        let model = try await model([connection("Zuletzt B", .ssh, used: 500), connection("Nie benutzt", .vnc), connection("Favorit B", favorite: true, used: 9000),
                                     connection("Zuletzt A", used: 60), connection("Favorit A", .smb, favorite: true), connection("Etwas anderes", .other("Rlogin"), favorite: true)])
        await model.load()
        let board = ConnectionBoard(model)
        XCTAssertEqual(board.items.map(\.name), ["Favorit A", "Favorit B", "Zuletzt A", "Zuletzt B", "Nie benutzt"], "what MatGate does not open is left out")
    }

    func testTheFileHasNamesOnlyAndIsWrittenOnce() async throws {
        let model = try await model([connection("Büro", favorite: true)])
        await model.load()
        let file = folder.appendingPathComponent("widget.json"), board = ConnectionBoard(model)
        XCTAssertTrue(board.write(to: file))
        XCTAssertFalse(board.write(to: file), "nothing changed: the widgets stay as they are")
        XCTAssertEqual(ConnectionBoard.read(from: file), board)
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(text.contains("192.0.2.17") || text.contains("anna"))
    }

    func testTheAddressOfATap() {
        let item = ConnectionBoard.Item(id: "matgate:a:b", name: "x", kind: .rdp)
        XCTAssertEqual(ConnectionBoard.id(in: item.url), item.id)
        XCTAssertNil(ConnectionBoard.id(in: URL(string: "matgate://delete?id=1")!))
        XCTAssertNil(ConnectionBoard.id(in: URL(string: "https://open?id=1")!))
    }

    /// Started by the tap: the library is read first. An id that is not there opens nothing.
    func testATapOpensTheFilesOfTheConnection() async throws {
        let files = connection("Ablage", .smb), window = FilesWindow()
        let model = try await model([files])
        await model.follow(ConnectionBoard.Item(id: "local:" + UUID().uuidString.lowercased(), name: "", kind: .smb).url, in: window)
        XCTAssertNil(window.target)
        await model.follow(ConnectionBoard.Item(id: "local:" + files.id.uuidString.lowercased(), name: "", kind: .smb).url, in: window)
        XCTAssertEqual(window.target?.source, .local(files.id))
        window.close()
    }

    /// A tap neither stops a statement nor loads anew what is open.
    func testATapLeavesARunningStatementAlone() async throws {
        let database = connection("Lager", .postgres), files = connection("Ablage", .smb), window = FilesWindow()
        let model = try await model([database, files])
        await model.load()
        let toFiles = ConnectionBoard.Item(id: ConnectionEntry.local(files).id, name: "", kind: .smb).url
        await model.follow(ConnectionBoard.Item(id: ConnectionEntry.local(database).id, name: "", kind: .postgres).url, in: window)
        let target = try XCTUnwrap(model.browsing)
        let browser = await model.databaseBrowser(for: target)
        let own = try XCTUnwrap(browser?.own)
        // nobody answers at this address: the statement waits
        let statement = Task { _ = try? await own.query("SELECT 1", database: "lager", queryId: "q", login: nil) }
        for _ in 0..<100 where !model.runsStatement { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(model.runsStatement)
        await model.follow(toFiles, in: window)
        XCTAssertEqual(model.browsing?.id, target.id)
        XCTAssertNil(window.target)
        model.browsing = nil
        await statement.value
        await model.follow(toFiles, in: window)
        XCTAssertEqual(window.target?.source, .local(files.id), "nothing runs any more")
        window.close()
    }
}
