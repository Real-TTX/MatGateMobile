import Foundation
@testable import MatRDP
@testable import MatSMB
import Network

/// A small SMB server on a loopback port for what no throwaway server does on demand: junctions, a server that hangs or drops the connection at one
/// request, answers that were changed on their way, hundreds of shares. Who may come in says `signIn`; with the right password (`password`) both sides have
/// the keys, and it signs and encrypts as `dialect`, `cipher` and `signing` say – with the app's own `SMBProtection`, which the published examples test.
final class FakeSMBServer: @unchecked Sendable {
    /// `lost`: done, but the connection ends before the answer.
    enum Action { case answer, drop, hang, lost, status(UInt32) }
    enum Kind { case smb2, smb1Silent, smb1Answer, smb3Only, web }

    /// What a request asks for, for `on`.
    struct Seen: Equatable {
        /// SMB's number: 0 negotiate, 1 session setup, 3 tree connect, 5 create, 6 close, 8 read, 9 write, 13 echo, 14 query directory, 17 set info.
        var command: Int
        var connection: Int
        /// The path of a create ("share\folder\file"), the share of a tree connect.
        var path = ""
    }

    final class Node {
        var isFolder: Bool
        var attributes: UInt32
        var data = Data()
        /// The path a reparse point leads to.
        var target: String?
        init(isFolder: Bool, attributes: UInt32, data: Data = Data(), target: String? = nil) {
            self.isFolder = isFolder; self.attributes = attributes; self.data = data; self.target = target
        }
    }

    private struct Open { var path: String; var deletes: Bool; var isListed = false; var pipe = Data() }
    private struct Client {
        var trees: [UInt32: String] = [:]
        var open: [UInt64: Open] = [:]
        var protection: SMBProtection?
        var preauth = [UInt8](repeating: 0, count: 64)
        /// What it answered to the negotiation, for the question whether that was so.
        var said: [UInt8] = []
        /// Credits the client holds; it starts with one.
        var credits = 1
    }

    private let queue = DispatchQueue(label: "fake-smb")
    private var listener: NWListener?
    private var clients: [Int: Client] = [:]
    private var links: [Int: NWConnection] = [:]
    private var counter = 0
    private var ids: UInt64 = 100

    // All of these are used on `queue`.
    private var _nodes: [String: Node] = [:]
    private var _seen: [Seen] = []
    private var _signIns: [String] = []

    var kind = Kind.smb2
    var password = "x"
    var dialect = SMBDialect.smb210
    var cipher: SMBCipher?
    var signing = SMBSigning.aesCMAC
    var requiresSigning = true
    /// The answer to the question whether the negotiation went as both remember: nil = as it did, empty = the server does not know the question.
    var validation: [UInt8]?
    /// Changes an answer on its way, whole and as it goes over the line (behind the length).
    var onTheWay: (Seen, inout [UInt8]) -> Void = { _, _ in }
    /// Answers as it should not: without the signature or encryption of the session.
    var forgetsToProtect: (Seen) -> Bool = { _ in false }
    private var _unprotected: [Seen] = []
    /// Requests after the sign-in that were neither signed (rightly) nor encrypted.
    var unprotected: [Seen] { queue.sync { _unprotected } }
    private var _sealed = 0
    var sealed: Int { queue.sync { _sealed } }
    /// The shares as the server lists them, with their types.
    var shares: [(name: String, type: UInt32)] = [("Data", 0), ("IPC$", 0x8000_0003), ("C$", 0x8000_0000), ("Printer", 1)]
    var shareFlags: UInt32 = 0
    var sessionFlags: UInt16 = 0
    /// The status of a sign-in, by user name and domain.
    var signIn: (_ user: String, _ domain: String) -> UInt32 = { _, _ in 0 }
    var on: (Seen) -> Action = { _ in .answer }
    /// How many credits every answer grants.
    var grant = 256
    private var _overdrawn = 0
    /// Requests that cost more credits than the client had; a real server ends the connection there.
    var overdrawn: Int { queue.sync { _overdrawn } }
    /// Names a listing has besides, as a Samba that passes on whatever Unix has.
    var extraNames: [String] = []

    var seen: [Seen] { queue.sync { _seen } }
    var signIns: [String] { queue.sync { _signIns } }
    /// The connections that signed in (the first look at the server is one of its own).
    var sessions: Int { Set(seen.filter { $0.command == 3 }.map(\.connection)).count }

    func start() async throws -> Int {
        let listener = try NWListener(using: .tcp, on: .any)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        return try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: Int(listener.port!.rawValue))
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener?.cancel()
        dropAll()
    }

    /// As a server that closes idle connections.
    func dropAll() {
        queue.sync {
            for link in links.values { link.cancel() }
            links = [:]
            clients = [:]
        }
    }

    // MARK: - the files

    func add(_ path: String, _ data: Data? = nil, attributes: UInt32 = 0, target: String? = nil) {
        queue.sync {
            let isFolder = data == nil
            _nodes[path.lowercased()] = Node(isFolder: isFolder, attributes: attributes | (isFolder ? 0x10 : 0x20) | (target == nil ? 0 : 0x400),
                                             data: data ?? Data(), target: target)
            names[path.lowercased()] = path
        }
    }

    private var names: [String: String] = [:]
    var paths: [String] { queue.sync { _nodes.keys.compactMap { names[$0] }.sorted() } }
    func data(_ path: String) -> Data? { queue.sync { _nodes[path.lowercased()]?.data } }

    /// Follows the reparse points of a path, the last part only when `last`.
    private func resolve(_ path: String, last: Bool) -> String {
        var parts = path.lowercased().split(separator: "\\").map(String.init)
        var index = 0
        while index < parts.count {
            let here = parts[0...index].joined(separator: "\\")
            if let target = _nodes[here]?.target, last || index < parts.count - 1 {
                let rest = parts[(index + 1)...]
                parts = target.lowercased().split(separator: "\\").map(String.init) + rest
                index = 0
            } else {
                index += 1
            }
        }
        return parts.joined(separator: "\\")
    }

    private func children(_ folder: String) -> [String] {
        _nodes.keys.filter { $0.hasPrefix(folder + "\\") && !$0.dropFirst(folder.count + 1).contains("\\") }.sorted()
    }

    // MARK: - the wire

    private func accept(_ connection: NWConnection) {
        counter += 1
        let id = counter
        links[id] = connection
        clients[id] = Client()
        connection.start(queue: queue)
        read(id, connection)
    }

    private func read(_ id: Int, _ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] head, _, _, _ in
            guard let self, let head, head.count == 4 else { return connection.cancel() }
            let length = Int(head[1]) << 16 | Int(head[2]) << 8 | Int(head[3])
            connection.receive(minimumIncompleteLength: length, maximumLength: length) { data, _, _, _ in
                guard let data, data.count == length else { return connection.cancel() }
                if let answer = self.answer(id, [UInt8](data)) {
                    connection.send(content: answer, completion: .contentProcessed { _ in self.read(id, connection) })
                }
            }
        }
    }

    /// nil: nothing comes back (dropped, or hanging).
    private func answer(_ id: Int, _ raw: [UInt8]) -> Data? {
        switch kind {
        case .smb1Silent:
            links[id]?.cancel()
            return nil
        case .smb1Answer: return frame([0xFF] + Array("SMB".utf8) + [UInt8](repeating: 0, count: 33))
        case .web: return Data("HTTP/1.1 400 Bad Request\r\n\r\n".utf8)
        case .smb2, .smb3Only: break
        }
        var message = raw
        let isSealed = raw.starts(with: SMBProtection.mark)
        if isSealed {
            guard let opened = try? clients[id]?.protection?.open(raw) else {
                links[id]?.cancel()
                return nil
            }
            message = opened
            _sealed += 1
        }
        var out: [UInt8] = []
        var offset = 0
        var last = Seen(command: 0, connection: id)
        var isForgotten = false
        var related: UInt64 = 0
        var failed: UInt32?
        while true {
            let next = Int(message.n32(offset + 20))
            var part = Array(message[offset..<(next == 0 ? message.count : offset + next)])
            let isSigned = part.n32(16) & 8 != 0
            let known = clients[id]?.protection
            let command = Int(part.n16(12))
            var seen = Seen(command: command, connection: id)
            let tree = part.n32(36)
            let share = clients[id]?.trees[tree] ?? ""
            if command == 5 { seen.path = share + "\\" + part.text(Int(part.n16(108)), Int(part.n16(110))) }
            if command == 3 { seen.path = String(part.text(72, Int(part.n16(70))).split(separator: "\\").last ?? "") }
            _seen.append(seen)
            last = seen
            if command > 1, !isSealed, !(isSigned && known?.isSigned(&part, part.indices) == true) { _unprotected.append(seen) }
            if command < 2 { remember(id, part) }
            clients[id]?.credits -= max(1, Int(part.n16(6)))
            if let left = clients[id]?.credits, left < 0 { _overdrawn += 1 }
            var result: (status: UInt32, body: [UInt8], tree: UInt32?)
            switch on(seen) {
            case .drop:
                links[id]?.cancel()
                return nil
            case .hang: return nil
            case .lost:
                _ = respond(id, command, part, seen.path, share, related: &related)
                links[id]?.cancel()
                return nil
            case .status(let status): result = (status, [], nil)
            case .answer:
                if let failed, part.n32(16) & 4 != 0 { result = (failed, [], nil) } else {
                    result = respond(id, command, part, seen.path, share, related: &related)
                }
            }
            if ![0, 0xC000_0016, 0x8000_0006].contains(result.status) { failed = result.status }
            var body = result.body.isEmpty ? [9, 0, 0, 0, 0, 0, 0, 0, 0] : result.body
            if next != 0 { while (64 + body.count) % 8 != 0 { body.append(0) } }
            var head: [UInt8] = [0xFE] + Array("SMB".utf8) + le(64, 2) + le(1, 2) + le(UInt64(result.status), 4)
            head += le(UInt64(command), 2) + le(UInt64(grant), 2) + le(1, 4) + le(next == 0 ? 0 : UInt64(64 + body.count), 4)
            head += Array(part[24..<32]) + le(0, 4) + le(UInt64(result.tree ?? tree), 4) + le(0x77, 8) + [UInt8](repeating: 0, count: 16)
            var piece = head + body
            isForgotten = isForgotten || forgetsToProtect(seen)
            clients[id]?.credits += grant
            // the last answer of a sign-in is signed whatever was asked
            if let protection = clients[id]?.protection, !isSealed, isSigned || command == 1, !isForgotten { try? protection.sign(&piece, piece.indices) }
            if command == 0 || (command == 1 && result.status != 0) { remember(id, piece) }
            out += piece
            if next == 0 { break }
            offset += next
        }
        if isSealed, !isForgotten, let sealed = try? clients[id]?.protection?.seal(out) { out = sealed }
        onTheWay(last, &out)
        return frame(out)
    }

    /// Into the hash over the sign-in.
    private func remember(_ id: Int, _ message: [UInt8]) {
        guard let old = clients[id]?.preauth else { return }
        clients[id]?.preauth = SMBCrypto.sha512(old, message)
    }

    private func frame(_ bytes: [UInt8]) -> Data {
        Data([0, UInt8(bytes.count >> 16 & 0xFF), UInt8(bytes.count >> 8 & 0xFF), UInt8(bytes.count & 0xFF)] + bytes)
    }

    // MARK: - the requests

    private func respond(_ id: Int, _ command: Int, _ message: [UInt8], _ path: String, _ share: String, related: inout UInt64)
        -> (status: UInt32, body: [UInt8], tree: UInt32?) {
        func file(_ offset: Int) -> UInt64 {
            let value = message.n64(offset)
            return value == .max ? related : value
        }
        switch command {
        case 0:
            let offered = (0..<Int(message.n16(66))).map { message.n16(100 + 2 * $0) }
            guard kind == .smb2, offered.contains(dialect.rawValue) else { return (0xC000_00BB, [], nil) }
            let capabilities: UInt64 = 4 | (cipher == .aes128CCM && dialect != .smb311 && dialect.isThree ? 0x40 : 0), mode: UInt64 = requiresSigning ? 3 : 1
            let guid = [UInt8](repeating: 7, count: 16)
            clients[id]?.said = le(capabilities, 4) + guid + le(mode, 2) + le(UInt64(dialect.rawValue), 2)
            var contexts: [UInt8] = []
            if dialect == .smb311 {
                contexts = le(1, 2) + le(38, 2) + le(0, 4) + le(1, 2) + le(32, 2) + le(1, 2) + [UInt8](repeating: 9, count: 32) + le(0, 2)
                contexts += le(2, 2) + le(4, 2) + le(0, 4) + le(1, 2) + le(UInt64(cipher?.rawValue ?? 0), 2) + le(0, 4)
                contexts += le(8, 2) + le(4, 2) + le(0, 4) + le(1, 2) + le(UInt64(signing.rawValue), 2)
            }
            var body = le(65, 2) + le(mode, 2) + le(UInt64(dialect.rawValue), 2) + le(contexts.isEmpty ? 0 : 3, 2) + guid + le(capabilities, 4)
            body += le(1 << 20, 4) + le(8 << 20, 4) + le(8 << 20, 4) + le(0, 8) + le(0, 8) + le(128, 2) + le(0, 2) + le(contexts.isEmpty ? 0 : 128, 4)
            return (0, body + contexts, nil)
        case 1:
            let blob = Array(message[Int(message.n16(76))...])
            if blob[8] == 1 {
                let info = le(2, 2) + le(2, 2) + [0x57, 0] + le(1, 2) + le(2, 2) + [0x4E, 0] + le(0, 4)
                let challenge: [UInt8] = Array("NTLMSSP".utf8) + [0] + le(2, 4) + le(0, 2) + le(0, 2) + le(56, 4) + le(0x6289_0235, 4)
                    + [1, 2, 3, 4, 5, 6, 7, 8] + le(0, 8) + le(UInt64(info.count), 2) + le(UInt64(info.count), 2) + le(56, 4) + le(0, 8) + info
                return (0xC000_0016, le(9, 2) + le(0, 2) + le(72, 2) + le(UInt64(challenge.count), 2) + challenge, nil)
            }
            let domain = blob.text(Int(blob.n32(32)), Int(blob.n16(28))), user = blob.text(Int(blob.n32(40)), Int(blob.n16(36)))
            _signIns.append(domain.isEmpty ? user : domain + "\\" + user)
            let status = signIn(user, domain)
            if status == 0, sessionFlags & 3 == 0, let key = sessionKey(blob, user, domain), let client = clients[id] {
                clients[id]?.protection = SMBProtection(dialect: dialect, cipher: cipher, signing: signing, sessionKey: key, preauth: client.preauth,
                                                        sessionID: 0x77, side: .server)
            }
            return (status, status == 0 ? le(9, 2) + le(UInt64(sessionFlags), 2) + le(72, 2) + le(0, 2) : [], nil)
        case 3:
            guard path == "IPC$" || _nodes[path.lowercased()] != nil else { return (0xC000_00CC, [], nil) }
            ids += 1
            clients[id]?.trees[UInt32(ids)] = path
            return (0, le(16, 2) + [path == "IPC$" ? 2 : 1, 0] + le(UInt64(shareFlags), 4) + le(0, 4) + le(0x1F01FF, 4), UInt32(ids))
        case 5: return create(id, message, path, &related)
        case 6:
            let handle = file(72)
            guard let open = clients[id]?.open.removeValue(forKey: handle) else { return (0xC000_0128, [], nil) }
            let node = _nodes[open.path]
            if open.deletes { _nodes[open.path] = nil }
            return (0, le(60, 2) + le(1, 2) + le(0, 4) + [UInt8](repeating: 0, count: 32) + le(0, 8) + le(UInt64(node?.data.count ?? 0), 8)
                + le(UInt64(node?.attributes ?? 0), 4), nil)
        case 8:
            let handle = file(80), length = Int(message.n32(68)), offset = Int(message.n64(72))
            guard var open = clients[id]?.open[handle] else { return (0xC000_0128, [], nil) }
            if open.path.hasSuffix("srvsvc") {
                // one piece of an answer at a time
                guard open.pipe.count >= 10 else { return (0xC000_0011, [], nil) }
                let size = Int([UInt8](open.pipe.prefix(10)).n16(8))
                let piece = [UInt8](open.pipe.prefix(size))
                open.pipe = Data(open.pipe.dropFirst(size))
                clients[id]?.open[handle] = open
                return (0, le(17, 2) + [80, 0] + le(UInt64(piece.count), 4) + le(0, 8) + piece, nil)
            }
            guard let data = _nodes[open.path]?.data, offset < data.count else { return (0xC000_0011, [], nil) }
            let piece = [UInt8](data[offset..<min(data.count, offset + length)])
            return (0, le(17, 2) + [80, 0] + le(UInt64(piece.count), 4) + le(0, 8) + piece, nil)
        case 9:
            let handle = file(80), length = Int(message.n32(68)), offset = Int(message.n64(72)), start = Int(message.n16(66))
            guard let open = clients[id]?.open[handle] else { return (0xC000_0128, [], nil) }
            let bytes = Array(message[start..<start + length])
            if open.path.hasSuffix("srvsvc") {
                clients[id]?.open[handle]?.pipe.append(pipe(bytes))
            } else if let node = _nodes[open.path] {
                if node.data.count < offset + length { node.data.append(Data(count: offset + length - node.data.count)) }
                node.data.replaceSubrange(offset..<offset + length, with: bytes)
            }
            return (0, le(17, 2) + le(0, 2) + le(UInt64(length), 4) + le(0, 4) + le(0, 4), nil)
        case 11:
            let answer = validation ?? clients[id]!.said
            guard !answer.isEmpty else { return (0xC000_0010, [], nil) }
            return (0, le(49, 2) + le(0, 2) + le(0x0014_0204, 4) + [UInt8](repeating: 0xFF, count: 16) + le(112, 4) + le(0, 4) + le(112, 4)
                + le(UInt64(answer.count), 4) + le(0, 8) + answer, nil)
        case 13: return (0, le(4, 2) + le(0, 2), nil)
        case 14:
            let handle = file(72)
            guard let open = clients[id]?.open[handle] else { return (0xC000_0128, [], nil) }
            guard !open.isListed else { return (0x8000_0006, [], nil) }
            clients[id]?.open[handle]?.isListed = true
            var list: [UInt8] = []
            let found = children(open.path)
            let entries: [(String, Node)] = [(".", _nodes[open.path]!), ("..", _nodes[open.path]!)]
                + found.map { (String(names[$0]!.split(separator: "\\").last!), _nodes[$0]!) }
                + extraNames.map { ($0, Node(isFolder: false, attributes: 0x20)) }
            for (index, (name, node)) in entries.enumerated() {
                var entry = le(0, 4) + le(133_000_000_000_000_000, 8) + le(133_000_000_000_000_000, 8) + le(133_000_000_000_000_000, 8) + le(0, 8)
                entry += le(UInt64(node.data.count), 8) + le(0, 8) + le(UInt64(node.attributes), 4) + le(UInt64(name.utf16.count * 2), 4)
                for unit in name.utf16 { entry += le(UInt64(unit), 2) }
                while (entry.count + 4) % 8 != 0 { entry.append(0) }
                list += le(index == entries.count - 1 ? 0 : UInt64(entry.count + 4), 4) + entry
            }
            return (0, le(9, 2) + le(72, 2) + le(UInt64(list.count), 4) + list, nil)
        case 17:
            let handle = file(80), kind = message[67], length = Int(message.n32(68)), start = Int(message.n16(72))
            guard let open = clients[id]?.open[handle] else { return (0xC000_0128, [], nil) }
            let info = Array(message[start..<start + length])
            if kind == 10 {
                let share = String(names[open.path]!.split(separator: "\\")[0])
                let target = share + "\\" + info.text(20, Int(info.n32(16)))
                let place = resolve(target, last: false)
                if _nodes[place] != nil, place != open.path { return (0xC000_0035, [], nil) }
                for path in _nodes.keys where path == open.path || path.hasPrefix(open.path + "\\") {
                    let node = _nodes.removeValue(forKey: path)!, new = place + path.dropFirst(open.path.count)
                    let old = names.removeValue(forKey: path)!
                    _nodes[new] = node
                    names[new] = path == open.path ? target : target + "\\" + old.split(separator: "\\").dropFirst(open.path.split(separator: "\\").count).joined(separator: "\\")
                }
                clients[id]?.open[handle]?.path = place
            }
            return (0, le(2, 2), nil)
        default: return (0xC000_0002, [], nil)
        }
    }

    /// The key of an NTLMv2 sign-in, when the password is the right one.
    private func sessionKey(_ message: [UInt8], _ user: String, _ domain: String) -> [UInt8]? {
        func field(_ offset: Int) -> [UInt8] { Array(message[Int(message.n32(offset + 4))..<Int(message.n32(offset + 4)) + Int(message.n16(offset))]) }
        let answer = field(20), key = NtlmClient.ntOwfV2(password, user, domain), challenge: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
        guard answer.count > 16 else { return nil }
        let proof = Array(answer[..<16])
        guard NtlmClient.ntProof(key, challenge, Array(answer[16...])) == proof else { return nil }
        return try? Rc4(key: NtlmClient.sessionBaseKey(key, proof)).process(field(52))
    }

    private func create(_ id: Int, _ message: [UInt8], _ path: String, _ related: inout UInt64) -> (status: UInt32, body: [UInt8], tree: UInt32?) {
        let disposition = message.n32(100), options = message.n32(104)
        let trimmed = path.hasSuffix("\\") ? String(path.dropLast()) : path
        let place = trimmed == "IPC$\\srvsvc" ? trimmed.lowercased() : resolve(trimmed, last: options & 0x0020_0000 == 0)
        if place != "ipc$\\srvsvc" {
            let parent = place.split(separator: "\\").dropLast().joined(separator: "\\")
            if let node = _nodes[place] {
                if disposition == 2 { return (0xC000_0035, [], nil) }
                if options & 0x40 != 0, node.isFolder { return (0xC000_00BA, [], nil) }
                if options & 0x1 != 0, !node.isFolder { return (0xC000_0103, [], nil) }
                if options & 0x1000 != 0, node.attributes & 1 != 0 { return (0xC000_0121, [], nil) }
                if options & 0x1000 != 0, node.target == nil, !children(place).isEmpty { return (0xC000_0101, [], nil) }
            } else {
                guard parent.isEmpty || _nodes[parent]?.isFolder == true else { return (0xC000_003A, [], nil) }
                guard disposition == 2 else { return (0xC000_0034, [], nil) }
                _nodes[place] = Node(isFolder: options & 1 != 0, attributes: options & 1 != 0 ? 0x10 : 0x20)
                names[place] = trimmed
            }
        }
        ids += 1
        related = ids
        clients[id]?.open[ids] = Open(path: place, deletes: options & 0x1000 != 0)
        let node = _nodes[place]
        let time = le(133_000_000_000_000_000, 8)
        return (0, le(89, 2) + [0, 0] + le(1, 4) + time + time + time + time + le(0, 8) + le(UInt64(node?.data.count ?? 0), 8)
            + le(UInt64(node?.attributes ?? 0x80), 4) + le(0, 4) + le(ids, 8) + le(0, 8) + le(0, 4) + le(0, 4), nil)
    }

    /// The service of the shares: a bind is answered, a request gets the list in pieces of 4280 bytes.
    private func pipe(_ message: [UInt8]) -> Data {
        func piece(_ kind: UInt8, _ flags: UInt8, _ body: [UInt8]) -> [UInt8] {
            [5, 0, kind, flags, 0x10, 0, 0, 0] + le(UInt64(16 + body.count), 2) + le(0, 2) + le(1, 4) + body
        }
        if message[2] == 11 {
            return Data(piece(12, 3, le(4280, 2) + le(4280, 2) + le(1, 4) + le(0, 4) + le(1, 4) + le(0, 4) + [UInt8](repeating: 0, count: 20)))
        }
        func text(_ value: String) -> [UInt8] {
            let units = Array(value.utf16) + [0]
            var out = le(UInt64(units.count), 4) + le(0, 4) + le(UInt64(units.count), 4)
            for unit in units { out += le(UInt64(unit), 2) }
            while out.count % 4 != 0 { out.append(0) }
            return out
        }
        var stub = le(1, 4) + le(1, 4) + le(0x20000, 4) + le(UInt64(shares.count), 4) + le(0x20004, 4) + le(UInt64(shares.count), 4)
        for (index, share) in shares.enumerated() { stub += le(UInt64(0x20008 + index * 8), 4) + le(UInt64(share.type), 4) + le(UInt64(0x2000C + index * 8), 4) }
        for share in shares { stub += text(share.name) + text("a comment") }
        stub += le(UInt64(shares.count), 4) + le(0x30000, 4) + le(0, 4) + le(0, 4)
        var out: [UInt8] = [], offset = 0
        while offset < stub.count {
            let end = min(stub.count, offset + 4256)
            out += piece(2, (offset == 0 ? 1 : 0) | (end == stub.count ? 2 : 0), le(UInt64(stub.count - offset), 4) + le(0, 4) + stub[offset..<end])
            offset = end
        }
        return Data(out)
    }
}

private extension Array where Element == UInt8 {
    func number(_ offset: Int, _ bytes: Int) -> UInt64 { (0..<bytes).reduce(0) { $0 | UInt64(self[offset + $1]) << (8 * UInt64($1)) } }
    func n16(_ offset: Int) -> UInt16 { UInt16(number(offset, 2)) }
    func n32(_ offset: Int) -> UInt32 { UInt32(number(offset, 4)) }
    func n64(_ offset: Int) -> UInt64 { number(offset, 8) }
    func text(_ offset: Int, _ bytes: Int) -> String {
        String(decoding: stride(from: offset, to: offset + bytes, by: 2).map { n16($0) }, as: UTF16.self)
    }
}
