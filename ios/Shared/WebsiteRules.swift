import Foundation
import MatRemoteCore

/// Scheme, host and port of a web address: what a saved login and a certificate's switch belong to (docs/MATGATE.md › 17).
struct WebsiteOrigin: Hashable, Sendable {
    let scheme: String
    /// Lowercase, an IPv6 address without brackets.
    let host: String
    let port: Int

    init(scheme: String, host: String, port: Int) {
        self.scheme = scheme.lowercased()
        self.host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        self.port = port > 0 ? port : Self.defaultPort(self.scheme)
    }

    /// nil: not http or https, or without a host.
    init?(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), let host = url.host(percentEncoded: false), !host.isEmpty else { return nil }
        self.init(scheme: scheme, host: host, port: url.port ?? 0)
    }

    var isEncrypted: Bool { scheme == "https" }
    var isDefaultPort: Bool { port == Self.defaultPort(scheme) }
    /// As it is shown: "nas.local", "nas.local:8443".
    var shown: String {
        let name = host.contains(":") ? "[\(host)]" : host
        return isDefaultPort ? name : name + ":\(port)"
    }

    static func defaultPort(_ scheme: String) -> Int { scheme == "http" ? 80 : 443 }
}

/// Who gets the login of a website of this device, and which certificate is taken.
struct WebsiteRules: Sendable {
    let site: WebsiteOrigin
    /// The connection's "Zertifikat nicht prüfen".
    let ignoreCertificate: Bool

    enum SignIn: Equatable {
        /// The login known for this server: the saved one or the one typed before.
        case known
        /// The person is asked; `failed`: the one before was refused.
        case ask(failed: Bool)
        /// Nobody is asked: the page shows what it is without a sign-in.
        case none
    }

    /// `failures`: how often this very request was refused. `page`: what the web view shows or is about to. A picture or frame from elsewhere that wants a
    /// password gets no question: nobody would know who asks.
    func signIn(for origin: WebsiteOrigin, failures: Int, hasLogin: Bool, page: WebsiteOrigin?) -> SignIn {
        guard origin == site || origin == page else { return .none }
        if failures == 0 && hasLogin { return .known }
        return .ask(failed: failures > 0)
    }

    enum Trust: Equatable {
        case accept
        case refuse
        /// The first time, or another one than before.
        case ask(SessionModel.CertificatePrompt.Kind)
    }

    /// A certificate the system does not trust. The switch and the question are for the website's own host only; there on every port, as its links go.
    func trust(_ certificate: CertificateInfo, known: KnownHosts.Verdict, trustedOnce: Bool) -> Trust {
        guard WebsiteOrigin(scheme: "https", host: certificate.host, port: certificate.port).host == site.host else { return .refuse }
        if ignoreCertificate { return .accept }
        switch known {
        case .known: return .accept
        case .unknown: return trustedOnce ? .accept : .ask(.unknown)
        case .changed(let previous): return .ask(.changed(previous: previous))
        }
    }
}
