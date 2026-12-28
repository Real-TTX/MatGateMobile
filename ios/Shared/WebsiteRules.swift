import Darwin
import Foundation
import MatRemoteCore

/// Scheme, host and port of a web address: what a saved login and a certificate's switch belong to (docs/MATGATE.md › 17).
struct WebsiteOrigin: Hashable, Sendable {
    let scheme: String
    /// As WebKit says it (`canonical`), an IPv6 address without brackets.
    let host: String
    let port: Int

    init(scheme: String, host: String, port: Int) {
        self.scheme = scheme.lowercased()
        self.host = Self.canonical(host)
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

    /// Beside another one: with the scheme where the name alone is the same.
    func shown(beside other: WebsiteOrigin) -> String { shown == other.shown && self != other ? scheme + "://" + shown : shown }

    /// Lowercase, and an IP address the way browsers write it ("192.168.001.010" is 192.168.1.8, "fe80:0:0::1" is fe80::1): the same server is the same text.
    static func canonical(_ host: String) -> String {
        let host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        if host.contains(":") {
            var address = in6_addr()
            guard inet_pton(AF_INET6, host, &address) == 1 else { return host }
            let bytes = withUnsafeBytes(of: &address) { Array($0) }
            let groups = stride(from: 0, to: 16, by: 2).map { UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1]) }
            // the first longest run of zeros, from two on
            var zeros = 0..<0
            var start = 0
            for i in 0...8 where i == 8 || groups[i] != 0 {
                if i - start > max(zeros.count, 1) { zeros = start..<i }
                start = i + 1
            }
            func text(_ part: ArraySlice<UInt16>) -> String { part.map { String($0, radix: 16) }.joined(separator: ":") }
            return zeros.isEmpty ? text(groups[...]) : text(groups[..<zeros.lowerBound]) + "::" + text(groups[zeros.upperBound...])
        }
        var address = in_addr()
        guard host.first?.isNumber == true, !host.contains(where: \.isWhitespace), inet_aton(host, &address) == 1 else { return host }
        return withUnsafeBytes(of: &address) { $0.map(String.init).joined(separator: ".") }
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

extension RemoteConnection {
    /// Another kind is chosen in the form: the address typed last goes along, whole (scheme, port, path) where the new kind takes a URL, else its computer. `url`
    /// remembers the whole one until the connection is saved, so that going back brings it back. `port`: the one typed beside a WebDAV name.
    mutating func carryAddress(from old: RemoteProtocol, to kind: RemoteProtocol, port: Int = 0) {
        let typed = (old.isWebsite ? url : host).trimmingCharacters(in: .whitespaces)
        let isWhole = typed.contains("://")
        func origin(_ text: String) -> WebsiteOrigin? { LibraryRules.websiteURL(LibraryRules.webAddress(text)).flatMap(WebsiteOrigin.init) }
        if !old.isWebsite {
            let isIPv6 = !isWhole && !typed.hasPrefix("[") && typed.filter { $0 == ":" }.count > 1
            let name = isIPv6 ? "[\(typed)]" : typed
            if old == .webdav, !isWhole, !typed.isEmpty, port > 0 {
                // as Matgate reads it: https at 443, http at any other port
                url = LibraryRules.webAddress((port == 443 ? "https://" : "http://") + name + ":\(port)")
            } else if isWhole || origin(url)?.host != WebsiteOrigin.canonical(typed) {
                url = name
            }
        }
        if kind.isWebsite { return }
        let address = origin(url)
        if kind == .webdav {
            if address != nil, url.contains(where: { ":/?#".contains($0) }), var parts = URLComponents(string: LibraryRules.webAddress(url)) {
                parts.query = nil
                parts.fragment = nil
                host = parts.string ?? url
            } else if old.isWebsite {
                host = url
            }
        } else if old.isWebsite || isWhole {
            host = address?.host ?? typed
        }
    }
}
