import Foundation
import MatRemoteCore
@testable import MatDatabase

/// A person for the tests of all engines: gives its answers one after the other and writes down what was asked.
final class FakeDatabaseHost: DatabaseHost, @unchecked Sendable {
    private let lock = NSLock()
    private var logins: [Credentials?]
    private let trusts: TrustDecision
    private let unencrypted: Bool
    private var askedLogins: [CredentialRequest] = []
    private var askedCertificates: [CertificateInfo] = []
    private var askedUnencrypted: [UnencryptedRequest] = []

    init(logins: [Credentials?] = [], trusts: TrustDecision = .reject, unencrypted: Bool = false) {
        self.logins = logins; self.trusts = trusts; self.unencrypted = unencrypted
    }

    var loginRequests: [CredentialRequest] { lock.withLock { askedLogins } }
    var certificates: [CertificateInfo] { lock.withLock { askedCertificates } }
    var unencryptedRequests: [UnencryptedRequest] { lock.withLock { askedUnencrypted } }

    func credentials(_ request: CredentialRequest) async -> Credentials? {
        lock.withLock {
            askedLogins.append(request)
            return logins.isEmpty ? nil : logins.removeFirst()
        }
    }

    func trust(_ certificate: CertificateInfo) async -> TrustDecision {
        lock.withLock { askedCertificates.append(certificate); return trusts }
    }

    func allowUnencrypted(_ request: UnencryptedRequest) async -> Bool {
        lock.withLock { askedUnencrypted.append(request); return unencrypted }
    }
}
