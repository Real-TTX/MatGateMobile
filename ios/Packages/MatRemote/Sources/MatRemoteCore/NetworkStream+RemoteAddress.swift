import Foundation
import Network

public extension NetworkStream {
    /// The other side's address of the connection ("10.0.0.9", "fe80::1%en0"), nil before it stands – for a library that opens a connection of
    /// its own and would look the name up without the fallbacks of `NetworkTransport` (MatSMB).
    var remoteAddress: String? {
        guard case let .hostPort(host, _)? = connection.currentPath?.remoteEndpoint ?? nil else { return nil }
        switch host {
        case let .ipv4(address):
            // an IPv4 address needs no interface ("10.0.0.9%en0" is what the system prints)
            return "\(address)".split(separator: "%").first.map(String.init)
        case let .ipv6(address):
            return "\(address)"
        default:
            return nil
        }
    }
}
