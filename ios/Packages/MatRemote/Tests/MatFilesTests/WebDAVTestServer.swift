import CryptoKit
import Foundation
import MatFiles
import MatRemoteCore
import Network
import XCTest

/// An HTTP server on this computer that says what a test tells it to: real connections, so that the system's redirects, challenges, uploads from a
/// file and dead connections are the real ones.
final class WebDAVTestServer: @unchecked Sendable {
    struct Request: Sendable {
        var method = ""
        /// As it came over the line.
        var path = ""
        var headers: [String: String] = [:]
        var body = Data()
        /// The connection it came on, counted from 1.
        var connection = 0
        func header(_ name: String) -> String? { headers[name.lowercased()] }
    }

    enum Reply: Sendable {
        case answer(Int, [String: String] = [:], Data = Data())
        /// Promises `length` bytes and goes after these.
        case broken(Data, length: Int)
        /// The connection is closed without a word.
        case drop
        /// Nothing comes.
        case silence

        static func xml(_ text: String, status: Int = 207) -> Reply { .answer(status, ["Content-Type": "application/xml; charset=utf-8"], Data(text.utf8)) }
        static let unauthorized = Reply.answer(401, ["WWW-Authenticate": "Basic realm=\"Files\""])
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "WebDAVTestServer")
    private let handler: @Sendable (Request) -> Reply
    private let lock = NSLock()
    private var log: [Request] = []
    private var connections: [NWConnection] = []

    init(_ handler: @escaping @Sendable (Request) -> Reply) throws {
        self.handler = handler
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] in self?.take($0) }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success else { throw XCTSkip("no listener") }
    }

    deinit { stop() }
    func stop() {
        listener.cancel()
        lock.withLock { connections }.forEach { $0.cancel() }
    }

    var port: Int { Int(listener.port?.rawValue ?? 0) }
    var address: String { "http://127.0.0.1:\(port)" }
    var requests: [Request] { lock.withLock { log } }

    private func take(_ connection: NWConnection) {
        let number = lock.withLock { connections.append(connection); return connections.count }
        connection.start(queue: queue)
        read(connection, number, Data())
    }

    private func read(_ connection: NWConnection, _ number: Int, _ buffer: Data) {
        if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
            var lines = String(decoding: buffer[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let first = lines.removeFirst().split(separator: " ")
            var request = Request(method: String(first[0]), path: String(first[1]), connection: number)
            for line in lines {
                let colon = line.firstIndex(of: ":")!
                request.headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            let length = Int(request.header("Content-Length") ?? "0") ?? 0
            let rest = buffer[end.upperBound...]
            if rest.count >= length {
                request.body = Data(rest.prefix(length))
                lock.withLock { log.append(request) }
                return reply(handler(request), connection, number, Data(rest.dropFirst(length)))
            }
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            guard let data, !data.isEmpty, error == nil else { return connection.cancel() }
            _ = isComplete
            self?.read(connection, number, buffer + data)
        }
    }

    private func reply(_ reply: Reply, _ connection: NWConnection, _ number: Int, _ rest: Data) {
        switch reply {
        case .drop: connection.cancel()
        case .silence: break
        case .answer(let status, var headers, let body):
            if status != 204 { headers["Content-Length"] = String(body.count) }
            connection.send(content: Self.head(status, headers) + body, completion: .contentProcessed { [weak self] _ in self?.read(connection, number, rest) })
        case .broken(let body, let length):
            connection.send(content: Self.head(200, ["Content-Length": String(length)]) + body, completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private static func head(_ status: Int, _ headers: [String: String]) -> Data {
        Data(("HTTP/1.1 \(status) X\r\n" + headers.map { "\($0): \($1)\r\n" }.joined() + "\r\n").utf8)
    }
}

/// The person at the device: answers from a list and keeps what it was asked.
final class WebDAVTestHost: FileHost, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [Credentials?]
    private let decision: TrustDecision
    private var asked: [CredentialRequest] = []
    private var shown: [CertificateInfo] = []

    init(_ answers: [Credentials?] = [], trust: TrustDecision = .reject) { self.answers = answers; decision = trust }

    var requests: [CredentialRequest] { lock.withLock { asked } }
    var certificates: [CertificateInfo] { lock.withLock { shown } }

    func credentials(_ request: CredentialRequest) async -> Credentials? {
        lock.withLock { asked.append(request); return answers.isEmpty ? nil : answers.removeFirst() }
    }
    func passphrase(failed: Bool) async -> String? { nil }
    func trust(_ key: FileHostKey) async -> TrustDecision { .reject }
    func trust(_ certificate: CertificateInfo) async -> TrustDecision {
        lock.withLock { shown.append(certificate) }
        return decision
    }
}

final class WebDAVBytes: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [Int64] = []
    var values: [Int64] { lock.withLock { list } }
    func add(_ value: Int64) { lock.withLock { list.append(value) } }
}

enum WebDAVFiles {
    static func make(_ data: Data) throws -> URL {
        let url = missing()
        try data.write(to: url)
        return url
    }
    static func missing() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("webdav-test-" + UUID().uuidString) }
    static func random(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        var data = Data(capacity: count)
        while data.count < count { withUnsafeBytes(of: generator.next()) { data.append(contentsOf: $0) } }
        return data.prefix(count)
    }
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}

func assertWebDAVError<T>(_ kind: FileError.Kind, _ text: String? = nil, reason: FileError.Reason? = nil, file: StaticString = #filePath, line: UInt = #line,
                              _ work: () async throws -> T) async {
    do {
        _ = try await work()
        XCTFail("no error, \(kind) expected", file: file, line: line)
    } catch let error as FileError {
        XCTAssertEqual(error.kind, kind, error.message, file: file, line: line)
        if let reason { XCTAssertEqual(error.reason, reason, error.message, file: file, line: line) }
        if let text { XCTAssertTrue(error.message.contains(text), error.message, file: file, line: line) }
    } catch {
        XCTFail("\(error)", file: file, line: line)
    }
}
