// MatGate: this file is not part of swift-nio-ssh (see MATGATE.md): the tests of the RSA keys MatGate added.

import Crypto
import Foundation
import NIOCore
import NIOEmbedded
import Security
import XCTest

@testable import NIOSSH

final class RSATests: XCTestCase {
    /// Keys made once for all tests (a random one each run).
    nonisolated(unsafe) private static let keys: [Int: SecKey] = Dictionary(uniqueKeysWithValues: [1024, 2048, 3072].map { ($0, secKey($0)) })
    private static let key = try! NIOSSHPrivateKey(rsaKey: keys[2048]!)

    private static func secKey(_ bits: Int) -> SecKey {
        SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: bits] as CFDictionary, nil)!
    }

    private func numbers(_ key: NIOSSHPrivateKey = RSATests.key) -> (n: Data, e: Data) {
        guard case .rsa(let rsa) = key.publicKey.backingKey else { fatalError() }
        return (rsa.modulus, rsa.exponent)
    }

    /// A key blob with the numbers as given (raw mpints).
    private func blob(e: Data, n: Data) -> ByteBuffer {
        var buffer = ByteBuffer()
        buffer.writeSSHString("ssh-rsa".utf8)
        buffer.writeSSHString(e)
        buffer.writeSSHString(n)
        return buffer
    }

    private func assertRefused(_ blob: ByteBuffer, _ error: NIOSSHRSAKeyError, line: UInt = #line) {
        var blob = blob
        XCTAssertThrowsError(try blob.readSSHHostKey(), line: line) { XCTAssertEqual($0 as? NIOSSHRSAKeyError, error, line: line) }
    }

    // MARK: - keys

    func testTheBlobOfAKeyThereAndBack() throws {
        let line = String(openSSHPublicKey: Self.key.publicKey)
        XCTAssertTrue(line.hasPrefix("ssh-rsa AAAAB3NzaC1yc2EAAAADAQAB"))
        XCTAssertEqual(try NIOSSHPublicKey(openSSHPublicKey: line), Self.key.publicKey)
        let other = try NIOSSHPrivateKey(rsaKey: Self.keys[3072]!).publicKey
        XCTAssertNotEqual(other, Self.key.publicKey)
        XCTAssertEqual(Set([other, Self.key.publicKey, Self.key.publicKey]).count, 2)
        XCTAssertEqual(Self.key.hostKeyAlgorithms, ["rsa-sha2-512", "rsa-sha2-256"])
    }

    func testKeysThatAreTooShortOrNoneAtAll() {
        XCTAssertThrowsError(try NIOSSHPrivateKey(rsaKey: Self.keys[1024]!)) { XCTAssertEqual($0 as? NIOSSHRSAKeyError, .size(1024)) }
        let ec = SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256] as CFDictionary, nil)!
        XCTAssertThrowsError(try NIOSSHPrivateKey(rsaKey: ec)) { XCTAssertEqual($0 as? NIOSSHRSAKeyError, .invalid) }
    }

    func testBlobsWithWrongNumbers() throws {
        let (n, e) = numbers()
        let signed = Data([0]) + n
        var good = blob(e: e, n: signed)
        XCTAssertNoThrow(try good.readSSHHostKey())
        // too short, too long, one bit below the limit
        assertRefused(blob(e: e, n: signed.prefix(129)), .size(1024))
        assertRefused(blob(e: e, n: Data([0]) + Data(repeating: 0xFF, count: 1025)), .size(8200))
        assertRefused(blob(e: e, n: Data([0x7F]) + n.dropFirst()), .size(2047))
        // negative, a zero too many, empty, even
        assertRefused(blob(e: e, n: n), .invalid)
        assertRefused(blob(e: e, n: Data([0]) + signed), .invalid)
        assertRefused(blob(e: e, n: Data()), .invalid)
        assertRefused(blob(e: e, n: signed.dropLast() + [signed.last! & 0xFE]), .invalid)
        // exponents: none, zero, one, even, negative, 33 bits
        for wrong in [[], [0], [1], [2], [0x81], [0, 1], [1, 0, 0], [1, 0, 0, 0, 1]] as [[UInt8]] {
            assertRefused(blob(e: Data(wrong), n: signed), .invalid)
        }
        for rare in [[3], [35], [0, 0x81]] as [[UInt8]] {
            var buffer = blob(e: Data(rare), n: signed)
            XCTAssertNotNil(try buffer.readSSHHostKey(), "\(rare)")
        }
        // cut off: nothing is read
        var cut = blob(e: e, n: signed)
        cut.moveWriterIndex(to: cut.writerIndex - 1)
        XCTAssertNil(try cut.readSSHHostKey())
    }

    // MARK: - signatures

    func testSignaturesOfBothKinds() throws {
        let digest = SHA256.hash(data: Data("hello".utf8))
        for algorithm in RSASignatureAlgorithm.allCases {
            let signature = try Self.key.signing(with: algorithm).sign(digest: digest)
            XCTAssertEqual(signature.rsaAlgorithm, algorithm)
            XCTAssertTrue(Self.key.publicKey.isValidSignature(signature, for: digest))
            XCTAssertTrue(Self.key.publicKey.isValidSignature(signature, for: ByteBuffer(bytes: digest)))
            XCTAssertFalse(Self.key.publicKey.isValidSignature(signature, for: SHA256.hash(data: Data("hallo".utf8))))
            XCTAssertFalse(try NIOSSHPrivateKey(rsaKey: Self.keys[3072]!).publicKey.isValidSignature(signature, for: digest))
            XCTAssertFalse(NIOSSHPrivateKey(ed25519Key: .init()).publicKey.isValidSignature(signature, for: digest))

            var wire = ByteBuffer()
            wire.writeSSHSignature(signature)
            var name = wire
            XCTAssertEqual(name.readSSHStringAsString(), algorithm.rawValue)
            XCTAssertEqual(name.readSSHString()?.readableBytes, 256)
            XCTAssertEqual(try wire.readSSHSignature(), signature)
        }
    }

    func testSignaturesThatAreWrong() throws {
        let digest = SHA256.hash(data: Data("hello".utf8))
        guard case .rsa(let good) = try Self.key.sign(digest: digest).backingSignature else { return XCTFail("no RSA") }
        func valid(_ bytes: Data, _ algorithm: RSASignatureAlgorithm = .sha512) -> Bool {
            Self.key.publicKey.isValidSignature(NIOSSHSignature(backingSignature: .rsa(.init(algorithm: algorithm, bytes: bytes))), for: digest)
        }
        XCTAssertTrue(valid(good.bytes))
        XCTAssertFalse(valid(good.bytes, .sha256), "the hash is not the one named")
        XCTAssertFalse(valid(Data()))
        XCTAssertFalse(valid(good.bytes.dropLast()))
        XCTAssertFalse(valid(good.bytes + [0]))
        XCTAssertFalse(valid(Data([0]) + good.bytes))
        XCTAssertFalse(valid(Data(count: 256)))
        XCTAssertFalse(valid(good.bytes.dropLast() + [good.bytes.last! ^ 1]))
        XCTAssertFalse(valid(numbers().n))
        // a server may leave out leading zeros
        var short: Data?
        var message = Data("0".utf8)
        for number in 0..<5000 where short == nil {
            message = Data("\(number)".utf8)
            let bytes = try Self.key.sign(digest: SHA256.hash(data: message))
            if case .rsa(let signature) = bytes.backingSignature, signature.bytes.first == 0 { short = signature.bytes.dropFirst() }
        }
        let stripped = NIOSSHSignature(backingSignature: .rsa(.init(algorithm: .sha512, bytes: Data(try XCTUnwrap(short)))))
        XCTAssertTrue(Self.key.publicKey.isValidSignature(stripped, for: SHA256.hash(data: message)))
    }

    func testASha1SignatureIsNotRead() {
        var wire = ByteBuffer()
        wire.writeSSHString("ssh-rsa".utf8)
        wire.writeSSHString(Data(count: 256))
        XCTAssertThrowsError(try wire.readSSHSignature()) { XCTAssertEqual(($0 as? NIOSSHError)?.type, .unknownSignature) }
        XCTAssertNil(RSASignatureAlgorithm(rawValue: "ssh-rsa"))
        XCTAssertFalse(SSHKeyExchangeStateMachine.supportedServerHostKeyAlgorithms.contains("ssh-rsa"))
    }

    // MARK: - against OpenSSL

    // A key made for this test with `openssl genrsa -traditional` (nobody's), its public half as `ssh-keygen -y` writes it, and what
    // `openssl dgst -sha512/-sha256 -sign` makes of "MatGate": the padding has no chance in it.
    private static let fixtureKey = """
        MIIEowIBAAKCAQEAxMEIw+Fjs7WW19rB8PYJ5C1lb0dH4dnjpCJw7PZNjUt0gV9rRDrVxKbGQpQE5ZdEyzFO/AEm7SaLqOsRBwO0nOAn09ylq5svWZEjCkic0axPKiW+mU\
        5q9eoCInl4BI2tunfWjOIcWeptgX4gm1JPnxBkgJSC72vx3AmJTP5goJkfbMucMUG1BHCkh4FSk9/leqngQtQ2fIRpG418SrjW4T+ORAlg8Iv/znttKD9XjwVIq9rsqpWc\
        K7N21j3niff6BaoxSYU5QYg4TGv1c2UQM18XO7X1+iYhbt0JZahZxIJ09ramhsfq1GWBpL0W9yP3ZC/WST6DV27iDg5aLwMCYwIDAQABAoIBADYVlfI6X6zDqt5VDODO0T\
        M+41Yucuz7dx7kNMR+hBzl8/WoJBVSUvbGnVMp2xq9dTShrkOJkYi5AsUBMOILu7cvyuLrEUNV2jM1uTsXcLwWMIC2dWkw7CgDFmkhmMMvquTKElkRwpdY4Jcq842el7Jy\
        0B2kNUXZF1fT60EV37vlP8oEq6FaixPwxqR0UDR0Y5AO2f+G7iVWTGBWNJ6u2lJmHYVNi7FU2B1Z+Czt3ZJpvfBn0DEwj6/5GoOF4riw+tzeyt7/0HFe53i2TZ6vpByZVa\
        4BkznLYKBeiHSWvGLaxjVrPvm0/TR8yMT7ikhyinTls01V25tiN8i2wNV9ukkCgYEA8doF/uLolE7HcTTIcQUd8aOlXrSs/V/JFWvynvfGgeqOGTVXVUI7EZcTeLBPDPex\
        23l9LGbQcvkPrmaf5IStcme6mL0ecWx/SokmMT0bN3UAtv0iCnY1ak5iIH/dFs3nNOzOS8GcGJt5MUohjHxZex/IBoM+pHLtCilvldE7JhcCgYEA0EOgtxGyHwpFiOiy/R\
        YhqL70G0N6iw9ITEX4jeAXcwd70HA8DpE/jyHKd9EF3qxsgLviMo8LycvCdMyMJVhBbV9bufIftUyYmRMJ4RLQzjXX20XoIJ1E0hLHb2WrpNJhxKz3HRHEAFtP97aAcB6c\
        WH5TJZqHFVCfTI+tVtCmQZUCgYAFxnwQKyD8sajnligXMtUVOSAw08Wxw0DNByfjDe2qmoxMI87zFULN17q6ThOFLsELiaoojkf6BuKN+ptk3Jo7uihlj1aTxNCBWicUU+\
        47c8rRk9flQg9ie36yYftImSAlTmZavsPYfpX1TFziuvF0FD01kprDWI86h+THQhjUfwKBgQCLsYEAqq72YRZpEeTVG94x6Puluepdkj+lYZ2p1HEGKDPliRLPlp+yazD6\
        k0rDpJYW929vCEIY9kKVw4oRlpQ0P60wGXcpTZphusJ6pPtIBhemrcpY7gR2gEAjuWebY75OhNIwPnVg497Mwi5+hhnKxdkRtQf8xRpE6W6Ud9m8zQKBgBBYhotRmOrHhl\
        gaAYuKcjqDLMrKEVvj232sPU1j6t7PIbjjSb/lnT4vdpFGQrLNJjrm78qYO+Rh6j2XP3mQlqP5cy5/Pxi3NsiCXmPthfo7GEX4iHGjQWdRu1QEqLqtyCnMvWa0nnra2CyU\
        FPg3J+HW/9DBGhwMGwg1gbkAi4lZ
        """
    private static let fixturePublic = """
        ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQDEwQjD4WOztZbX2sHw9gnkLWVvR0fh2eOkInDs9k2NS3SBX2tEOtXEpsZClATll0TLMU78ASbtJouo6xEHA7Sc4CfT3K\
        Wrmy9ZkSMKSJzRrE8qJb6ZTmr16gIieXgEja26d9aM4hxZ6m2BfiCbUk+fEGSAlILva/HcCYlM/mCgmR9sy5wxQbUEcKSHgVKT3+V6qeBC1DZ8hGkbjXxKuNbhP45ECWDw\
        i//Oe20oP1ePBUir2uyqlZwrs3bWPeeJ9/oFqjFJhTlBiDhMa/VzZRAzXxc7tfX6JiFu3QllqFnEgnT2tqaGx+rUZYGkvRb3I/dkL9ZJPoNXbuIODlovAwJj
        """
    private static let fixtureSHA512 = """
        FnhEgvYsDrX+WYTQku0XaZ7wZgDmpDdxYOl78pcNopItuXZ8Jqn1lThkk/ziOzW2QllucEevl/L/z3jedxPY8m8UmuAYRLVL+jmk0kaXJcMrhIvOfVGAWFcRWIymERkB/v\
        MJbXtDxF1OrknkrD/XoAL8/8R4WSrs6xz/DW1BmJhAr28NaWw4qqgixT7hZKGv8WDdetr10ynWMfV1XO6eZ6Pykfinuh6PhE7qQRmmRhpDIRZIATR1ZnqgZqG3JU570DsI\
        0kL7Sb1kB7ORF89y2ryNpdIUQQ69ne3b5rWhYuC9DJdySwKPaw5R3SuQ2pz7zhgKmPPAcqevKO9g7bYHgA==
        """
    private static let fixtureSHA256 = """
        v/58x7xOCaovwFkSbaAk3mUE4MnjskErGikST1oxu/EP3LWcEXvhvtmMxvIDosgbMob6ME+igwus6Ta4Crd9BoZy8maAc79uJ/89yx1xmdZkM8efsbbLTQA10fP89w9Zcx\
        5t+VzZnZ4vNdOG09dBV0oD6aIjUPquuflLqgvTDV18KMyR6ZRVb2M70yYVbi2THrThcpBRltsgP7n/BygYjf2I3Rz2mcFSchsAt1BqDAPxC0/PovfZSnZWRGxt4kp69kgh\
        XDTF/jW0vjdwaXxOxvW3LMIqyBC0tZsLzyzTWjH57TY8vHP5zIpUk59XrZCvxUxxb3g0HTZBGT6n/zbHhw==
        """

    func testKnownAnswersOfOpenSSL() throws {
        let der = try XCTUnwrap(Data(base64Encoded: Self.fixtureKey))
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary
        let key = try NIOSSHPrivateKey(rsaKey: try XCTUnwrap(SecKeyCreateWithData(der as CFData, attributes, nil)))
        XCTAssertEqual(String(openSSHPublicKey: key.publicKey), Self.fixturePublic)
        let message = ByteBuffer(string: "MatGate")
        for (algorithm, expected) in [(RSASignatureAlgorithm.sha512, Self.fixtureSHA512), (.sha256, Self.fixtureSHA256)] {
            guard case .rsa(let rsa) = key.signing(with: algorithm).backingKey else { return XCTFail("no RSA") }
            let signature = try rsa.signature(for: message.readableBytesView)
            XCTAssertEqual(signature.bytes.base64EncodedString(), expected, algorithm.rawValue)
            var wire = ByteBuffer()
            wire.writeSSHString(algorithm.rawValue.utf8)
            wire.writeSSHString(try XCTUnwrap(Data(base64Encoded: expected)))
            let read = try XCTUnwrap(try wire.readSSHSignature())
            XCTAssertTrue(try NIOSSHPublicKey(openSSHPublicKey: Self.fixturePublic).isValidSignature(read, for: message))
        }
    }

    // MARK: - what the server takes

    func testTheOrderOfTheAlgorithms() {
        func order(_ list: String?) -> [RSASignatureAlgorithm] {
            RSASignatureAlgorithm.candidates(serverAlgorithms: list.map { $0.split(separator: ",") })
        }
        XCTAssertEqual(order(nil), [.sha512, .sha256])
        XCTAssertEqual(order("ssh-ed25519,rsa-sha2-256,rsa-sha2-512"), [.sha512])
        XCTAssertEqual(order("ssh-ed25519,rsa-sha2-256"), [.sha256])
        XCTAssertEqual(order("rsa-sha2-512"), [.sha512])
        // names neither: it may take them all the same – never SHA-1
        XCTAssertEqual(order("ssh-rsa,ssh-dss"), [.sha512, .sha256])
        XCTAssertEqual(order(""), [.sha512, .sha256])
    }

    func testRSAComesAfterTheOtherHostKeys() {
        XCTAssertEqual(SSHKeyExchangeStateMachine.supportedServerHostKeyAlgorithms,
                       ["ssh-ed25519", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp521", "rsa-sha2-512", "rsa-sha2-256"])
    }

    func testTheTypeAServerIsKnownByComesFirst() {
        let usual = SSHKeyExchangeStateMachine.supportedServerHostKeyAlgorithms
        func order(_ known: String?) -> [Substring] { SSHKeyExchangeStateMachine.serverHostKeyAlgorithms(knownKeyType: known) }
        XCTAssertEqual(order("ssh-rsa"), ["rsa-sha2-512", "rsa-sha2-256"] + usual.dropLast(2))
        XCTAssertEqual(order("ecdsa-sha2-nistp256").prefix(3), ["ecdsa-sha2-nistp256", "ssh-ed25519", "ecdsa-sha2-nistp384"])
        for unchanged in [nil, "ssh-ed25519", "ssh-dss", "", "rsa"] { XCTAssertEqual(order(unchanged), usual) }
        for known in ["ssh-rsa", "ecdsa-sha2-nistp521"] { XCTAssertEqual(Set(order(known)), Set(usual)) }
    }

    func testExtInfoThereAndBack() throws {
        let message = SSHMessage.ExtInfoMessage(extensions: [
            .init(name: "publickey-hostbound@openssh.com", value: ByteBuffer(string: "0")),
            .init(name: "server-sig-algs", value: ByteBuffer(string: "ssh-ed25519,rsa-sha2-256")),
            .init(name: "binary", value: ByteBuffer(bytes: [0, 0xFF])),
        ])
        var wire = ByteBuffer()
        wire.writeSSHMessage(.extInfo(message))
        XCTAssertEqual(wire.getInteger(at: 0, as: UInt8.self), 7)
        let whole = wire
        XCTAssertEqual(try wire.readSSHMessage(), .extInfo(message))
        XCTAssertEqual(message.serverSignatureAlgorithms, ["ssh-ed25519", "rsa-sha2-256"])
        XCTAssertNil(SSHMessage.ExtInfoMessage(extensions: []).serverSignatureAlgorithms)
        // more promised than sent
        var lying = ByteBuffer(bytes: [7, 0xFF, 0xFF, 0xFF, 0xFF])
        XCTAssertNil(try lying.readSSHMessage())
        var cut = whole
        cut.moveWriterIndex(to: cut.writerIndex - 1)
        XCTAssertNil(try cut.readSSHMessage())
    }

    func testTheFirstKeyExchangeOfAClientAsksForExtInfo() throws {
        func algorithms(_ role: SSHConnectionRole, rekeying: Bool) -> [Substring] {
            SSHKeyExchangeStateMachine(allocator: .init(), loop: EmbeddedEventLoop(), role: role, remoteVersion: "SSH-2.0-x",
                                       protectionSchemes: Constants.bundledTransportProtectionSchemes,
                                       previousSessionIdentifier: rekeying ? ByteBuffer(string: "id") : nil).createKeyExchangeMessage().keyExchangeAlgorithms
        }
        let client = SSHConnectionRole.client(.init(userAuthDelegate: Offers([]), serverAuthDelegate: Trusting()))
        let server = SSHConnectionRole.server(.init(hostKeys: [Self.key], userAuthDelegate: Takes { _ in true }))
        XCTAssertEqual(algorithms(client, rekeying: false).last, "ext-info-c")
        XCTAssertFalse(algorithms(client, rekeying: true).contains("ext-info-c"))
        XCTAssertFalse(algorithms(server, rekeying: false).contains("ext-info-c"))
    }

    // MARK: - signing in

    private let session = ByteBuffer(string: "a session")

    /// The state machine of a client after the service was accepted, with the first message it sends.
    private func signingIn(_ offers: Offers, algorithms: String?, loop: EmbeddedEventLoop) throws
        -> (UserAuthenticationStateMachine, SSHMessage.UserAuthRequestMessage?) {
        var machine = UserAuthenticationStateMachine(role: .client(.init(userAuthDelegate: offers, serverAuthDelegate: Trusting())), loop: loop, sessionID: session)
        machine.sendServiceRequest(try XCTUnwrap(machine.beginAuthentication()))
        if let algorithms {
            machine.receiveExtInfo(.init(extensions: [.init(name: "server-sig-algs", value: ByteBuffer(string: algorithms))]))
        }
        let first = try sent(machine.receiveServiceAccept(.init(service: "ssh-userauth")), loop)
        return (machine, first)
    }

    private func sent(_ future: EventLoopFuture<SSHMessage.UserAuthRequestMessage?>?, _ loop: EmbeddedEventLoop) throws -> SSHMessage.UserAuthRequestMessage? {
        loop.run()
        return try future?.wait()
    }

    /// The names of the algorithm in the request and in the signature; checks the signature over what RFC 4252 § 7 says.
    private func check(_ message: SSHMessage.UserAuthRequestMessage?, _ algorithm: RSASignatureAlgorithm, line: UInt = #line) throws {
        let message = try XCTUnwrap(message, line: line)
        var wire = ByteBuffer()
        wire.writeSSHMessage(.userAuthRequest(message))
        let whole = wire
        XCTAssertEqual(try wire.readSSHMessage(), .userAuthRequest(message), line: line)
        wire = whole
        XCTAssertEqual(wire.readInteger(as: UInt8.self), 50)
        XCTAssertEqual([wire.readSSHStringAsString(), wire.readSSHStringAsString(), wire.readSSHStringAsString()], ["anna", "ssh-connection", "publickey"])
        XCTAssertEqual(wire.readSSHBoolean(), true)
        XCTAssertEqual(wire.readSSHStringAsString(), algorithm.rawValue, line: line)
        var key = try XCTUnwrap(wire.readSSHString())
        XCTAssertEqual(key.readSSHStringAsString(), "ssh-rsa", line: line)
        // what is signed: the session, then the request up to the key
        var signed = ByteBuffer()
        var session = session
        signed.writeSSHString(&session)
        signed.writeBytes(whole.readableBytesView.prefix(wire.readerIndex))
        var signature = try XCTUnwrap(wire.readSSHString())
        XCTAssertEqual(signature.readSSHStringAsString(), algorithm.rawValue, line: line)
        let bytes = Data(try XCTUnwrap(signature.readSSHString()).readableBytesView)
        XCTAssertTrue(SecKeyVerifySignature(SecKeyCopyPublicKey(Self.keys[2048]!)!, algorithm.secKeyAlgorithm, Data(signed.readableBytesView) as CFData,
                                            bytes as CFData, nil), line: line)
    }

    private let refusal = SSHMessage.UserAuthFailureMessage(authentications: ["publickey", "password"], partialSuccess: false)

    func testTheServersListChoosesTheAlgorithm() throws {
        for (list, algorithm) in [("ssh-ed25519,rsa-sha2-512,rsa-sha2-256", RSASignatureAlgorithm.sha512), ("rsa-sha2-256,ssh-rsa", .sha256)] {
            let loop = EmbeddedEventLoop()
            let offers = Offers([.privateKey(.init(privateKey: Self.key))])
            var (machine, first) = try signingIn(offers, algorithms: list, loop: loop)
            try check(first, algorithm)
            machine.sendUserAuthRequest(first!)
            // refused: the key is not offered again, the delegate is asked
            XCTAssertNil(try sent(machine.receiveUserAuthFailure(refusal), loop))
            XCTAssertEqual(offers.asked, 2)
        }
    }

    func testWithoutAListBothAreTriedOnce() throws {
        let loop = EmbeddedEventLoop()
        let offers = Offers([.privateKey(.init(privateKey: Self.key)), .password(.init(password: "x"))])
        var (machine, message) = try signingIn(offers, algorithms: nil, loop: loop)
        try check(message, .sha512)
        machine.sendUserAuthRequest(message!)
        message = try sent(machine.receiveUserAuthFailure(refusal), loop)
        try check(message, .sha256)
        XCTAssertEqual(offers.asked, 1)
        machine.sendUserAuthRequest(message!)
        message = try sent(machine.receiveUserAuthFailure(refusal), loop)
        XCTAssertEqual(message?.method, .password("x"))
        XCTAssertEqual(offers.asked, 2)
        machine.sendUserAuthRequest(message!)
        XCTAssertNil(try sent(machine.receiveUserAuthFailure(refusal), loop))
    }

    func testAKeyThatWasTakenOrIsNoLongerWantedIsNotTriedAgain() throws {
        for failure in [SSHMessage.UserAuthFailureMessage(authentications: ["publickey", "password"], partialSuccess: true),
                        .init(authentications: ["password"], partialSuccess: false)] {
            let loop = EmbeddedEventLoop()
            let offers = Offers([.privateKey(.init(privateKey: Self.key))])
            var (machine, first) = try signingIn(offers, algorithms: nil, loop: loop)
            machine.sendUserAuthRequest(first!)
            XCTAssertNil(try sent(machine.receiveUserAuthFailure(failure), loop))
            XCTAssertEqual(offers.asked, 2)
        }
    }

    func testARequestWhoseNamesDiffer() throws {
        let signature = try Self.key.signing(with: .sha256).sign(digest: SHA256.hash(data: Data()))
        func request(_ name: String, _ key: NIOSSHPublicKey) -> ByteBuffer {
            var wire = ByteBuffer(bytes: [50])
            for text in ["anna", "ssh-connection", "publickey"] { wire.writeSSHString(text.utf8) }
            wire.writeSSHBoolean(true)
            wire.writeSSHString(name.utf8)
            wire.writeCompositeSSHString { $0.writeSSHHostKey(key) }
            wire.writeCompositeSSHString { $0.writeSSHSignature(signature) }
            return wire
        }
        var good = request("rsa-sha2-256", Self.key.publicKey)
        XCTAssertNoThrow(try good.readSSHMessage())
        var other = request("rsa-sha2-512", Self.key.publicKey)
        XCTAssertThrowsError(try other.readSSHMessage())
        var ed = request("rsa-sha2-256", NIOSSHPrivateKey(ed25519Key: .init()).publicKey)
        XCTAssertThrowsError(try ed.readSSHMessage())
        // SHA-1 is an algorithm nobody knows here
        var sha1 = request("ssh-rsa", Self.key.publicKey)
        XCTAssertEqual(try sha1.readSSHMessage(), .userAuthRequest(.init(username: "anna", service: "ssh-connection", method: .publicKey(.unknown))))
    }

    // MARK: - a client and a server

    func testAHostKeyThatIsRSA() throws {
        let trusting = Trusting()
        XCTAssertTrue(try connect(hostKeys: [Self.key], trusting: trusting, offers: Offers([.password(.init(password: "x"))])) { _ in true })
        XCTAssertEqual(trusting.seen, [Self.key.publicKey])
    }

    func testAServerWithBothKeysShowsTheOtherOne() throws {
        let ed = NIOSSHPrivateKey(ed25519Key: .init())
        let p256 = NIOSSHPrivateKey(p256Key: .init())
        for other in [ed, p256] {
            let trusting = Trusting()
            XCTAssertTrue(try connect(hostKeys: [Self.key, other], trusting: trusting, offers: Offers([.password(.init(password: "x"))])) { _ in true })
            XCTAssertEqual(trusting.seen, [other.publicKey])
        }
    }

    /// Also in a later key exchange: the server shows the key it is known by, and any other when it no longer has that one.
    func testAServerKnownByItsRSAKeyKeepsShowingIt() throws {
        let ed = NIOSSHPrivateKey(ed25519Key: .init())
        for (keys, shown) in [([ed, Self.key], Self.key), ([ed], ed)] {
            let trusting = Trusting()
            XCTAssertTrue(try connect(hostKeys: keys, trusting: trusting, offers: Offers([.password(.init(password: "x"))]), known: "ssh-rsa") { _ in true })
            XCTAssertEqual(trusting.seen, [shown.publicKey])
        }
    }

    func testAnRSAKeySignsIn() throws {
        var tries = 0
        let offers = Offers([.privateKey(.init(privateKey: Self.key))])
        XCTAssertTrue(try connect(hostKeys: [Self.key], trusting: Trusting(), offers: offers) { request in
            tries += 1
            XCTAssertEqual(request, .publicKey(.init(publicKey: Self.key.publicKey)))
            return tries == 2  // this server says nothing about its algorithms: the second try is rsa-sha2-256
        })
        XCTAssertEqual(tries, 2)
        XCTAssertEqual(offers.asked, 1)
    }

    /// The name of the algorithm in a server's signature must be the one agreed on.
    func testAHostKeySignatureOfTheOtherAlgorithm() throws {
        let digest = SHA256.hash(data: Data())
        let signature = try Self.key.signing(with: .sha256).sign(digest: digest)
        XCTAssertTrue(Self.key.publicKey.matches(negotiated: "rsa-sha2-256", signature: signature))
        XCTAssertFalse(Self.key.publicKey.matches(negotiated: "rsa-sha2-512", signature: signature))
        XCTAssertFalse(Self.key.publicKey.matches(negotiated: "ssh-rsa", signature: signature))
        XCTAssertFalse(Self.key.publicKey.matches(negotiated: "ssh-ed25519", signature: signature))
        let ed = NIOSSHPrivateKey(ed25519Key: .init())
        XCTAssertFalse(ed.publicKey.matches(negotiated: "rsa-sha2-512", signature: signature))
        XCTAssertFalse(Self.key.publicKey.matches(negotiated: "rsa-sha2-512", signature: try ed.sign(digest: digest)))
    }

    /// Whether a client signs in to a server in memory.
    private func connect(hostKeys: [NIOSSHPrivateKey], trusting: Trusting, offers: Offers, known: String? = nil,
                         takes: @escaping (NIOSSHUserAuthenticationRequest.Request) -> Bool) throws -> Bool {
        let loop = EmbeddedEventLoop()
        let client = EmbeddedChannel(loop: loop)
        let server = EmbeddedChannel(loop: loop)
        let done = Done()
        var configuration = SSHClientConfiguration(userAuthDelegate: offers, serverAuthDelegate: trusting)
        configuration.knownHostKeyType = known
        try client.pipeline.syncOperations.addHandlers([
            NIOSSHHandler(role: .client(configuration), allocator: client.allocator, inboundChildChannelInitializer: nil),
            done,
        ])
        try server.pipeline.syncOperations.addHandler(
            NIOSSHHandler(role: .server(.init(hostKeys: hostKeys, userAuthDelegate: Takes(takes))), allocator: server.allocator, inboundChildChannelInitializer: nil))
        try client.connect(to: .init(unixDomainSocketPath: "/fake")).wait()
        try server.connect(to: .init(unixDomainSocketPath: "/fake")).wait()
        var busy = true
        while busy {
            loop.run()
            busy = false
            while let data = try client.readOutbound(as: IOData.self) { try server.writeInbound(data); busy = true }
            while let data = try server.readOutbound(as: IOData.self) { try client.writeInbound(data); busy = true }
        }
        _ = try? client.finish()
        _ = try? server.finish()
        return done.signedIn
    }
}

/// Offers one after the other, then nothing.
private final class Offers: NIOSSHClientUserAuthenticationDelegate {
    private var list: [NIOSSHUserAuthenticationOffer.Offer]
    private(set) var asked = 0
    init(_ list: [NIOSSHUserAuthenticationOffer.Offer]) { self.list = list }

    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods, nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        asked += 1
        nextChallengePromise.succeed(list.isEmpty ? nil : .init(username: "anna", serviceName: "", offer: list.removeFirst()))
    }
}

private final class Trusting: NIOSSHClientServerAuthenticationDelegate {
    private(set) var seen: [NIOSSHPublicKey] = []
    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        seen.append(hostKey)
        validationCompletePromise.succeed(())
    }
}

private final class Takes: NIOSSHServerUserAuthenticationDelegate {
    let supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods = [.publicKey, .password]
    private let takes: (NIOSSHUserAuthenticationRequest.Request) -> Bool
    init(_ takes: @escaping (NIOSSHUserAuthenticationRequest.Request) -> Bool) { self.takes = takes }

    func requestReceived(request: NIOSSHUserAuthenticationRequest, responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>) {
        responsePromise.succeed(takes(request.request) ? .success : .failure)
    }
}

private final class Done: ChannelInboundHandler {
    typealias InboundIn = Any
    private(set) var signedIn = false
    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is UserAuthSuccessEvent { signedIn = true }
    }
}
