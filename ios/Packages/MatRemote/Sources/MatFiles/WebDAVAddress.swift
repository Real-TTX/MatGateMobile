import Foundation

/// Where a WebDAV connection lives on its server, and how its paths are written in a URL – Matgate's `WebDavBaseUri` and `WebDavAbsolutePath`.
/// Every part of a path is encoded and decoded by hand: Foundation leaves "+", ";" or "'" as they are, and servers read those differently.
struct WebDAVAddress: Sendable, Equatable {
    var scheme: String
    /// As in a URL: an IPv6 address in brackets.
    var host: String
    /// nil: the scheme's own.
    var port: Int?
    /// The root of the connection, decoded: the path of the host's URL, then `FileTarget.rootPath`.
    var root: [String]

    /// `FileTarget.host` is a name or a whole URL. A URL's own scheme and port win over the port of the connection; for a name the port decides:
    /// 443 = https, anything else http (as Matgate).
    init(target: FileTarget) throws {
        var text = target.host.trimmingCharacters(in: .whitespacesAndNewlines)
        var given: String?
        for name in ["https", "http"] where text.lowercased().hasPrefix(name + "://") {
            given = name
            text = String(text.dropFirst(name.count + 3))
            break
        }
        if given == nil, let range = text.range(of: "://") {
            throw FileError(.unsupported, "WebDAV goes over http or https, not \(text[..<range.lowerBound]).")
        }
        text = String(text.prefix { $0 != "?" && $0 != "#" })
        let slash = text.firstIndex(of: "/") ?? text.endIndex
        var authority = String(text[..<slash])
        // a user name in the URL is not used: the connection has a field for it
        if let at = authority.lastIndex(of: "@") { authority = String(authority[authority.index(after: at)...]) }

        var ownPort: Int?
        if authority.hasPrefix("[") {
            guard let end = authority.firstIndex(of: "]") else { throw Self.invalid(target.host) }
            let rest = authority[authority.index(after: end)...]
            host = String(authority[...end])
            if !rest.isEmpty {
                guard rest.hasPrefix(":"), let number = Int(rest.dropFirst()) else { throw Self.invalid(target.host) }
                ownPort = number
            }
        } else if authority.filter({ $0 == ":" }).count > 1 {
            host = "[" + authority + "]"
        } else if let colon = authority.firstIndex(of: ":") {
            host = String(authority[..<colon])
            let digits = authority[authority.index(after: colon)...]
            if !digits.isEmpty {
                guard let number = Int(digits) else { throw Self.invalid(target.host) }
                ownPort = number
            }
        } else {
            host = authority
        }
        guard !host.isEmpty else { throw Self.invalid(target.host) }

        let number: Int?
        if let given {
            scheme = given
            number = ownPort
        } else {
            let effective = ownPort ?? target.effectivePort
            scheme = effective == 443 ? "https" : "http"
            number = effective
        }
        if let number {
            guard (1...65535).contains(number) else { throw FileError(.network, "The port \(number) is not valid.") }
        }
        port = number == Self.defaultPort(scheme) ? nil : number

        // the URL's path as typed or copied from a browser: encoded; the root path as a person writes it: not
        root = WebDAVPath.parts(ofHref: String(text[slash...]))
        root += FilePath.parts(target.rootPath.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\\", with: "/"))
        for part in root { try FilePath.check(part) }
        guard URL(string: origin) != nil else { throw Self.invalid(target.host) }
    }

    var effectivePort: Int { port ?? Self.defaultPort(scheme) }
    var origin: String { scheme + "://" + host + (port.map { ":\($0)" } ?? "") }

    /// The parts of a virtual path on the server.
    func parts(_ path: String) -> [String] { root + FilePath.parts(path) }

    /// The absolute path of a URL. A folder is addressed with a slash at the end: many servers redirect without it, nginx refuses.
    static func path(_ parts: [String], folder: Bool) -> String {
        guard !parts.isEmpty else { return "/" }
        return "/" + parts.map(WebDAVPath.encode).joined(separator: "/") + (folder ? "/" : "")
    }

    func url(_ parts: [String], folder: Bool) throws -> URL {
        guard let url = URL(string: origin + Self.path(parts, folder: folder)) else {
            throw FileError(.invalidName, "Not an address: \(origin)\(Self.path(parts, folder: folder))")
        }
        return url
    }

    /// Whether a URL is on this very server: scheme, host and port.
    func isOrigin(of url: URL) -> Bool {
        url.scheme?.lowercased() == scheme && isHost(url.host) && (url.port ?? Self.defaultPort(scheme)) == effectivePort
    }

    /// The path and query of a URL as they go over the line. Not cut from its text: that may write the origin in another way (punycode, ":443").
    static func requestTarget(of url: URL) -> String {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return "/" }
        return (parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath) + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
    }

    func isHost(_ other: String?) -> Bool {
        guard let other else { return false }
        func plain(_ name: String) -> String { name.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased() }
        // URL writes a name with umlauts in punycode
        return plain(other) == plain(host) || plain(other) == URL(string: origin)?.host.map(plain)
    }

    static func defaultPort(_ scheme: String) -> Int { scheme == "https" ? 443 : 80 }
    private static func invalid(_ host: String) -> FileError { FileError(.network, "Not the address of a server: \(host.debugDescription)") }
}

/// Percent-encoding of the parts of a path.
enum WebDAVPath {
    /// Only RFC 3986's unreserved characters stay; everything else is its UTF-8 bytes as %XX (as .NET's `Uri.EscapeDataString`).
    static func encode(_ part: String) -> String {
        var result = ""
        for byte in part.utf8 {
            switch byte {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2D, 0x2E, 0x5F, 0x7E: result.unicodeScalars.append(Unicode.Scalar(byte))
            default: result += String(format: "%%%02X", byte)
            }
        }
        return result
    }

    /// "%XX" to its byte; a "%" that starts no such pair stays (servers that do not encode), and a "+" is a plus. Bytes that are no UTF-8 are
    /// read as Latin-1 (old servers).
    static func decode(_ part: String) -> String {
        let bytes = Array(part.utf8)
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            if bytes[index] == 0x25, index + 2 < bytes.count, let high = hex(bytes[index + 1]), let low = hex(bytes[index + 2]) {
                result.append(high << 4 | low)
                index += 3
            } else {
                result.append(bytes[index])
                index += 1
            }
        }
        return String(validatingUTF8: result.map { CChar(bitPattern: $0) } + [0]).flatMap { result.contains(0) ? nil : $0 }
            ?? String(result.map { Character(Unicode.Scalar($0)) })
    }

    private static func hex(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x41...0x46: return byte - 0x41 + 10
        case 0x61...0x66: return byte - 0x61 + 10
        default: return nil
        }
    }

    /// The decoded parts of a `DAV:href` – a whole URL or an absolute path, with or without the slash at the end. "?" and "#" stay in the name: a
    /// server that writes them unencoded means the character.
    static func parts(ofHref href: String) -> [String] {
        var text = Substring(href.trimmingCharacters(in: .whitespacesAndNewlines))
        for scheme in ["http://", "https://"] where text.lowercased().hasPrefix(scheme) {
            text = text.dropFirst(scheme.count)
            text = text.firstIndex(of: "/").map { text[$0...] } ?? ""
            break
        }
        return text.split(separator: "/", omittingEmptySubsequences: true).map { decode(String($0)) }
    }
}
