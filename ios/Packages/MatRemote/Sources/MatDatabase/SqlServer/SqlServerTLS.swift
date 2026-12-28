import Foundation
import MatRemoteCore
import Security

// The TLS of SQL Server (MS-TDS 2.2.6.5, 3.2.5.2). TDS 7 packs the handshake into its own PRELOGIN packets and lets TLS run bare on the connection only
// after it; `StartTLSFramer` cannot do that, so Secure Transport runs here on bytes we carry ourselves, as for FTP (MatFiles/FTPTLS.swift). It speaks TLS
// 1.2 at most – which is also all that TDS 7 allows: TLS 1.3 needs TDS 8 ("strict"), whose servers take 1.2 as well. Deprecated, but part of iOS and macOS.

struct SqlServerTLSError: Error {
    var status: OSStatus
    var message: String { "TLS failed: \(SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus") (\(status))" }
}

struct SqlServerTLSOptions {
    /// The name for SNI and the certificate.
    var serverName: String
    /// TDS 8: TLS before everything else, with the name of the protocol inside it.
    var strict = false
    /// The tests' server side.
    var identity: SecIdentity?
}

private enum SqlServerTLSStep { case needsInput, certificate, done }

/// Kept behind a protocol so that the deprecation of Secure Transport stays in this file.
private protocol SqlServerTLSEngine: AnyObject {
    func received(_ bytes: [UInt8])
    func inputEnded()
    func takeOutput() -> [UInt8]
    func handshake() throws -> SqlServerTLSStep
    func peerTrust() -> SecTrust?
    func read(max: Int) throws -> [UInt8]?
    func write(_ bytes: [UInt8]) throws
}

private protocol SqlServerTLSMaking { func engine(_ options: SqlServerTLSOptions) throws -> SqlServerTLSEngine }

private struct SqlServerTLS: SqlServerTLSMaking {
    static let shared: SqlServerTLSMaking = SqlServerTLS()
    @available(macOS, deprecated: 10.15) @available(iOS, deprecated: 13.0)
    func engine(_ options: SqlServerTLSOptions) throws -> SqlServerTLSEngine { try SqlServerSecureTransport(options) }
}

@available(macOS, deprecated: 10.15) @available(iOS, deprecated: 13.0)
private final class SqlServerSecureTransport: SqlServerTLSEngine {
    private let context: SSLContext
    private var input: [UInt8] = []
    private var inputStart = 0
    private var ended = false
    private var output: [UInt8] = []

    init(_ options: SqlServerTLSOptions) throws {
        guard let context = SSLCreateContext(nil, options.identity == nil ? .clientSide : .serverSide, .streamType) else {
            throw SqlServerTLSError(status: errSecAllocate)
        }
        self.context = context
        try check(SSLSetIOFuncs(context, { connection, data, length in
            Unmanaged<SqlServerSecureTransport>.fromOpaque(connection).takeUnretainedValue().pull(data, length)
        }, { connection, data, length in
            Unmanaged<SqlServerSecureTransport>.fromOpaque(connection).takeUnretainedValue().push(data, length)
        }))
        // The context calls back only from within calls of this engine: unretained is enough.
        try check(SSLSetConnection(context, Unmanaged.passUnretained(self).toOpaque()))
        try check(SSLSetProtocolVersionMin(context, .tlsProtocol12))
        try check(SSLSetProtocolVersionMax(context, .tlsProtocol12))
        if let identity = options.identity {
            try check(SSLSetCertificate(context, [identity] as CFArray))
            return
        }
        try check(SSLSetSessionOption(context, .breakOnServerAuth, true))
        // SNI knows names only, no addresses.
        let name = options.serverName
        if !name.isEmpty && !name.contains(":") && name.contains(where: \.isLetter) {
            try check(name.withCString { SSLSetPeerDomainName(context, $0, strlen($0)) })
        }
        if options.strict { try check(SSLSetALPNProtocols(context, ["tds/8.0"] as CFArray)) }
    }

    private func check(_ status: OSStatus) throws {
        if status != errSecSuccess { throw SqlServerTLSError(status: status) }
    }

    func received(_ bytes: [UInt8]) {
        input.removeFirst(inputStart)
        inputStart = 0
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

    func handshake() throws -> SqlServerTLSStep {
        let status = SSLHandshake(context)
        switch status {
        case errSecSuccess: return .done
        case errSSLWouldBlock: return .needsInput
        case errSSLPeerAuthCompleted: return .certificate
        case errSSLClosedNoNotify, errSSLClosedGraceful, errSSLClosedAbort: throw StreamClosed()
        default: throw SqlServerTLSError(status: status)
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
        // The end of a TDS message says whether all came, not the end of TLS.
        case errSSLClosedGraceful, errSSLClosedNoNotify, errSSLClosedAbort: throw StreamClosed()
        default: throw SqlServerTLSError(status: status)
        }
    }

    func write(_ bytes: [UInt8]) throws {
        var done = 0
        while done < bytes.count {
            var count = 0
            let status = bytes.withUnsafeBytes { SSLWrite(context, $0.baseAddress! + done, bytes.count - done, &count) }
            done += count
            if status != errSecSuccess && !(status == errSSLWouldBlock && count > 0) { throw SqlServerTLSError(status: status) }
        }
    }
}

/// TLS over a connection that is already open. One reader and one writer, which may run beside each other (a statement's rows and the ATTENTION).
final class SqlServerTLSStream: ByteStream, @unchecked Sendable {
    private let base: ByteStream
    private let engine: SqlServerTLSEngine
    private let lock = NSLock()

    init(base: ByteStream, options: SqlServerTLSOptions) throws {
        self.base = base
        engine = try SqlServerTLS.shared.engine(options)
    }

    /// `wrapped`: inside PRELOGIN packets (TDS 7). `check` throws when the certificate is not accepted; `seconds` is the time for each answer of the
    /// other side, the person's decision not counted.
    func handshake(wrapped: Bool, seconds: Double, check: (SecTrust) async throws -> Void) async throws {
        while true {
            let step: SqlServerTLSStep
            do {
                step = try lock.withLock { try engine.handshake() }
            } catch {
                try? await flush(wrapped: wrapped) // the alert, so that the server's log says why
                throw error
            }
            try await flush(wrapped: wrapped)
            switch step {
            case .done: return
            case .needsInput: try await databaseTimed(seconds, closing: base) { try await self.feed(wrapped: wrapped) }
            case .certificate:
                guard let trust = lock.withLock({ engine.peerTrust() }) else {
                    throw DatabaseError(.certificate, "The server showed no certificate.")
                }
                try await check(trust)
            }
        }
    }

    private func feed(wrapped: Bool) async throws {
        do {
            let bytes = wrapped ? try await SqlServerPacket.read(from: base, types: [SqlServerPacket.prelogin, SqlServerPacket.response]).payload
                : try await base.read(max: 65536)
            lock.withLock { engine.received(bytes) }
        } catch is StreamClosed {
            lock.withLock { engine.inputEnded() }
        }
    }

    private func flush(wrapped: Bool = false) async throws {
        let bytes = lock.withLock { engine.takeOutput() }
        if bytes.isEmpty { return }
        if wrapped {
            try await SqlServerPacket.send(SqlServerPacket.prelogin, bytes, size: SqlServerPacket.firstSize, to: base)
        } else {
            try await base.write(bytes)
        }
    }

    func read(max: Int) async throws -> [UInt8] {
        while true {
            let bytes = try lock.withLock { try engine.read(max: min(max, 65536)) }
            if let bytes { return bytes }
            try await flush()
            try await feed(wrapped: false)
        }
    }

    func write(_ bytes: [UInt8]) async throws {
        try lock.withLock { try engine.write(bytes) }
        try await flush()
    }

    func close() { base.close() }
}
