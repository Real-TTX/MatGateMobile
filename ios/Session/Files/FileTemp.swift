import Foundation

/// The files on their way: what was fetched to look at or to hand on, what was picked to upload. One folder per open browser below a folder of
/// their own in tmp, protected while the device is locked, emptied when the browser closes – and all of it at the start (a run that was ended).
enum FileTemp {
    private static let place = FileManager.default.temporaryDirectory.appendingPathComponent("MatGateFiles", isDirectory: true)

    static var root: URL {
        _ = emptied
        return place
    }

    /// What an earlier run left, once per run: at the start of the app, in any case before anything new comes in.
    private static let emptied: Void = {
        try? FileManager.default.removeItem(at: place)
    }()

    /// The app starts: nothing of the run before stays, also when no files are opened this time.
    static func emptyAtStart() {
        Task.detached(priority: .utility) { _ = emptied }
    }

    static func session() -> URL { folder(in: root) }

    /// A new folder for one file, so that it keeps its name.
    static func folder(in parent: URL) -> URL {
        let url = parent.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        // files made in it take its protection: written on while the device is locked, not opened anew
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUnlessOpen])
        return url
    }

    /// Copies what was picked into `session` (a clone on the same volume): the place it came from may be gone when its turn comes.
    static func stage(_ source: URL, name: String? = nil, in session: URL) throws -> URL {
        let isScoped = source.startAccessingSecurityScopedResource()
        defer { if isScoped { source.stopAccessingSecurityScopedResource() } }
        let target = folder(in: session).appendingPathComponent(name ?? source.lastPathComponent)
        var (refused, failure): (NSError?, Error?) = (nil, nil)
        NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &refused) { url in
            do { try FileManager.default.copyItem(at: url, to: target) } catch { failure = error }
        }
        if let error = failure ?? refused {
            try? FileManager.default.removeItem(at: target.deletingLastPathComponent())
            throw error
        }
        return target
    }

    /// A staged file that lies elsewhere below `root`, moved into a browser's folder: it goes with it – at once, when that browser is closed already.
    static func adopt(_ staged: URL, in session: URL) throws -> URL {
        let folder = staged.deletingLastPathComponent()
        let target = session.appendingPathComponent(folder.lastPathComponent, isDirectory: true)
        do {
            try FileManager.default.moveItem(at: folder, to: target)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return target.appendingPathComponent(staged.lastPathComponent)
    }

    static func isFolder(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }

    static func size(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    /// Everything in a folder of this device, parents first; symbolic links are left out.
    static func walk(_ folder: URL) -> [(url: URL, path: String, isFolder: Bool)] {
        var result: [(URL, String, Bool)] = []
        func add(_ folder: URL, _ prefix: String) {
            let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
            let children = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let values = try? child.resourceValues(forKeys: Set(keys))
                if values?.isSymbolicLink == true { continue }
                let path = prefix + "/" + child.lastPathComponent.precomposedStringWithCanonicalMapping
                let isFolder = values?.isDirectory == true
                result.append((child, path, isFolder))
                if isFolder { add(child, path) }
            }
        }
        add(folder, "")
        return result
    }
}
