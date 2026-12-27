import Foundation
import Network

/// A proxy on the loopback that leads every new connection to the next of its servers, the last one for all further ones.
final class Relay: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "relay")
    private let lock = NSLock()
    private var ports: [Int]

    var port: Int { Int(listener.port?.rawValue ?? 0) }
    func lead(to ports: [Int]) { lock.withLock { self.ports = ports } }

    init(host: String, ports: [Int]) async throws {
        self.ports = ports
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] client in
            guard let self else { return client.cancel() }
            let port = lock.withLock { self.ports.count > 1 ? self.ports.removeFirst() : self.ports[0] }
            let server = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: UInt16(port))!, using: .tcp)
            client.start(queue: queue)
            server.start(queue: queue)
            Self.pump(client, server)
            Self.pump(server, client)
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { [listener] state in
                if case .ready = state { listener.stateUpdateHandler = nil; continuation.resume() }
            }
            listener.start(queue: queue)
        }
    }

    deinit { listener.cancel() }

    private static func pump(_ from: NWConnection, _ to: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
            guard let data, !data.isEmpty else {
                from.cancel()
                return to.cancel()
            }
            to.send(content: data, completion: .contentProcessed { failure in
                guard failure == nil, !isComplete, error == nil else { from.cancel(); return to.cancel() }
                pump(from, to)
            })
        }
    }
}
