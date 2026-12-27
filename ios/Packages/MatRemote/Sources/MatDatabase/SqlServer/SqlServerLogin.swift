import Foundation

/// The first message both ways, before any encryption (MS-TDS 2.2.6.5): which versions, and whether TLS follows.
enum SqlServerPrelogin {
    enum Encryption: UInt8 {
        case off = 0, on = 1, notSupported = 2, required = 3
    }

    /// Asks for all of the connection inside TLS – never only the login, which ENCRYPT_OFF would mean.
    static func request(strict: Bool) -> [UInt8] {
        let options: [(UInt8, [UInt8])] = [
            (0, [16, 0, 0, 0, 0, 0]),                                                            // our version
            (1, [(strict ? Encryption.notSupported : .on).rawValue]),                            // inside TLS already, this says nothing
            (2, [0]),                                                                            // the instance: not compared
            (3, [0, 0, 0, 0]),                                                                   // thread
            (4, [0]),                                                                            // one statement at a time
        ]
        var head: [UInt8] = [], data: [UInt8] = []
        let start = options.count * 5 + 1
        for (token, value) in options {
            let offset = start + data.count
            head += [token, UInt8(offset >> 8), UInt8(offset & 255), 0, UInt8(value.count)]
            data += value
        }
        return head + [0xFF] + data
    }

    static func answer(_ payload: [UInt8]) throws -> Encryption {
        let strange = DatabaseError(.other, "The answer is not one of SQL Server.", reason: .notThisServer)
        var index = 0
        while index < payload.count, payload[index] != 0xFF {
            guard index + 5 <= payload.count else { throw strange }
            let offset = Int(payload[index + 1]) << 8 | Int(payload[index + 2]), length = Int(payload[index + 3]) << 8 | Int(payload[index + 4])
            guard offset + length <= payload.count else { throw strange }
            if payload[index] == 1 {
                guard length >= 1, let answer = Encryption(rawValue: payload[offset]) else { throw strange }
                return answer
            }
            index += 5
        }
        throw strange
    }
}

/// LOGIN7 (MS-TDS 2.2.6.4).
struct SqlServerLogin {
    /// What this app calls itself; the device's own name is nobody's business.
    static let program = "MatGate"
    /// TDS 7.4 (SQL Server 2012), and 8.0.
    static let version: UInt32 = 0x7400_0004, strictVersion: UInt32 = 0x0800_0000

    var strict = false
    var userName = ""
    var password = ""
    var server = ""
    var database = ""
    /// The first message of a Windows sign-in; then name and password stay out.
    var sspi: [UInt8]?

    func message() throws -> [UInt8] {
        for text in [userName, password, server] where text.utf16.count > 128 {
            throw DatabaseError(.signIn, "The user name, password or server name is longer than SQL Server takes (128).")
        }
        guard database.utf16.count <= 128 else { throw DatabaseError(.other, "Not a valid name.", reason: .invalidName) }
        let fixed = 94
        var fields: [UInt8] = [], data: [UInt8] = []
        func field(_ text: [UInt8], units: Int) {
            fields.put16(fixed + data.count)
            fields.put16(units)
            data += text
        }
        func field(_ text: String) {
            var bytes: [UInt8] = []
            bytes.putText(text)
            field(bytes, units: bytes.count / 2)
        }
        // UTF-8 columns as they are; without this the server turns them into the client's code page.
        let features: [UInt8] = [0x0A, 1, 0, 0, 0, 1, 0xFF]
        field(Self.program)
        field(sspi == nil ? userName : "")
        field(sspi == nil ? Self.hidden(password) : [], units: sspi == nil ? password.utf16.count : 0)
        field(Self.program)
        field(server)
        let extensionAt = data.count
        field([0, 0, 0, 0], units: 4)
        field(Self.program)
        field("") // the language: the login's
        field(database)
        fields += [0, 0, 0, 0, 0, 0] // the client's network address
        field(sspi ?? [], units: sspi?.count ?? 0)
        field("") // no file to attach
        field("") // no new password
        fields.put32(0)

        var place: [UInt8] = []
        place.put32(UInt32(fixed + data.count))
        data.replaceSubrange(extensionAt..<(extensionAt + 4), with: place)
        data += features

        var out: [UInt8] = []
        out.put32(UInt32(fixed + data.count))
        out.put32(strict ? Self.strictVersion : Self.version)
        out.put32(UInt32(SqlServerPacket.wantedSize))
        out.put32(1) // our version
        out.put32(0) // process
        out.put32(0) // connection
        // The database and language must be had, changes of them are told; ANSI settings as ODBC and SqlClient; the features at the end.
        out += [0xE0, 0x03 | (sspi == nil ? 0 : 0x80), 0, 0x10]
        out.put32(0) // time zone
        out.put32(0x0409)
        return out + fields + data
    }

    /// The password as Login7 has it: both halves of a byte swapped, and 0xA5 over it. No protection at all – TLS is.
    static func hidden(_ password: String) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.putText(password)
        return bytes.map { ($0 << 4 | $0 >> 4) ^ 0xA5 }
    }
}

/// Where a named instance (`HOST\INSTANCE`) listens: asked of the SQL Server Browser on UDP 1434 (MC-SQLR), as SqlClient does without a port.
enum SqlServerBrowser {
    /// The host and the instance ("" = the default one) of what was typed.
    static func split(_ host: String) -> (host: String, instance: String) {
        guard let slash = host.firstIndex(of: "\\") else { return (host, "") }
        let instance = String(host[host.index(after: slash)...]).trimmingCharacters(in: .whitespaces)
        return (String(host[..<slash]), instance.uppercased() == "MSSQLSERVER" ? "" : instance)
    }

    static func request(_ instance: String) -> [UInt8] { [4] + Array(instance.utf8) + [0] }

    /// The TCP port in "ServerName;PC;InstanceName;SQLEXPRESS;IsClustered;No;Version;16.0.1000.6;tcp;49712;;".
    static func port(_ answer: [UInt8]) -> Int? {
        guard answer.count > 3, answer[0] == 5 else { return nil }
        let words = String(decoding: answer[3...], as: UTF8.self).components(separatedBy: ";")
        for index in stride(from: 0, to: words.count - 1, by: 2) where words[index].lowercased() == "tcp" {
            return Int(words[index + 1]).flatMap { (1...65535).contains($0) ? $0 : nil }
        }
        return nil
    }
}
