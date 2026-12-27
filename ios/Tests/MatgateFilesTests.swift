import CryptoKit
import MatFiles
import XCTest
@testable import MatGate

/// The files of a Matgate (`MatgateFiles`, Matgate's `/app/api/files/{id}/…`): the requests as Matgate reads them and what its answers mean.
final class MatgateFilesTests: XCTestCase {
    private let server = URL(string: "https://gate.example.invalid")!
    private let connection = UUID(uuidString: "E2D10B3E-7236-4D0A-848C-8B4B0A18C935")!
    private var base: String { "/app/api/files/" + connection.uuidString.lowercased() }
    private let odd = "Größe #1 (50 %) + 'x' ß.txt"

    override func setUp() {
        MatgateStub.reset()
    }

    private func files() -> MatgateFiles {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MatgateStub.self]
        return MatgateFiles(server: server, token: "mgd_test", connection: connection, configuration: configuration)
    }

    private func kind(_ work: () async throws -> Void) async -> FileError.Kind? {
        do {
            try await work()
            return nil
        } catch {
            XCTAssertTrue(error is FileError || error is CancellationError, "\(error)")
            return (error as? FileError)?.kind
        }
    }

    private func json(_ request: URLRequest?) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request?.httpBody)) as? NSDictionary)
    }

    func testAListAsMatgateWritesIt() async throws {
        MatgateStub.answer("GET \(base)/list", .init(status: 200, body: #"""
        {"path":"/Größe + 1","parentPath":"/","readOnly":true,"entries":[
         {"name":"Unterordner","path":"/Größe + 1/Unterordner","isDirectory":true,"size":null,"modifiedAt":"2026-12-20T10:00:00.1234567+00:00"},
         {"name":"Größe #1 (50 %) + 'x' ß.txt","path":"/x","isDirectory":false,"size":3000000000,"modifiedAt":"2026-12-20T10:00:00+01:00"},
         {"name":"ohne.txt","path":"/ohne.txt","isDirectory":false,"size":0,"modifiedAt":null},
         {"name":"../../hinaus","path":"/hinaus","isDirectory":false,"size":1,"modifiedAt":null},
         {"name":".profile","path":"/.profile","isDirectory":false,"size":1,"modifiedAt":null}]}
        """#))
        let files = files()
        let list = try await files.list("/Größe + 1")
        XCTAssertEqual(list.map(\.name), ["Unterordner", odd, "ohne.txt", ".profile"], "a name that is a path is left out")
        XCTAssertEqual(list[0].path, "/Größe + 1/Unterordner")
        XCTAssertTrue(list[0].isFolder)
        XCTAssertNil(list[0].size)
        XCTAssertEqual(list[1].size, 3_000_000_000)
        XCTAssertEqual(try XCTUnwrap(list[1].modified).timeIntervalSince1970, 1_797_757_200, accuracy: 1)
        XCTAssertNotNil(list[0].modified)
        XCTAssertTrue(list[3].isHidden)
        XCTAssertTrue(files.capabilities.readOnly)

        let request = try XCTUnwrap(MatgateStub.requests.first)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer mgd_test")
        XCTAssertEqual(request.url?.query(percentEncoded: true), "path=/Gr%C3%B6%C3%9Fe%20%2B%201", "a plus is no space")
    }

    func testADownloadGoesIntoTheFile() async throws {
        let text = String(repeating: "Größe 0123456789 ", count: 200_000)
        MatgateStub.answer("GET \(base)/download", .init(status: 200, body: text))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let counter = ByteCounter()
        try await files().download("/" + odd, to: url) { counter.report($0) }
        XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: url)), SHA256.hash(data: Data(text.utf8)))
        XCTAssertEqual(counter.bytes, Int64(text.utf8.count))
        let query = try XCTUnwrap(MatgateStub.requests.last?.url?.query(percentEncoded: true))
        XCTAssertEqual(query.replacingOccurrences(of: "path=", with: "").removingPercentEncoding, "/" + odd)
        XCTAssertFalse(query.contains("+"))
    }

    func testAnEmptyFileAndARefusedDownload() async throws {
        MatgateStub.answer("GET \(base)/download", .init(status: 200, body: ""))
        MatgateStub.answer("GET \(base)/download", .init(status: 404, body: #"{"code":"notFound"}"#))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let files = files()
        try await files.download("/leer", to: url) { _ in }
        XCTAssertEqual(try Data(contentsOf: url), Data())
        let refused = await kind { try await files.download("/weg", to: url) { _ in } }
        XCTAssertEqual(refused, .notFound)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "no error page in the place of the file")
    }

    func testAnUploadIsMultipartWithTheFieldsBeforeTheFile() async throws {
        MatgateStub.answer("POST \(base)/upload", .init(status: 200, body: #"{"ok":true}"#))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let data = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let counter = ByteCounter()
        try await files().upload(url, to: "/Ordner/" + odd, overwrite: true) { counter.report($0) }
        XCTAssertEqual(counter.bytes, 3_000_000)

        // the stub cannot see the body of an upload from a file: its head is looked at by itself
        let request = try XCTUnwrap(MatgateStub.requests.last)
        XCTAssertTrue(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=MatGate-") == true)
        let head = String(decoding: MatgateFiles.head(folder: "/Ordner", name: odd, overwrite: false, boundary: "B"), as: UTF8.self)
        XCTAssertEqual(head, "--B\r\nContent-Disposition: form-data; name=\"path\"\r\n\r\n/Ordner\r\n"
            + "--B\r\nContent-Disposition: form-data; name=\"overwrite\"\r\n\r\nfalse\r\n"
            + "--B\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(odd)\"; "
            + "filename*=UTF-8''Gr%C3%B6%C3%9Fe%20%231%20%2850%20%25%29%20%2B%20%27x%27%20%C3%9F.txt\r\nContent-Type: application/octet-stream\r\n\r\n")
        XCTAssertTrue(String(decoding: MatgateFiles.head(folder: "/", name: "a\"b\\c", overwrite: false, boundary: "B"), as: UTF8.self).contains(#"filename="a\"b\\c""#))
    }

    func testWhatIsThereIsNotReplaced() async throws {
        MatgateStub.answer("POST \(base)/upload", .init(status: 409, body: #"{"code":"exists"}"#))
        MatgateStub.answer("POST \(base)/mkdir", .init(status: 409, body: #"{"code":"exists"}"#))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let files = files()
        let upload = await kind { try await files.upload(url, to: "/a", overwrite: false) { _ in } }
        XCTAssertEqual(upload, .exists)
        let folder = await kind { try await files.createFolder("/Ordner/Neu") }
        XCTAssertEqual(folder, .exists)
        XCTAssertEqual(try json(MatgateStub.requests.last), ["path": "/Ordner", "name": "Neu"])
    }

    func testRenameMoveCopyAndDelete() async throws {
        for name in ["rename", "move", "copy", "delete"] { MatgateStub.answer("POST \(base)/\(name)", .init(status: 200, body: #"{"ok":true}"#)) }
        let files = files()
        try await files.move("/Ordner/a.txt", to: "/Ordner/" + odd)
        XCTAssertEqual(MatgateStub.requests.last?.url?.path, base + "/rename")
        XCTAssertEqual(try json(MatgateStub.requests.last), ["path": "/Ordner/a.txt", "name": odd])
        try await files.move("/Ordner/a.txt", to: "/Ziel/a.txt")
        XCTAssertEqual(MatgateStub.requests.last?.url?.path, base + "/move")
        XCTAssertEqual(try json(MatgateStub.requests.last), ["paths": ["/Ordner/a.txt"], "destinationPath": "/Ziel"])
        try await files.copy("/Ordner/a.txt", to: "/a.txt")
        XCTAssertEqual(try json(MatgateStub.requests.last), ["paths": ["/Ordner/a.txt"], "destinationPath": "/"])
        try await files.delete(RemoteFile(name: "a", path: "/Ordner/a", isFolder: true))
        XCTAssertEqual(try json(MatgateStub.requests.last), ["paths": ["/Ordner/a"]])
    }

    /// Another folder and another name are two steps; the second refused, the first is taken back.
    func testAMoveWithANewNameIsTakenBackWhenItFails() async throws {
        MatgateStub.answer("POST \(base)/rename", .init(status: 200, body: #"{"ok":true}"#))
        MatgateStub.answer("POST \(base)/move", .init(status: 409, body: #"{"code":"exists"}"#))
        let files = files()
        let refused = await kind { try await files.move("/a.txt", to: "/Ziel/a 2.txt") }
        XCTAssertEqual(refused, .exists)
        let paths = MatgateStub.requests.map { $0.url!.lastPathComponent }
        XCTAssertEqual(paths, ["rename", "move", "rename"])
        XCTAssertEqual(try json(MatgateStub.requests[0]), ["path": "/a.txt", "name": "a 2.txt"])
        XCTAssertEqual(try json(MatgateStub.requests[1]), ["paths": ["/a 2.txt"], "destinationPath": "/Ziel"])
        XCTAssertEqual(try json(MatgateStub.requests[2]), ["path": "/a 2.txt", "name": "a.txt"])
    }

    /// "Beide behalten" found a name that is free in the target, but not where the file comes from: it goes there under a name of its own.
    func testAMoveWithANewNameThatIsTakenAtHome() async throws {
        MatgateStub.answer("POST \(base)/rename", .init(status: 409, body: #"{"code":"exists"}"#))
        MatgateStub.answer("POST \(base)/rename", .init(status: 200, body: #"{"ok":true}"#))
        MatgateStub.answer("POST \(base)/move", .init(status: 200, body: #"{"ok":true}"#))
        try await files().move("/a/x.txt", to: "/b/x 2.txt")
        XCTAssertEqual(MatgateStub.requests.map { $0.url!.lastPathComponent }, ["rename", "rename", "move", "rename"])
        let way = try XCTUnwrap(try json(MatgateStub.requests[1])["name"] as? String)
        XCTAssertTrue(way.hasPrefix("x.txt.matgate-"), "it still says what it is: " + way)
        XCTAssertEqual(try json(MatgateStub.requests[2]), ["paths": ["/a/" + way], "destinationPath": "/b"])
        XCTAssertEqual(try json(MatgateStub.requests[3]), ["path": "/b/" + way, "name": "x 2.txt"])
    }

    /// The last step refused: the file is back where it was, under its name.
    func testAMoveByANameOfItsOwnIsTakenBackStepByStep() async throws {
        for status in [409, 200, 409, 200] { MatgateStub.answer("POST \(base)/rename", .init(status: status, body: status == 200 ? "{}" : #"{"code":"exists"}"#)) }
        MatgateStub.answer("POST \(base)/move", .init(status: 200, body: "{}"))
        let files = files()
        let refused = await kind { try await files.move("/a/x.txt", to: "/b/x 2.txt") }
        XCTAssertEqual(refused, .exists)
        XCTAssertEqual(MatgateStub.requests.map { $0.url!.lastPathComponent }, ["rename", "rename", "move", "rename", "move", "rename"])
        let way = try XCTUnwrap(try json(MatgateStub.requests[1])["name"] as? String)
        XCTAssertEqual(try json(MatgateStub.requests[4]), ["paths": ["/b/" + way], "destinationPath": "/a"])
        XCTAssertEqual(try json(MatgateStub.requests[5]), ["path": "/a/" + way, "name": "x.txt"])
    }

    func testWhatMatgatesRefusalsMean() async throws {
        let answers: [(Int, String, FileError.Kind)] = [
            (401, "", .signedOut), (403, #"{"code":"readOnly"}"#, .readOnly), (403, "", .denied), (404, #"{"code":"notFound"}"#, .notFound),
            (409, #"{"code":"exists"}"#, .exists), (400, #"{"error":"Der Ordner ist gesperrt."}"#, .other), (502, "<html>", .network), (507, "", .full),
        ]
        for (status, body, expected) in answers {
            MatgateStub.reset()
            MatgateStub.answer("POST \(base)/delete", .init(status: status, body: body))
            let files = files()
            do {
                try await files.delete(RemoteFile(name: "a", path: "/a", isFolder: false))
                XCTFail("\(status) was taken for yes")
            } catch {
                XCTAssertEqual((error as? FileError)?.kind, expected, "\(status)")
                if status == 400 { XCTAssertEqual((error as? FileError)?.words, "Der Ordner ist gesperrt.") }
            }
        }
        MatgateStub.reset()
        let files = files()
        let unreachable = await kind { _ = try await files.list("/") }
        XCTAssertEqual(unreachable, .network)
        let outside = await kind { _ = try await files.list("/../etc") }
        XCTAssertEqual(outside, .invalidName)
    }

    func testCancellingEndsSoonAndTheNextCallWorks() async throws {
        MatgateStub.answer("GET \(base)/download", .init(status: 200, body: "langsam", delay: 20))
        MatgateStub.answer("GET \(base)/list", .init(status: 200, body: #"{"entries":[]}"#))
        let files = files()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let running = Task { try await files.download("/a", to: url) { _ in } }
        try await Task.sleep(nanoseconds: 300_000_000)
        let before = Date()
        running.cancel()
        do {
            try await running.value
            XCTFail("it went on")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(before), 2)
        let list = try await files.list("/")
        XCTAssertTrue(list.isEmpty)
    }

    func testClosingEndsWhatRunsAndNothingCrashesAfterwards() async throws {
        MatgateStub.answer("GET \(base)/list", .init(status: 200, body: #"{"entries":[]}"#, delay: 20))
        let files = files()
        let running = Task { try await files.list("/") }
        try await Task.sleep(nanoseconds: 300_000_000)
        files.close()
        let ended = await kind { _ = try await running.value }
        XCTAssertEqual(ended, .cancelled)
        let after = await kind { _ = try await files.list("/") }
        XCTAssertEqual(after, .cancelled)
    }
}
