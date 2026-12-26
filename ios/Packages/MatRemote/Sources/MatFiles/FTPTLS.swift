import Foundation
import MatRemoteCore
import Security

// The TLS of FTP (docs/MATGATE.md › 19). Many FTP servers (vsftpd, FileZilla Server, ProFTPD) take a data connection only when it RESUMES the TLS
// session of the control connection: so they know it is the same client. Network.framework resumes only on the same
// port (tried against vsftpd with TLS 1.2 and 1.3, resumption and tickets on: a second control connection resumes, a data connection never) and has no
// way to hand a session over; Secure Transport has one: two contexts with the same `SSLSetPeerID` share their session. It is deprecated, but
// part of iOS and macOS, and speaks TLS 1.2 at most – so only FTP uses it, all other TLS of MatGate is the Network.framework's.

/// The sans-I/O TLS of one connection: bytes of the wire in and out, the plain ones on the other side.
protocol FTPTLSEngine: AnyObject {
    /// Bytes from the other side; `inputEnded`: there come no more.
    func received(_ bytes: [UInt8])
    func inputEnded()
    /// What is to be sent.
    func takeOutput() -> [UInt8]
    func handshake() throws -> FTPTLSStep
    /// The other side's certificate chain (at `.certificate`).
    func peerTrust() -> SecTrust?
    /// Decrypted bytes; nil: more input first; `StreamClosed` at the end.
    func read(max: Int) throws -> [UInt8]?
    func write(_ bytes: [UInt8]) throws
    /// Says goodbye (close_notify): the other side knows that nothing was cut off.
    func close()
}

enum FTPTLSStep { case needsInput, certificate, done }

struct FTPTLSError: Error {
    var status: OSStatus
    var message: String { "TLS failed: \(SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus") (\(status))" }
    /// No common version or cipher: a server that takes only TLS 1.3, or only something older than 1.2.
    var isNegotiation: Bool { [-9836, -9801, -9824, -9850].contains(status) }
}

struct FTPTLSOptions {
    /// The name for SNI; "" for an address (SNI knows names only).
    var serverName = ""
    /// The same for every connection of a file system: they share the session.
    var sessionID: [UInt8]
    /// The tests' server side.
    var identity: SecIdentity?
}

protocol FTPTLSMaking {
    func engine(_ options: FTPTLSOptions) throws -> FTPTLSEngine
}

/// Makes the engine – through a protocol, so that the deprecation of Secure Transport stays in this file.
struct FTPTLS: FTPTLSMaking {
    static let shared: FTPTLSMaking = FTPTLS()
    @available(macOS, deprecated: 10.15) @available(iOS, deprecated: 13.0)
    func engine(_ options: FTPTLSOptions) throws -> FTPTLSEngine { try SecureTransportEngine(options) }
}

@available(macOS, deprecated: 10.15) @available(iOS, deprecated: 13.0)
private final class SecureTransportEngine: FTPTLSEngine {
    private let context: SSLContext
    private var input: [UInt8] = []
    private var inputStart = 0
    private var ended = false
    private var output: [UInt8] = []

    init(_ options: FTPTLSOptions) throws {
        guard let context = SSLCreateContext(nil, options.identity == nil ? .clientSide : .serverSide, .streamType) else {
            throw FTPTLSError(status: errSecAllocate)
        }
        self.context = context
        try check(SSLSetIOFuncs(context, { connection, data, length in
            Unmanaged<SecureTransportEngine>.fromOpaque(connection).takeUnretainedValue().pull(data, length)
        }, { connection, data, length in
            Unmanaged<SecureTransportEngine>.fromOpaque(connection).takeUnretainedValue().push(data, length)
        }))
        // The context calls back only from within calls of this engine: unretained is enough.
        try check(SSLSetConnection(context, Unmanaged.passUnretained(self).toOpaque()))
        try check(SSLSetProtocolVersionMin(context, .tlsProtocol12))
        try check(SSLSetProtocolVersionMax(context, .tlsProtocol12))
        try check(options.sessionID.withUnsafeBytes { SSLSetPeerID(context, $0.baseAddress, $0.count) })
        // Tickets besides session numbers: FileZilla Server resumes only with them.
        SSLSetSessionOption(context, .enableSessionTickets, true)
        if let identity = options.identity {
            try check(SSLSetCertificate(context, [identity] as CFArray))
        } else {
            try check(SSLSetSessionOption(context, .breakOnServerAuth, true))
            if !options.serverName.isEmpty {
                try check(options.serverName.withCString { SSLSetPeerDomainName(context, $0, strlen($0)) })
            }
        }
    }

    private func check(_ status: OSStatus) throws {
        if status != errSecSuccess { throw FTPTLSError(status: status) }
    }

    func received(_ bytes: [UInt8]) {
        if inputStart > 0 {
            input.removeFirst(inputStart)
            inputStart = 0
        }
        input.append(contentsOf: bytes)
    }

    func inputEnded() { ended = true }

    func takeOutput() -> [UInt8] {
        defer { output = [] }
        return output
    }

    private func pull(_ data: UnsafeMutableRawPointer, _ length: UnsafeMutablePointer<Int>) -> OSStatus {
        let wanted = length.pointee
        let count = min(wanted, input.count - inputStart)
        if count > 0 {
            input.withUnsafeBytes { data.copyMemory(from: $0.baseAddress! + inputStart, byteCount: count) }
            inputStart += count
        }
        length.pointee = count
        if count == wanted { return errSecSuccess }
        return ended ? errSSLClosedNoNotify : errSSLWouldBlock
    }

    private func push(_ data: UnsafeRawPointer, _ length: UnsafeMutablePointer<Int>) -> OSStatus {
        output.append(contentsOf: UnsafeRawBufferPointer(start: data, count: length.pointee))
        return errSecSuccess
    }

    func handshake() throws -> FTPTLSStep {
        let status = SSLHandshake(context)
        switch status {
        case errSecSuccess: return .done
        case errSSLWouldBlock: return .needsInput
        case errSSLPeerAuthCompleted: return .certificate
        case errSSLClosedNoNotify, errSSLClosedGraceful, errSSLClosedAbort: throw StreamClosed()
        default: throw FTPTLSError(status: status)
        }
    }

    func peerTrust() -> SecTrust? {
        var trust: SecTrust?
        return SSLCopyPeerTrust(context, &trust) == errSecSuccess ? trust : nil
    }

    func read(max: Int) throws -> [UInt8]? {
        var status: OSStatus = errSecSuccess
        let bytes = [UInt8](unsafeUninitializedCapacity: max) { buffer, count in
            status = SSLRead(context, buffer.baseAddress!, max, &count)
        }
        if !bytes.isEmpty { return bytes }
        switch status {
        case errSecSuccess, errSSLWouldBlock: return nil
        // Without close_notify too: many servers just close. The server's word on the control connection says whether all came.
        case errSSLClosedGraceful, errSSLClosedNoNotify, errSSLClosedAbort: throw StreamClosed()
        default: throw FTPTLSError(status: status)
        }
    }

    func write(_ bytes: [UInt8]) throws {
        var done = 0
        while done < bytes.count {
            var count = 0
            let status = bytes.withUnsafeBytes { SSLWrite(context, $0.baseAddress! + done, bytes.count - done, &count) }
            done += count
            if status != errSecSuccess && !(status == errSSLWouldBlock && count > 0) { throw FTPTLSError(status: status) }
        }
    }

    func close() { SSLClose(context) }
}

/// TLS over a stream that is already open (AUTH TLS on the control connection, a data connection after its 150).
final class FTPTLSStream: ByteStream, @unchecked Sendable {
    let base: ByteStream
    private let engine: FTPTLSEngine
    private let lock = NSLock()
    /// The server showed no certificate because it took the session of an earlier connection.
    private(set) var resumed = true

    init(base: ByteStream, options: FTPTLSOptions) throws {
        self.base = base
        engine = try FTPTLS.shared.engine(options)
    }

    /// `check` throws when the certificate is not accepted. `seconds`: the time for each answer of the other side (the person's decision not counted).
    func handshake(seconds: Double, check: (SecTrust) async throws -> Void) async throws {
        while true {
            let step: FTPTLSStep
            do {
                step = try lock.withLock { try engine.handshake() }
            } catch {
                try? await flush() // the alert, so that the server's log says why
                throw error
            }
            try await flush()
            switch step {
            case .done: return
            case .needsInput: try await ftpTimed(seconds, closing: base) { try await self.feed() }
            case .certificate:
                resumed = false
                guard let trust = lock.withLock({ engine.peerTrust() }) else { throw FileError(.certificate, "The server showed no certificate.") }
                try await check(trust)
            }
        }
    }

    private func feed() async throws {
        do {
            let bytes = try await base.read(max: 65536)
            lock.withLock { engine.received(bytes) }
        } catch is StreamClosed {
            lock.withLock { engine.inputEnded() }
        }
    }

    private func flush() async throws {
        let bytes = lock.withLock { engine.takeOutput() }
        if !bytes.isEmpty { try await base.write(bytes) }
    }

    func read(max: Int) async throws -> [UInt8] {
        while true {
            let bytes = try lock.withLock { try engine.read(max: min(max, 65536)) }
            try await flush()
            if let bytes { return bytes }
            try await feed()
        }
    }

    func write(_ bytes: [UInt8]) async throws {
        try lock.withLock { try engine.write(bytes) }
        try await flush()
    }

    /// The end of what is sent: close_notify, then the connection's own end.
    func finishWriting() async throws {
        lock.withLock { engine.close() }
        try await flush()
        try await (base as? NetworkStream)?.finishWriting()
    }

    func close() { base.close() }
}
