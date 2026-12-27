import Foundation
import MatRemoteCore
import Network
@testable import MatDatabase

/// A stream that gives what a server "sent" (in pieces of `piece` bytes) and keeps what was written.
final class RecordedStream: ByteStream, @unchecked Sendable {
    private let lock = NSLock()
    private var input: ArraySlice<UInt8>
    private let piece: Int
    private var output: [UInt8] = []

    init(_ input: [UInt8], piece: Int = .max) { self.input = input[...]; self.piece = piece }

    var written: [UInt8] { lock.withLock { output } }

    func read(max: Int) async throws -> [UInt8] {
        try lock.withLock {
            guard !input.isEmpty else { throw StreamClosed() }
            let part = input.prefix(min(max, piece))
            input = input.dropFirst(part.count)
            return Array(part)
        }
    }

    func write(_ bytes: [UInt8]) async throws { lock.withLock { output += bytes } }
    func close() {}
}

/// A server on the loopback that answers every connection with a script and keeps everything it was sent.
final class FakeServer: @unchecked Sendable {
    typealias Script = @Sendable (_ connection: Peer, _ index: Int) async throws -> Void

    final class Peer: @unchecked Sendable {
        fileprivate let connection: NWConnection
        fileprivate let server: FakeServer
        fileprivate init(_ connection: NWConnection, _ server: FakeServer) { self.connection = connection; self.server = server }

        func read(_ count: Int) async throws -> [UInt8] {
            let data: Data = try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                    if let data, data.count == count { continuation.resume(returning: data) } else { continuation.resume(throwing: error ?? NWError.posix(.ECONNRESET)) }
                }
            }
            server.lock.withLock { server.input += data }
            return Array(data)
        }

        func write(_ bytes: [UInt8]) async throws {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connection.send(content: Data(bytes), completion: .contentProcessed { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                })
            }
        }
    }

    private let listener: NWListener
    fileprivate let lock = NSLock()
    fileprivate var input: [UInt8] = []
    private var count = 0

    /// Everything the clients sent and the script read.
    var received: [UInt8] { lock.withLock { input } }
    var connections: Int { lock.withLock { count } }
    var port: Int { Int(listener.port?.rawValue ?? 0) }

    init(_ script: @escaping Script) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "fake-database")
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            let index = lock.withLock { () -> Int in self.count += 1; return self.count - 1 }
            connection.start(queue: queue)
            Task {
                try? await script(Peer(connection, self), index)
                connection.cancel()
            }
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { [listener] state in
                if case .ready = state { listener.stateUpdateHandler = nil; continuation.resume() }
            }
            listener.start(queue: queue)
        }
    }

    deinit { listener.cancel() }

    func engine(_ kind: DatabaseKind, password: String = "secret-test-pw") -> DatabaseEngine {
        DatabaseEngines.make(DatabaseTarget(kind: kind, host: "127.0.0.1", port: port, userName: "demo", password: password, database: "demo"))
    }
}

/// The same numbers in every run.
struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
