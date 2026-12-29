import CryptoKit
import Foundation
import MatFiles
import MatRemoteCore
import XCTest
@testable import MatSMB

/// The algorithms and messages of SMB 3 against published examples (RFC 4493, RFC 3610, IEEE's GCM example, Microsoft's `SMBExamples`), values made with
/// OpenSSL ("cross"), and whatever a hostile server may send.
final class SMB3CryptoTests: XCTestCase {
    private func hex(_ text: String) -> [UInt8] { SMBExamples.bytes(text) }
    private func cmac(_ key: [UInt8], _ message: [UInt8]) throws -> [UInt8] { try message.withUnsafeBytes { try SMBCrypto.cmac(key: key, $0) } }
    private func pattern(_ count: Int, _ step: Int) -> [UInt8] { (0..<count).map { UInt8(truncatingIfNeeded: $0 * step + 7) } }

    func testCMAC() throws {
        let key = hex("2b7e151628aed2a6abf7158809cf4f3c")
        let message = hex("6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e5130c81c46a35ce411e5fbc1191a0a52eff69f2445df4f9b17ad2b417be66c3710")
        for (count, tag) in [(0, "bb1d6929e95937287fa37d129b756746"), (16, "070a16b46b4d4144f79bdd9dd04a287c"), (40, "dfa66747de9ae63030ca32611497c827"),
                             (64, "51f0bebf7e3b9d92fc49741779363cfe")] {
            XCTAssertEqual(try cmac(key, Array(message[..<count])), hex(tag), "\(count)")
        }
        // more than goes through at once (cross)
        XCTAssertEqual(try cmac(pattern(16, 3), pattern(70000, 13)), hex("6ea3fa9891cb4fdc976ab3d887cbc9a5"))
    }

    func testGMAC() throws {
        let message = hex("D609B1F056637A0D46DF998D88E5222AB2C2846512153524C0895E8108000F101112131415161718191A1B1C1D1E1F202122232425262728292A2B2C2D2E2F30313233340001")
        XCTAssertEqual(try message.withUnsafeBytes { try SMBCrypto.gmac(key: hex("AD7A2BD03EAC835A6F620FDCB506B345"), nonce: hex("12153524C0895E81B2C28465"), $0) },
                       hex("F09478A9B09007D06F46E9B6A1DA25DD"))
        XCTAssertEqual(try pattern(100, 13).withUnsafeBytes { try SMBCrypto.gmac(key: pattern(16, 3), nonce: pattern(12, 5), $0) }, hex("9a2d110f4c90e2eefda09492373f30ad"))
    }

    func testCCM() throws {
        // RFC 3610, packet vector 1
        let key = hex("C0C1C2C3C4C5C6C7C8C9CACBCCCDCECF"), nonce = hex("00000003020100A0A1A2A3A4A5"), head = hex("0001020304050607")
        let message = hex("08090A0B0C0D0E0F101112131415161718191A1B1C1D1E")
        let sealed = try SMBCrypto.sealCCM(key: key, nonce: nonce, authenticated: head, message, tagLength: 8)
        XCTAssertEqual(sealed.bytes, hex("588C979A61C663D2F066D0C2C0F989806D5F6B61DAC384"))
        XCTAssertEqual(sealed.tag, hex("17E8D12CFDF926E0"))
        XCTAssertEqual(try SMBCrypto.openCCM(key: key, nonce: nonce, authenticated: head, sealed.bytes[...], tag: sealed.tag), message)
        // with the lengths SMB has (cross)
        for (bytes, count, digest, tag) in [(16, 0, "e3b0c44298fc1c14", "0de98679745bcb12a27aec6f81e4a8a6"), (16, 1, "d4f09e5c5af99a24", "c4971d37255045b325703bdcbc7b1304"),
                                            (16, 100, "0cf969038c5bd55e", "dd619cf922c29f6426e635f8a68bf0d3"), (32, 100, "56d871b547384307", "b47b00346abe90556de74ebe8cdf16d9"),
                                            (32, 70000, "c7d73baee8058a06", "c62b979981cccf2088094b128a807dea")] {
            let sealed = try SMBCrypto.sealCCM(key: pattern(bytes, 3), nonce: pattern(11, 5), authenticated: pattern(32, 11), pattern(count, 13))
            XCTAssertEqual(Array(Array(SHA256.hash(data: sealed.bytes)).prefix(8)), hex(digest), "\(bytes) \(count)")
            XCTAssertEqual(sealed.tag, hex(tag), "\(bytes) \(count)")
        }
    }

    func testTheKeysOfSMB30() {
        for (session, signing) in [("7CD451825D0450D235424E44BA6E78CC", "0B7E9C5CAC36C0F6EA9AB275298CEDCE"), ("4E01A2B313BCF660CC250BEF021AEDE6", "BA1A17DBBFEC349BCA105563D598952F"),
                                   ("B4546771B515F766A86735532DD6C4F0", "F773CD23C18FD1E08EE510CADA7CF852")] {
            XCTAssertEqual(SMBProtection.keys(dialect: .smb300, sessionKey: hex(session), preauth: [], cipherKeyLength: 16).signing, hex(signing))
        }
        let first = SMBProtection.keys(dialect: .smb302, sessionKey: hex("7CD451825D0450D235424E44BA6E78CC"), preauth: [], cipherKeyLength: 16)
        XCTAssertEqual(first.toServer, hex("FAD27796665B313EBB578F388632B4F7"))
        XCTAssertEqual(first.toClient, hex("B0F0427F7CEB416D1D9DCC0CD4F99447"))
    }

    func testTheHashAndTheKeysOfSMB311() {
        var hash = [UInt8](repeating: 0, count: 64)
        for message in [SMBExamples.negotiateRequest, SMBExamples.negotiateAnswer, SMBExamples.setupRequest1, SMBExamples.setupAnswer1, SMBExamples.setupRequest2] {
            hash = SMBCrypto.sha512(hash, message)
        }
        XCTAssertEqual(hash, SMBExamples.preauth)
        let keys = SMBProtection.keys(dialect: .smb311, sessionKey: SMBExamples.sessionKey, preauth: hash, cipherKeyLength: 16)
        XCTAssertEqual(keys.signing, SMBExamples.signingKey)
        XCTAssertEqual(keys.toServer, SMBExamples.toServerKey)
        XCTAssertEqual(keys.toClient, SMBExamples.toClientKey)
        // 256 bits (cross)
        XCTAssertEqual(SMBCrypto.derive(key: pattern(16, 3), label: Array("SMBC2SCipherKey".utf8) + [0], context: pattern(64, 11), bytes: 32),
                       hex("0040faa6febb8cb927d5665d557a117993b53ecb3d6c907e46212ada2ac399d0"))
    }

    private func example311(_ side: SMBProtection.Side = .client) -> SMBProtection {
        SMBProtection(dialect: .smb311, cipher: .aes128GCM, signing: .aesCMAC, sessionKey: SMBExamples.sessionKey, preauth: SMBExamples.preauth,
                      sessionID: 0x1000_0000_0025, side: side)
    }

    func testTheSignatureOfTheLastAnswerOfASignIn() {
        var answer = SMBExamples.setupAnswer2
        XCTAssertTrue(example311().isSigned(&answer, answer.indices))
        XCTAssertEqual(answer, SMBExamples.setupAnswer2, "left as it was")
    }

    func testTheEncryptedExamples() throws {
        XCTAssertEqual(try example311(.server).open(SMBExamples.writeSealed), SMBExamples.write)
        XCTAssertEqual(try example311().open(SMBExamples.writeAnswerSealed), SMBExamples.writeAnswer)
        let old = { SMBProtection(dialect: .smb300, cipher: .aes128CCM, signing: .aesCMAC, sessionKey: SMBExamples.session30, preauth: [], sessionID: 0x8_E400_1400_0011, side: $0) }
        XCTAssertEqual(try old(.server).open(SMBExamples.write30Sealed), SMBExamples.write30)
        XCTAssertEqual(try old(.client).open(SMBExamples.write30AnswerSealed), SMBExamples.write30Answer)
        // the same bytes from the same nonce
        let whole = SMBExamples.writeSealed
        let sealed = try SMBCrypto.sealGCM(key: SMBExamples.toServerKey, nonce: Array(whole[20..<32]), authenticated: Array(whole[20..<52]), SMBExamples.write)
        XCTAssertEqual(sealed.bytes, Array(whole[52...]))
        XCTAssertEqual(sealed.tag, Array(whole[4..<20]))
    }

    private func pair(_ dialect: SMBDialect, _ cipher: SMBCipher?, _ signing: SMBSigning = .aesCMAC) -> (client: SMBProtection, server: SMBProtection) {
        func one(_ side: SMBProtection.Side) -> SMBProtection {
            SMBProtection(dialect: dialect, cipher: cipher, signing: signing, sessionKey: pattern(16, 9), preauth: pattern(64, 3), sessionID: 0x1234_5678_9ABC, side: side)
        }
        return (one(.client), one(.server))
    }

    private var message: [UInt8] {
        var header = SMBHeader(command: .read, messageID: 77)
        header.sessionID = 0x1234_5678_9ABC
        return header.bytes + pattern(90, 7)
    }

    /// Every bit of a packet counts: the tag, the nonce, the length, the flags, the session and the message.
    func testAFlippedBitAnywhereInAnEncryptedPacket() throws {
        for (dialect, cipher) in [(SMBDialect.smb300, SMBCipher.aes128CCM)] + SMBCipher.allCases.map({ (.smb311, $0) }) {
            let (client, server) = pair(dialect, cipher)
            let packet = try server.seal(message)
            XCTAssertEqual(try client.open(packet), message)
            for index in packet.indices {
                for bit in [0, 3, 7] {
                    var changed = packet
                    changed[index] ^= 1 << bit
                    XCTAssertThrowsError(try client.open(changed), "\(cipher) byte \(index) bit \(bit)")
                }
            }
            for count in [0, 4, 51, 52, 60, packet.count - 1] { XCTAssertThrowsError(try client.open(Array(packet[..<count])), "\(count)") }
            XCTAssertThrowsError(try client.open(packet + [0]))
            // its own packet sent back to it
            XCTAssertThrowsError(try client.open(try client.seal(message)))
        }
        XCTAssertThrowsError(try pair(.smb210, .aes128GCM).client.seal(message), "SMB 2 has no encryption")
    }

    func testAFlippedBitAnywhereInASignedMessage() throws {
        for (dialect, signing) in [(SMBDialect.smb202, SMBSigning.hmacSHA256), (.smb210, .aesGMAC), (.smb300, .aesCMAC), (.smb302, .aesCMAC), (.smb311, .hmacSHA256),
                                   (.smb311, .aesCMAC), (.smb311, .aesGMAC)] {
            let (client, server) = pair(dialect, nil, signing)
            // in the middle of a packet
            var signed = [UInt8](repeating: 5, count: 8) + message + [UInt8](repeating: 6, count: 8)
            let range = 8..<8 + message.count
            try server.sign(&signed, range)
            XCTAssertEqual(signed.prefix(8), [5, 5, 5, 5, 5, 5, 5, 5])
            XCTAssertTrue(client.isSigned(&signed, range), "\(dialect) \(signing)")
            for index in range {
                var changed = signed
                changed[index] ^= 1 << (index % 8)
                XCTAssertFalse(client.isSigned(&changed, range), "\(dialect) \(signing) byte \(index)")
            }
            var plain = message
            XCTAssertFalse(client.isSigned(&plain, plain.indices), "not signed at all")
            XCTAssertFalse(client.isSigned(&signed, 8..<40))
            if signing == .aesGMAC, dialect == .smb311 {
                var own = message
                try client.sign(&own, own.indices)
                XCTAssertFalse(client.isSigned(&own, own.indices), "its own message sent back to it")
            }
        }
    }

    func testNoNonceTwice() throws {
        for cipher in SMBCipher.allCases {
            let client = pair(.smb311, cipher).client
            var seen: Set<[UInt8]> = []
            for _ in 0..<2000 { XCTAssertTrue(seen.insert(Array(try client.seal(message)[20..<20 + cipher.nonceLength])).inserted) }
        }
    }

    /// Only the device's own part, in the pieces of a transfer; printed for docs/MATGATE.md.
    func testTheSpeedOnThisDevice() throws {
        let piece = pattern(1 << 20, 13)
        for cipher in SMBCipher.allCases {
            let (client, server) = pair(.smb311, cipher)
            var start = ContinuousClock.now
            var packet: [UInt8] = []
            for _ in 0..<50 { packet = try client.seal(piece) }
            let up = start.duration(to: .now)
            start = .now
            for _ in 0..<50 { _ = try server.open(packet) }
            print("speed of \(cipher), 50 MB: encrypted in \(up), decrypted in \(start.duration(to: .now))")
        }
        for signing in SMBSigning.allCases {
            let client = pair(.smb311, nil, signing).client
            let start = ContinuousClock.now
            var packet = message + piece
            for _ in 0..<50 { try client.sign(&packet, packet.indices) }
            print("speed of \(signing), 50 MB: signed in \(start.duration(to: .now))")
        }
    }

    // MARK: - the negotiation

    func testTheOffer() throws {
        let offer = SMBOffer()
        let message = offer.message(salt: pattern(32, 1))
        XCTAssertEqual(try message.u16(66), 5)
        XCTAssertEqual((0..<5).map { try! message.u16(100 + 2 * $0) }, [0x0202, 0x0210, 0x0300, 0x0302, 0x0311])
        let place = Int(try message.u32(92))
        XCTAssertEqual(place % 8, 0)
        XCTAssertEqual(try message.u16(96), 3)
        XCTAssertEqual(Array(message[place..<place + 8]), [1, 0, 38, 0, 0, 0, 0, 0])
        let old = SMBOffer(dialects: [.smb202, .smb210]).message(salt: [])
        XCTAssertEqual(old.count, 104)
        XCTAssertEqual(try old.u32(72), 0, "SMB 2 has no capabilities of the client")
    }

    func testWhatAServerChose() throws {
        // Windows' own answer: its context is on 8 bytes behind the security blob
        var offer = SMBOffer()
        let agreed = try SMBDoor.check(SMBExamples.negotiateAnswer, offer: offer)
        XCTAssertEqual(agreed.dialect, .smb311)
        XCTAssertEqual(agreed.cipher, .aes128GCM)
        XCTAssertEqual(agreed.signing, .aesCMAC, "a server that says nothing of it")
        XCTAssertTrue(agreed.takesLarge)
        XCTAssertFalse(agreed.requiresSigning)
        // what was not offered is not taken
        offer.ciphers = [.aes256GCM]
        XCTAssertThrowsError(try SMBDoor.check(SMBExamples.negotiateAnswer, offer: offer))
        offer = SMBOffer(dialects: [.smb202, .smb210])
        XCTAssertThrowsError(try SMBDoor.check(SMBExamples.negotiateAnswer, offer: offer)) { XCTAssertEqual(($0 as? FileError)?.reason, .noCommonSMB) }
    }

    func testBrokenAnswersToTheNegotiationAreRefusedNotRead() {
        let answer = SMBExamples.negotiateAnswer
        for count in 0..<answer.count { XCTAssertThrowsError(try SMBDoor.check(Array(answer[..<count])), "\(count) bytes") }
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<20_000 {
            var changed = answer
            for _ in 0..<Int.random(in: 1...6, using: &generator) { changed[Int.random(in: changed.indices, using: &generator)] = .random(in: 0...255, using: &generator) }
            _ = try? SMBDoor.check(changed) // it only must not crash
        }
        // two ciphers chosen, one chosen twice, no hash
        let contexts = Int(try! answer.u32(124))
        let head = Array(answer[..<contexts]), hash = Array(answer[contexts..<contexts + 46]) + [0, 0], cipher: [UInt8] = [2, 0, 4, 0, 0, 0, 0, 0, 1, 0, 2, 0]
        func with(_ count: UInt8, _ parts: [UInt8]) -> [UInt8] {
            var out = head + parts
            out[70] = count
            return out
        }
        XCTAssertNoThrow(try SMBDoor.check(with(2, hash + cipher)))
        XCTAssertNil(try SMBDoor.check(with(1, hash)).cipher)
        XCTAssertNil(try SMBDoor.check(with(2, hash + [2, 0, 4, 0, 0, 0, 0, 0, 1, 0, 0, 0])).cipher, "none in common")
        XCTAssertThrowsError(try SMBDoor.check(with(2, hash + [2, 0, 6, 0, 0, 0, 0, 0, 2, 0, 2, 0, 1, 0])))
        XCTAssertThrowsError(try SMBDoor.check(with(3, hash + cipher + [0, 0, 0, 0] + cipher)))
        XCTAssertThrowsError(try SMBDoor.check(with(1, cipher)))
        XCTAssertThrowsError(try SMBDoor.check(with(3, hash + cipher)), "one more announced than there")
    }

    func testABrokenFolderIsRefusedNotRead() throws {
        func entry(_ next: UInt64, _ name: String) -> [UInt8] {
            le(next, 4) + [UInt8](repeating: 1, count: 36) + le(5, 8) + le(8, 8) + le(0x20, 4) + le(UInt64(name.utf16.count * 2), 4) + name.utf16LE
        }
        let first = entry(72, "abcd"), list = first + entry(0, "ü")
        let answer = SMBHeader(command: .queryDirectory, messageID: 1).bytes + le(9, 2) + le(72, 2) + le(UInt64(list.count), 4) + list
        XCTAssertEqual(try SMBSession.entries(answer).map(\.name), ["abcd", "ü"])
        XCTAssertEqual(try SMBSession.entries(answer).first?.size, 5)
        for count in 0..<answer.count { XCTAssertThrowsError(try SMBSession.entries(Array(answer[..<count]))) }
        for value: UInt8 in [1, 8, 63, 73, 200, 255] {
            var changed = answer
            changed[72] = value
            _ = try? SMBSession.entries(changed)
        }
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<20_000 {
            var changed = answer
            for _ in 0..<4 { changed[Int.random(in: 64..<changed.count, using: &generator)] = .random(in: 0...255, using: &generator) }
            _ = try? SMBSession.entries(changed)
        }
    }
}
