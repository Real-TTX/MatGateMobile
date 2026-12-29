import Foundation
import MatRemoteCore
import Security

/// What came back for one request. The body lies in a file of its own that goes with the answer.
final class WebDAVAnswer: @unchecked Sendable {
    let response: HTTPURLResponse
    let body: URL?
    /// The first bytes of an answer that was not kept as a file (PUT).
    private let start: Data
    /// The request went out twice: the first connection was dead.
    var reconnected = false
    /// `URLSession` signed in (NTLM); a 401 is its refusal.
    let signedIn: Bool

    init(response: HTTPURLResponse, body: URL?, start: Data, signedIn: Bool) {
        self.response = response; self.body = body; self.start = start; self.signedIn = signedIn
    }

    deinit { if let body { try? FileManager.default.removeItem(at: body) } }

    var status: Int { response.statusCode }
    var url: URL { response.url ?? URL(fileURLWithPath: "/") }
    func header(_ name: String) -> String? { response.value(forHTTPHeaderField: name) }

    /// The server's own words, for the message of an error: the message of sabre/dav (Nextcloud, ownCloud), a page's title, or a short text.
    var words: String {
        var data = start
        if let body, let handle = try? FileHandle(forReadingFrom: body) {
            data = (try? handle.read(upToCount: 8192)) ?? Data()
            try? handle.close()
        }
        let text = String(decoding: data, as: UTF8.self)
        for (open, close) in [("<s:message>", "</s:message>"), ("<title>", "</title>")] {
            if let from = text.range(of: open, options: .caseInsensitive),
               let to = text.range(of: close, options: .caseInsensitive, range: from.upperBound..<text.endIndex) {
                return Self.line(String(text[from.upperBound..<to.lowerBound]))
            }
        }
        return header("Content-Type")?.lowercased().hasPrefix("text/plain") == true ? Self.line(text) : ""
    }

    private static func line(_ text: String) -> String {
        String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(200))
    }
}

/// One request on its way. Its values are written on the session's delegate queue, one after another, and read when it is over (`wait`).
final class WebDAVExchange: @unchecked Sendable {
    let progress: (@Sendable (Int64) -> Void)?
    /// How long the body of the answer may be.
    let limit: Int64
    var body: URL?
    var start = Data()
    var error: Error?
    /// Why the delegate itself ended it.
    var refusal: FileError?
    /// A certificate nobody decided on yet.
    var unknown: CertificateInfo?
    /// A certificate the system does not trust was let through – what fails then is App Transport Security.
    var overrode = false
    var bodySent: Int64 = 0
    /// NTLM was answered once.
    var signedIn = false
    /// The 401 whose ways to sign in are not the system's: the request was ended with it.
    var unauthorized: HTTPURLResponse?

    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var isOver = false

    init(limit: Int64, progress: (@Sendable (Int64) -> Void)?) { self.limit = limit; self.progress = progress }

    /// Starts the task and waits for its end – which may come before anybody waits (a task cancelled before it began).
    func wait(_ start: () -> Void) async {
        await withCheckedContinuation { continuation in
            let isOver = lock.withLock {
                if !self.isOver { self.continuation = continuation }
                return self.isOver
            }
            isOver ? continuation.resume() : start()
        }
    }

    func end() {
        let waiting = lock.withLock {
            isOver = true
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume()
    }
}

/// The delegate of a file system's `URLSession`: progress, certificates and NTLM. Redirects it never follows, Basic and Digest it never answers:
/// they are `WebDAVFileSystem.send`'s, which knows which server may have the password.
final class WebDAVSessionDelegate: NSObject, URLSessionDownloadDelegate, URLSessionDataDelegate, @unchecked Sendable {
    /// What the delegate has to know of its file system, asked anew for every challenge.
    struct Facts {
        var address: WebDAVAddress
        var credentials: Credentials?
        var ignoreCertificate: Bool
        var accepted: Set<String>
    }

    private let lock = NSLock()
    private var exchanges: [Int: WebDAVExchange] = [:]
    private let facts: @Sendable () -> Facts?

    init(facts: @escaping @Sendable () -> Facts?) { self.facts = facts }

    func add(_ exchange: WebDAVExchange, for task: URLSessionTask) { lock.withLock { exchanges[task.taskIdentifier] = exchange } }
    private func exchange(_ task: URLSessionTask) -> WebDAVExchange? { lock.withLock { exchanges[task.taskIdentifier] } }

    // MARK: Bytes

    func urlSession(_ session: URLSession, downloadTask task: URLSessionDownloadTask, didWriteData written: Int64, totalBytesWritten total: Int64,
                    totalBytesExpectedToWrite expected: Int64) {
        guard let exchange = exchange(task) else { return }
        if total > exchange.limit {
            exchange.refusal = FileError(.other, "The server's answer is too long (more than \(exchange.limit >> 20) MB).")
            return task.cancel()
        }
        if (task.response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false { exchange.progress?(total) }
    }

    func urlSession(_ session: URLSession, downloadTask task: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // the file goes when this returns
        guard let exchange = exchange(task) else { return }
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent("webdav-" + UUID().uuidString)
        do {
            try FileManager.default.moveItem(at: location, to: kept)
            exchange.body = kept
        } catch {
            exchange.error = error
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let exchange = exchange(dataTask), exchange.start.count < 8192 else { return }
        exchange.start.append(data.prefix(8192 - exchange.start.count))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData sent: Int64, totalBytesSent total: Int64,
                    totalBytesExpectedToSend expected: Int64) {
        guard let exchange = exchange(task) else { return }
        exchange.bodySent = max(exchange.bodySent, total)
        if task is URLSessionUploadTask { exchange.progress?(total) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let exchange = lock.withLock({ exchanges.removeValue(forKey: task.taskIdentifier) }) else { return }
        exchange.error = error ?? exchange.error
        exchange.end()
    }

    // MARK: Redirects and challenges

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    // The session's own challenge method is left out: then server trust comes here too, with its task.
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard let exchange = exchange(task), let facts = facts(), !space.isProxy() else { return completionHandler(.performDefaultHandling, nil) }
        switch space.authenticationMethod {
        case NSURLAuthenticationMethodServerTrust:
            guard let trust = space.serverTrust else { return completionHandler(.performDefaultHandling, nil) }
            // Trusted: the system's own handling, so that App Transport Security has nothing to object to.
            if SecTrustEvaluateWithError(trust, nil) { return completionHandler(.performDefaultHandling, nil) }
            guard let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else {
                exchange.refusal = FileError(.certificate, "The server showed no certificate.")
                return completionHandler(.cancelAuthenticationChallenge, nil)
            }
            let info = Certificate.info(der: [UInt8](SecCertificateCopyData(leaf) as Data), host: space.host, port: space.port, systemTrusted: false)
            guard facts.address.isHost(space.host) else {
                exchange.refusal = FileError(.certificate, "The certificate of \(space.host) is not trusted.")
                return completionHandler(.cancelAuthenticationChallenge, nil)
            }
            if facts.ignoreCertificate || facts.accepted.contains(info.sha256) {
                exchange.overrode = true
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                // Ended here and sent again once the person decided: the request's clock would run out meanwhile.
                exchange.unknown = info
                completionHandler(.cancelAuthenticationChallenge, nil)
            }

        case NSURLAuthenticationMethodNTLM:
            let isOrigin = facts.address.isHost(space.host) && space.port == facts.address.effectivePort && space.protocol?.lowercased() == facts.address.scheme
            guard isOrigin, !exchange.signedIn, let credentials = facts.credentials else { return completionHandler(.rejectProtectionSpace, nil) }
            exchange.signedIn = true
            completionHandler(.useCredential, URLCredential(user: credentials.userName, password: credentials.password, persistence: .forSession))

        case NSURLAuthenticationMethodNegotiate:
            completionHandler(.rejectProtectionSpace, nil)

        case NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest:
            // Ended here, with the 401 as the answer: "default handling" sends the same request once more, and an upload would go on.
            guard let answer = challenge.failureResponse as? HTTPURLResponse else { return completionHandler(.performDefaultHandling, nil) }
            exchange.unauthorized = answer
            completionHandler(.cancelAuthenticationChallenge, nil)

        default:
            completionHandler(.performDefaultHandling, nil)
        }
    }
}
