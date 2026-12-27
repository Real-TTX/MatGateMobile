import Foundation
import MatFiles
import MatRDP
import MatRemoteCore

/// One connection to a file server, signed in, with one share: SMB 2.0.2 to 3.1.1 from Microsoft's [MS-SMB2]. What was agreed at its start holds until its
/// end: an answer that should be signed or encrypted and is not, or was changed, ends the connection.
///
/// One request at a time (`SMBConnection`'s gate sees to it); only `disconnect` may come from anywhere at any time.
final class SMBSession: @unchecked Sendable {
    /// The largest piece of a file or a folder asked for at once.
    private static let largest = 1 << 20
    /// How many credits are held: enough for the largest piece and what goes with it.
    private static let wantedCredits = 64
    /// What a server sends at most: the largest piece with its headers, and what it adds to a listing.
    private static let largestPacket = (8 << 20) + (64 << 10)

    private let stream: ByteStream
    /// The name as the person gave it (for the sign-in), and the address that answered (for the path of the share: a server need not know every name it has).
    private let host: String
    private let address: String
    private let offer: SMBOffer
    private let lock = NSLock()
    private var ended = false

    private(set) var agreed: SMBAgreed?
    private var protection: SMBProtection?
    /// How requests go out since the sign-in, and how their answers have to come back.
    private enum Mode { case plain, signed, encrypted }
    private var mode = Mode.plain
    private var preauth = [UInt8](repeating: 0, count: 64)
    private var sessionID: UInt64 = 0
    private var treeID: UInt32 = 0
    private var messageID: UInt64 = 0
    private var credits = 1

    init(stream: ByteStream, host: String, address: String, offer: SMBOffer = SMBOffer()) {
        self.stream = stream; self.host = host; self.address = address; self.offer = offer
    }

    /// Ends it at once; what waits for an answer gets an error.
    func disconnect() {
        lock.withLock { ended = true }
        stream.close()
    }

    var isEnded: Bool { lock.withLock { ended } }
    var isEncrypted: Bool { mode == .encrypted }

    /// How much one write takes now.
    var maxWriteSize: Int { piece(agreed?.maxWrite ?? 0) }

    // MARK: - starting

    @discardableResult
    func negotiate() async throws -> SMBAgreed {
        do {
            let request = offer.message(salt: SMBSession.random(32))
            try await send(request)
            let answer = try await receive(atMost: 1 << 20)
            let agreed = try SMBDoor.check(answer, offer: offer)
            messageID = 1
            credits = Int(try SMBHeader(answer).credits)
            if agreed.dialect == .smb311 { preauth = SMBCrypto.sha512(SMBCrypto.sha512(preauth, request), answer) }
            self.agreed = agreed
            return agreed
        } catch is StreamClosed {
            disconnect()
            // an SMB 1 server ends the connection at the first message it does not know
            throw SMBDoor.oldSMB
        } catch {
            disconnect()
            throw error
        }
    }

    private static func random(_ count: Int) -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        return (0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
    }

    /// Signs in with NTLMv2. Throws `SMBFailure` when the server says no.
    func signIn(user: String, password: String, domain: String) async throws -> SMBSessionFlags {
        guard let agreed else { throw FileError.garbledSMB }
        // the server lets its own list of names decide; the last step gives the key
        let ntlm = try NtlmClient(user: user, domain: domain, password: password, workstation: "", targetName: "cifs/" + host,
                                  options: NtlmClientOptions(keepsSessionKey: true))
        defer { ntlm.dispose() }
        let first = try await setup(try ntlm.createNegotiate())
        guard first.header.status == SMBStatus.moreProcessing else {
            if first.header.status == SMBStatus.success { throw FileError.garbledSMB }
            throw SMBFailure(status: first.header.status)
        }
        sessionID = first.header.sessionID
        let token: [UInt8]
        do {
            token = try ntlm.createAuthenticate(Self.token(first.bytes))
        } catch is NtlmError {
            throw FileError(.unsupported, "The server takes no sign-in with a password (NTLM).", reason: .signInMethod)
        }
        var last = try await setup(token)
        guard last.header.status == SMBStatus.success else { throw SMBFailure(status: last.header.status) }
        guard last.header.sessionID == sessionID else { throw tampered() }
        let flags = SMBSessionFlags(rawValue: try last.bytes.u16(66))
        // Nobody in particular: there is no key both sides know. Whoever gave a name and a password does not take that for a sign-in (`SMBConnection`).
        guard flags.isDisjoint(with: [.guest, .null]), let key = ntlm.sessionKey else { return flags }
        let made = SMBProtection(dialect: agreed.dialect, cipher: agreed.cipher, signing: agreed.signing, sessionKey: key, preauth: preauth, sessionID: sessionID)
        // Signed with a key that comes from the password and, from 3.1.1 on, from every byte so far: whoever changed one in between is found out here.
        if agreed.dialect == .smb311 || last.header.flags.contains(.signed) || (agreed.dialect.isThree && agreed.requiresSigning) {
            guard made.isSigned(&last.bytes, last.bytes.indices) else { throw tampered() }
        }
        protection = made
        if agreed.dialect.isThree {
            // Encrypted whenever the server can, also where it does not ask for it; else at least signed.
            mode = made.cipher != nil ? .encrypted : .signed
        } else {
            mode = agreed.requiresSigning ? .signed : .plain
        }
        return flags
    }

    /// One step of the sign-in; the hash of 3.1.1 takes both messages, but for the last answer.
    private func setup(_ token: [UInt8]) async throws -> Answer {
        // no channel, no session before this one
        let body = le(25, 2) + [0, UInt8(SMBOffer.securityMode)] + le(0, 4) + le(0, 4) + le(88, 2) + le(UInt64(token.count), 2) + le(0, 8) + token
        let (sent, answer) = try await exchangeSetup(body)
        if agreed?.dialect == .smb311 {
            preauth = SMBCrypto.sha512(preauth, sent)
            if answer.header.status == SMBStatus.moreProcessing { preauth = SMBCrypto.sha512(preauth, answer.bytes) }
        }
        return answer
    }

    private static func token(_ answer: [UInt8]) throws -> [UInt8] { Array(try answer.part(Int(answer.u16(68)), Int(answer.u16(70)))) }

    struct Tree { var isDisk: Bool; var isPipe: Bool; var demandsEncryption: Bool }

    /// Opens the share and makes sure nobody talked the two sides into an older version.
    func openShare(_ share: String) async throws -> Tree {
        let path = "\\\\\(address)\\\(share)".utf16LE
        let answer = try await one(Request(.treeConnect, le(9, 2) + le(0, 2) + le(72, 2) + le(UInt64(path.count), 2) + path))
        treeID = answer.header.treeID
        let kind = try answer.bytes.part(66, 1).first, flags = try answer.bytes.u32(68)
        try await validateNegotiation()
        return Tree(isDisk: kind == 1, isPipe: kind == 2, demandsEncryption: flags & 0x8000 != 0)
    }

    /// What both sides said at the start, once more under the protection of the session ([MS-SMB2] 3.2.5.5): someone in between could have struck SMB 3
    /// out of the offer. 3.1.1 has its hash instead. An older server does not know the question; that it says so has to be signed as well.
    private func validateNegotiation() async throws {
        guard let agreed, agreed.dialect != .smb311, offer.dialects.contains(where: \.isThree), protection != nil else { return }
        let said = le(UInt64(offer.capabilities), 4) + offer.guid + le(UInt64(SMBOffer.securityMode), 2) + le(UInt64(offer.dialects.count), 2)
            + offer.dialects.flatMap { le(UInt64($0.rawValue), 2) }
        let answer = try await control(0x0014_0204, file: [UInt8](repeating: 0xFF, count: 16), said, atMost: 24, isAlwaysSigned: true)
        guard answer.header.status == SMBStatus.success else {
            if [SMBStatus.notSupported, 0xC000_0010, 0xC000_0002, 0xC000_0128, 0xC000_000D, 0xC000_0225].contains(answer.header.status) { return }
            throw SMBFailure(status: answer.header.status)
        }
        let place = Int(try answer.bytes.u32(96)), length = Int(try answer.bytes.u32(100))
        let expected = le(UInt64(agreed.capabilities), 4) + agreed.guid + le(UInt64(agreed.securityMode), 2) + le(UInt64(agreed.dialect.rawValue), 2)
        guard length == 24, try answer.bytes.part(place, length).elementsEqual(expected) else { throw tampered() }
    }

    // MARK: - files

    func echo() async throws { _ = try await one(Request(.echo, le(4, 2) + le(0, 2))) }

    func create(desiredAccess: SMBAccess, fileAttributes: SMBAttributes, shareAccess: SMBSharing, createDisposition: SMBDisposition,
                createOptions: SMBCreateOptions, name: String) async throws -> SMBOpened {
        let answer = try await one(Self.create(desiredAccess, fileAttributes, shareAccess, createDisposition, createOptions, name))
        // which file it opened is not known: only the end of the connection closes it
        do { return try Self.opened(answer) } catch { throw garbled() }
    }

    private static func create(_ access: SMBAccess, _ attributes: SMBAttributes, _ sharing: SMBSharing, _ disposition: SMBDisposition,
                               _ options: SMBCreateOptions, _ name: String) -> Request {
        let path = name.utf16LE
        var body = le(57, 2) + [0, 0] + le(2, 4) + le(0, 8) + le(0, 8) + le(UInt64(access.rawValue), 4) + le(UInt64(attributes.rawValue), 4)
        body += le(UInt64(sharing.rawValue), 4) + le(UInt64(disposition.rawValue), 4) + le(UInt64(options.rawValue), 4) + le(120, 2)
        body += le(UInt64(path.count), 2) + le(0, 4) + le(0, 4) + (path.isEmpty ? [0] : path)
        return Request(.create, body)
    }

    private static func opened(_ answer: Answer) throws -> SMBOpened {
        SMBOpened(id: Array(try answer.bytes.part(128, 16)), attributes: try answer.bytes.u32(120), size: try answer.bytes.u64(112), written: try answer.bytes.u64(88))
    }

    /// Closes a file; what the server says of its size then (0: nothing).
    @discardableResult
    func close(fileID: [UInt8]) async throws -> UInt64 {
        try await one(Self.close(fileID, asksSize: true)).bytes.u64(112)
    }

    private static func close(_ file: [UInt8], asksSize: Bool = false) -> Request { Request(.close, le(24, 2) + le(asksSize ? 1 : 0, 2) + le(0, 4) + file) }

    /// Up to `length` bytes; none at the end of the file.
    func read(fileID: [UInt8], offset: UInt64, length: Int) async throws -> Data {
        let length = min(length, piece(agreed?.maxRead ?? 0))
        var body = le(49, 2) + [80, 0] + le(UInt64(length), 4) + le(offset, 8) + fileID
        body += le(0, 4) + le(0, 4) + le(0, 4) + le(0, 2) + le(0, 2) + [0]
        let answer = try await one(Request(.read, body, charge: charge(length)), also: [SMBStatus.endOfFile, SMBStatus.bufferOverflow])
        guard answer.header.status != SMBStatus.endOfFile else { return Data() }
        let count = Int(try answer.bytes.u32(68))
        guard count <= length else { throw garbled() }
        return Data(try answer.bytes.part(Int(answer.bytes.part(66, 1).first ?? 0), count))
    }

    /// Writes as much as goes at once; how much that was.
    @discardableResult
    func write(data: Data, fileID: [UInt8], offset: UInt64) async throws -> Int {
        let count = min(data.count, maxWriteSize)
        var body = le(49, 2) + le(112, 2) + le(UInt64(count), 4) + le(offset, 8) + fileID
        body.reserveCapacity(48 + count)
        body += le(0, 4) + le(0, 4) + le(0, 2) + le(0, 2) + le(0, 4)
        body += data.prefix(count)
        let written = Int(try await one(Request(.write, body, charge: charge(count))).bytes.u32(68))
        guard written <= count else { throw garbled() }
        return written
    }

    /// Everything a folder has, "." and ".." too.
    func list(path: String) async throws -> [SMBListed] {
        func query(_ file: [UInt8]) -> Request {
            // as much as the credits pay now: a server may give back fewer than were spent
            let length = piece(agreed?.maxTransact ?? 0)
            // FileDirectoryInformation, from where the last answer ended
            return Request(.queryDirectory, le(33, 2) + [1, 0] + le(0, 4) + file + le(96, 2) + le(2, 2) + le(UInt64(length), 4) + "*".utf16LE, charge: charge(length))
        }
        let open = Self.create([.readData, .readAttributes, .synchronize], [.directory], [.read, .write, .delete], .open, [.directoryFile], path)
        let answers = try await exchange(open, then: [query])
        try Self.check(answers[0])
        let file = try Self.opened(answers[0]).id
        do {
            var found: [SMBListed] = []
            var answer = answers[1]
            while answer.header.status != SMBStatus.noMoreFiles {
                try Self.check(answer)
                let entries = try Self.entries(answer.bytes)
                // "nothing" again and again would never end
                guard !entries.isEmpty else { throw garbled() }
                found += entries
                answer = try await exchange([query(file)])[0]
            }
            try await close(fileID: file)
            return found
        } catch {
            if error is SMBFailure { _ = try? await close(fileID: file) }
            throw error
        }
    }

    static func entries(_ answer: [UInt8]) throws -> [SMBListed] {
        let start = Int(try answer.u16(66)), length = Int(try answer.u32(68))
        _ = try answer.part(start, length)
        guard length > 0 else { return [] }
        var out: [SMBListed] = []
        var place = start
        while true {
            let size = Int(try answer.u32(place + 60))
            guard size % 2 == 0, place + 64 + size <= start + length else { throw FileError.garbledSMB }
            out.append(SMBListed(name: String(utf16LE: Array(try answer.part(place + 64, size)), stopAtNul: false), attributes: try answer.u32(place + 56),
                                 size: try answer.u64(place + 40), written: try answer.u64(place + 24)))
            let next = Int(try answer.u32(place))
            guard next != 0 else { return out }
            guard next >= 64, place + next < start + length else { throw FileError.garbledSMB }
            place += next
        }
    }

    /// Renames, never over something that is there. The new path goes in composed form.
    func move(from: String, to: String) async throws {
        let name = to.precomposedStringWithCanonicalMapping.utf16LE
        var info = [UInt8](repeating: 0, count: 16) + le(UInt64(name.count), 4) + name
        if info.count < 24 { info += [UInt8](repeating: 0, count: 24 - info.count) }
        let answers = try await exchange(Self.create([.readAttributes, .delete, .synchronize], [.normal], [], .open, [], from), then: [
            // FileRenameInformation
            { Request(.setInfo, le(33, 2) + [1, 10] + le(UInt64(info.count), 4) + le(96, 2) + le(0, 2) + le(0, 4) + $0 + info) },
            { Self.close($0) },
        ])
        // It is renamed when the server says so, whatever it says of the closing.
        for answer in answers.prefix(2) { try Self.check(answer) }
    }

    private func control(_ code: UInt32, file: [UInt8], _ input: [UInt8], atMost: Int, isAlwaysSigned: Bool) async throws -> Answer {
        var body = le(57, 2) + le(0, 2) + le(UInt64(code), 4) + file + le(120, 4) + le(UInt64(input.count), 4) + le(0, 4)
        body += le(0, 4) + le(0, 4) + le(UInt64(atMost), 4) + le(1, 4) + le(0, 4) + input
        return try await exchange([Request(.ioctl, body)], isAlwaysSigned: isAlwaysSigned)[0]
    }

    // MARK: - requests and answers

    /// The file a request before in the same packet opened.
    private static let related = [UInt8](repeating: 0xFF, count: 16)

    private struct Request {
        var command: SMBCommand
        var body: [UInt8]
        var charge: Int
        init(_ command: SMBCommand, _ body: [UInt8], charge: Int = 1) { self.command = command; self.body = body; self.charge = charge }
    }

    /// One message of the server, from its header on.
    private struct Answer {
        var header: SMBHeader
        var bytes: [UInt8]
    }

    private static func check(_ answer: Answer) throws {
        guard answer.header.status == SMBStatus.success else { throw SMBFailure(status: answer.header.status) }
    }

    private func one(_ request: Request, also: Set<UInt32> = []) async throws -> Answer {
        let answer = try await exchange([request])[0]
        if !also.contains(answer.header.status) { try Self.check(answer) }
        return answer
    }

    /// How much goes at once: what the server takes, what is worth it, and what the credits pay (64 KB each).
    private func piece(_ most: Int) -> Int {
        guard agreed?.takesLarge == true else { return min(most, 64 << 10) }
        // one credit stays for what goes with it in the same packet
        return min(most, Self.largest, max(1, credits - 1) << 16)
    }

    private func charge(_ bytes: Int) -> Int { max(1, (bytes + 0xFFFF) >> 16) }

    private func tampered() -> FileError {
        disconnect()
        return .tamperedSMB
    }

    private func garbled() -> FileError {
        disconnect()
        return .garbledSMB
    }

    /// The header of the next message, paid.
    private func header(_ request: Request) throws -> SMBHeader {
        guard credits >= request.charge else { throw garbled() }
        var header = SMBHeader(command: request.command, messageID: messageID)
        // SMB 2.0.2 knows no charge
        header.charge = agreed?.dialect == .smb202 ? 0 : UInt16(request.charge)
        header.credits = UInt16(max(request.charge, Self.wantedCredits - credits + request.charge))
        header.sessionID = sessionID
        header.treeID = treeID
        credits -= request.charge
        messageID += UInt64(request.charge)
        return header
    }

    private func exchangeSetup(_ body: [UInt8]) async throws -> (sent: [UInt8], answer: Answer) {
        let header = try header(Request(.sessionSetup, body))
        let message = header.bytes + body
        return try await whole {
            try await self.send(message)
            return (message, try await self.answers([header.messageID: .sessionSetup], mode: .plain)[header.messageID]!)
        }
    }

    /// Opens a file and works with it: in one packet, or one by one when the server keeps the credits short. Only the first answer when it was not opened
    /// and nothing else was sent.
    private func exchange(_ open: Request, then next: [([UInt8]) -> Request]) async throws -> [Answer] {
        while true {
            let requests = [open] + next.map { $0(Self.related) }, held = credits
            if requests.reduce(0, { $0 + $1.charge }) <= held { return try await exchange(requests) }
            // most give more with every answer
            try await echo()
            guard credits > held else { break }
        }
        var answers = try await exchange([open])
        guard answers[0].header.status == SMBStatus.success else { return answers }
        let file: [UInt8]
        do { file = try Self.opened(answers[0]).id } catch { throw garbled() }
        for request in next { answers += try await exchange([request(file)]) }
        return answers
    }

    /// Sends the requests in one packet – every one after the first works with the file the one before opened – and waits for all their answers.
    /// `isAlwaysSigned`: also where the session does not sign.
    private func exchange(_ requests: [Request], isAlwaysSigned: Bool = false) async throws -> [Answer] {
        let mode = self.mode == .plain && isAlwaysSigned ? .signed : self.mode
        var packet: [UInt8] = []
        packet.reserveCapacity(requests.reduce(0) { $0 + $1.body.count + 80 })
        var ids: [UInt64] = [], expected: [UInt64: SMBCommand] = [:]
        for (index, request) in requests.enumerated() {
            var header = try header(request)
            if index > 0 { header.flags.insert(.related) }
            let start = packet.count
            let padding = index == requests.count - 1 ? 0 : (8 - (SMBHeader.size + request.body.count) % 8) % 8
            if index < requests.count - 1 { header.next = UInt32(SMBHeader.size + request.body.count + padding) }
            packet += header.bytes
            packet += request.body
            packet += [UInt8](repeating: 0, count: padding)
            ids.append(header.messageID)
            expected[header.messageID] = request.command
            if mode == .signed { try protection?.sign(&packet, start..<packet.count) }
        }
        let sent = packet, known = expected
        return try await whole {
            try await self.send(mode == .encrypted ? try self.protection!.seal(sent) : sent)
            let answers = try await self.answers(known, mode: mode)
            return ids.map { answers[$0]! }
        }
    }

    /// What fails in the middle of an exchange leaves a connection on which nothing fits any more.
    private func whole<T>(_ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch {
            disconnect()
            switch error {
            case is StreamClosed: throw SMBLost(error: FileError(.network, "The connection to the server broke off."))
            case let error as ScreenError: throw SMBLost(error: FileError(.network, error.message))
            default: throw error
            }
        }
    }

    private func answers(_ expected: [UInt64: SMBCommand], mode: Mode) async throws -> [UInt64: Answer] {
        var found: [UInt64: Answer] = [:]
        while found.count < expected.count {
            var packet = try await receive(atMost: Self.largestPacket)
            let isSealed = packet.starts(with: SMBProtection.mark)
            if isSealed {
                guard let protection else { throw FileError.tamperedSMB }
                packet = try protection.open(packet)
            }
            var start = 0
            while true {
                let header = try SMBHeader(packet, at: start)
                let next = Int(header.next)
                guard next == 0 || (next >= SMBHeader.size && next % 8 == 0 && next < packet.count - start) else { throw FileError.garbledSMB }
                let end = next == 0 ? packet.count : start + next
                // word of its own accord (a file somebody else wants), about nothing that was asked for here
                if header.messageID != .max {
                    guard header.flags.contains(.answer), let command = expected[header.messageID], header.command == command.rawValue,
                          found[header.messageID] == nil else { throw FileError.garbledSMB }
                    credits = min(credits + Int(header.credits), 8192)
                    // "it takes a while": the answer itself comes later
                    if header.status != SMBStatus.pending || !header.flags.contains(.async) {
                        try checkProtection(header, &packet, start..<end, isSealed: isSealed, mode: mode)
                        found[header.messageID] = Answer(header: header, bytes: start == 0 && end == packet.count ? packet : Array(packet[start..<end]))
                    } else if mode == .encrypted, !isSealed {
                        throw FileError.tamperedSMB
                    }
                }
                guard next != 0 else { break }
                start = end
            }
        }
        return found
    }

    private func checkProtection(_ header: SMBHeader, _ packet: inout [UInt8], _ range: Range<Int>, isSealed: Bool, mode: Mode) throws {
        if isSealed {
            guard header.sessionID == sessionID else { throw FileError.tamperedSMB }
            return
        }
        let isRight = switch mode {
        case .encrypted: false
        case .signed: protection?.isSigned(&packet, range) == true
        case .plain: protection == nil || !header.flags.contains(.signed) || protection?.isSigned(&packet, range) == true
        }
        guard !isRight else { return }
        // A server that forgot the session has no key any more to say it with. Believed or not, the connection ends; a new one signs in anew.
        if SMBStatus.lost.contains(header.status) { throw SMBLost(error: SMBStatus.error(header.status)) }
        throw FileError.tamperedSMB
    }

    // MARK: - packets

    /// A packet has its length before it, in three bytes ([MS-SMB2] 2.1).
    private func send(_ message: [UInt8]) async throws {
        guard message.count < 1 << 24 else { throw FileError.garbledSMB }
        var packet: [UInt8] = [0, UInt8(message.count >> 16), UInt8(message.count >> 8 & 0xFF), UInt8(message.count & 0xFF)]
        packet.reserveCapacity(message.count + 4)
        packet += message
        try await stream.write(packet)
    }

    private func receive(atMost most: Int) async throws -> [UInt8] {
        let head = try await stream.readExactly(4)
        let length = Int(head[1]) << 16 | Int(head[2]) << 8 | Int(head[3])
        guard head[0] == 0, length >= 32, length <= most else { throw agreed == nil ? SMBDoor.noSMB : FileError.garbledSMB }
        return try await stream.readExactly(length)
    }
}
