import CryptoKit
import Foundation
import NIOSSH
import XCTest
@testable import MatSSH

/// The key files as `ssh-keygen` (and `openssl`) of the Mac write them, made fresh in a temporary folder: every format, with and without a
/// passphrase; the public key the parser derives must be the `.pub` the tool wrote.
final class SSHKeyTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("matssh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    @discardableResult
    private func run(_ tool: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.currentDirectoryURL = folder
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard process.terminationStatus == 0 else { throw XCTSkip("\(tool) \(arguments.joined(separator: " ")) failed: \(output)") }
        return output
    }

    private func keygen(_ name: String, _ arguments: [String], passphrase: String = "") throws -> (key: String, pub: String) {
        try run("/usr/bin/ssh-keygen", ["-q", "-N", passphrase, "-C", name, "-f", name] + arguments)
        let key = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
        let pub = try String(contentsOf: folder.appendingPathComponent(name + ".pub"), encoding: .utf8)
        return (key, pub)
    }

    private func publicPart(_ line: String) -> String {
        line.split(separator: " ").prefix(2).joined(separator: " ")
    }

    private func assertParses(_ file: (key: String, pub: String), kind: SSHPrivateKey.Kind, passphrase: String? = nil,
                              file line: StaticString = #filePath, line number: UInt = #line) throws {
        let key = try SSHPrivateKey(text: file.key, passphrase: passphrase)
        XCTAssertEqual(key.kind, kind, file: line, line: number)
        XCTAssertEqual(String(openSSHPublicKey: key.key.publicKey), publicPart(file.pub), file: line, line: number)
    }

    func testEd25519() throws {
        let file = try keygen("ed", ["-t", "ed25519"])
        XCTAssertFalse(SSHPrivateKey.isEncrypted(file.key))
        XCTAssertTrue(SSHPrivateKey.looksLikeKey(file.key))
        try assertParses(file, kind: .ed25519)
        XCTAssertEqual(try SSHPrivateKey(text: file.key).comment, "ed")
    }

    func testEd25519WithAPassphraseAes256CtrBcrypt() throws {
        let file = try keygen("edpass", ["-t", "ed25519", "-a", "4"], passphrase: "geheim mit Leerzeichen")
        XCTAssertTrue(SSHPrivateKey.isEncrypted(file.key))
        XCTAssertThrowsError(try SSHPrivateKey(text: file.key)) { XCTAssertEqual($0 as? SSHPrivateKey.ParseError, .needsPassphrase) }
        XCTAssertThrowsError(try SSHPrivateKey(text: file.key, passphrase: "falsch")) {
            XCTAssertEqual($0 as? SSHPrivateKey.ParseError, .wrongPassphrase)
        }
        try assertParses(file, kind: .ed25519, passphrase: "geheim mit Leerzeichen")
    }

    func testOtherCiphersOfTheKeyFile() throws {
        for cipher in ["aes128-ctr", "aes256-cbc", "aes192-ctr"] {
            let file = try keygen("c-\(cipher)", ["-t", "ed25519", "-a", "2", "-Z", cipher], passphrase: "pass1234")
            try assertParses(file, kind: .ed25519, passphrase: "pass1234")
        }
    }

    func testEcdsaOfEverySize() throws {
        try assertParses(try keygen("p256", ["-t", "ecdsa", "-b", "256"]), kind: .p256)
        try assertParses(try keygen("p384", ["-t", "ecdsa", "-b", "384"], passphrase: "x-y-z-1"), kind: .p384, passphrase: "x-y-z-1")
        try assertParses(try keygen("p521", ["-t", "ecdsa", "-b", "521"]), kind: .p521)
    }

    func testPkcs8AndSec1() throws {
        // ssh-keygen -p -m PKCS8 / PEM rewrites an ECDSA key in those formats
        var file = try keygen("pk8", ["-t", "ecdsa", "-b", "256"])
        try run("/usr/bin/ssh-keygen", ["-q", "-p", "-N", "", "-m", "PKCS8", "-f", "pk8"])
        file.key = try String(contentsOf: folder.appendingPathComponent("pk8"), encoding: .utf8)
        XCTAssertTrue(file.key.contains("BEGIN PRIVATE KEY"))
        try assertParses(file, kind: .p256)

        var sec1 = try keygen("sec1", ["-t", "ecdsa", "-b", "384"])
        try run("/usr/bin/ssh-keygen", ["-q", "-p", "-N", "", "-m", "PEM", "-f", "sec1"])
        sec1.key = try String(contentsOf: folder.appendingPathComponent("sec1"), encoding: .utf8)
        XCTAssertTrue(sec1.key.contains("BEGIN EC PRIVATE KEY"))
        try assertParses(sec1, kind: .p384)
    }

    func testEd25519Pkcs8AsOpenSSLWritesIt() throws {
        // `openssl genpkey -algorithm ed25519` (LibreSSL of the Mac has none): RFC 8410's fixed prefix and the 32-byte seed
        let seed = Curve25519.Signing.PrivateKey()
        let der = [0x30, 0x2E, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2B, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20] + [UInt8](seed.rawRepresentation)
        let pem = "-----BEGIN PRIVATE KEY-----\n" + Data(der).base64EncodedString(options: .lineLength64Characters) + "\n-----END PRIVATE KEY-----\n"
        let key = try SSHPrivateKey(text: pem)
        XCTAssertEqual(key.kind, .ed25519)
        XCTAssertEqual(key.key.publicKey, NIOSSHPrivateKey(ed25519Key: seed).publicKey)
    }

    func testRsaOfEverySize() throws {
        for bits in [2048, 3072, 4096, 8192] {
            try assertParses(try keygen("rsa\(bits)", ["-t", "rsa", "-b", "\(bits)"]), kind: .rsa)
        }
        let locked = try keygen("rsapass", ["-t", "rsa", "-b", "2048", "-a", "4"], passphrase: "geheim")
        XCTAssertThrowsError(try SSHPrivateKey(text: locked.key, passphrase: "falsch")) {
            XCTAssertEqual($0 as? SSHPrivateKey.ParseError, .wrongPassphrase)
        }
        try assertParses(locked, kind: .rsa, passphrase: "geheim")
        XCTAssertEqual(try SSHPrivateKey(text: locked.key, passphrase: "geheim").comment, "rsapass")
    }

    func testRsaInTheOlderFormats() throws {
        for (format, label) in [("PEM", "BEGIN RSA PRIVATE KEY"), ("PKCS8", "BEGIN PRIVATE KEY")] {
            let file = try keygen("rsa-\(format)", ["-t", "rsa", "-b", "2048", "-m", format])
            XCTAssertTrue(file.key.contains(label))
            try assertParses(file, kind: .rsa)
            // the old encryption of these is refused by name, as for the other kinds
            let locked = try keygen("rsa-\(format)-pass", ["-t", "rsa", "-b", "2048", "-m", format], passphrase: "geheim")
            XCTAssertTrue(SSHPrivateKey.isEncrypted(locked.key))
            XCTAssertThrowsError(try SSHPrivateKey(text: locked.key, passphrase: "geheim")) {
                XCTAssertEqual($0 as? SSHPrivateKey.ParseError, .unsupportedCipher(format == "PEM" ? "PEM" : "PKCS#8"))
            }
        }
    }

    func testRsaKeysThatAreTooShort() throws {
        for format in ["RFC4716", "PEM", "PKCS8"] {
            let file = try keygen("short-\(format)", ["-t", "rsa", "-b", "1024", "-m", format])
            XCTAssertThrowsError(try SSHPrivateKey(text: file.key), format) {
                XCTAssertEqual($0 as? SSHPrivateKey.ParseError, .rsaSize(1024))
                XCTAssertEqual(SSHTerminal.keyProblem($0), "The RSA key has 1024 bits; 2048 to 8192 are supported.")
            }
        }
    }

    func testRsaKeysWithWrongNumbers() throws {
        let file = try keygen("pem", ["-t", "rsa", "-b", "2048", "-m", "PEM"])
        let der = try XCTUnwrap(SSHPrivateKey.pem(file.key)).1
        XCTAssertNoThrow(try RSAKeyFile.pkcs1(der))
        var outer = DERReader(der)
        var fields = DERReader(try XCTUnwrap(outer.element(0x30)))
        let numbers = try (0..<9).map { _ in try XCTUnwrap(fields.integer()) }
        func rewritten(_ change: (inout [[UInt8]]) -> Void) -> [UInt8] {
            var changed = numbers
            change(&changed)
            return DERReader.write(0x30, changed.flatMap(DERReader.integer))
        }
        XCTAssertEqual(rewritten { _ in }, der)
        func refused(_ what: String, _ body: () throws -> NIOSSHPrivateKey) {
            XCTAssertThrowsError(try body(), what) { XCTAssertEqual($0 as? SSHPrivateKey.ParseError, .damaged, what) }
        }
        // (the secret itself, 3, is not used where the primes are there)
        for index in 1..<9 where index != 3 { refused("number \(index)") { try RSAKeyFile.pkcs1(rewritten { $0[index][$0[index].count / 2] ^= 0x10 }) } }
        refused("a version with more primes") { try RSAKeyFile.pkcs1(rewritten { $0[0] = [1] }) }
        refused("a number missing") { try RSAKeyFile.pkcs1(rewritten { $0.removeLast() }) }
        for count in stride(from: 0, to: der.count, by: 97) { refused("cut at \(count)") { try RSAKeyFile.pkcs1(Array(der.prefix(count))) } }

        // OpenSSH's order of the numbers; the exponents of the primes are worked out
        func openSSH(_ n: [UInt8], _ e: [UInt8], _ d: [UInt8], _ c: [UInt8], _ p: [UInt8], _ q: [UInt8]) throws -> NIOSSHPrivateKey {
            try RSAKeyFile.openSSH(modulus: n, exponent: e, secret: d, coefficient: c, p: p, q: q)
        }
        let (n, e, d, p, q, c) = (numbers[1], numbers[2], numbers[3], numbers[4], numbers[5], numbers[8])
        XCTAssertEqual(try openSSH([0] + n, e, d, c, [0] + p, [0] + q).publicKey, try RSAKeyFile.pkcs1(der).publicKey)
        XCTAssertEqual(RSAKeyFile.remainder(d, p.dropLast() + [p.last! & 0xFE]), numbers[6])
        XCTAssertEqual(RSAKeyFile.remainder(d, q.dropLast() + [q.last! & 0xFE]), numbers[7])
        refused("primes the wrong way round") { try openSSH(n, e, d, c, q, p) }
        refused("another modulus") { try openSSH(Array(n.dropLast()) + [n.last! ^ 2], e, d, c, p, q) }
        refused("no prime") { try openSSH(n, e, d, c, [], q) }
        refused("one is no prime") { try openSSH(n, e, d, c, [1], q) }
        refused("an even prime") { try openSSH(n, e, d, c, Array(p.dropLast()) + [2], q) }
        refused("a secret longer than the modulus") { try openSSH(n, e, d + [0, 0], c, p, q) }
    }

    func testRemainders() {
        XCTAssertEqual(RSAKeyFile.remainder([100], [7]), [2])
        XCTAssertEqual(RSAKeyFile.remainder([7], [7]), [])
        XCTAssertEqual(RSAKeyFile.remainder([], [7]), [])
        XCTAssertEqual(RSAKeyFile.remainder([5], [1, 0, 0, 0, 0]), [5])
        // 2^64 - 1 mod 2^32 + 1 = 0, mod 2^32 - 1 = 0; 2^64 mod 2^32 + 1 = 1
        XCTAssertEqual(RSAKeyFile.remainder([UInt8](repeating: 0xFF, count: 8), [1, 0, 0, 0, 1]), [])
        XCTAssertEqual(RSAKeyFile.remainder([UInt8](repeating: 0xFF, count: 8), [0xFF, 0xFF, 0xFF, 0xFF]), [])
        XCTAssertEqual(RSAKeyFile.remainder([1] + [UInt8](repeating: 0, count: 8), [1, 0, 0, 0, 1]), [1])
        // against numbers that fit into 64 bits
        var random = SystemRandomNumberGenerator()
        for _ in 0..<2000 {
            let (a, m) = (UInt64.random(in: 0 ... .max, using: &random), UInt64.random(in: 1 ... .max, using: &random) >> UInt64.random(in: 0...50, using: &random) | 1)
            func bytes(_ value: UInt64) -> [UInt8] { withUnsafeBytes(of: value.bigEndian) { Array($0.drop { $0 == 0 }) } }
            XCTAssertEqual(RSAKeyFile.remainder(bytes(a), bytes(m)), bytes(a % m), "\(a) mod \(m)")
        }
    }

    func testRubbishIsRefusedWithWords() throws {
        let rsa = try keygen("rsa", ["-t", "rsa", "-b", "2048"])
        XCTAssertTrue(SSHTerminal.keyProblem(SSHPrivateKey.ParseError.unsupportedType("DSA")).contains("Ed25519"))
        XCTAssertThrowsError(try SSHPrivateKey(text: "hello")) { XCTAssertEqual($0 as? SSHPrivateKey.ParseError, .notAKey) }
        XCTAssertFalse(SSHPrivateKey.looksLikeKey(rsa.pub))
        let cut = String(rsa.key.prefix(200)) + "\n-----END OPENSSH PRIVATE KEY-----\n"
        XCTAssertThrowsError(try SSHPrivateKey(text: cut))
    }

    func testAKeyWithWindowsLineEndsAndIndentation() throws {
        let file = try keygen("crlf", ["-t", "ed25519"])
        let mangled = file.key.split(separator: "\n").map { "  " + $0 }.joined(separator: "\r\n")
        try assertParses((mangled, file.pub), kind: .ed25519)
    }

    func testFingerprintsAsSshKeygenWritesThem() throws {
        for (name, arguments) in [("fp-ed", ["-t", "ed25519"]), ("fp-ec", ["-t", "ecdsa", "-b", "256"]), ("fp-rsa", ["-t", "rsa", "-b", "2048"])] {
            let file = try keygen(name, arguments)
            let listed = try run("/usr/bin/ssh-keygen", ["-l", "-E", "sha256", "-f", name + ".pub"])
            let expected = listed.split(separator: " ")[1]
            let info = SSHHostKey(host: "h", port: 22, openSSH: file.pub)
            XCTAssertEqual(info.fingerprint, String(expected), name)
            XCTAssertEqual(SSHHostKey.openSSHFingerprint(hex: info.sha256), info.fingerprint)
            XCTAssertEqual(info.sha256.count, 64)
        }
        XCTAssertEqual(SSHHostKey(host: "h", port: 22, openSSH: "ssh-ed25519 AAAA").algorithmName, "Ed25519")
        XCTAssertNil(SSHHostKey.openSSHFingerprint(hex: "abc"))
    }

    func testBlowfishIsTheReferenceCipher() {
        // Schneier's test vector: key 0x0000000000000000, plaintext 0x0000000000000000 → 0x4EF997456198DD78 (the standard key schedule)
        var blowfish = Blowfish()
        blowfish.expand0(key: [0, 0, 0, 0, 0, 0, 0, 0])
        let (l, r) = blowfish.encipher(0, 0)
        XCTAssertEqual(String(format: "%08X%08X", l, r), "4EF997456198DD78")
    }

    func testBcryptPbkdfSpreadsTheOutputWithAStride() {
        let key = BcryptPBKDF.derive(password: Array("password".utf8), salt: Array("salt".utf8), keyLength: 48, rounds: 2)
        XCTAssertEqual(key?.count, 48)
        XCTAssertNotEqual(key, BcryptPBKDF.derive(password: Array("password".utf8), salt: Array("salt".utf8), keyLength: 48, rounds: 3))
        XCTAssertNil(BcryptPBKDF.derive(password: [], salt: [1], keyLength: 32, rounds: 1))
        XCTAssertNil(BcryptPBKDF.derive(password: [1], salt: [1], keyLength: 32, rounds: 0))
    }
}
