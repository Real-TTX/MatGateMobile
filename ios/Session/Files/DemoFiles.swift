#if DEBUG
import Foundation
import MatFiles
import MatRemoteCore
import UIKit

/// A file system in memory: the invented files of the demo, and the server of the unit tests (`before` lets one wait or fail).
final class MemoryFiles: RemoteFileSystem, @unchecked Sendable {
    private final class Node {
        var data: Data?
        var children: [String: Node] = [:]
        var modified: Date?
        var isFolder: Bool { data == nil }

        init(data: Data?, modified: Date?) {
            self.data = data
            self.modified = modified
        }

        func copy() -> Node {
            let node = Node(data: data, modified: modified)
            node.children = children.mapValues { $0.copy() }
            return node
        }
    }

    enum Operation: String, Sendable { case connect, list, download, upload, createFolder, delete, move }

    private let lock = NSLock()
    private let root = Node(data: nil, modified: nil)
    private var closed = false
    private var _capabilities: FileCapabilities
    private var _calls: [String] = []
    /// Seconds a file takes, in steps (the progress for the pictures and tests).
    var seconds: Double = 0
    var onConnect: (@Sendable (FileHost) async throws -> Void)?
    var before: (@Sendable (Operation, String) async throws -> Void)?

    init(capabilities: FileCapabilities = FileCapabilities()) {
        _capabilities = capabilities
    }

    var capabilities: FileCapabilities { lock.withLock { _capabilities } }
    var isClosed: Bool { lock.withLock { closed } }
    /// "list /a", "move /a /b" … in the order they came.
    var calls: [String] { lock.withLock { _calls } }

    // MARK: - what is in it

    func put(_ path: String, _ data: Data? = nil, modified: Date? = Date(timeIntervalSince1970: 1_797_000_000)) {
        lock.withLock {
            var node = root
            let parts = FilePath.parts(path)
            for part in parts.dropLast() {
                if node.children[part] == nil { node.children[part] = Node(data: nil, modified: modified) }
                node = node.children[part]!
            }
            if let name = parts.last { node.children[name] = Node(data: data, modified: modified) }
        }
    }

    func data(_ path: String) -> Data? { lock.withLock { node(path)?.data } }
    func exists(_ path: String) -> Bool { lock.withLock { node(path) != nil } }

    private func node(_ path: String) -> Node? {
        FilePath.parts(path).reduce(root as Node?) { $0?.children[$1] }
    }

    private func enter(_ operation: Operation, _ path: String, _ more: String = "") async throws {
        lock.withLock { _calls.append(operation.rawValue + " " + path + (more.isEmpty ? "" : " " + more)) }
        try Task.checkCancellation()
        if isClosed { throw FileError(.cancelled, "closed") }
        try await before?(operation, path)
        if isClosed { throw FileError(.cancelled, "closed") }
    }

    private func change<T>(_ body: () throws -> T) throws -> T {
        try lock.withLock {
            if _capabilities.readOnly { throw FileError(.readOnly, "read only") }
            return try body()
        }
    }

    // MARK: - RemoteFileSystem

    func connect(host: FileHost) async throws {
        lock.withLock { closed = false }
        try await enter(.connect, "/")
        try await onConnect?(host)
    }

    func list(_ path: String) async throws -> [RemoteFile] {
        try await enter(.list, path)
        return try lock.withLock {
            guard let node = node(path), node.isFolder else { throw FileError(.notFound, "no folder \(path)") }
            return node.children.map { name, child in
                RemoteFile(name: name, path: FilePath.join(path, name), isFolder: child.isFolder, size: child.data.map { Int64($0.count) }, modified: child.modified)
            }
        }
    }

    private func steps(_ size: Int, _ progress: @Sendable (Int64) -> Void) async throws {
        guard seconds > 0 else { return progress(Int64(size)) }
        for step in 1...20 {
            try await Task.sleep(nanoseconds: UInt64(seconds / 20 * 1e9))
            progress(Int64(size * step / 20))
        }
    }

    func download(_ path: String, to url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        try await enter(.download, path)
        guard let data = data(path) else { throw FileError(.notFound, "no file \(path)") }
        try await steps(data.count, progress)
        try data.write(to: url)
    }

    func upload(_ url: URL, to path: String, overwrite: Bool, progress: @escaping @Sendable (Int64) -> Void) async throws {
        try await enter(.upload, path, overwrite ? "overwrite" : "")
        if !overwrite, exists(path) { throw FileError(.exists, path) }
        let data = try Data(contentsOf: url)
        try await steps(data.count, progress)
        try change {
            guard let parent = node(FilePath.parent(path)), parent.isFolder else { throw FileError(.notFound, FilePath.parent(path)) }
            parent.children[FilePath.name(path)] = Node(data: data, modified: Date())
        }
    }

    func createFolder(_ path: String) async throws {
        try await enter(.createFolder, path)
        try change {
            guard let parent = node(FilePath.parent(path)), parent.isFolder else { throw FileError(.notFound, FilePath.parent(path)) }
            guard parent.children[FilePath.name(path)] == nil else { throw FileError(.exists, path) }
            parent.children[FilePath.name(path)] = Node(data: nil, modified: Date())
        }
    }

    func delete(_ file: RemoteFile) async throws {
        try await enter(.delete, file.path)
        try change {
            guard node(FilePath.parent(file.path))?.children.removeValue(forKey: file.name) != nil else { throw FileError(.notFound, file.path) }
        }
    }

    func move(_ path: String, to newPath: String) async throws {
        try await enter(.move, path, newPath)
        try change {
            guard let node = node(path) else { throw FileError(.notFound, path) }
            guard let target = self.node(FilePath.parent(newPath)), target.isFolder else { throw FileError(.notFound, FilePath.parent(newPath)) }
            guard target.children[FilePath.name(newPath)] == nil else { throw FileError(.exists, newPath) }
            self.node(FilePath.parent(path))?.children[FilePath.name(path)] = nil
            target.children[FilePath.name(newPath)] = node
        }
    }

    func close() {
        lock.withLock { closed = true }
    }
}

/// The invented files of `MATGATE_DEMO`, for every file connection of the invented library, and `MATGATE_FILES_DEMO=1`: the browser open at the start
/// (without a connection in the library). `MATGATE_FILES_SLOW=1`: every file takes eight seconds, its progress shows;
/// `MATGATE_FILES_PLAIN=1`: a connection without encryption; `MATGATE_FILES_ASKS=1`: a message and two questions at once, a message more during the second.
enum DemoFiles {
    static let atStart = FilesTarget(source: .local(UUID(uuidString: "6d617467-6174-4500-8000-0000000000f0")!), name: "NAS", protocolKind: RemoteProtocol(name: "Sftp"))

    @MainActor private static var opened = false

    @MainActor
    static func openAtStart(_ app: AppModel, _ files: FilesWindow) {
        guard DebugHooks.flag("FILES_DEMO"), !opened else { return }
        opened = true
        files.open(atStart, app: app)
        guard DebugHooks.flag("FILES_ASKS"), let model = files.model else { return }
        @Sendable @MainActor func ask(_ name: String) async {
            let file = RemoteFile(name: name, path: "/" + name, isFolder: false)
            _ = await model.ask(FilesModel.Conflict(name: name, existing: file, isFolder: false, canReplace: true, several: false))
        }
        Task {
            while model.phase != .live { try? await Task.sleep(nanoseconds: 50_000_000) }
            model.problem = FilesModel.Problem(title: "Nachricht 1", message: "")
            Task { await ask("Frage 1") }
            Task {
                await ask("Frage 2")
                model.problem = FilesModel.Problem(title: "Nachricht 3", message: "")
            }
            while model.conflict?.name != "Frage 2" { try? await Task.sleep(nanoseconds: 50_000_000) }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            model.problem = FilesModel.Problem(title: "Nachricht 2", message: "")
        }
    }

    /// Every file connection of the invented library and the invented Matgate – not the live targets ("Live …") and not the test Matgate.
    @MainActor
    static func opens(_ target: FilesTarget, app: AppModel) -> Bool {
        if target.source == atStart.source { return true }
        guard DebugHooks.flag("DEMO") else { return false }
        switch target.source {
        case .local(let id): return app.connection(id)?.name.hasPrefix("Live ") != true
        case .matgate(let account, _): return account == DebugHooks.demoAccountID
        }
    }

    static func make() -> RemoteFileSystem {
        let files = MemoryFiles(capabilities: FileCapabilities(unencrypted: DebugHooks.flag("FILES_PLAIN")))
        if DebugHooks.flag("FILES_SLOW") { files.seconds = 8 }
        let text = DemoLibrary.text
        func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
            Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute)) ?? Date()
        }
        func write(_ path: String, _ words: String, _ modified: Date) { files.put(path, Data(words.utf8), modified: modified) }

        let photos = "/" + text("Fotos", "Photos"), papers = "/" + text("Dokumente", "Documents"), web = "/Website", music = "/" + text("Musik", "Music")
        files.put(photos, modified: date(12, 20, 18, 4))
        files.put(photos + "/" + text("Sonnenuntergang.jpg", "Sunset.jpg"), picture(sky: (0x2B3A67, 0xF39C6B), hills: 0x23283D, sun: 0xFFE3A3), modified: date(12, 20, 18, 4))
        files.put(photos + "/" + text("Berge am Morgen.jpg", "Mountains.jpg"), picture(sky: (0x7FB2E5, 0xE8F1F8), hills: 0x4E6E81, sun: 0xFFFFFF), modified: date(12, 14, 8, 31))
        files.put(photos + "/" + text("Haus am See.jpg", "Lake house.jpg"), picture(sky: (0xA8D5BA, 0xF6F4D2), hills: 0x2F5D50, sun: 0xFFF6CF), modified: date(11, 2, 15, 12))

        files.put(papers + "/" + text("Angebot 2026-118.pdf", "Quote 2026-118.pdf"), offer(), modified: date(12, 22, 9, 15))
        write(papers + "/" + text("Preisliste.csv", "Price list.csv"), text("Artikel;Preis\nMontage;68,00\nAnfahrt;35,00\nKabel je Meter;2,40\n", "Item,Price\nFitting,68.00\nTravel,35.00\nCable per metre,2.40\n"), date(12, 3, 14, 40))
        files.put(papers + "/" + text("Verträge", "Contracts"), modified: date(10, 8, 11, 0))
        write(papers + "/" + text("Verträge/Übersicht.txt", "Contracts/Overview.txt"), text("Wartung bis 31.12.2027\n", "Maintenance until 31 December 2027\n"), date(10, 8, 11, 0))

        write(web + "/index.html", "<!doctype html>\n<title>Demo</title>\n<h1>Demo</h1>\n", date(12, 18, 10, 2))
        write(web + "/style.css", "body { font: 17px system-ui; }\n", date(12, 18, 10, 2))
        write(web + "/server.conf", "listen 443 ssl;\nserver_name example.invalid;\nroot /srv/website;\n", date(9, 12, 16, 20))
        write(web + "/.htaccess", "Options -Indexes\n", date(9, 12, 16, 20))
        files.put(music, modified: date(6, 1, 12, 0))

        write("/" + text("Einkauf #1 (50 %) + Rest.txt", "Shopping #1 (50 %) + rest.txt"), text("Brot\nMilch\nKaffee\n", "Bread\nMilk\nCoffee\n"), date(12, 23, 17, 45))
        write("/" + text("Notizen.txt", "Notes.txt"), text("Router: Neustart nach dem Update.\nDrucker: Papier nachlegen.\n", "Router: restart after the update.\nPrinter: refill the paper.\n"), date(12, 24, 11, 8))
        files.put("/Backup.vbk", Data((0..<262_144).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) }), modified: date(12, 24, 3, 0))
        write("/.profile", "umask 022\n", date(3, 1, 9, 0))
        return files
    }

    private static func colour(_ hex: UInt32) -> UIColor {
        UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    /// A painted landscape: nobody's photo.
    private static func picture(sky: (UInt32, UInt32), hills: UInt32, sun: UInt32) -> Data {
        let size = CGSize(width: 1200, height: 900)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { context in
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [colour(sky.0).cgColor, colour(sky.1).cgColor] as CFArray, locations: nil)!
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height * 0.75), options: .drawsAfterEndLocation)
            colour(sun).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 780, y: 330, width: 150, height: 150))
            for (index, height) in [CGFloat(0.55), 0.68, 0.8].enumerated() {
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 0, y: size.height))
                for x in stride(from: CGFloat(0), through: size.width, by: 20) {
                    path.addLine(to: CGPoint(x: x, y: size.height * height + sin(x / (170 - CGFloat(index) * 35) + CGFloat(index) * 2) * (70 - CGFloat(index) * 18)))
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                colour(hills).withAlphaComponent(0.45 + CGFloat(index) * 0.27).setFill()
                path.fill()
            }
        }
    }

    private static func offer() -> Data {
        let text = DemoLibrary.text
        return UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { context in
            context.beginPage()
            let title: [NSAttributedString.Key: Any] = [.font: UIFont.boldSystemFont(ofSize: 26)]
            let body: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 14)]
            (text("Angebot 2026-118", "Quote 2026-118") as NSString).draw(at: CGPoint(x: 60, y: 70), withAttributes: title)
            (text("Montage\t4 Std.\t272,00 €\nAnfahrt\t1\t35,00 €\nKabel\t25 m\t60,00 €\n\nSumme netto\t\t367,00 €", "Fitting\t4 h\t€272.00\nTravel\t1\t€35.00\nCable\t25 m\t€60.00\n\nNet total\t\t€367.00") as NSString)
                .draw(in: CGRect(x: 60, y: 130, width: 475, height: 400), withAttributes: body)
        }
    }
}
#endif
