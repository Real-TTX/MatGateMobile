import Foundation

/// The connections as the widgets show them. The app writes them into the app group (`widget.json`): names and kinds only, never an address, a user or a password.
struct ConnectionBoard: Codable, Equatable, Sendable {
    struct Item: Codable, Identifiable, Hashable, Sendable {
        /// `ConnectionEntry.id`.
        let id: String
        let name: String
        let kind: RemoteProtocol
        /// The Matgate it is on; nil: this device.
        var server: String?

        /// A tap on it: MatGate opens the connection of this id, if it has one.
        var url: URL {
            var parts = URLComponents()
            (parts.scheme, parts.host) = (ConnectionBoard.scheme, "open")
            parts.queryItems = [URLQueryItem(name: "id", value: id)]
            return parts.url!
        }
    }

    static let scheme = "matgate"

    /// The favourites by name, then what was used last, then the others by name.
    var items: [Item] = []

    /// The id in the address of a tap.
    static func id(in url: URL) -> String? {
        guard url.scheme?.lowercased() == scheme, url.host() == "open" else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value
    }

    // MARK: - the file

    static var file: URL { AppGroup.folder.appendingPathComponent("widget.json") }

    static func read(from file: URL = file) -> ConnectionBoard {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(ConnectionBoard.self, from: $0) } ?? ConnectionBoard()
    }

    /// True: it says something else than before.
    func write(to file: URL = file) -> Bool {
        guard self != Self.read(from: file), let data = try? JSONEncoder().encode(self) else { return false }
        return (try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil
    }

    /// What the gallery of iOS shows.
    static let sample: ConnectionBoard = {
        let items = [Item(id: "1", name: String(localized: "Workplace"), kind: .rdp), Item(id: "2", name: String(localized: "Media centre"), kind: .vnc),
                     Item(id: "3", name: String(localized: "Web server"), kind: .ssh), Item(id: "4", name: String(localized: "Documents"), kind: .smb),
                     Item(id: "5", name: String(localized: "Backup"), kind: .sftp), Item(id: "6", name: String(localized: "Workshop"), kind: .rdp)]
        return ConnectionBoard(items: items)
    }()
}
