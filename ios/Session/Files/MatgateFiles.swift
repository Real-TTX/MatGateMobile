import Foundation
import MatFiles
import MatKit
import MatRemoteCore

/// The files of a connection of a Matgate (SFTP, FTP, SMB, WebDAV) through its app API (Matgate 0.102.0, `/app/api/files/{id}/…` with the device
/// token): the endpoints of the web's file manager. Matgate signs in to the server itself, so nothing is ever asked here. Down- and uploads are
/// streamed from and to files, never held in memory. A 401 is `.signedOut`.
final class MatgateFiles: ServerCopying, @unchecked Sendable {
    private let base: URL
    private let token: String
    private let session: URLSession
    private let relay = Relay()
    private let lock = NSLock()
    private var readOnly = false
    private var closed = false

    init(server: URL, token: String, connection: UUID, configuration: URLSessionConfiguration = MatgateFiles.configuration) {
        base = MatgateAPI.apiBase(server).appendingPathComponent("files").appendingPathComponent(connection.uuidString.lowercased())
        self.token = token
        session = URLSession(configuration: configuration, delegate: relay, delegateQueue: nil)
    }

    deinit {
        close()
    }

    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return configuration
    }

    var capabilities: FileCapabilities { lock.withLock { FileCapabilities(readOnly: readOnly) } }

    func connect(host: FileHost) async throws {
        _ = try await list("/")
    }

    func close() {
        lock.withLock {
            guard !closed else { return }
            closed = true
            session.invalidateAndCancel()
        }
    }

    // MARK: - reading

    private struct Listing: Decodable {
        struct Entry: Decodable {
            var name: String
            var isDirectory: Bool?
            var size: Int64?
            var modifiedAt: String?
        }

        var entries: [Entry]?
        var readOnly: Bool?
    }

    func list(_ path: String) async throws -> [RemoteFile] {
        let folder = try FilePath.normalized(path)
        let data = try await send(request("list", query: ["path": folder]))
        guard let listing = try? JSONDecoder().decode(Listing.self, from: data) else {
            throw FileError(.other, String(localized: "MatGate sent an answer the app cannot read."))
        }
        lock.withLock { readOnly = listing.readOnly ?? false }
        return (listing.entries ?? []).compactMap { entry in
            // a name that is a path would lead out of the folder, here and on this device
            guard (try? FilePath.check(entry.name)) != nil else { return nil }
            let isFolder = entry.isDirectory ?? false
            return RemoteFile(name: entry.name, path: FilePath.join(folder, entry.name), isFolder: isFolder, size: isFolder ? nil : entry.size,
                              modified: entry.modifiedAt.flatMap(ISODate.parse))
        }
    }

    func download(_ path: String, to url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let request = request("download", query: ["path": try FilePath.normalized(path)], timeout: 300)
        do {
            _ = try await send(request, into: url, progress: progress)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    // MARK: - changing

    /// Multipart: `path` (the folder) and `overwrite` before the part `file`, so that Matgate knows them when the file begins. The body is a file on
    /// disk for as long as it takes.
    func upload(_ url: URL, to path: String, overwrite: Bool, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let path = try FilePath.normalized(path)
        let boundary = "MatGate-" + UUID().uuidString
        let folder = FileTemp.folder(in: FileTemp.root)
        defer { try? FileManager.default.removeItem(at: folder) }
        let body = folder.appendingPathComponent("body")
        let head = Self.head(folder: FilePath.parent(path), name: FilePath.name(path), overwrite: overwrite, boundary: boundary)
        let size = try Self.write(body, head: head, file: url, tail: Data("\r\n--\(boundary)--\r\n".utf8))

        var request = request("upload", method: "POST", timeout: 1800)
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let before = Int64(head.count)
        _ = try await send(request, body: body) { sent in progress(min(size, max(0, sent - before))) }
        progress(size)
    }

    func createFolder(_ path: String) async throws {
        let path = try FilePath.normalized(path)
        try await post("mkdir", ["path": FilePath.parent(path), "name": FilePath.name(path)])
    }

    func delete(_ file: RemoteFile) async throws {
        try await post("delete", ["paths": [try FilePath.normalized(file.path)]])
    }

    /// Matgate renames in place or moves with the name kept: with both changed the new name comes first (and goes again when the move fails). Taken in the folder it
    /// comes from, it is given only after the move, and a name of its own takes the file there.
    func move(_ path: String, to newPath: String) async throws {
        let from = try FilePath.normalized(path), to = try FilePath.normalized(newPath)
        if from == to { return }
        let (folder, name) = (FilePath.parent(to), FilePath.name(to))
        if FilePath.parent(from) == folder { return try await rename(from, name) }
        if FilePath.name(from) == name { return try await post("move", ["paths": [from], "destinationPath": folder]) }
        let home = FilePath.parent(from)
        var way = name
        do {
            try await rename(from, name)
        } catch let error as FileError where error.kind == .exists {
            way = FilePath.name(from) + ".matgate-" + UUID().uuidString.prefix(8).lowercased()
            try await rename(from, way)
        }
        var place = home
        do {
            try await post("move", ["paths": [FilePath.join(home, way)], "destinationPath": folder])
            place = folder
            if way != name { try await rename(FilePath.join(folder, way), name) }
        } catch {
            // step by step back, also when this task was cancelled
            await Task { [place] in
                if place != home { try? await self.post("move", ["paths": [FilePath.join(place, way)], "destinationPath": home]) }
                try? await self.rename(FilePath.join(home, way), FilePath.name(from))
            }.value
            throw error
        }
    }

    func copy(_ path: String, to newPath: String) async throws {
        let from = try FilePath.normalized(path), to = try FilePath.normalized(newPath)
        guard FilePath.name(from) == FilePath.name(to) else { throw FileError(.unsupported, "Matgate copies with the name kept") }
        try await post("copy", ["paths": [from], "destinationPath": FilePath.parent(to)])
    }

    private func rename(_ path: String, _ name: String) async throws {
        try await post("rename", ["path": path, "name": name])
    }

    // MARK: - requests

    private func request(_ name: String, method: String = "GET", query: [String: String] = [:], timeout: TimeInterval = 120) -> URLRequest {
        var url = base.appendingPathComponent(name)
        if !query.isEmpty, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
            // URLComponents leaves "+", which a server reads as a space
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            url = components.url ?? url
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// Matgate moves, copies and deletes a whole folder before it answers.
    private func post(_ name: String, _ body: [String: Any]) async throws {
        var request = request(name, method: "POST", timeout: 1800)
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        _ = try await send(request)
    }

    @discardableResult
    private func send(_ request: URLRequest, body: URL? = nil, into file: URL? = nil, progress: (@Sendable (Int64) -> Void)? = nil) async throws -> Data {
        try Task.checkCancellation()
        let running = Running()
        let status: Int
        let data: Data
        do {
            (status, data) = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let task: URLSessionTask? = lock.withLock {
                        // a task made in an invalidated session is an exception of Objective-C
                        guard !closed else { return nil }
                        let task: URLSessionTask = body.map { session.uploadTask(with: request, fromFile: $0) } ?? session.dataTask(with: request)
                        relay.add(Relay.Exchange(file: file, progress: progress, continuation: continuation), for: task)
                        return task
                    }
                    guard let task else { return continuation.resume(throwing: FileError(.cancelled, "closed")) }
                    running.set(task)
                    task.resume()
                }
            } onCancel: {
                running.cancel()
            }
        } catch let error as URLError {
            if Task.isCancelled { throw CancellationError() }
            if error.code == .cancelled { throw FileError(.cancelled, "closed") }
            throw FileError(.network, error.localizedDescription)
        }
        if let error = Self.problem(status: status, data: data) { throw error }
        return data
    }

    /// What Matgate's refusals mean; nil: it did what was asked.
    static func problem(status: Int, data: Data) -> FileError? {
        struct Problem: Decodable {
            var code: String?
            var error: String?
        }
        if (200..<300).contains(status) { return nil }
        let problem = try? JSONDecoder().decode(Problem.self, from: data)
        let words = problem?.error ?? HTTPURLResponse.localizedString(forStatusCode: status)
        switch (status, problem?.code) {
        case (401, _): return FileError(.signedOut, "401")
        case (409, _), (_, "exists"): return FileError(.exists, words)
        case (404, _), (_, "notFound"): return FileError(.notFound, words)
        case (_, "readOnly"): return FileError(.readOnly, words)
        case (403, _): return FileError(.denied, words)
        case (507, _): return FileError(.full, words)
        case (502, _), (503, _), (504, _): return FileError(.network, words)
        default: return FileError(.other, words)
        }
    }

    /// The fields before the file, up to the empty line after the headers of its part.
    static func head(folder: String, name: String, overwrite: Bool, boundary: String) -> Data {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        allowed.insert(charactersIn: "-._~")
        // the name twice: as it is for a simple reader, exactly (RFC 5987) for one that knows it
        let plain = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let exact = name.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        func field(_ key: String, _ value: String) -> String {
            "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n"
        }
        return Data((field("path", folder) + field("overwrite", overwrite ? "true" : "false")
            + "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(plain)\"; filename*=UTF-8''\(exact)\r\n"
            + "Content-Type: application/octet-stream\r\n\r\n").utf8)
    }

    /// The body on disk; the size of the file in it.
    private static func write(_ body: URL, head: Data, file: URL, tail: Data) throws -> Int64 {
        do {
            _ = FileManager.default.createFile(atPath: body.path, contents: nil)
            let output = try FileHandle(forWritingTo: body)
            defer { try? output.close() }
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close() }
            var size: Int64 = 0
            try output.write(contentsOf: head)
            while try autoreleasepool(invoking: {
                guard let part = try input.read(upToCount: 1 << 20), !part.isEmpty else { return false }
                try output.write(contentsOf: part)
                size += Int64(part.count)
                return true
            }) { try Task.checkCancellation() }
            try output.write(contentsOf: tail)
            return size
        } catch let error as CancellationError {
            throw error
        } catch {
            throw FileError(.other, error.localizedDescription)
        }
    }
}

/// The task of a call, for a cancellation that may come before it exists.
private final class Running: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var cancelled = false

    func set(_ task: URLSessionTask) {
        lock.withLock { self.task = task }
        if lock.withLock({ cancelled }) { task.cancel() }
    }

    func cancel() {
        lock.withLock { () -> URLSessionTask? in
            cancelled = true
            return task
        }?.cancel()
    }
}

/// The delegate of the session: an answer goes into memory (its JSON) or, when the call wants a file and Matgate says yes, straight into the file.
private final class Relay: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    final class Exchange {
        let file: URL?
        let progress: (@Sendable (Int64) -> Void)?
        let continuation: CheckedContinuation<(Int, Data), Error>
        var status = 0
        var data = Data()
        var handle: FileHandle?
        var received: Int64 = 0
        var failure: Error?

        init(file: URL?, progress: (@Sendable (Int64) -> Void)?, continuation: CheckedContinuation<(Int, Data), Error>) {
            self.file = file
            self.progress = progress
            self.continuation = continuation
        }
    }

    private let lock = NSLock()
    private var exchanges: [Int: Exchange] = [:]

    func add(_ exchange: Exchange, for task: URLSessionTask) {
        lock.withLock { exchanges[task.taskIdentifier] = exchange }
    }

    private func exchange(_ task: URLSessionTask) -> Exchange? {
        lock.withLock { exchanges[task.taskIdentifier] }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let exchange = exchange(dataTask) else { return completionHandler(.cancel) }
        exchange.status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if let file = exchange.file, (200..<300).contains(exchange.status) {
            do {
                try? FileManager.default.removeItem(at: file)
                _ = FileManager.default.createFile(atPath: file.path, contents: nil)
                exchange.handle = try FileHandle(forWritingTo: file)
            } catch {
                exchange.failure = FileError(.other, error.localizedDescription)
                return completionHandler(.cancel)
            }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let exchange = exchange(dataTask) else { return }
        guard let handle = exchange.handle else {
            // an error page of a proxy needs no more
            if exchange.data.count < 64 << 20 { exchange.data.append(data) }
            return
        }
        do {
            try handle.write(contentsOf: data)
            exchange.received += Int64(data.count)
            exchange.progress?(exchange.received)
        } catch {
            exchange.failure = FileError(.other, error.localizedDescription)
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard let exchange = exchange(task), exchange.file == nil else { return }
        exchange.progress?(totalBytesSent)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let exchange = lock.withLock({ exchanges.removeValue(forKey: task.taskIdentifier) }) else { return }
        try? exchange.handle?.close()
        if let error = exchange.failure ?? error {
            exchange.continuation.resume(throwing: error)
        } else {
            exchange.continuation.resume(returning: (exchange.status, exchange.data))
        }
    }
}
