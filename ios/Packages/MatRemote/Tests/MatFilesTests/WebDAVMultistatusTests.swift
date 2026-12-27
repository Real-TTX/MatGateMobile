@testable import MatFiles
import MatRemoteCore
import XCTest

/// What real servers answer to PROPFIND (shortened), and paths in URLs.
final class WebDAVMultistatusTests: XCTestCase {
    private func read(_ text: String, folder: [String]) throws -> [String: WebDAVMultistatus.Entry] {
        let result = try XCTUnwrap(WebDAVMultistatus(data: Data(text.utf8)))
        return Dictionary(uniqueKeysWithValues: result.split(folder: folder).children.map { ($0.name, $0.entry) })
    }

    func testNextcloud() throws {
        let files = try read(Self.nextcloud, folder: ["remote.php", "dav", "files", "demo"])
        XCTAssertEqual(Set(files.keys), ["Fotos & Übersicht", "100% + mehr;#1?.txt"])
        XCTAssertEqual(files["Fotos & Übersicht"]?.isFolder, true)
        let file = try XCTUnwrap(files["100% + mehr;#1?.txt"])
        XCTAssertFalse(file.isFolder)
        XCTAssertEqual(file.size, 2024)
        XCTAssertEqual(file.modified, Date(timeIntervalSince1970: 1_765_454_400)) // 11 Dec 2025 12:00:00 GMT
    }

    static let nextcloud = """
    <?xml version="1.0"?>
    <d:multistatus xmlns:d="DAV:" xmlns:s="http://sabredav.org/ns" xmlns:oc="http://owncloud.org/ns" xmlns:nc="http://nextcloud.org/ns">\
    <d:response><d:href>/remote.php/dav/files/demo/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype>\
    <d:getlastmodified>Thu, 11 Dec 2025 12:00:00 GMT</d:getlastmodified></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>\
    <d:propstat><d:prop><d:getcontentlength/><d:ishidden/></d:prop><d:status>HTTP/1.1 404 Not Found</d:status></d:propstat></d:response>\
    <d:response><d:href>/remote.php/dav/files/demo/Fotos%20%26%20%c3%9cbersicht/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype>\
    <d:getlastmodified>Thu, 11 Dec 2025 12:00:00 GMT</d:getlastmodified></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>\
    <d:response><d:href>/remote.php/dav/files/demo/100%25%20%2b%20mehr%3b%231%3f.txt</d:href><d:propstat><d:prop><d:resourcetype/>\
    <d:getcontentlength>2024</d:getcontentlength><d:getlastmodified>Thu, 11 Dec 2025 12:00:00 GMT</d:getlastmodified></d:prop>\
    <d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response></d:multistatus>
    """

    /// Apache puts the live properties in namespaces of their own prefix, and does not encode "+" or "'".
    func testApache() throws {
        let files = try read("""
        <?xml version="1.0" encoding="utf-8"?>
        <D:multistatus xmlns:D="DAV:" xmlns:ns0="DAV:">
        <D:response xmlns:lp1="DAV:" xmlns:lp2="http://apache.org/dav/props/">
        <D:href>/dav/a%20b/</D:href>
        <D:propstat>
        <D:prop>
        <lp1:resourcetype><D:collection/></lp1:resourcetype>
        <lp1:getlastmodified>Sat, 26 Dec 2026 22:09:41 GMT</lp1:getlastmodified>
        </D:prop>
        <D:status>HTTP/1.1 200 OK</D:status>
        </D:propstat>
        <D:propstat>
        <D:prop><D:getcontentlength/></D:prop>
        <D:status>HTTP/1.1 404 Not Found</D:status>
        </D:propstat>
        </D:response>
        <D:response xmlns:lp1="DAV:" xmlns:lp2="http://apache.org/dav/props/">
        <D:href>/dav/a%20b/it's+%23.txt</D:href>
        <D:propstat>
        <D:prop>
        <lp1:resourcetype/>
        <lp1:getcontentlength>0</lp1:getcontentlength>
        <lp2:getcontentlength>99</lp2:getcontentlength>
        <lp1:getlastmodified>Sat, 26 Dec 2026 22:09:41 GMT</lp1:getlastmodified>
        </D:prop>
        <D:status>HTTP/1.1 200 OK</D:status>
        </D:propstat>
        </D:response>
        </D:multistatus>
        """, folder: ["dav", "a b"])
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(files["it's+#.txt"]?.size, 0)
        XCTAssertEqual(files["it's+#.txt"]?.isFolder, false)
    }

    /// nginx (dav-ext) writes no slash after a folder and may leave the size out.
    func testNginx() throws {
        let files = try read("""
        <?xml version="1.0" encoding="utf-8" ?>
        <D:multistatus xmlns:D="DAV:">
        <D:response><D:href>/dav</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>
        <D:response><D:href>/dav/sub</D:href><D:propstat><D:prop><D:getlastmodified>Sat, 26 Dec 2026 22:09:41 GMT</D:getlastmodified><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>
        <D:response><D:href>/dav/x.bin</D:href><D:propstat><D:prop><D:resourcetype/></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>
        </D:multistatus>
        """, folder: ["dav"])
        XCTAssertEqual(files["sub"]?.isFolder, true)
        XCTAssertEqual(files["x.bin"]?.isFolder, false)
        XCTAssertNil(files["x.bin"]?.size)
    }

    /// IIS: whole URLs in other letters than asked for, the sizes of folders, hidden files.
    func testIIS() throws {
        let files = try read("""
        <?xml version="1.0" encoding="utf-8"?><D:multistatus xmlns:D="DAV:">\
        <D:response><D:href>http://nas/DAV/</D:href><D:propstat><D:status>HTTP/1.1 200 OK</D:status><D:prop><D:resourcetype><D:collection/></D:resourcetype>\
        <D:getcontentlength>0</D:getcontentlength><D:getlastmodified>Sat, 26 Dec 2026 22:09:41 GMT</D:getlastmodified><D:ishidden>0</D:ishidden></D:prop></D:propstat></D:response>\
        <D:response><D:href>http://nas/DAV/desktop.ini</D:href><D:propstat><D:status>HTTP/1.1 200 OK</D:status><D:prop><D:resourcetype/>\
        <D:getcontentlength>174</D:getcontentlength><D:getlastmodified>Sat, 26 Dec 2026 22:09:41 GMT</D:getlastmodified><D:ishidden>1</D:ishidden></D:prop></D:propstat></D:response>\
        <D:response><D:href>http://nas/DAV/B%C3%BCro/</D:href><D:propstat><D:status>HTTP/1.1 200 OK</D:status><D:prop><D:resourcetype><D:collection/></D:resourcetype>\
        <D:getcontentlength>0</D:getcontentlength><D:ishidden>0</D:ishidden></D:prop></D:propstat></D:response></D:multistatus>
        """, folder: ["dav"])
        XCTAssertEqual(Set(files.keys), ["desktop.ini", "Büro"])
        XCTAssertEqual(files["desktop.ini"]?.isHidden, true)
        XCTAssertEqual(files["Büro"]?.isHidden, false)
        XCTAssertEqual(files["Büro"]?.isFolder, true)
    }

    /// Synology and QNAP: Apache's words; names that are not encoded, an entry the account may not see into, one that just went.
    func testNAS() throws {
        let files = try read("""
        <?xml version="1.0" encoding="utf-8"?>
        <D:multistatus xmlns:D="DAV:" xmlns:ns0="DAV:">
        <D:response><D:href>/home/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>
        <D:response><D:href>/home/100% fertig #2.txt</D:href><D:propstat><D:prop><D:resourcetype/><D:getcontentlength>5</D:getcontentlength></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>
        <D:response><D:href>/home/%23recycle/</D:href><D:status>HTTP/1.1 403 Forbidden</D:status></D:response>
        <D:response><D:href>/home/weg.txt</D:href><D:status>HTTP/1.1 404 Not Found</D:status></D:response>
        <D:response><D:href>/home/a/b</D:href><D:propstat><D:prop><D:resourcetype/></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>
        </D:multistatus>
        """, folder: ["home"])
        XCTAssertEqual(Set(files.keys), ["100% fertig #2.txt", "#recycle"])
        XCTAssertEqual(files["#recycle"]?.isFolder, true)
    }

    /// A proxy that cuts a part of the path off: the answers know nothing of it.
    func testAnotherPathBehindAProxy() throws {
        let text = """
        <multistatus xmlns="DAV:"><response><href>/</href><propstat><prop><resourcetype><collection/></resourcetype></prop><status>HTTP/1.1 200 OK</status></propstat></response>\
        <response><href>/a.txt</href><propstat><prop><resourcetype/><getcontentlength>1</getcontentlength></prop><status>HTTP/1.1 200 OK</status></propstat></response></multistatus>
        """
        XCTAssertEqual(Set(try read(text, folder: ["dav"]).keys), ["a.txt"])
        // an empty folder: the one entry is the folder itself …
        let one = "<multistatus xmlns=\"DAV:\"><response><href>/x/</href><propstat><prop><resourcetype><collection/></resourcetype></prop></propstat></response></multistatus>"
        XCTAssertTrue(try read(one, folder: ["dav", "x"]).isEmpty)
        // … unless a server left the folder itself out
        XCTAssertEqual(Set(try read(one, folder: []).keys), ["x"])
    }

    func testNoAnswerOfAWebDAV() {
        XCTAssertNil(WebDAVMultistatus(data: Data("<!DOCTYPE html><html><body>Hallo</body></html>".utf8)))
        XCTAssertNil(WebDAVMultistatus(data: Data("<multistatus xmlns=\"DAV:\"><response>".utf8)))
        XCTAssertNil(WebDAVMultistatus(data: Data("<multistatus/>".utf8)))
        XCTAssertNil(WebDAVMultistatus(data: Data()))
        let entities = "<?xml version=\"1.0\"?><!DOCTYPE m [<!ENTITY a \"aaaa\"><!ENTITY b \"&a;&a;\">]><multistatus xmlns=\"DAV:\"><response><href>/&b;</href></response></multistatus>"
        XCTAssertNil(WebDAVMultistatus(data: Data(entities.utf8)))
        let outside = "<!DOCTYPE m [<!ENTITY a SYSTEM \"file:///etc/hosts\">]><multistatus xmlns=\"DAV:\"><response><href>/&a;</href></response></multistatus>"
        XCTAssertNil(WebDAVMultistatus(data: Data(outside.utf8)))
    }

    func testDates() {
        let date = Date(timeIntervalSince1970: 784_111_777)
        for text in ["Sun, 06 Nov 1994 08:49:37 GMT", "Sunday, 06-Nov-94 08:49:37 GMT", "Sun Nov  6 08:49:37 1994", "1994-11-06T08:49:37Z"] {
            XCTAssertEqual(WebDAVMultistatus.date(text), date, text)
        }
        XCTAssertNil(WebDAVMultistatus.date("gestern"))
    }

    func testTheCodingOfNames() {
        for name in ["a+b", "a#b", "100%", "%41", "a;b?c=d&e", "Grüße 'zwei'", "日本 🎉", "a\\b", "~x-._", "e\u{301}"] {
            let encoded = WebDAVPath.encode(name)
            XCTAssertTrue(encoded.utf8.allSatisfy { $0 < 0x80 && !"+#;?'& ".utf8.contains($0) }, encoded)
            XCTAssertEqual(Array(WebDAVPath.decode(encoded).unicodeScalars), Array(name.unicodeScalars))
        }
        XCTAssertEqual(WebDAVPath.encode("ü+ %"), "%C3%BC%2B%20%25")
        XCTAssertEqual(WebDAVPath.decode("%fc%zz%4"), "ü%zz%4") // Latin-1, and what is no code
        XCTAssertEqual(WebDAVPath.parts(ofHref: " https://h:1/a%2Fb/c%20d/ "), ["a/b", "c d"])
        XCTAssertEqual(WebDAVPath.parts(ofHref: "https://h"), [])
    }

    func testTheAddress() throws {
        func url(_ host: String, _ port: Int = 0, _ root: String = "", _ path: String = "/ü") throws -> String {
            let address = try WebDAVAddress(target: FileTarget(kind: .webdav, host: host, port: port, rootPath: root))
            return try address.url(address.parts(path), folder: false).absoluteString
        }
        XCTAssertEqual(try url("nas"), "https://nas/%C3%BC")
        XCTAssertEqual(try url("nas", 443), "https://nas/%C3%BC")
        XCTAssertEqual(try url("nas", 80), "http://nas/%C3%BC")
        XCTAssertEqual(try url("nas", 5005, "/home/a+b/"), "http://nas:5005/home/a%2Bb/%C3%BC")
        XCTAssertEqual(try url("https://cloud.example/remote.php/dav/files/Max%20M/", 80, "x"), "https://cloud.example/remote.php/dav/files/Max%20M/x/%C3%BC")
        XCTAssertEqual(try url("HTTPS://cloud.example:8443", 443, "", "/"), "https://cloud.example:8443/")
        XCTAssertEqual(try url("http://nas:80/dav?x#y"), "http://nas/dav/%C3%BC")
        XCTAssertEqual(try url("nas/dav", 443), "https://nas/dav/%C3%BC")
        XCTAssertEqual(try url("nas:5005/dav"), "http://nas:5005/dav/%C3%BC")
        XCTAssertEqual(try url("fd00::1", 80), "http://[fd00::1]/%C3%BC")
        XCTAssertEqual(try url("http://[fd00::1]:81"), "http://[fd00::1]:81/%C3%BC")
        for (host, kind) in [("", FileError.Kind.network), ("ftp://x", .unsupported), ("nas:abc", .network), ("https://nas/../x", .invalidName)] {
            XCTAssertThrowsError(try url(host), host) { XCTAssertEqual(($0 as? FileError)?.kind, kind, host) }
        }
        XCTAssertThrowsError(try url("nas", 0, "../etc"))
    }

    func testTheWaysToSignIn() throws {
        let both = WebDAVSignIn.challenges("Digest realm=\"Basic, \\\"x\\\"\", nonce=\"a=\", qop=\"auth-int, auth\", stale=TRUE, Basic realm=\"y\", charset=\"UTF-8\"")
        XCTAssertEqual(both.map(\.scheme), ["digest", "basic"])
        XCTAssertEqual(both[0].parameters["realm"], "Basic, \"x\"")
        XCTAssertEqual(both[1].parameters, ["realm": "y", "charset": "UTF-8"])
        XCTAssertTrue(WebDAVSignIn.isStale(both))
        guard case .digest(let digest)? = WebDAVSignIn.best(both) else { return XCTFail("no Digest") }
        XCTAssertEqual(digest.nonce, "a=")
        XCTAssertTrue(digest.hasQop)
        XCTAssertEqual(WebDAVSignIn.challenges("Negotiate, NTLM TlRM==").map(\.scheme), ["negotiate", "ntlm"])
        XCTAssertNil(WebDAVSignIn.best(WebDAVSignIn.challenges("Bearer")))
        XCTAssertNil(WebDAVSignIn.best(WebDAVSignIn.challenges("Digest realm=\"a\", nonce=\"b\", algorithm=SHA-512-256")))
        XCTAssertEqual(WebDAVSignIn.best(WebDAVSignIn.challenges("Digest realm=\"a\", nonce=\"b\", qop=\"auth-int\", Basic realm=\"a\"")), .basic)
        XCTAssertEqual(WebDAVSignIn.best([]), .basic)
    }

    /// The examples of RFC 7616, 3.9.1, and of RFC 2069 as corrected by its errata.
    func testDigest() throws {
        let nonce = "7ypf/xlj9XXwfDPEoM4URrv/xwf94BcCAzFZH4GiTo0v"
        let header = "Digest realm=\"http-auth@example.org\", qop=\"auth, auth-int\", algorithm=SHA-256, nonce=\"\(nonce)\", opaque=\"FQhe/qaU925kfnzjCev0ciny7QMkPqMAFRtzCUYo5tdS\""
        let mufasa = Credentials(userName: "Mufasa", password: "Circle of Life")
        for (algorithm, response) in [("SHA-256", "753927fa0e85d155564e2e272a28d1802ca10daf4496794697cf8db5856cb6c1"), ("MD5", "8ca523f5e9506fed4657c9700eebdbec")] {
            var signIn = try XCTUnwrap(WebDAVSignIn.best(WebDAVSignIn.challenges(header.replacingOccurrences(of: "SHA-256", with: algorithm))))
            let text = signIn.authorization(mufasa, method: "GET", uri: "/dir/index.html", cnonce: "f2/wE4q74E6zIJEtWaHKaf5wv/H5QzzpXusqGemxURZJ")
            XCTAssertTrue(text.contains("response=\"\(response)\""), text)
            XCTAssertTrue(text.contains("nc=00000001"), text)
            XCTAssertTrue(signIn.authorization(mufasa, method: "GET", uri: "/").contains("nc=00000002"))
        }
        var old = try XCTUnwrap(WebDAVSignIn.best(WebDAVSignIn.challenges("Digest realm=\"testrealm@host.com\", nonce=\"dcd98b7102dd2f0e8b11d0f600bfb0c093\"")))
        let text = old.authorization(Credentials(userName: "Mufasa", password: "CircleOfLife"), method: "GET", uri: "/dir/index.html")
        XCTAssertTrue(text.contains("response=\"1949323746fe6a43ef61f9606e7febea\""), text)
        XCTAssertFalse(text.contains("qop"))
    }
}
