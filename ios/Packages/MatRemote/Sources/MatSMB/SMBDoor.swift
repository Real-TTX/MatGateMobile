import Foundation
import MatFiles
import MatRemoteCore
import SMBClient

/// The first look at a server, over a connection of our own that is closed again: where it is and whether it speaks SMB 2 at all.
/// - `NetworkTransport` finds names the system's resolver does not (docs/MATGATE.md › 2); the library opens its connection itself and knows only the
///   system's, so it gets the ADDRESS that answered here.
/// - The library reads an answer without looking at its length and kind, and what is no SMB 2 took the app with it.
enum SMBDoor {
    /// SMB 2.0.2 and 2.1: what the library speaks. From 3.0 on messages are signed in another way (AES), which it does not have.
    static let dialects: [Negotiate.Dialects] = [.smb202, .smb210]

    static func open(host: String, port: Int, timeout: Duration) async throws -> String {
        let stream = try await NetworkTransport.connect(host: host, port: port, timeout: timeout)
        defer { stream.close() }
        let message = Negotiate.Request(messageId: 0, securityMode: [.signingEnabled], dialects: dialects).encoded()
        do {
            try await stream.write([UInt8](DirectTCPPacket(smb2Message: message).encoded()))
            let head = try await stream.readExactly(4)
            let length = Int(head[1]) << 16 | Int(head[2]) << 8 | Int(head[3])
            guard head[0] == 0, length >= 32, length <= 1 << 20 else { throw noSMB }
            try check([UInt8](try await stream.readExactly(length)))
        } catch is StreamClosed {
            // an SMB 1 server ends the connection at the first message it does not know
            throw oldSMB
        } catch let error as ScreenError {
            throw FileError(.network, error.message)
        }
        return (stream as? NetworkStream)?.remoteAddress ?? host
    }

    static let noSMB = FileError(.other, "There is no file server (SMB) at this port.", reason: .noFileServer)
    static let oldSMB = FileError(.unsupported, "The server does not answer SMB 2. It has only SMB 1, which is unsafe and which MatGate does not speak.",
                                  reason: .onlySMB1)
    static let newSMB = FileError(.unsupported, "The server demands SMB 3, which MatGate does not speak yet. It has to allow SMB 2.1.",
                                  reason: .needsSMB3)

    /// The answer to the first message ([MS-SMB2] 2.2.4), so far that the library can read it.
    static func check(_ answer: [UInt8]) throws {
        guard answer.count >= 32, answer[1...3].elementsEqual(Array("SMB".utf8)) else { throw noSMB }
        guard answer[0] == 0xFE else { throw answer[0] == 0xFF ? oldSMB : noSMB }
        guard answer.count >= 72 else { throw noSMB }
        func number(_ offset: Int, _ bytes: Int) -> Int { (0..<bytes).reduce(0) { $0 | Int(answer[offset + $1]) << (8 * $1) } }
        let status = UInt32(number(8, 4))
        guard status == SMBStatus.success else { throw status == SMBStatus.notSupported ? newSMB : SMBStatus.error(status) }
        guard answer.count >= 128 else { throw noSMB }
        guard dialects.contains(where: { Int($0.rawValue) == number(68, 2) }) else { throw newSMB }
        guard number(120, 2) + number(122, 2) <= answer.count else { throw noSMB }
    }
}
