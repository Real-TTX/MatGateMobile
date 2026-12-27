@testable import MatFiles
import MatRemoteCore
import XCTest

/// The file system against a server that plays its part (`WebDAVTestServer`).
final class WebDAVFileSystemTests: XCTestCase {
    typealias Request = WebDAVTestServer.Request
    typealias Reply = WebDAVTestServer.Reply

    /// A multistatus of these hrefs: with a slash at the end a folder, else a file of one byte.
    static func status(_ hrefs: String...) -> Reply {
        .xml("<d:multistatus xmlns:d=\"DAV:\">" + hrefs.map {
            "<d:response><d:href>\($0)</d:href><d:propstat><d:prop>" + ($0.hasSuffix("/") ? "<d:resourcetype><d:collection/></d:resourcetype>"
                : "<d:resourcetype/><d:getcontentlength>1</d:getcontentlength>") + "</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>"
        }.joined() + "</d:multistatus>")
    }

    private func connected(_ host: WebDAVTestHost = WebDAVTestHost(), user: String = "", password: String = "", path: String = "",
                           _ handler: @escaping @Sendable (Request) -> Reply) async throws -> (WebDAVFileSystem, WebDAVTestServer) {
        let server = try WebDAVTestServer(handler)
        let files = WebDAVFileSystem(target: FileTarget(kind: .webdav, host: server.address + path, userName: user, password: password))
        addTeardownBlock { files.close(); server.stop() }
        try await files.connect(host: host)
        return (files, server)
    }

    /// The root is there, everything else as `handler` says (nil: 404).
    private func simple(_ handler: @escaping @Sendable (Request) -> Reply?) async throws -> (WebDAVFileSystem, WebDAVTestServer) {
        try await connected { request in
            if let reply = handler(request) { return reply }
            return request.method == "PROPFIND" && request.path == "/" ? Self.status("/") : .answer(404)
        }
    }

    func testListing() async throws {
        let (files, server) = try await connected { _ in Self.status("/", "/a%2Bb/", "http://127.0.0.1/%C3%BC.txt", "/.x") }
        XCTAssertTrue(files.capabilities.unencrypted)
        let list = try await files.list("/")
        XCTAssertEqual(list.map(\.path), ["/a+b", "/ü.txt", "/.x"])
        XCTAssertEqual(list.map(\.isFolder), [true, false, false])
        XCTAssertEqual(list.map(\.isHidden), [false, false, true])
        XCTAssertEqual(list.map(\.size), [nil, 1, 1])
        let request = try XCTUnwrap(server.requests.last)
        XCTAssertEqual(request.method, "PROPFIND")
        XCTAssertEqual(request.header("Depth"), "1")
        XCTAssertEqual(request.body, WebDAVMultistatus.request)
        XCTAssertNil(request.header("Authorization"))
        XCTAssertNil(request.header("Cookie"))
    }

    // MARK: Signing in

    func testBasicOnlyAfterTheServerAskedAndThenAtOnce() async throws {
        let expected = "Basic " + Data("dému:pä:ss".utf8).base64EncodedString()
        let host = WebDAVTestHost()
        let (files, server) = try await connected(host, user: "dému", password: "pä:ss") {
            $0.header("Authorization") == expected ? Self.status("/") : .unauthorized
        }
        _ = try await files.list("/")
        XCTAssertEqual(server.requests.map { $0.header("Authorization") }, [nil, expected, expected])
        XCTAssertTrue(host.requests.isEmpty)
    }

    func testAWrongPasswordIsAskedForAgain() async throws {
        let expected = "Basic " + Data("demo:right".utf8).base64EncodedString()
        let host = WebDAVTestHost([Credentials(userName: "", password: "no"), Credentials(userName: "demo", password: "right")])
        _ = try await connected(host, user: "demo", password: "old") { $0.header("Authorization") == expected ? Self.status("/") : .unauthorized }
        XCTAssertEqual(host.requests, Array(repeating: CredentialRequest(need: [.username, .password], userName: "demo", failed: true), count: 2))
    }

    func testThreeTriesAndNoMore() async throws {
        let host = WebDAVTestHost(Array(repeating: Credentials(userName: "demo", password: "no"), count: 9))
        await assertWebDAVError(.signIn) { try await self.connected(host, user: "demo") { _ in .unauthorized } }
        XCTAssertEqual(host.requests.count, 3)
        XCTAssertEqual(host.requests.first, CredentialRequest(need: [.password], userName: "demo", failed: false))
        await assertWebDAVError(.cancelled) { try await self.connected { _ in .unauthorized } }
        await assertWebDAVError(.unsupported, "negotiate", reason: .signInMethod) { try await self.connected { _ in .answer(401, ["WWW-Authenticate": "Negotiate"]) } }
    }

    func testDigest() async throws {
        let host = WebDAVTestHost([Credentials(userName: "demo", password: "x")])
        // the nonce is good for four requests
        let used = WebDAVBytes()
        let (files, server) = try await connected(host) { request in
            let nonce = "n\(used.values.count / 4)"
            guard let sent = request.header("Authorization"), sent.contains("nonce=\"\(nonce)\""), sent.contains("username=\"demo\""),
                  sent.contains("uri=\"\(request.path)\"") else {
                return .answer(401, ["WWW-Authenticate": "Digest realm=\"r\", nonce=\"\(nonce)\", qop=\"auth\", algorithm=MD5"])
            }
            used.add(1)
            return request.path == "/" ? Self.status("/") : .answer(request.method == "PUT" ? 201 : 404)
        }
        _ = try await files.list("/")
        // later requests are signed at once: the bytes of an upload go only one time
        let url = try WebDAVFiles.make(WebDAVFiles.random(1_000_000))
        defer { try? FileManager.default.removeItem(at: url) }
        try await files.upload(url, to: "/ä/b +.bin", overwrite: false) { _ in }
        XCTAssertEqual(server.requests.filter { $0.method == "PUT" }.count, 1)
        XCTAssertFalse(server.requests.contains { $0.header("Authorization")?.hasPrefix("Basic") == true })
        XCTAssertEqual(server.requests.filter { $0.header("Authorization") == nil }.count, 1)
        for _ in 0..<6 { _ = try await files.list("/") }
        // refused: the same password is not sent a second time, and never as Basic
        let refusing = WebDAVTestHost()
        let log = WebDAVBytes()
        await assertWebDAVError(.cancelled) {
            try await self.connected(refusing, user: "demo", password: "x") {
                if let sent = $0.header("Authorization") { log.add(sent.hasPrefix("Digest ") ? 1 : 100) }
                return .answer(401, ["WWW-Authenticate": "Digest realm=\"r\", nonce=\"abc\", qop=\"auth\", Basic realm=\"r\""])
            }
        }
        XCTAssertEqual(log.values, [1])
        XCTAssertEqual(refusing.requests.map(\.failed), [true])
    }

    /// Anybody may read, writing wants the password – and what comes with a wrong one is refused, reading too.
    private func readable(_ log: WebDAVBytes = WebDAVBytes()) -> @Sendable (Request) -> Reply {
        let expected = "Basic " + Data("demo:right".utf8).base64EncodedString()
        return { request in
            let sent = request.header("Authorization")
            if sent.map({ $0 != expected }) ?? (request.method != "PROPFIND") { return .unauthorized }
            if request.method == "PROPFIND" { return request.path == "/" ? Self.status("/") : .answer(404) }
            log.add(Int64(request.body.count))
            return .answer(201)
        }
    }

    func testAPasswordOnlyForWritingIsAskedForThen() async throws {
        let wrong = Credentials(userName: "demo", password: "no"), right = Credentials(userName: "demo", password: "right")
        let log = WebDAVBytes()
        let host = WebDAVTestHost([wrong, right])
        let (files, _) = try await connected(host, user: "demo", readable(log))
        XCTAssertTrue(host.requests.isEmpty, "nobody asks for reading")
        let url = try WebDAVFiles.make(WebDAVFiles.random(1_000_000))
        defer { try? FileManager.default.removeItem(at: url) }
        try await files.upload(url, to: "/a", overwrite: false) { _ in }
        XCTAssertEqual(log.values, [1_000_000])
        XCTAssertEqual(host.requests, [CredentialRequest(need: [.password], userName: "demo"),
                                       CredentialRequest(need: [.username, .password], userName: "demo", failed: true)])
        try await files.createFolder("/b")
        _ = try await files.list("/")
        XCTAssertEqual(host.requests.count, 2, "asked once")

        // several at the same time: one question
        let one = WebDAVTestHost([right])
        let (other, _) = try await connected(one, user: "demo", readable())
        async let a: Void = other.createFolder("/a")
        async let b: Void = other.createFolder("/b")
        _ = try await (a, b)
        XCTAssertEqual(one.requests.count, 1)
    }

    func testAPasswordForWritingRefusedOrNotGiven() async throws {
        let wrong = Credentials(userName: "demo", password: "no")
        let host = WebDAVTestHost([wrong, wrong, wrong, nil, Credentials(userName: "demo", password: "right")])
        let (files, _) = try await connected(host, user: "demo", readable())
        await assertWebDAVError(.signIn) { try await files.createFolder("/a") }
        XCTAssertEqual(host.requests.count, 3)
        _ = try await files.list("/") // not signed with the refused one
        let url = try WebDAVFiles.make(WebDAVFiles.random(1_000_000))
        defer { try? FileManager.default.removeItem(at: url) }
        await assertWebDAVError(.cancelled) { try await files.upload(url, to: "/a", overwrite: false) { _ in } }
        XCTAssertEqual(host.requests.count, 4, "clearing away does not ask again")
        _ = try await files.list("/")
        try await files.createFolder("/a")

        // a stored password that is wrong shows only now, too
        let second = WebDAVTestHost([Credentials(userName: "demo", password: "right")])
        let (stored, _) = try await connected(second, user: "demo", password: "old", readable())
        try await stored.createFolder("/a")
        XCTAssertEqual(second.requests.map(\.failed), [true])
    }

    func testDigestSignsWhatGoesOverTheLine() async throws {
        for (url, target) in [("https://xn--mller-kva.example/dav/a%2Bb?x=1%20", "/dav/a%2Bb?x=1%20"), ("https://host:443/dav/", "/dav/"), ("http://host", "/"),
                              ("http://host/a;b/#top", "/a;b/")] {
            XCTAssertEqual(WebDAVAddress.requestTarget(of: try XCTUnwrap(URL(string: url))), target)
        }
        let (files, _) = try await connected(user: "demo", password: "x", path: "/alt") { request in
            guard let sent = request.header("Authorization"), sent.contains("uri=\"\(request.path)\"") else {
                return .answer(401, ["WWW-Authenticate": "Digest realm=\"r\", nonce=\"n\", qop=\"auth\""])
            }
            return request.path.hasPrefix("/alt") ? .answer(301, ["Location": "/neu/#top"]) : Self.status("/neu/")
        }
        _ = try await files.list("/")
    }

    // MARK: Redirects

    func testRedirectsOnTheSameServerKeepMethodBodyAndPassword() async throws {
        let (files, server) = try await connected(user: "demo", password: "x", path: "/alt") {
            guard $0.header("Authorization") != nil else { return .unauthorized }
            if $0.path.hasPrefix("/alt") { return .answer(301, ["Location": "/neu" + $0.path.dropFirst(4)]) }
            return $0.method == "PROPFIND" ? Self.status("/neu/", "/neu/a.txt") : .answer(201)
        }
        XCTAssertEqual(server.requests.last?.body, WebDAVMultistatus.request)
        // where the root is now
        let list = try await files.list("/")
        XCTAssertEqual(list.map(\.path), ["/a.txt"])
        XCTAssertEqual(server.requests.last?.path, "/neu/")
    }

    func testThePasswordNeverGoesToAnotherServer() async throws {
        let other = try WebDAVTestServer { _ in .answer(200, [:], Data("elsewhere".utf8)) }
        defer { other.stop() }
        let elsewhere = other.address
        let (files, _) = try await connected(user: "demo", password: "x") {
            guard $0.header("Authorization") != nil else { return .unauthorized }
            return $0.path == "/" ? Self.status("/") : .answer(302, ["Location": elsewhere + "/x"])
        }
        await assertWebDAVError(.other, "another address") { try await files.list("/a") }
        await assertWebDAVError(.other, "another address") { try await files.createFolder("/a") }
        XCTAssertTrue(other.requests.isEmpty)
        let url = WebDAVFiles.missing()
        defer { try? FileManager.default.removeItem(at: url) }
        try await files.download("/a", to: url) { _ in }
        XCTAssertEqual(try Data(contentsOf: url), Data("elsewhere".utf8))
        XCTAssertEqual(other.requests.count, 1)
        XCTAssertNil(other.requests.first?.header("Authorization"))
    }

    /// Apache behind a proxy: the slash of a folder is missing, and the address is the one behind it.
    func testTheSlashOfAFolder() async throws {
        let (files, server) = try await simple {
            guard $0.path.hasPrefix("/ordner") else { return nil }
            if $0.path == "/ordner" { return .answer(301, ["Location": "http://127.0.0.1:1/ordner/"]) }
            return $0.method == "PROPFIND" ? Self.status("/ordner/") : .answer(201)
        }
        try await files.move("/ordner", to: "/neu")
        let move = try XCTUnwrap(server.requests.last)
        XCTAssertEqual(move.path, "/ordner/")
        XCTAssertEqual(move.header("Destination"), server.address + "/neu/")
        XCTAssertEqual(move.header("Overwrite"), "F")
        await assertWebDAVError(.other, "is a folder", reason: .isFolder) { try await files.download("/ordner", to: WebDAVFiles.missing()) { _ in } }
    }

    func testARedirectWithoutAnEnd() async throws {
        await assertWebDAVError(.other, "from one address to the next") {
            try await self.connected { .answer(302, ["Location": $0.path + "x"]) }
        }
    }

    // MARK: No WebDAV, errors

    func testAServerThatIsNoWebDAV() async throws {
        for reply in [Reply.answer(200, ["Content-Type": "text/html"], Data("<html>".utf8)), .answer(405), .answer(501), .xml("<html/>")] {
            await assertWebDAVError(.unsupported, reason: .noWebDAV) { try await self.connected { _ in reply } }
        }
        await assertWebDAVError(.notFound) { try await self.connected { _ in .answer(404) } }
        await assertWebDAVError(.other, "plain HTTP request") {
            try await self.connected { _ in .answer(400, [:], Data("<html><title>400 The plain HTTP request was sent to HTTPS port</title>".utf8)) }
        }
        await assertWebDAVError(.network) {
            try await WebDAVFileSystem(target: FileTarget(kind: .webdav, host: "http://127.0.0.1:1")).connect(host: WebDAVTestHost())
        }
    }

    func testStatusCodes() {
        for (status, method, kind) in [(401, "GET", FileError.Kind.signIn), (403, "GET", .denied), (404, "GET", .notFound), (405, "PUT", .denied),
                                       (409, "PUT", .notFound), (412, "MOVE", .exists), (423, "DELETE", .denied), (507, "PUT", .full), (400, "PUT", .invalidName),
                                       (400, "GET", .other), (500, "GET", .other), (503, "GET", .network)] {
            XCTAssertEqual(WebDAVFileSystem.error(status, method, "/a", words: "").kind, kind, "\(status) \(method)")
        }
        let url = URL(string: "http://files.example/")!
        XCTAssertEqual(WebDAVFileSystem.error(URLError(.appTransportSecurityRequiresSecureConnection), url: url, overrode: false).reason, .httpNotAllowed)
        XCTAssertEqual(WebDAVFileSystem.error(URLError(.secureConnectionFailed), url: url, overrode: true).reason, .certificateNotAllowed)
        XCTAssertEqual(WebDAVFileSystem.error(URLError(.secureConnectionFailed), url: url, overrode: false).kind, .network)
        XCTAssertEqual(WebDAVFileSystem.error(URLError(.serverCertificateUntrusted), url: url, overrode: false).kind, .certificate)
        XCTAssertEqual(WebDAVFileSystem.error(URLError(.cannotFindHost), url: url, overrode: false).kind, .network)
    }

    func testTheServersWords() async throws {
        let (files, _) = try await simple {
            $0.method == "PROPFIND" ? nil : .xml("<d:error xmlns:d=\"DAV:\" xmlns:s=\"http://sabredav.org/ns\"><s:message>Quota of\n 5 GB</s:message></d:error>", status: 507)
        }
        await assertWebDAVError(.full, "Quota of 5 GB") { try await files.createFolder("/a") }
    }

    // MARK: Folders, deleting, moving

    func testCreateFolder() async throws {
        let (files, server) = try await simple {
            switch ($0.method, $0.path) {
            case ("MKCOL", "/neu%20%231/"): return .answer(201)
            case ("MKCOL", "/da/"): return .answer(405)
            case ("MKCOL", "/auch/"): return .answer(403)
            case ("PROPFIND", "/auch"): return Self.status("/auch/")
            case ("MKCOL", "/weg/a/"): return .answer(409)
            default: return nil
            }
        }
        try await files.createFolder("/neu #1")
        XCTAssertEqual(server.requests.last?.path, "/neu%20%231/")
        await assertWebDAVError(.exists) { try await files.createFolder("/da") }
        await assertWebDAVError(.exists) { try await files.createFolder("/auch") }
        await assertWebDAVError(.notFound) { try await files.createFolder("/weg/a") }
        await assertWebDAVError(.invalidName) { try await files.createFolder("/a/..") }
        await assertWebDAVError(.invalidName) { try await files.createFolder("/") }
    }

    func testDeleteReadsWhatIsLeft() async throws {
        let (files, server) = try await simple {
            guard $0.method == "DELETE" else { return nil }
            if $0.path == "/gut/" { return .answer(204) }
            return .xml("<d:multistatus xmlns:d=\"DAV:\"><d:response><d:href>/a/</d:href><d:status>HTTP/1.1 424 Failed Dependency</d:status></d:response>"
                + "<d:response><d:href>/a/b%20c</d:href><d:status>HTTP/1.1 423 Locked</d:status></d:response></d:multistatus>")
        }
        try await files.delete(RemoteFile(name: "gut", path: "/gut", isFolder: true))
        await assertWebDAVError(.denied, "b c") { try await files.delete(RemoteFile(name: "a", path: "/a", isFolder: true)) }
        await assertWebDAVError(.invalidName) { try await files.delete(RemoteFile(name: "", path: "/", isFolder: true)) }
        XCTAssertEqual(server.requests.filter { $0.method == "DELETE" }.map(\.path), ["/gut/", "/a/"])
    }

    func testMoveNeverOverSomething() async throws {
        let (files, server) = try await simple {
            switch ($0.method, $0.path) {
            case ("PROPFIND", "/a"), ("PROPFIND", "/da"): return Self.status($0.path)
            case ("MOVE", _): return $0.header("Destination")?.hasSuffix("/late") == true ? .answer(412)
                : $0.header("Destination")?.hasPrefix("http") == true ? .answer(502) : .answer(201)
            default: return nil
            }
        }
        await assertWebDAVError(.exists) { try await files.move("/a", to: "/da") }
        await assertWebDAVError(.exists) { try await files.move("/a", to: "/late") }
        await assertWebDAVError(.notFound) { try await files.move("/fehlt", to: "/b") }
        await assertWebDAVError(.invalidName, reason: .intoItself) { try await files.move("/a", to: "/a/b") }
        // a proxy that ended TLS: 502 to the whole URL, then the path alone
        try await files.move("/a", to: "/ü +")
        XCTAssertEqual(server.requests.last?.header("Destination"), "/%C3%BC%20%2B")
        // only the letters change: the file that is "there" is itself
        try await files.move("/a", to: "/A")
    }

    /// The server did it, but the connection broke before its answer: sent again, the request is refused.
    func testAChangeWhoseAnswerWasLost() async throws {
        for status in [404, 412, 400] {
            let moves = WebDAVBytes(), folders = WebDAVBytes()
            let (files, server) = try await simple {
                switch ($0.method, $0.path) {
                case ("PROPFIND", "/a"): return moves.values.isEmpty ? Self.status("/a") : nil
                case ("PROPFIND", "/b"): return moves.values.isEmpty ? nil : Self.status("/b")
                case ("PROPFIND", "/neu"): return folders.values.isEmpty ? nil : Self.status("/neu/")
                case ("MOVE", _):
                    moves.add(1)
                    return moves.values.count == 1 ? .drop : .answer(status)
                case ("MKCOL", _):
                    folders.add(1)
                    return folders.values.count == 1 ? .drop : .answer(405)
                default: return nil
                }
            }
            try await files.move("/a", to: "/b")
            try await files.createFolder("/neu")
            XCTAssertEqual(server.requests.filter { $0.method == "MOVE" }.count, 2)
            // a folder that was there before stays an error
            await assertWebDAVError(.exists) { try await files.createFolder("/neu") }
        }
    }

    /// Sent again and refused, and nothing was moved: the error stays.
    func testAMoveSentAgainThatWasNotDone() async throws {
        let moves = WebDAVBytes()
        let (files, _) = try await simple {
            if $0.method == "PROPFIND", $0.path == "/a" { return Self.status("/a") }
            guard $0.method == "MOVE" else { return nil }
            moves.add(1)
            return moves.values.count == 1 ? .drop : .answer(403)
        }
        await assertWebDAVError(.denied) { try await files.move("/a", to: "/b") }
    }

    // MARK: Transfers

    func testDownload() async throws {
        let data = WebDAVFiles.random(3_000_000)
        let (files, _) = try await simple {
            switch $0.path {
            case "/a": return .answer(200, [:], data)
            case "/leer": return .answer(200)
            case "/halb": return .broken(Data("abc".utf8), length: 100)
            default: return nil
            }
        }
        let url = try WebDAVFiles.make(Data("old".utf8))
        defer { try? FileManager.default.removeItem(at: url) }
        let bytes = WebDAVBytes()
        try await files.download("/a", to: url) { bytes.add($0) }
        XCTAssertEqual(try Data(contentsOf: url), data)
        XCTAssertEqual(bytes.values.last, 3_000_000)
        XCTAssertEqual(bytes.values, bytes.values.sorted())
        try await files.download("/leer", to: url) { _ in }
        XCTAssertEqual(try Data(contentsOf: url), Data())
        await assertWebDAVError(.network) { try await files.download("/halb", to: url) { _ in } }
        await assertWebDAVError(.notFound) { try await files.download("/nichts", to: url) { _ in } }
        XCTAssertEqual(try Data(contentsOf: url), Data(), "a failure leaves the file alone")
    }

    func testUpload() async throws {
        let (files, server) = try await simple {
            switch ($0.method, $0.path) {
            case ("PUT", "/late"): return .answer(412)
            case ("PUT", "/voll"): return .answer(507)
            case ("PUT", "/kein/a"): return .answer(409)
            case ("PUT", _): return .answer(201)
            case ("PROPFIND", "/da"): return Self.status("/da")
            case ("PROPFIND", "/ordner"): return Self.status("/ordner/")
            case ("DELETE", _): return .answer(204)
            default: return nil
            }
        }
        let data = WebDAVFiles.random(2_000_000)
        let url = try WebDAVFiles.make(data), empty = try WebDAVFiles.make(Data())
        defer { [url, empty].forEach { try? FileManager.default.removeItem(at: $0) } }
        let bytes = WebDAVBytes()
        try await files.upload(url, to: "/neu", overwrite: false) { bytes.add($0) }
        var put = try XCTUnwrap(server.requests.last)
        XCTAssertEqual(put.body, data)
        XCTAssertEqual(put.header("If-None-Match"), "*")
        XCTAssertEqual(bytes.values.last, 2_000_000)
        try await files.upload(empty, to: "/leer", overwrite: false) { _ in }
        XCTAssertEqual(server.requests.last?.header("Content-Length"), "0")

        await assertWebDAVError(.exists) { try await files.upload(url, to: "/da", overwrite: false) { _ in } }
        await assertWebDAVError(.exists) { try await files.upload(url, to: "/ordner", overwrite: true) { _ in } }
        XCTAssertEqual(server.requests.filter { $0.method == "PUT" }.count, 2)
        try await files.upload(url, to: "/da", overwrite: true) { _ in }
        put = try XCTUnwrap(server.requests.last)
        XCTAssertNil(put.header("If-None-Match"))

        await assertWebDAVError(.exists) { try await files.upload(url, to: "/late", overwrite: false) { _ in } }
        await assertWebDAVError(.notFound) { try await files.upload(url, to: "/kein/a", overwrite: false) { _ in } }
        XCTAssertFalse(server.requests.contains { $0.method == "DELETE" })
        // half a file that was not there before is cleared away
        await assertWebDAVError(.full) { try await files.upload(url, to: "/voll", overwrite: true) { _ in } }
        XCTAssertEqual(server.requests.last?.method, "DELETE")
        XCTAssertEqual(server.requests.last?.path, "/voll")
        await assertWebDAVError(.other, reason: .localFile) { try await files.upload(WebDAVFiles.missing(), to: "/x", overwrite: false) { _ in } }
    }

    // MARK: Connections

    func testADeadConnectionIsOpenedAnew() async throws {
        let log = WebDAVBytes()
        let (files, server) = try await simple {
            guard $0.path == "/a/" else { return nil }
            log.add(1)
            return log.values.count == 1 ? .drop : Self.status("/a/")
        }
        _ = try await files.list("/a")
        XCTAssertGreaterThanOrEqual(server.requests.filter { $0.path == "/a/" }.count, 2)
    }

    func testAServerThatAlwaysHangsUp() async throws {
        let (files, _) = try await simple { $0.path == "/a/" ? .drop : nil }
        await assertWebDAVError(.network) { try await files.list("/a") }
        _ = try await files.list("/")
    }

    func testCancelAndClose() async throws {
        let (files, _) = try await simple { $0.path == "/a/" ? .silence : nil }
        let task = Task { try await files.list("/a") }
        try await Task.sleep(for: .milliseconds(300))
        let start = ContinuousClock.now
        task.cancel()
        do { _ = try await task.value; XCTFail("no error") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
        _ = try await files.list("/")

        // cancelled before it began
        let early = Task { withUnsafeCurrentTask { $0?.cancel() }; _ = try await files.list("/") }
        do { try await early.value; XCTFail("no error") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }

        let running = Task { try await files.list("/a") }
        try await Task.sleep(for: .milliseconds(300))
        files.close()
        await assertWebDAVError(.cancelled) { try await running.value }
        await assertWebDAVError(.cancelled) { try await files.list("/") }
    }

    /// A file that a server labels "Content-Encoding: gzip": URLSession keeps it as it is or unpacks it – never kept as another file unnoticed.
    func testAFileSentAsEncoded() async throws {
        // gzip of "hello\n"
        let packed = try XCTUnwrap(Data(base64Encoded: "H4sIAAAAAAAAA8tIzcnJ5wIAIDA6NgYAAAA="))
        let (files, server) = try await simple {
            let encoded = ["Content-Encoding": "x-gzip"]
            switch ($0.method, $0.path) {
            case ("GET", "/a.gz"): return .answer(200, encoded.merging(["Content-Type": "application/x-gzip"]) { $1 }, packed)
            case ("GET", _): return .answer(200, encoded, packed)
            // stored as the packed 26 bytes, or as the 6 bytes that are packed on the way
            case ("PROPFIND", "/a.bin"), ("PROPFIND", "/a.txt"):
                return .xml("<multistatus xmlns=\"DAV:\"><response><href>\($0.path)</href><propstat><prop><resourcetype/><getcontentlength>"
                    + ($0.path == "/a.bin" ? "26" : "6") + "</getcontentlength></prop></propstat></response></multistatus>")
            default: return nil
            }
        }
        let url = WebDAVFiles.missing()
        defer { try? FileManager.default.removeItem(at: url) }
        try await files.download("/a.gz", to: url) { _ in }
        XCTAssertEqual(try Data(contentsOf: url), packed)
        XCTAssertEqual(server.requests.last?.header("Accept-Encoding"), "identity")
        await assertWebDAVError(.unsupported) { try await files.download("/a.bin", to: url) { _ in } }
        try await files.download("/a.txt", to: url) { _ in }
        XCTAssertEqual(try Data(contentsOf: url), Data("hello\n".utf8))
    }
}
