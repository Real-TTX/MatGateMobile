import Foundation
import Network

extension SqlServerBrowser {
    static let udpPort: UInt16 = 1434

    /// Asks three times, a second each: a datagram may be lost, and a computer without the Browser says nothing at all.
    static func find(host: String, instance: String, udpPort: UInt16 = udpPort) async throws -> Int {
        guard !instance.isEmpty, instance.utf8.count <= 32, !instance.utf8.contains(0) else {
            throw DatabaseError(.other, "Not a valid name.", reason: .invalidName)
        }
        for _ in 0..<3 {
            if let port = try await databaseRace({ await ask(host: host, request(instance), udpPort: udpPort, seconds: 1) }) { return port }
        }
        throw DatabaseError(.network, "The SQL Server Browser there does not say where the instance listens: give its port.")
    }

    private static func ask(host: String, _ request: [UInt8], udpPort: UInt16, seconds: Double) async -> Int? {
        guard let port = NWEndpoint.Port(rawValue: udpPort) else { return nil }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .udp)
        let queue = DispatchQueue(label: "info.schmoldt.matgate.sqlbrowser")
        defer { connection.cancel() }
        return await withCheckedContinuation { continuation in
            var waiting: CheckedContinuation<Int?, Never>? = continuation // only touched on the queue
            func end(_ port: Int?) {
                waiting?.resume(returning: port)
                waiting = nil
            }
            connection.start(queue: queue)
            connection.send(content: Data(request), completion: .contentProcessed { _ in })
            connection.receiveMessage { data, _, _, _ in end(data.flatMap { Self.port([UInt8]($0)) }) }
            queue.asyncAfter(deadline: .now() + seconds) { end(nil) }
        }
    }
}
