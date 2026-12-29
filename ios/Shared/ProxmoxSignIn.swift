import Foundation
import MatRemoteCore

/// The sign-in at Proxmox VE (port 8006) and Proxmox Backup Server (8007) as MatGate Desktop does it (`WebSites.ProxmoxSignInAsync`): the login gets a ticket,
/// which the web view has as its cookie before it opens the page. Over the app's own TLS, not URLSession: iOS would refuse a certificate of its own on a full
/// name, which is what nearly every Proxmox has.
struct ProxmoxSignIn: Sendable {
    let origin: WebsiteOrigin
    let userName: String
    let password: String

    /// nil: no Proxmox, or no login. Never over http.
    init?(_ url: URL, userName: String, password: String) {
        guard let origin = WebsiteOrigin(url), origin.isEncrypted, origin.port == 8006 || origin.port == 8007 else { return nil }
        self.init(origin: origin, userName: userName, password: password)
    }

    init?(origin: WebsiteOrigin, userName: String, password: String) {
        guard !userName.isEmpty, !password.isEmpty else { return nil }
        self.origin = origin
        self.userName = userName
        self.password = password
    }

    private var isBackup: Bool { origin.port == 8007 }

    /// The names to try: a user without a realm is one of the system or of Proxmox itself.
    var names: [String] {
        userName.contains("@") ? [userName] : [userName + "@pam", userName + (isBackup ? "@pbs" : "@pve")]
    }

    /// The ticket as a cookie; nil: refused, or one only for the second factor – then the page asks.
    func cookie(check: @escaping CertificateCheck) async -> HTTPCookie? {
        for name in names {
            guard let answer = try? await post(name, check: check) else { return nil }
            if let ticket = Self.ticket(status: answer.status, body: answer.body) { return cookie(ticket: ticket) }
        }
        return nil
    }

    func cookie(ticket: String) -> HTTPCookie? {
        HTTPCookie(properties: [.name: isBackup ? "PBSAuthCookie" : "PVEAuthCookie", .value: ticket, .domain: origin.host, .path: "/", .secure: "TRUE"])
    }

    static func ticket(status: Int, body: Data) -> String? {
        struct Answer: Decodable {
            struct Ticket: Decodable { let ticket: String? }
            let data: Ticket?
        }
        guard status == 200, let ticket = (try? JSONDecoder().decode(Answer.self, from: body))?.data?.ticket, !ticket.isEmpty, !ticket.contains("!tfa!") else { return nil }
        return ticket
    }

    static func form(_ name: String, _ password: String) -> String {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        allowed.insert(charactersIn: "-._~")
        func encoded(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        return "username=\(encoded(name))&password=\(encoded(password))"
    }

    // MARK: - one request

    private func post(_ name: String, check: @escaping CertificateCheck) async throws -> (status: Int, body: Data) {
        let body = Self.form(name, password)
        let stream = try await NetworkTransport.connect(host: origin.host, port: origin.port, tls: TLSSettings(serverName: origin.host, check: check))
        defer { stream.close() }
        _ = try await stream.startTLS()
        // (the certificate's question had all the time it needed)
        let clock = Task {
            try await Task.sleep(nanoseconds: 15_000_000_000)
            stream.close()
        }
        defer { clock.cancel() }
        try await stream.write(Array("""
        POST /api2/json/access/ticket HTTP/1.1\r
        Host: \(origin.shown)\r
        Content-Type: application/x-www-form-urlencoded\r
        Content-Length: \(body.utf8.count)\r
        Accept: application/json\r
        Connection: close\r
        \r
        \(body)
        """.utf8))
        var answer = Data()
        while answer.count < 262_144, Self.parse(answer, isWhole: false) == nil {
            do { answer.append(contentsOf: try await stream.read(max: 16_384)) } catch { break }
        }
        guard let result = Self.parse(answer, isWhole: true) else { throw StreamClosed() }
        return result
    }

    /// An HTTP/1.1 answer; nil: not all of it is there yet (`isWhole`: nothing more comes, its end is the end of the connection).
    static func parse(_ data: Data, isWhole: Bool) -> (status: Int, body: Data)? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count >= 2, first[0].hasPrefix("HTTP/"), let status = Int(first[1]) else { return nil }
        func header(_ name: String) -> String? {
            lines.dropFirst().first { $0.lowercased().hasPrefix(name + ":") }.map { $0.dropFirst(name.count + 1).trimmingCharacters(in: .whitespaces) }
        }
        let rest = Data(data[end.upperBound...])
        if header("transfer-encoding")?.lowercased() == "chunked" { return chunks(rest).map { (status, $0) } }
        if let length = header("content-length").flatMap(Int.init), length >= 0 { return rest.count >= length ? (status, rest.prefix(length)) : nil }
        return isWhole ? (status, rest) : nil
    }

    private static func chunks(_ data: Data) -> Data? {
        var (rest, body) = (data, Data())
        while let line = rest.range(of: Data("\r\n".utf8)) {
            let size = String(decoding: rest[..<line.lowerBound], as: UTF8.self).prefix { $0 != ";" }
            guard let count = Int(size, radix: 16), count >= 0 else { return nil }
            if count == 0 { return body }
            let from = line.upperBound
            guard count <= rest.endIndex - from else { return nil }
            body.append(rest[from..<(from + count)])
            rest = Data(rest[(from + count)...].dropFirst(2))
        }
        return nil
    }
}
