// MatGate: this file is not part of swift-nio-ssh (see MATGATE.md).
//
// Which signature an RSA user key makes: the server says what it takes with SSH_MSG_EXT_INFO (RFC 8308, "server-sig-algs"), which it sends right after
// its first SSH_MSG_NEWKEYS when the client's key exchange names "ext-info-c".

import NIOCore

extension SSHMessage {
    struct ExtInfoMessage: Equatable {
        // SSH_MSG_EXT_INFO
        static let id: UInt8 = 7

        struct Extension: Equatable {
            var name: String
            var value: ByteBuffer
        }

        var extensions: [Extension]

        /// The server's signature algorithms for user keys; nil: not said.
        var serverSignatureAlgorithms: [Substring]? {
            self.extensions.first { $0.name == "server-sig-algs" }.map { String(buffer: $0.value).split(separator: ",") }
        }
    }
}

extension SSHKeyExchangeStateMachine {
    /// The host key algorithms a client asks for: those of the key it knows the server by first, as `ssh` does; an RSA key has two.
    static func serverHostKeyAlgorithms(knownKeyType: String?) -> [Substring] {
        guard let knownKeyType else { return self.supportedServerHostKeyAlgorithms }
        let known = knownKeyType == "ssh-rsa" ? RSASignatureAlgorithm.allCases.map(\.rawValue) : [knownKeyType]
        let isKnown = { (algorithm: Substring) in known.contains(String(algorithm)) }
        return self.supportedServerHostKeyAlgorithms.filter(isKnown) + self.supportedServerHostKeyAlgorithms.filter { !isKnown($0) }
    }
}

extension ByteBuffer {
    mutating func readExtInfoMessage() -> SSHMessage.ExtInfoMessage? {
        guard let count = self.readInteger(as: UInt32.self) else { return nil }
        var extensions: [SSHMessage.ExtInfoMessage.Extension] = []
        // the count is the server's word: every round takes bytes from the packet or ends
        for _ in 0..<count {
            guard let name = self.readSSHStringAsString(), let value = self.readSSHString() else { return nil }
            extensions.append(.init(name: name, value: value))
        }
        return .init(extensions: extensions)
    }

    mutating func writeExtInfoMessage(_ message: SSHMessage.ExtInfoMessage) -> Int {
        var written = self.writeInteger(UInt32(message.extensions.count))
        for item in message.extensions {
            var value = item.value
            written += self.writeSSHString(item.name.utf8)
            written += self.writeSSHString(&value)
        }
        return written
    }
}

/// The offers of the user's delegate as messages: an RSA key signs with what the server takes, and is offered once more with the other algorithm when
/// the server did not say what it takes and refused the first. Used on the connection's event loop only.
internal final class RSAUserAuthOffers: @unchecked Sendable {
    private var serverAlgorithms: [Substring]?
    private var again: (() throws -> SSHMessage.UserAuthRequestMessage)?

    func received(_ message: SSHMessage.ExtInfoMessage) {
        if let algorithms = message.serverSignatureAlgorithms { self.serverAlgorithms = algorithms }
    }

    func message(for request: NIOSSHUserAuthenticationOffer, sessionID: ByteBuffer) throws -> SSHMessage.UserAuthRequestMessage {
        self.again = nil
        guard case .privateKey(let offered) = request.offer, offered.publicKey.isRSA, offered.privateKey.rsaAlgorithm != nil else {
            return try .init(request: request, sessionID: sessionID)
        }
        @Sendable func signed(with algorithm: RSASignatureAlgorithm) throws -> SSHMessage.UserAuthRequestMessage {
            var key = offered
            key.privateKey = key.privateKey.signing(with: algorithm)
            return try .init(request: .init(username: request.username, serviceName: "", offer: .privateKey(key)), sessionID: sessionID)
        }
        let candidates = RSASignatureAlgorithm.candidates(serverAlgorithms: self.serverAlgorithms)
        if candidates.count > 1 { self.again = { try signed(with: candidates[1]) } }
        return try signed(with: candidates[0])
    }

    /// The last offer once more with the other algorithm; nil: there is none, the delegate is asked.
    func next(after failure: SSHMessage.UserAuthFailureMessage) throws -> SSHMessage.UserAuthRequestMessage? {
        defer { self.again = nil }
        // partial success: the key was taken, the server wants something else besides
        guard !failure.partialSuccess, failure.authentications.contains("publickey") else { return nil }
        return try self.again?()
    }
}
