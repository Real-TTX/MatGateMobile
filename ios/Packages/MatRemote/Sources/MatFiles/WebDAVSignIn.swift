import CryptoKit
import Foundation
import MatRemoteCore

/// How the requests of a connection carry the user name and password: Basic (RFC 7617) or Digest (RFC 7616, RFC 2069), written here so that every
/// request carries it at once. `URLSession` would send the body of an upload first without it and, refused, a second time.
enum WebDAVSignIn: Sendable, Equatable {
    case basic
    case digest(Digest)

    /// What a "WWW-Authenticate" offers.
    struct Challenge: Equatable {
        /// In small letters.
        var scheme: String
        var parameters: [String: String] = [:]
    }

    struct Digest: Sendable, Equatable {
        var realm: String
        var nonce: String
        var opaque: String?
        /// As the server wrote it; nil = MD5.
        var algorithm: String?
        var hasQop: Bool
        var isUTF8: Bool
        /// How many requests used the nonce.
        var count = 0
        /// The server took it before: refused now, the nonce is too old and not the password wrong.
        var worked = false
    }

    /// The headers of the ways a server offers come as one, joined by commas – as are the parameters of each.
    static func challenges(_ header: String?) -> [Challenge] {
        var result: [Challenge] = []
        for part in parts(header ?? "") {
            var rest = Substring(part)
            let word = rest.prefix { $0 != " " && $0 != "=" }
            if word.count == rest.count || rest[word.endIndex] == " " && !rest[word.endIndex...].drop(while: { $0 == " " }).hasPrefix("=") {
                result.append(Challenge(scheme: word.lowercased()))
                rest = rest[word.endIndex...].drop { $0 == " " }
            }
            guard let equals = rest.firstIndex(of: "="), !result.isEmpty else { continue }
            let name = rest[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            var value = rest[rest.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                value = String(value.dropFirst().dropLast()).replacingOccurrences(of: "\\\\(.)", with: "$1", options: .regularExpression)
            }
            result[result.count - 1].parameters[name] = value
        }
        return result
    }

    /// Split at the commas outside of quotes.
    private static func parts(_ header: String) -> [String] {
        var parts = [""]
        var isQuoted = false, isEscaped = false
        for character in header {
            if character == ",", !isQuoted { parts.append(""); continue }
            if character == "\"", !isEscaped { isQuoted.toggle() }
            isEscaped = character == "\\" && isQuoted && !isEscaped
            parts[parts.count - 1].append(character)
        }
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The best way this app has among those offered – Digest before Basic; nothing said at all: Basic. nil: none.
    static func best(_ challenges: [Challenge]) -> WebDAVSignIn? {
        for challenge in challenges where challenge.scheme == "digest" {
            let parameters = challenge.parameters
            let qop = parameters["qop"]?.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let realm = parameters["realm"], let nonce = parameters["nonce"], qop?.contains("auth") ?? true,
                  ["md5", "md5-sess", "sha-256", "sha-256-sess"].contains(parameters["algorithm"]?.lowercased() ?? "md5") else { continue }
            return .digest(Digest(realm: realm, nonce: nonce, opaque: parameters["opaque"], algorithm: parameters["algorithm"], hasQop: qop != nil,
                                  isUTF8: parameters["charset"]?.lowercased() == "utf-8"))
        }
        return challenges.isEmpty || challenges.contains { $0.scheme == "basic" } ? .basic : nil
    }

    static func isStale(_ challenges: [Challenge]) -> Bool { challenges.contains { $0.parameters["stale"]?.lowercased() == "true" } }

    /// The "Authorization" of the next request. `uri`: the path as it goes over the line.
    mutating func authorization(_ credentials: Credentials, method: String, uri: String, cnonce: String = UUID().uuidString) -> String {
        switch self {
        case .basic:
            return "Basic " + Data("\(credentials.userName):\(credentials.password)".utf8).base64EncodedString()
        case .digest(var digest):
            digest.count += 1
            self = .digest(digest)
            return digest.authorization(credentials, method: method, uri: uri, cnonce: cnonce)
        }
    }
}

extension WebDAVSignIn.Digest {
    func authorization(_ credentials: Credentials, method: String, uri: String, cnonce: String) -> String {
        let algorithm = self.algorithm?.lowercased() ?? "md5"
        func hash(_ text: String) -> String {
            let data = Data(text.utf8)
            let bytes = algorithm.hasPrefix("sha-256") ? Array(SHA256.hash(data: data)) : Array(Insecure.MD5.hash(data: data))
            return bytes.map { String(format: "%02x", $0) }.joined()
        }
        func quoted(_ text: String) -> String {
            "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let nc = String(format: "%08x", count)
        var secret = hash("\(credentials.userName):\(realm):\(credentials.password)")
        if algorithm.hasSuffix("-sess") { secret = hash("\(secret):\(nonce):\(cnonce)") }
        let request = hash("\(method):\(uri)")
        let response = hash(hasQop ? "\(secret):\(nonce):\(nc):\(cnonce):auth:\(request)" : "\(secret):\(nonce):\(request)")

        let isPlain = credentials.userName.utf8.allSatisfy { $0 < 0x80 }
        var fields = [isPlain || !isUTF8 ? "username=\(quoted(credentials.userName))" : "username*=UTF-8''\(WebDAVPath.encode(credentials.userName))",
                      "realm=\(quoted(realm))", "nonce=\(quoted(nonce))", "uri=\(quoted(uri))", "response=\"\(response)\""]
        if let algorithm = self.algorithm { fields.append("algorithm=\(algorithm)") }
        if let opaque { fields.append("opaque=\(quoted(opaque))") }
        if hasQop || algorithm.hasSuffix("-sess") { fields.append("cnonce=\"\(cnonce)\"") }
        if hasQop { fields += ["qop=auth", "nc=\(nc)"] }
        return "Digest " + fields.joined(separator: ", ")
    }
}
