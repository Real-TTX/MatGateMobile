import Foundation
import MatRemoteCore

/// An answer of the server: "250 Done", or several lines ("211-Features:" … "211 End").
struct FTPReply: Equatable, Sendable {
    var code: Int
    /// Every line, the first and the last without their code.
    var lines: [String]
    var text: String { lines.filter { !$0.isEmpty }.joined(separator: " ") }

    /// 1xx: a transfer begins, another answer follows.
    var isPreliminary: Bool { code < 200 }
    var isDone: Bool { (200..<300).contains(code) }
    var isRefusal: Bool { code >= 400 }
    /// The server does not know the command (or not with these arguments).
    var isUnknownCommand: Bool { [500, 501, 502, 504].contains(code) }

    private func says(_ words: String...) -> Bool {
        let text = text.lowercased()
        return words.contains { text.contains($0) }
    }

    /// The sign-in is refused because it is not encrypted ("530 Non-anonymous sessions must use encryption.").
    var wantsTLS: Bool { [421, 503, 504, 521, 522, 530, 533, 534, 550].contains(code) && says("tls", "ssl", "encrypt", "secure") }

    /// A data connection refused because it did not resume the TLS session (vsftpd 522, FileZilla Server 425/450, ProFTPD 425).
    var wantsSession: Bool { [425, 426, 450, 451, 522, 534].contains(code) && says("session", "reuse", "resum") }

    /// RMD's words for a folder with something in it, and for what is no folder itself (a link listed as the folder it leads to).
    var isNotEmpty: Bool { says("not empty", "nicht leer") }
    var isNoFolder: Bool { says("not a directory", "not a folder") }

    /// What a refusal means, from its code and its words; nil: the server leaves open whether something is missing or forbidden (550 is both).
    var problem: FileError.Kind? {
        switch code {
        case 425, 426, 421: return .network
        case 452, 552: return .full
        case 430, 530, 532: return .denied
        case 500, 502, 504, 522, 534, 536: return .unsupported
        default: break
        }
        if says("no space", "disk full", "quota", "not enough space", "insufficient") { return .full }
        if says("no such", "not found", "doesn't exist", "does not exist", "not exist", "cannot find", "nicht gefunden") { return .notFound }
        if says("already exists", "file exists", "directory exists", "exists already") { return .exists }
        if says("permission", "denied", "not permitted", "not allowed", "read-only", "read only", "forbidden", "zugriff") { return .denied }
        if code == 553 && says("name") { return .invalidName }
        return [450, 550, 553].contains(code) ? nil : .other
    }
}

/// The server refused a command.
struct FTPRefused: Error {
    var command: String
    var reply: FTPReply
    var message: String { "\(command): \(reply.code) \(reply.text)" }
}

/// The control connection: commands and answers, one after another. Used by one operation at a time (`FTPTurn`).
final class FTPControl: @unchecked Sendable {
    private(set) var stream: ByteStream
    /// The address the connection goes to: the data connections go there too.
    let address: String
    private(set) var isTLS = false
    /// Answers so far (without a farewell's 421): an operation without one met a dead connection.
    private(set) var answers = 0
    /// Commands whose last answer is still to come (1 at first: the greeting).
    private var pending = 1
    private var buffer: [UInt8] = []
    private var lastUsed = Date()
    private let closed = FTPFlag()
    private let seconds: Double

    init(stream: ByteStream, address: String, seconds: Double) {
        self.stream = stream; self.address = address; self.seconds = seconds
    }

    /// Alive as far as is known, and no answer outstanding.
    var isUsable: Bool { !closed.isSet && pending == 0 }

    func close() {
        closed.set()
        stream.close()
    }

    /// From here on inside TLS. What the server sent in plaintext after its "234" would be taken as said inside TLS: refused.
    func startTLS(options: FTPTLSOptions, check: (SecTrust) async throws -> Void) async throws {
        guard buffer.isEmpty else {
            close()
            throw FileError(.other, "The server sent more than expected before TLS.")
        }
        do {
            let secure = try FTPTLSStream(base: stream, options: options)
            try await secure.handshake(seconds: seconds, check: check)
            stream = secure
            isTLS = true
        } catch {
            close()
            throw error
        }
    }

    /// Sends a command (`argument`: a path or name in the server's bytes) and gives its first answer. A 421 or a dead connection throws `FTPDropped`.
    @discardableResult
    func command(_ verb: String, _ argument: [UInt8]? = nil) async throws -> FTPReply {
        var bytes = Array(verb.utf8)
        if let argument { bytes += [0x20] + argument }
        // A line break would be a second command.
        guard !bytes.contains(where: { $0 == 0x0D || $0 == 0x0A || $0 == 0 }) else { throw FileError(.invalidName, "A line break in \(verb)") }
        bytes += [0x0D, 0x0A]
        // A connection that lay idle may be dead without a word (NAT, a phone that slept): ask it shorter.
        let limit = Date().timeIntervalSince(lastUsed) > 30 ? min(seconds, 10) : seconds
        pending += 1
        let stream = stream
        let line = bytes
        try await alive { try await ftpTimed(limit, closing: stream) { try await stream.write(line) } }
        return try await reply(within: limit)
    }

    /// The same for a text argument.
    @discardableResult
    func command(_ verb: String, text: String) async throws -> FTPReply { try await command(verb, Array(text.utf8)) }

    /// A command that must succeed (2xx).
    @discardableResult
    func done(_ verb: String, _ argument: [UInt8]? = nil) async throws -> FTPReply {
        let reply = try await command(verb, argument)
        guard reply.isDone else { throw FTPRefused(command: verb, reply: reply) }
        return reply
    }

    /// The next answer of the server.
    func reply(within limit: Double? = nil) async throws -> FTPReply {
        let limit = limit ?? seconds
        let first = try await line(limit)
        guard first.count >= 3, let code = Int(FTPListing.decode(first.prefix(3)).text), (100..<700).contains(code) else {
            close()
            throw FileError(.other, "The server does not speak FTP: \(FTPListing.decode(first.prefix(80)).text)", reason: .noFileServer)
        }
        var lines = [FTPListing.decode(first.dropFirst(4)).text]
        if first.count > 3, first[3] == UInt8(ascii: "-") {
            let digits = Array(first.prefix(3))
            var size = 0
            while true {
                let next = try await line(limit)
                size += next.count
                guard size < 1 << 20 else {
                    close()
                    throw FileError(.other, "The server's answer does not end.")
                }
                if next.starts(with: digits), next.count == 3 || next[3] == 0x20 {
                    lines.append(FTPListing.decode(next.dropFirst(4)).text)
                    break
                }
                // some repeat the code on every line: "211-MDTM"
                lines.append(FTPListing.decode(next.starts(with: digits + [UInt8(ascii: "-")]) ? next.dropFirst(4) : next[...]).text)
            }
        }
        let reply = FTPReply(code: code, lines: lines)
        lastUsed = Date()
        if code == 421 {
            close()
            throw FTPDropped(message: "421 \(reply.text)")
        }
        answers += 1
        if !reply.isPreliminary { pending = max(0, pending - 1) }
        return reply
    }

    private func line(_ limit: Double) async throws -> [UInt8] {
        var from = 0
        while true {
            if let end = buffer[from...].firstIndex(of: 0x0A) {
                var line = Array(buffer[..<end])
                buffer.removeFirst(end + 1)
                if line.last == 0x0D { line.removeLast() }
                return line
            }
            from = buffer.count
            guard from < 1 << 16 else {
                close()
                throw FileError(.other, "The server's answer does not end.")
            }
            let stream = stream
            buffer += try await alive { try await ftpTimed(limit, closing: stream) { try await stream.read(max: 65536) } }
        }
    }

    /// A failure of the connection itself as `FTPDropped`; the connection is closed then.
    private func alive<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch {
            close()
            switch error {
            case is StreamClosed: throw FTPDropped(message: "The server closed the connection.")
            case let error as ScreenError: throw FTPDropped(message: error.message)
            case let error as FTPTLSError: throw FTPDropped(message: error.message)
            default: throw error
            }
        }
    }

    // MARK: answers read

    /// The port of "229 Entering Extended Passive Mode (|||6446|)".
    static func extendedPort(_ text: String) -> Int? {
        guard let open = text.lastIndex(of: "("), let close = text[open...].firstIndex(of: ")") else { return nil }
        let inner = text[text.index(after: open)..<close]
        guard let mark = inner.first else { return nil }
        let parts = inner.split(separator: mark, omittingEmptySubsequences: false)
        guard parts.count == 5, let port = Int(parts[3]), (1...65535).contains(port) else { return nil }
        return port
    }

    /// The port of "227 Entering Passive Mode (192,168,1,2,25,46)", with or without the brackets. Its address is not used: behind a router it is
    /// often the server's private one, and one that is another machine's would send the data there.
    static func passivePort(_ text: String) -> Int? {
        let numbers = text.split(whereSeparator: { !($0.isASCII && $0.isNumber) && $0 != "," })
            .map { $0.split(separator: ",").compactMap { Int($0) } }.last { $0.count == 6 }
        guard let numbers, numbers.allSatisfy({ (0...255).contains($0) }) else { return nil }
        let port = numbers[4] * 256 + numbers[5]
        return port > 0 ? port : nil
    }

    /// The folder of `257 "/a ""quoted"" folder" is current`.
    static func quotedPath(_ text: String) -> String? {
        guard let open = text.firstIndex(of: "\"") else { return nil }
        var out = ""
        var index = text.index(after: open)
        while index < text.endIndex {
            if text[index] == "\"" {
                let next = text.index(after: index)
                guard next < text.endIndex, text[next] == "\"" else { return out }
                index = next
            }
            out.append(text[index])
            index = text.index(after: index)
        }
        return nil
    }
}

/// What the server can do, from FEAT and what it refused since.
struct FTPFeatures {
    /// The lines of FEAT in capitals ("AUTH TLS", "MLST TYPE*;SIZE*;"); nil: the server did not say.
    private(set) var lines: [String]?
    /// MLSD and MLST until refused.
    var facts: Bool
    var listsHidden = true
    var extendedPassive = true

    init(_ reply: FTPReply?) {
        if let reply, reply.isDone, reply.lines.count > 1 {
            lines = reply.lines.dropFirst().dropLast().map { $0.trimmingCharacters(in: .whitespaces).uppercased() }
        }
        facts = false
        facts = has("MLST") || has("MLSD")
    }

    func has(_ name: String) -> Bool { lines?.contains { $0 == name || $0.hasPrefix(name + " ") } == true }

    /// "AUTH TLS", "AUTH SSL", "AUTH TLS;SSL;" – or PBSZ and PROT alone, which mean nothing without TLS (vsftpd with only TLS 1.2 and newer).
    var offersTLS: Bool {
        has("PROT") || has("PBSZ") || lines?.contains { $0.hasPrefix("AUTH") && ($0.contains("TLS") || $0.contains("SSL")) } == true
    }

    /// The facts wanted, when the server would leave out one of them by itself (those it sends are marked with "*").
    var factsToAskFor: String? {
        guard let line = lines?.first(where: { $0.hasPrefix("MLST ") }) else { return nil }
        let known = line.dropFirst(5).split(separator: ";").map(String.init)
        let wanted = ["TYPE", "SIZE", "MODIFY"]
        guard wanted.contains(where: { known.contains($0) }) else { return nil }
        return wanted.filter { known.contains($0) || known.contains($0 + "*") }.map { $0.lowercased() + ";" }.joined()
    }
}
