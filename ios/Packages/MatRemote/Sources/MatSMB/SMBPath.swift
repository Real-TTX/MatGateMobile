import Foundation
import MatFiles

/// The root of a connection – Matgate's `SmbConfiguredRoot` (Mat.Remote/Files/RemoteFiles.cs): "" and "/" = the shares of the server, "share" or
/// "share/folder" (backslashes as well) = a folder of one share. "\\server\share\folder" as Windows writes it loses the server when it is this one.
struct SMBRoot: Equatable {
    var share: String?
    /// The folder inside the share.
    var folder: [String]

    init(_ rootPath: String, host: String) throws {
        let text = rootPath.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\", with: "/")
        var parts = FilePath.parts(text).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if text.hasPrefix("/"), parts.count > 1, parts[0].caseInsensitiveCompare(host) == .orderedSame { parts.removeFirst() }
        for part in parts { try SMBName.check(part) }
        share = parts.first
        folder = Array(parts.dropFirst())
    }

    /// Where a virtual path lies. Throws `.invalidName` for what no path may have.
    func place(_ path: String) throws -> SMBPlace {
        let parts = FilePath.parts(try FilePath.normalized(path))
        for part in parts { try SMBName.check(part) }
        if let share { return SMBPlace(share: share, parts: folder + parts, isRoot: parts.isEmpty) }
        return SMBPlace(share: parts.first, parts: Array(parts.dropFirst()), isRoot: parts.count < 2)
    }
}

/// A file or folder of a share, or (`share` nil) the list of the shares.
struct SMBPlace: Equatable {
    var share: String?
    var parts: [String]
    /// The list of the shares, a share of it, or the root of the connection: nothing of these is made, deleted, renamed or replaced.
    var isRoot: Bool

    /// The path inside the share as SMB has it: backslashes, none in front, "" = the share itself.
    var path: String { parts.joined(separator: "\\") }
    var name: String { parts.last ?? "" }

    func sibling(_ name: String) -> SMBPlace { SMBPlace(share: share, parts: parts.dropLast() + [name], isRoot: false) }
    func child(_ name: String) -> SMBPlace { SMBPlace(share: share, parts: parts + [name], isRoot: false) }

    /// The name in composed form ("ü" as one character), as Windows and every other client write it; the folders keep the form the server has them in.
    var composed: SMBPlace { sibling(name.precomposedStringWithCanonicalMapping) }
    /// Whether the two are the same sequence of characters: Swift's `==` takes both forms of "ü" for equal, a server does not.
    func isIdentical(_ other: SMBPlace) -> Bool { path.utf16.elementsEqual(other.path.utf16) }
}

enum SMBName {
    /// What a part of any path must not have. ":" would open a stream of a file ("a.txt:b"), a backslash is a separator.
    static func check(_ name: String) throws {
        try FilePath.check(name)
        // by scalars: with a combining mark behind it a backslash would be another character, on the wire it stays one
        if let bad = name.unicodeScalars.first(where: { "<>:\"|?*\\/".unicodeScalars.contains($0) }) {
            throw FileError(.invalidName, "A name on a Windows share cannot have \(bad): \(name)")
        }
    }

    /// What a name in a listing must not have, or it would be a path to another file or a stream of one. Whatever else a server lists it may delete.
    static func checkEntry(_ name: String) throws {
        if name.isEmpty || name == "." || name == ".." || name.unicodeScalars.contains(where: { "\\/:\0".unicodeScalars.contains($0) }) {
            throw FileError(.invalidName, "The server lists a name that is none: \(name.debugDescription)")
        }
    }

    /// What a new name must not have besides: Windows drops a dot or space at the end, and the file would then be called something else.
    static func checkNew(_ name: String) throws {
        try check(name)
        if name.hasSuffix(".") || name.hasSuffix(" ") {
            throw FileError(.invalidName, "A name on a Windows share cannot end with a dot or a space: \(name.debugDescription)")
        }
        guard name.utf16.count <= 255 else { throw FileError(.invalidName, "The name is longer than 255 characters.") }
    }

    /// The names of a transfer's own files, beside the file they become: short, whatever the file is called.
    static func temporary(_ ending: String) -> String {
        ".matgate-" + UUID().uuidString.prefix(8).lowercased() + "." + ending
    }
}

/// How a person signs in: the name may carry the domain, as Windows takes it.
struct SMBLogin: Equatable {
    struct Account: Equatable {
        var user: String
        var domain: String
    }

    /// In the order they are tried.
    var accounts: [Account]
    var password: String

    init(userName: String, password: String, domain: String) {
        self.password = password
        let name = userName.trimmingCharacters(in: .whitespaces)
        let domain = domain.trimmingCharacters(in: .whitespaces)
        if name.isEmpty {
            accounts = [Account(user: "guest", domain: "")]
        } else if let slash = name.firstIndex(where: { $0 == "\\" || $0 == "/" }) {
            // "DOMAIN\user" – what is typed there counts more than the field; ".\user" is an account of the server itself
            let typed = String(name[..<slash])
            accounts = [Account(user: String(name[name.index(after: slash)...]), domain: typed == "." ? "" : typed)]
        } else if domain.isEmpty, let at = name.lastIndex(of: "@"), at != name.startIndex, name.index(after: at) != name.endIndex {
            // "user@domain": a Windows domain takes it whole (it need not name the domain the account is in), and a NAS may have an account that
            // is an e-mail address; a server of its own knows only the user.
            accounts = [Account(user: name, domain: ""), Account(user: String(name[..<at]), domain: String(name[name.index(after: at)...]))]
        } else {
            accounts = [Account(user: name, domain: domain)]
        }
    }

    /// Nobody in particular: no password is missing.
    var isGuest: Bool { accounts.allSatisfy { $0.user.lowercased() == "guest" } }
}
