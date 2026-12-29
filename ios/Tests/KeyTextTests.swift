import MatSSH
import Security
import XCTest
@testable import MatGate

/// What a form says about a key someone picked or pasted. RSA keys are made here by the system, each run.
final class KeyTextTests: XCTestCase {
    private func rsa(_ bits: Int) throws -> String {
        let key = try XCTUnwrap(SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: bits] as CFDictionary, nil))
        let der = try XCTUnwrap(SecKeyCopyExternalRepresentation(key, nil) as Data?)
        return "-----BEGIN RSA PRIVATE KEY-----\n\(der.base64EncodedString(options: .lineLength64Characters))\n-----END RSA PRIVATE KEY-----\n"
    }

    func testAnRsaKeyIsTaken() throws {
        let text = try rsa(2048)
        let answer = KeyText.forDevice(text)
        XCTAssertTrue(answer.isTaken)
        XCTAssertNil(answer.problem)
        XCTAssertEqual(try SSHPrivateKey(text: text).kind, .rsa)
    }

    func testAShortRsaKeyIsSaid() throws {
        let problem = try XCTUnwrap(KeyText.forDevice(try rsa(1024)).problem)
        XCTAssertTrue(problem.contains("1024") && problem.contains("2048"), problem)
    }

    func testWhatIsNoKey() {
        for text in ["", "hello", "ssh-rsa AAAAB3NzaC1yc2E= anna", "-----BEGIN RSA PRIVATE KEY-----\nAAAA\n-----END RSA PRIVATE KEY-----"] {
            XCTAssertFalse(KeyText.forDevice(text).isTaken, text)
            XCTAssertNotNil(KeyText.forDevice(text).problem, text)
        }
    }
}
