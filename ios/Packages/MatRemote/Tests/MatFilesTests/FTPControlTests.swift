import MatRemoteCore
import XCTest
@testable import MatFiles

final class FTPControlTests: XCTestCase {
    /// Gives its bytes in the pieces they were made of, and keeps what is written.
    private final class Script: ByteStream, @unchecked Sendable {
        private var pieces: [[UInt8]]
        private(set) var written: [UInt8] = []
        private(set) var isClosed = false
        init(_ pieces: String...) { self.pieces = pieces.map { Array($0.utf8) } }
        func read(max: Int) async throws -> [UInt8] {
            if pieces.isEmpty { throw StreamClosed() }
            return pieces.removeFirst()
        }
        func write(_ bytes: [UInt8]) async throws { written += bytes }
        func close() { isClosed = true }
    }

    private func control(_ script: Script) -> FTPControl { FTPControl(stream: script, address: "127.0.0.1", seconds: 5) }

    func testAnswers() async throws {
        let script = Script("220 He", "llo\r\n211-Features:\r\n MDTM\n211-SIZE\r\n2", "11 End\r\n226\r\n")
        let control = control(script)
        var reply = try await control.reply()
        XCTAssertEqual(reply, FTPReply(code: 220, lines: ["Hello"]))
        XCTAssertTrue(control.isUsable)
        reply = try await control.command("FEAT")
        XCTAssertEqual(reply.lines, ["Features:", " MDTM", "SIZE", "End"])
        XCTAssertEqual(String(decoding: script.written, as: UTF8.self), "FEAT\r\n")
        reply = try await control.reply()
        XCTAssertEqual(reply.code, 226)
        XCTAssertEqual(reply.text, "")
    }

    func testAnOpenTransferIsNotUsable() async throws {
        let control = control(Script("220 x\r\n150 Begins\r\n", "226 Done\r\n"))
        _ = try await control.reply()
        let reply = try await control.command("RETR", Array("/x".utf8))
        XCTAssertTrue(reply.isPreliminary)
        XCTAssertFalse(control.isUsable)
        _ = try await control.reply()
        XCTAssertTrue(control.isUsable)
    }

    func testNoSecondCommand() async throws {
        let script = Script("220 x\r\n")
        let control = control(script)
        _ = try await control.reply()
        for bad in ["a\r\nDELE b", "a\nb", "a\0b"] {
            do {
                try await control.command("CWD", text: bad)
                XCTFail("sent")
            } catch let error as FileError { XCTAssertEqual(error.kind, .invalidName) }
        }
        XCTAssertEqual(script.written, [])
    }

    func testAFarewellAndTheEndAreADroppedConnection() async throws {
        for script in [Script("220 x\r\n", "421 Timeout.\r\n"), Script("220 x\r\n")] {
            let control = control(script)
            _ = try await control.reply()
            do {
                try await control.command("PWD")
                XCTFail("no answer expected")
            } catch is FTPDropped {}
            XCTAssertFalse(control.isUsable)
            XCTAssertEqual(control.answers, 1)
        }
    }

    func testNotFTP() async throws {
        do {
            _ = try await control(Script("SSH-2.0-OpenSSH_9.6\r\n")).reply()
            XCTFail("no FTP")
        } catch let error as FileError { XCTAssertEqual(error.kind, .other) }
    }

    func testPassiveAnswers() {
        XCTAssertEqual(FTPControl.extendedPort("Entering Extended Passive Mode (|||6446|)"), 6446)
        XCTAssertEqual(FTPControl.extendedPort("(!!!21000!)"), 21000)
        XCTAssertNil(FTPControl.extendedPort("(|||99999|)"))
        XCTAssertNil(FTPControl.extendedPort("no port"))
        XCTAssertEqual(FTPControl.passivePort("Entering Passive Mode (192,168,1,2,25,46)."), 25 * 256 + 46)
        XCTAssertEqual(FTPControl.passivePort("Entering Passive Mode 10,0,0,1,0,21"), 21)
        XCTAssertNil(FTPControl.passivePort("Entering Passive Mode (192,168,1,2,25)"))
        XCTAssertNil(FTPControl.passivePort("Entering Passive Mode (192,168,1,2,256,1)"))
    }

    func testQuotedPath() {
        XCTAssertEqual(FTPControl.quotedPath("\"/home/demo\" is the current directory"), "/home/demo")
        XCTAssertEqual(FTPControl.quotedPath("\"/a \"\"b\"\"\" x"), "/a \"b\"")
        XCTAssertNil(FTPControl.quotedPath("/home"))
    }

    func testWhatARefusalMeans() {
        func kind(_ code: Int, _ text: String) -> FileError.Kind? { FTPReply(code: code, lines: [text]).problem }
        XCTAssertEqual(kind(550, "x: No such file or directory"), .notFound)
        XCTAssertEqual(kind(550, "The system cannot find the file specified."), .notFound)
        XCTAssertEqual(kind(550, "Permission denied."), .denied)
        XCTAssertEqual(kind(550, "File already exists"), .exists)
        XCTAssertNil(kind(550, "Failed to open file."))
        XCTAssertNil(kind(553, "Could not create file."))
        XCTAssertEqual(kind(553, "File name not allowed"), .denied)
        XCTAssertEqual(kind(553, "Illegal file name"), .invalidName)
        XCTAssertEqual(kind(552, "x"), .full)
        XCTAssertEqual(kind(451, "Quota exceeded"), .full)
        XCTAssertEqual(kind(426, "x"), .network)
        XCTAssertTrue(FTPReply(code: 522, lines: ["SSL connection failed: session reuse required"]).wantsSession)
        XCTAssertTrue(FTPReply(code: 425, lines: ["Unable to build data connection: TLS session of data connection not resumed."]).wantsSession)
        XCTAssertFalse(FTPReply(code: 550, lines: ["session"]).wantsSession)
        XCTAssertTrue(FTPReply(code: 530, lines: ["Non-anonymous sessions must use encryption."]).wantsTLS)
        XCTAssertFalse(FTPReply(code: 530, lines: ["Login incorrect."]).wantsTLS)
    }

    func testFeatures() {
        let features = FTPFeatures(FTPReply(code: 211, lines: ["Features:", " AUTH TLS;SSL;", " MLST type*;size;modify;perm*;", " utf8", "End"]))
        XCTAssertTrue(features.offersTLS)
        XCTAssertTrue(features.facts)
        XCTAssertTrue(features.has("UTF8"))
        XCTAssertFalse(features.has("SIZE"))
        XCTAssertEqual(features.factsToAskFor, "type;size;modify;")
        XCTAssertNil(FTPFeatures(FTPReply(code: 211, lines: ["", " MLST type*;size*;modify*;", ""])).factsToAskFor)
        XCTAssertNil(FTPFeatures(FTPReply(code: 502, lines: ["No"])).lines)
        XCTAssertEqual(FTPFeatures(FTPReply(code: 211, lines: ["No features"])).lines, nil)
    }
}
