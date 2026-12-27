import Foundation

/// The answer 207 of a WebDAV server (RFC 4918, 13): read as a stream, by namespace – "D:", "d:", "lp1:" or no prefix at all.
struct WebDAVMultistatus: Sendable, Equatable {
    struct Entry: Sendable, Equatable {
        /// As the server wrote them (`WebDAVPath.parts(ofHref:)`); a listing has one, an answer about errors may have several.
        var hrefs: [String] = []
        /// The status of the whole entry – instead of properties.
        var status: Int?
        /// From here on only what a `propstat` with a status 2xx said.
        var isCollection: Bool?
        var size: Int64?
        var modified: Date?
        var isHidden = false
        var href: String { hrefs.first ?? "" }
        var isFolder: Bool { isCollection ?? href.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("/") }
    }

    var entries: [Entry] = []

    /// A folder of 100,000 entries has about 40 MB.
    static let sizeLimit: Int64 = 128 << 20

    /// The properties asked for by name: without a body a server sends all it has (Nextcloud then computes them).
    static let request = Data(("<?xml version=\"1.0\" encoding=\"utf-8\"?><d:propfind xmlns:d=\"DAV:\"><d:prop><d:resourcetype/><d:getcontentlength/>"
        + "<d:getlastmodified/><d:ishidden/></d:prop></d:propfind>").utf8)

    /// nil: this is no `DAV:multistatus`.
    init?(contentsOf url: URL) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        let start = (try? handle.read(upToCount: 4096)) ?? Data()
        try? handle.close()
        guard !Self.hasDocumentType(start), let stream = InputStream(url: url) else { return nil }
        self.init(XMLParser(stream: stream))
    }

    init?(data: Data) {
        guard !Self.hasDocumentType(data.prefix(4096)) else { return nil }
        self.init(XMLParser(data: data))
    }

    /// No WebDAV answer has a document type (a web page does); only one could bring entities ("billion laughs", files from elsewhere).
    private static func hasDocumentType(_ start: Data) -> Bool {
        String(decoding: start, as: UTF8.self).range(of: "<!DOCTYPE", options: .caseInsensitive) != nil
    }

    private init?(_ parser: XMLParser) {
        let reader = Reader()
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = reader
        guard parser.parse(), reader.isMultistatus else { return nil }
        entries = reader.entries
    }

    /// The children of the folder that was asked for (`folder`: its decoded parts on the server) and the entry of the folder itself.
    ///
    /// A server behind a proxy may write other paths than the ones asked for: then the folder itself is the one entry whose path all others
    /// continue by one name.
    func split(folder: [String]) -> (itself: Entry?, children: [(name: String, entry: Entry)]) {
        let all = entries.filter { !$0.href.isEmpty }.map { (parts: WebDAVPath.parts(ofHref: $0.href), entry: $0) }
        var base = folder
        var itself = all.first { $0.parts == folder }?.entry
        if itself == nil, let shortest = all.min(by: { $0.parts.count < $1.parts.count }), shortest.entry.isFolder,
           all.count > 1 || !(shortest.parts.count == folder.count + 1 && Array(shortest.parts.dropLast()) == folder),
           all.filter({ $0.parts.count == shortest.parts.count }).count == 1,
           all.allSatisfy({ Array($0.parts.prefix(shortest.parts.count)) == shortest.parts }) {
            base = shortest.parts
            itself = shortest.entry
        }
        var seen = Set<String>()
        var children: [(name: String, entry: Entry)] = []
        // deeper ones (a server that ignores "Depth: 1") are left out, and what no path can name
        for item in all where item.parts.count == base.count + 1 && Array(item.parts.dropLast()) == base {
            guard let name = item.parts.last, name != ".", name != "..", !name.contains("/"), item.entry.status != 404, item.entry.status != 410,
                  seen.insert(name).inserted else { continue }
            children.append((name, item.entry))
        }
        return (itself, children)
    }

    /// The entries that failed (the answer to DELETE and MOVE names only those).
    var failures: [Entry] { entries.filter { $0.status.map { !(200..<300).contains($0) } ?? false } }

    /// "HTTP/1.1 200 OK" → 200
    static func status(_ line: String) -> Int? {
        let words = line.split(whereSeparator: \.isWhitespace)
        return words.count > 1 ? Int(words[1]) : words.first.flatMap { Int($0) }
    }

    /// RFC 1123 as HTTP wants it, its two old forms, and ISO 8601 (servers that mix it up with `creationdate`).
    static func date(_ text: String) -> Date? {
        for formatter in formatters { if let date = formatter.date(from: text) { return date } }
        return ISO8601DateFormatter().date(from: text)
    }

    private static let formatters: [DateFormatter] = ["EEE, dd MMM yyyy HH:mm:ss zzz", "EEEE, dd-MMM-yy HH:mm:ss zzz", "EEE MMM d HH:mm:ss yyyy"].map {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = $0
        return formatter
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var entries: [Entry] = []
        var isMultistatus = false
        /// The open elements; "" for one that is not in the namespace "DAV:".
        private var path: [String] = []
        private var entry = Entry()
        private var properties = Entry()
        private var propertyStatus: Int?
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            let known = namespaceURI == "DAV:" ? name : ""
            if path.isEmpty {
                guard known == "multistatus" else { return parser.abortParsing() }
                isMultistatus = true
            }
            path.append(known)
            text = ""
            switch path.count {
            case 2 where known == "response": entry = Entry()
            case 3 where known == "propstat": properties = Entry(); propertyStatus = nil
            case 5 where known == "resourcetype": properties.isCollection = properties.isCollection ?? false
            case 6 where known == "collection" && path[4] == "resourcetype": properties.isCollection = true
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
        func parser(_ parser: XMLParser, foundCDATA block: Data) { text += String(decoding: block, as: UTF8.self) }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let depth = path.count
            let known = path.popLast() ?? ""
            text = ""
            guard path.count < 2 || path[1] == "response" else { return }
            switch depth {
            case 2 where known == "response": entries.append(entry)
            case 3 where known == "href": entry.hrefs.append(value)
            case 3 where known == "status": entry.status = WebDAVMultistatus.status(value)
            case 3 where known == "propstat":
                guard propertyStatus.map({ (200..<300).contains($0) }) ?? true else { return }
                entry.isCollection = properties.isCollection ?? entry.isCollection
                entry.size = properties.size ?? entry.size
                entry.modified = properties.modified ?? entry.modified
                entry.isHidden = entry.isHidden || properties.isHidden
            case 4 where known == "status" && path[2] == "propstat": propertyStatus = WebDAVMultistatus.status(value)
            case 5 where path[2] == "propstat" && path[3] == "prop":
                switch known {
                case "getcontentlength": properties.size = Int64(value).flatMap { $0 >= 0 ? $0 : nil }
                case "getlastmodified": properties.modified = WebDAVMultistatus.date(value)
                case "ishidden": properties.isHidden = value == "1" || value.lowercased() == "true"
                default: break
                }
            default: break
            }
        }

        // `hasDocumentType` met none; one that comes later ends it here.
        func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) { parser.abortParsing() }
        func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) { parser.abortParsing() }
        func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? { nil }
    }
}
