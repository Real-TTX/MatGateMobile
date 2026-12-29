import Foundation
import Network

/// What the file protocols need of a connection besides reading and writing (FTP: its second connections; SMB: the address for its library).
public extension NetworkStream {
    /// The address of the other side ("10.0.0.5", "fe80::1%en0"); nil before the connection stands or when the system does not say. FTP opens its
    /// data connections to it, not to the name again: a name with several addresses would lead to another machine.
    var remoteAddress: String? {
        guard case let .hostPort(host, _)? = connection.currentPath?.remoteEndpoint else { return nil }
        switch host {
        case let .ipv4(address): return "\(address)".split(separator: "%").first.map(String.init)
        case let .ipv6(address): return "\(address)"
        case let .name(name, _): return name
        @unknown default: return nil
        }
    }

    /// Ends the sending side (TCP's FIN after everything written); reading goes on. The end of an uploaded file in FTP.
    func finishWriting() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: ScreenError(.network, NetworkStream.describe(error)))
                } else {
                    continuation.resume()
                }
            })
        }
    }
}
