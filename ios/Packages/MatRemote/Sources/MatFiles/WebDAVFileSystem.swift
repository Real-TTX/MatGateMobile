import Foundation
import MatRemoteCore

/// WebDAV (RFC 4918) over the system's `URLSession` – Matgate's `RemoteFiles` (WebDAV): Nextcloud, Apache, nginx, IIS, a NAS.
///
/// - **Sign-in**: the first request goes without the password. Digest and Basic are written here (`WebDAVSignIn`), NTLM is
///   the system's – and only ever for the connection's own server, whatever a redirect says.
/// - **Redirects** keep the method and the body, but only on the same server or from http to https of the same host. Another server gets at
///   most a GET, without the password.
/// - **Certificates** the system does not trust are the person's decision, once per certificate and file system. The request is ended for it and
///   sent again.
/// - **App Transport Security** (docs/MATGATE.md › 19): with `NSAllowsLocalNetworking` http:// and a self-signed certificate go to an IP address, a
///   bare name and *.local; for a full DNS name the system refuses both, whatever this class decides – said as `.unsupported`.
public final class WebDAVFileSystem: RemoteFileSystem, @unchecked Sendable {
    private struct State {
        var address: WebDAVAddress?
        var session: URLSession?
        var host: FileHost?
        var credentials: Credentials?
        /// How the server wants it: from then on every request to it is signed at once.
        var signIn: WebDAVSignIn?
        /// The server asked for these credentials and took them: a 401 from now on is no question any more.
        var isProven = false
        var isConnected = false
        /// Sessions replaced while requests may still run in them.
        var former: [URLSession] = []
        var accepted: Set<String> = []
        var rejected: Set<String> = []
        var isClosed = false
        var generation = 0
    }

    private let target: FileTarget
    private let configure: @Sendable (URLSessionConfiguration) -> Void
    private let lock = NSLock()
    private var state = State()
    private let questions = Questions()

    public convenience init(target: FileTarget) { self.init(target: target, configure: { _ in }) }

    init(target: FileTarget, configure: @escaping @Sendable (URLSessionConfiguration) -> Void) {
        self.target = target
        self.configure = configure
    }

    deinit { endSessions() }

    // MARK: RemoteFileSystem

    public var capabilities: FileCapabilities {
        let scheme = lock.withLock { state.address?.scheme } ?? (try? WebDAVAddress(target: target).scheme)
        return FileCapabilities(unencrypted: scheme == "http")
    }

    public func connect(host: FileHost) async throws {
        let address = try WebDAVAddress(target: target)
        lock.withLock {
            endSessions()
            state = State(address: address, host: host, accepted: state.accepted, generation: state.generation + 1)
            if !target.userName.isEmpty && !target.password.isEmpty {
                state.credentials = Credentials(userName: target.userName, password: target.password)
            }
            openSession()
        }
        do {
            try await signIn(host: host)
        } catch {
            if !lock.withLock({ state.isClosed }) { close() }
            throw error
        }
    }

    private func signIn(host: FileHost) async throws {
        var asked = 0
        while true {
            let answer = try await propfind([], depth: 1)
            guard answer.status == 401 else {
                _ = try listing(answer, path: "/", connecting: true)
                // The folder has moved for good (…/webdav → …/remote.php/webdav/): the root is where it is now.
                lock.withLock {
                    if state.address?.isOrigin(of: answer.url) == true { state.address?.root = WebDAVPath.parts(ofHref: answer.url.absoluteString) }
                    if asked > 0 { state.isProven = true }
                    state.isConnected = true
                }
                return
            }
            let challenges = try Self.challenges(answer)
            guard asked < 3 else { throw FileError(.signIn, "The server refused the user name or the password.") }
            asked += 1
            try await ask(host, challenges, refused: lock.withLock { state.credentials })
        }
    }

    /// The ways to sign in of a 401; throws when this app has none of them.
    private static func challenges(_ answer: WebDAVAnswer) throws -> [WebDAVSignIn.Challenge] {
        let challenges = WebDAVSignIn.challenges(answer.header("WWW-Authenticate"))
        guard WebDAVSignIn.best(challenges) != nil || challenges.contains(where: { $0.scheme == "ntlm" }) else {
            throw FileError(.unsupported, "The server wants a way to sign in this app does not have (\(challenges.map(\.scheme).joined(separator: ", "))).",
                            reason: .signInMethod)
        }
        return challenges
    }

    /// Asks for the user name and the password; the next request is signed with them. `before`: the ones the server refused.
    private func ask(_ host: FileHost, _ challenges: [WebDAVSignIn.Challenge], refused before: Credentials?) async throws {
        let userName = before?.userName ?? target.userName
        let request = CredentialRequest(need: before == nil && !userName.isEmpty ? [.password] : [.username, .password], userName: userName,
                                        failed: before != nil)
        let given = await host.credentials(request)
        try check()
        guard var given else { throw FileError(.cancelled, "The sign-in was cancelled.") }
        if given.userName.isEmpty { given.userName = userName }
        let credentials = given
        lock.withLock {
            guard !state.isClosed else { return }
            state.credentials = credentials
            guard challenges.contains(where: { $0.scheme == "ntlm" }) else { return state.signIn = WebDAVSignIn.best(challenges) }
            state.signIn = nil
            // a new session: the old one keeps the password NTLM was refused with
            if let old = state.session {
                old.finishTasksAndInvalidate()
                state.former.append(old)
            }
            openSession()
        }
    }

    /// A 401 after `connect` from a server that lets anybody read and asks only now: one question, also when several calls meet it. A password
    /// that was refused, or not given, is forgotten – signed with it, what anybody may read would be refused too.
    private func askLate(_ answer: WebDAVAnswer, refused before: Credentials?) async throws {
        let challenges = try Self.challenges(answer)
        try await ftpRace {
            try await self.questions.one {
                let (host, current, isProven) = self.lock.withLock { (self.state.host, self.state.credentials, self.state.isProven) }
                guard let host else { throw Self.closed }
                if isProven || current != before { return } // another call has asked meanwhile
                do {
                    try await self.ask(host, challenges, refused: before)
                } catch {
                    self.forget(before)
                    throw error
                }
            }
        }
    }

    private func forget(_ credentials: Credentials?) {
        lock.withLock {
            guard !state.isProven, state.credentials == credentials else { return }
            state.credentials = nil
            state.signIn = nil
        }
    }

    public func list(_ path: String) async throws -> [RemoteFile] {
        let path = try FilePath.normalized(path)
        return try listing(try await propfind(FilePath.parts(path), depth: 1), path: path, connecting: false)
    }

    public func download(_ path: String, to url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let path = try named(path)
        // "identity": a server that compresses on the way would leave the progress without an end
        let counter = Counter(progress)
        let answer = try await send("GET", path, headers: ["Accept-Encoding": "identity"], timeout: Self.longTimeout, limit: .max,
                                    progress: { counter.report($0) })
        guard answer.status == 200 || answer.status == 203, let body = answer.body else { throw error(answer, "GET", path) }
        if answer.url.absoluteString.hasSuffix("/") { throw FileError(.other, "\(path) is a folder.", reason: .isFolder) }
        let size = Self.size(body)
        let isEncoded = (answer.header("Content-Encoding") ?? "identity").lowercased() != "identity"
        if !isEncoded, answer.response.expectedContentLength >= 0, answer.response.expectedContentLength != size {
            throw FileError(.network, "The connection ended before the file was complete.", reason: .incomplete)
        }
        // Compressed although nobody asked for it: `URLSession` unpacks that (except a ".gz" of a type it knows from Apache). Right for a server that
        // compresses on the way, wrong for a compressed file that is stored like this – the listing knows which size the file has.
        if isEncoded, answer.header("Content-Length") != String(size), let stored = try await stat(path)?.size, stored != size {
            throw FileError(.unsupported, "The server sends \(path) as compressed content; the system unpacks it, and it would not be the same file.")
        }
        do {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            try FileManager.default.moveItem(at: body, to: url)
        } catch {
            throw FileError(.other, "The file could not be kept on this device: \(error.localizedDescription)", reason: .localFile)
        }
        counter.report(size)
    }

    public func upload(_ url: URL, to path: String, overwrite: Bool, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let path = try named(path)
        guard let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64 else {
            throw FileError(.other, "The file to upload cannot be read.", reason: .localFile)
        }
        // Asked first: many servers ignore "If-None-Match", and only a file that was not there may be cleared away after a failure.
        let before = try await stat(path)
        if let before, !overwrite || before.isFolder { throw FileError(.exists, "\(path) is there already.") }
        let counter = Counter(progress)
        do {
            let answer = try await send("PUT", path, headers: ["Content-Type": "application/octet-stream"]
                .merging(overwrite ? [:] : ["If-None-Match": "*"]) { $1 }, upload: url, timeout: Self.longTimeout, progress: { counter.report($0) })
            if answer.status == 403 || answer.status == 409, try await stat(FilePath.parent(path)) == nil {
                throw FileError(.notFound, "\(FilePath.parent(path)) is not there.") // Apache says 403
            }
            guard (200..<300).contains(answer.status) else { throw error(answer, "PUT", path) }
        } catch {
            let kind = (error as? FileError)?.kind
            if before == nil, counter.highest > 0, ![.exists, .denied, .signIn, .notFound, .invalidName].contains(kind), !lock.withLock({ state.isClosed }) {
                // half a file: not every server throws it away by itself. A task of its own – this one may be cancelled.
                await Task { await self.clearAway(path) }.value
            }
            throw error
        }
        counter.report(size)
    }

    /// The server may still be busy with what it got of a cancelled upload, and the file appears only then: asked again for a moment. The caller
    /// waits for it – later, the same name could already be a new upload.
    private func clearAway(_ path: String) async {
        for pause in [0, 200, 500, 1000] {
            try? await Task.sleep(for: .milliseconds(pause))
            guard let answer = try? await send("DELETE", path, timeout: 5, mayAsk: false), answer.status == 404 else { return }
        }
    }

    public func createFolder(_ path: String) async throws {
        let path = try named(path)
        let answer = try await send("MKCOL", path, folder: true, timeout: Self.longTimeout)
        guard !(200..<300).contains(answer.status) else { return }
        // the dead connection had taken it after all
        if answer.reconnected, [400, 403, 405, 409].contains(answer.status), try await stat(path)?.isFolder == true { return }
        // 405 is RFC 4918's word for "is there"; servers also say 403, 409 or 400
        if answer.status == 405 { throw FileError(.exists, "\(path) is there already.") }
        if [400, 403, 409].contains(answer.status), (try? await stat(path)) != nil { throw FileError(.exists, "\(path) is there already.") }
        throw error(answer, "MKCOL", path)
    }

    public func delete(_ file: RemoteFile) async throws {
        let path = try named(file.path)
        let answer = try await send("DELETE", path, folder: file.isFolder, timeout: Self.longTimeout)
        if answer.reconnected && answer.status == 404 { return } // the dead connection had taken it after all
        try finished(answer, "DELETE", path)
    }

    public func move(_ path: String, to newPath: String) async throws {
        let path = try named(path), newPath = try named(newPath)
        guard path != newPath else { return }
        guard !FilePath.contains(path, newPath) else { throw FileError(.invalidName, "A folder cannot be moved into itself.", reason: .intoItself) }
        // nginx wants the slash of a folder in both addresses
        guard let file = try await stat(path) else { throw FileError(.notFound, "\(path) is not there.") }
        // Another spelling of the same name is the same file where the server does not tell large letters from small ones.
        if path.caseInsensitiveCompare(newPath) != .orderedSame, try await stat(newPath) != nil {
            throw FileError(.exists, "\(newPath) is there already.")
        }
        var answer = try await send("MOVE", path, folder: file.isFolder, headers: ["Overwrite": "F"], destination: newPath, timeout: Self.longTimeout)
        if try await isMoved(answer, path, newPath) { return }
        if answer.status == 502 || answer.status == 400 {
            // Apache behind a proxy that ends TLS takes "https://…" for another server: the path alone (RFC 4918, 10.3)
            answer = try await send("MOVE", path, folder: file.isFolder, headers: ["Overwrite": "F"], destination: newPath, shortDestination: true,
                                    timeout: Self.longTimeout)
            if try await isMoved(answer, path, newPath) { return }
        }
        try finished(answer, "MOVE", path)
    }

    /// Whether a MOVE that was sent again is refused because the dead connection had taken it after all. Nothing was at `newPath` before.
    private func isMoved(_ answer: WebDAVAnswer, _ path: String, _ newPath: String) async throws -> Bool {
        guard answer.reconnected, answer.status >= 400, answer.status != 401, try await stat(path) == nil else { return false }
        return try await stat(newPath) != nil
    }

    public func close() {
        lock.withLock {
            state.isClosed = true
            endSessions()
            state.host = nil
        }
    }

    // MARK: Listing

    private func propfind(_ parts: [String], depth: Int) async throws -> WebDAVAnswer {
        try await send("PROPFIND", "/" + parts.joined(separator: "/"), folder: depth == 1,
                       headers: ["Depth": String(depth), "Content-Type": "application/xml; charset=utf-8"], data: WebDAVMultistatus.request,
                       timeout: Self.shortTimeout, limit: WebDAVMultistatus.sizeLimit)
    }

    private func listing(_ answer: WebDAVAnswer, path: String, connecting: Bool) throws -> [RemoteFile] {
        guard answer.status == 207 else {
            if connecting, [200, 204, 405, 501].contains(answer.status) || (300..<400).contains(answer.status) && answer.header("Location") == nil {
                throw FileError(.unsupported, "\(answer.url.absoluteString) is no WebDAV (\(answer.status) to PROPFIND).", reason: .noWebDAV)
            }
            if connecting && answer.status == 404 { throw FileError(.notFound, "\(answer.url.absoluteString) is not there.") }
            throw error(answer, "PROPFIND", path)
        }
        guard let body = answer.body, let result = WebDAVMultistatus(contentsOf: body) else {
            throw FileError(connecting ? .unsupported : .other, "\(answer.url.absoluteString) did not answer as WebDAV does.", reason: .noWebDAV)
        }
        let (itself, children) = result.split(folder: WebDAVPath.parts(ofHref: answer.url.absoluteString))
        if let status = itself?.status, !(200..<300).contains(status) { throw Self.error(status, "PROPFIND", path, words: "") }
        if children.isEmpty, let itself, !itself.isFolder { throw FileError(.other, "\(path) is not a folder.") }
        return children.map { Self.file($0.entry, name: $0.name, path: FilePath.join(path, $0.name)) }
    }

    private static func file(_ entry: WebDAVMultistatus.Entry, name: String, path: String) -> RemoteFile {
        RemoteFile(name: name, path: path, isFolder: entry.isFolder, size: entry.isFolder ? nil : entry.size, modified: entry.modified,
                   isHidden: entry.isHidden || name.hasPrefix("."))
    }

    /// nil: it is not there.
    private func stat(_ path: String) async throws -> RemoteFile? {
        let answer = try await propfind(FilePath.parts(path), depth: 0)
        if answer.status == 404 || answer.status == 410 { return nil }
        guard answer.status == 207 else { throw error(answer, "PROPFIND", path) }
        guard let body = answer.body, let result = WebDAVMultistatus(contentsOf: body), let first = result.entries.first else {
            throw FileError(.other, "\(answer.url.absoluteString) did not answer as WebDAV does.", reason: .noWebDAV)
        }
        let parts = WebDAVPath.parts(ofHref: answer.url.absoluteString)
        let entry = result.entries.first { WebDAVPath.parts(ofHref: $0.href) == parts } ?? first
        if let status = entry.status, !(200..<300).contains(status) {
            if status == 404 || status == 410 { return nil }
            throw Self.error(status, "PROPFIND", path, words: "")
        }
        return Self.file(entry, name: FilePath.name(path), path: path)
    }

    /// Below the root: "/" itself is not deleted, moved or written.
    private func named(_ path: String) throws -> String {
        let path = try FilePath.normalized(path)
        guard path != "/" else { throw FileError(.invalidName, "The root of the connection stays as it is.") }
        return path
    }

    // MARK: Requests

    private static let shortTimeout: TimeInterval = 30
    /// Without a byte in either direction: a server works on after the last one (Nextcloud puts a large file together, a folder is deleted).
    private static let longTimeout: TimeInterval = 180

    /// Call with the lock held.
    private func endSessions() {
        for session in state.former { session.invalidateAndCancel() }
        state.former = []
        state.session?.invalidateAndCancel()
        state.session = nil
    }

    /// Call with the lock held.
    private func openSession() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        configure(configuration)
        let ignore = target.ignoreCertificate
        let delegate = WebDAVSessionDelegate { [weak self] in
            guard let self else { return nil }
            return self.lock.withLock {
                self.state.address.map { .init(address: $0, credentials: self.state.credentials, ignoreCertificate: ignore, accepted: self.state.accepted) }
            }
        }
        state.session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    private func check() throws {
        try Task.checkCancellation()
        if lock.withLock({ state.isClosed }) { throw Self.closed }
    }

    private static let closed = FileError(.cancelled, "The connection was closed.")

    /// Sends one request and what follows from its answer: the certificate's question, Basic, redirects, a connection that was dead.
    private func send(_ method: String, _ path: String, folder: Bool = false, headers: [String: String] = [:], destination: String? = nil,
                      shortDestination: Bool = false, data: Data? = nil, upload: URL? = nil, timeout: TimeInterval, limit: Int64 = 1 << 20,
                      mayAsk: Bool = true, progress: (@Sendable (Int64) -> Void)? = nil) async throws -> WebDAVAnswer {
        guard var address = lock.withLock({ state.address }) else { throw FileError(.network, "Not connected.") }
        var folder = folder
        var url = try address.url(address.parts(path), folder: folder)
        var hops = 0
        var reconnected = false
        var renewed = false
        var isChallenged = false
        var asked = 0
        while true {
            try check()
            var request = URLRequest(url: url, timeoutInterval: timeout)
            request.httpMethod = method
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            if let destination {
                let parts = address.parts(destination)
                request.setValue((shortDestination ? "" : address.origin) + WebDAVAddress.path(parts, folder: folder), forHTTPHeaderField: "Destination")
            }
            request.httpBody = data
            let isOrigin = address.isOrigin(of: url)
            let (credentials, authorization) = lock.withLock { () -> (Credentials?, String?) in
                guard isOrigin, let credentials = state.credentials else { return (nil, nil) }
                return (credentials, state.signIn?.authorization(credentials, method: method, uri: WebDAVAddress.requestTarget(of: url)))
            }
            if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }

            let exchange = WebDAVExchange(limit: limit, progress: progress)
            let response = try await run(request, upload: upload, exchange: exchange) ?? exchange.unauthorized
            if exchange.unauthorized == nil, let problem = exchange.error ?? (response == nil ? URLError(.badServerResponse) : nil) {
                if let body = exchange.body { try? FileManager.default.removeItem(at: body) }
                try check()
                if let certificate = exchange.unknown {
                    try await decide(certificate)
                    continue
                }
                if let refusal = exchange.refusal { throw refusal }
                let code = (problem as? URLError)?.code
                if code == .networkConnectionLost, !reconnected, upload == nil || exchange.bodySent == 0 {
                    reconnected = true
                    continue
                }
                if code == .cannotFindHost || code == .dnsLookupFailed, isOrigin, let local = NetworkTransport.localName(for: address.host) {
                    // a bare name iOS did not find: the computer itself answers "<name>.local" (as `NetworkTransport.connect`)
                    address.host = local
                    lock.withLock { state.address?.host = local }
                    url = try address.url(address.parts(path), folder: folder)
                    continue
                }
                throw Self.error(problem, url: url, overrode: exchange.overrode)
            }
            let answer = WebDAVAnswer(response: exchange.unauthorized ?? response!, body: exchange.body, start: exchange.start, signedIn: exchange.signedIn)
            answer.reconnected = reconnected
            try check()

            if answer.status == 401, isOrigin { isChallenged = true }
            if answer.status == 401, credentials != nil, !answer.signedIn {
                // Not signed yet, or with a nonce that is too old. A refused password is not sent a second time.
                let challenges = WebDAVSignIn.challenges(answer.header("WWW-Authenticate"))
                var isOld = false
                if authorization != nil, !renewed, case .digest(let digest)? = lock.withLock({ state.signIn }) {
                    isOld = digest.worked || WebDAVSignIn.isStale(challenges)
                    renewed = true
                }
                if authorization == nil || isOld, let signIn = WebDAVSignIn.best(challenges) {
                    lock.withLock { state.signIn = signIn }
                    continue
                }
            } else if authorization != nil, answer.status != 401 {
                lock.withLock {
                    if case .digest(var digest)? = state.signIn, !digest.worked {
                        digest.worked = true
                        state.signIn = .digest(digest)
                    }
                }
            }
            if credentials != nil, isChallenged || answer.signedIn, answer.status != 401 {
                lock.withLock { if state.credentials == credentials { state.isProven = true } }
            } else if answer.status == 401, isOrigin, lock.withLock({ state.isConnected && !state.isProven }) {
                if mayAsk, asked < 3 {
                    asked += 1
                    renewed = false
                    try await askLate(answer, refused: credentials)
                    continue
                }
                forget(credentials)
            }
            guard [301, 302, 303, 307, 308].contains(answer.status), let location = answer.header("Location"),
                  let next = URL(string: location, relativeTo: url)?.absoluteURL else { return answer }
            hops += 1
            guard hops <= 5 else { throw FileError(.other, "The server sends from one address to the next (\(next.absoluteString)).") }

            // Only the slash of a folder was missing. The rest of the address may be the one behind a proxy ("http://…:8080"): ours stays.
            let nextParts = WebDAVPath.parts(ofHref: next.absoluteString)
            if address.isHost(next.host), !folder, next.absoluteString.hasSuffix("/"), nextParts == WebDAVPath.parts(ofHref: url.absoluteString) {
                if method == "GET" { throw FileError(.other, "\(path) is a folder.", reason: .isFolder) }
                folder = true
                url = try address.url(address.parts(path), folder: true)
                continue
            }
            if address.isOrigin(of: next), answer.status != 303 || method == "GET" {
                url = next
            } else if isOrigin, address.scheme == "http", next.scheme?.lowercased() == "https", address.isHost(next.host) {
                // the server wants TLS: from now on for everything
                address.scheme = "https"
                address.port = next.port == 443 ? nil : next.port
                lock.withLock { state.address?.scheme = "https"; state.address?.port = address.port }
                url = next
            } else if method == "GET", next.scheme?.lowercased() == "https" || url.scheme?.lowercased() == "http" && next.scheme?.lowercased() == "http" {
                url = next // a storage behind the server; without the password (`isOrigin`)
            } else {
                throw FileError(.other, "The server sends to another address: \(next.absoluteString)")
            }
        }
    }

    /// One task of the session, until it is over. The answer's body comes as a file, except to an upload.
    private func run(_ request: URLRequest, upload: URL?, exchange: WebDAVExchange) async throws -> HTTPURLResponse? {
        // under the lock: a task made in a session that was closed meanwhile would end the app
        let task: URLSessionTask = try lock.withLock {
            guard !state.isClosed, let session = state.session, let delegate = session.delegate as? WebDAVSessionDelegate else { throw Self.closed }
            let task = upload.map { session.uploadTask(with: request, fromFile: $0) } ?? session.downloadTask(with: request)
            delegate.add(exchange, for: task)
            return task
        }
        await withTaskCancellationHandler {
            await exchange.wait { task.resume() }
        } onCancel: {
            task.cancel()
        }
        return task.response as? HTTPURLResponse
    }

    /// Asks for a certificate – once, also when several calls meet it at the same time.
    private func decide(_ certificate: CertificateInfo) async throws {
        try await questions.one {
            let (host, isAccepted, isRejected) = self.lock.withLock {
                (self.state.host, self.state.accepted.contains(certificate.sha256), self.state.rejected.contains(certificate.sha256))
            }
            if isAccepted { return }
            guard !isRejected, let host, await host.trust(certificate) != .reject else {
                self.lock.withLock { _ = self.state.rejected.insert(certificate.sha256) }
                try self.check()
                throw FileError(.certificate, "The server's certificate was not trusted (SHA-256 \(certificate.sha256)).")
            }
            self.lock.withLock { _ = self.state.accepted.insert(certificate.sha256) }
        }
    }

    private static func size(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }

    // MARK: Errors

    /// Throws unless the answer to DELETE or MOVE says all of it is done; a 207 names what is not.
    private func finished(_ answer: WebDAVAnswer, _ method: String, _ path: String) throws {
        guard answer.status == 207 else {
            if !(200..<300).contains(answer.status) { throw error(answer, method, path) }
            return
        }
        guard let body = answer.body, let result = WebDAVMultistatus(contentsOf: body), let first = result.failures.first else { return }
        // 424: only because of another one
        let failure = result.failures.first { $0.status != 424 } ?? first
        let name = WebDAVPath.parts(ofHref: failure.href).last ?? path
        throw Self.error(failure.status ?? 500, method, path, words: "\(name); \(result.failures.count) not done")
    }

    private func error(_ answer: WebDAVAnswer, _ method: String, _ path: String) -> FileError {
        Self.error(answer.status, method, path, words: answer.words)
    }

    static func error(_ status: Int, _ method: String, _ path: String, words: String) -> FileError {
        let writes = ["PUT", "MKCOL", "MOVE"].contains(method)
        let kind: FileError.Kind
        switch status {
        case 401: kind = .signIn
        case 403: kind = .denied
        case 404, 410: kind = .notFound
        case 409: kind = writes ? .notFound : .other   // the folder it should go to is not there
        case 412: kind = .exists
        case 400, 414: kind = writes ? .invalidName : .other
        case 405: kind = .denied
        case 423: kind = .denied                         // locked by somebody
        case 507: kind = .full
        case 501: kind = .unsupported
        case 502, 503, 504: kind = .network              // a proxy without its server, a server in maintenance
        default: kind = .other
        }
        let note: [Int: String] = [401: "sign-in refused", 409: "the folder is not there", 413: "the file is too large for the server", 423: "locked",
                                   502: "no answer behind the proxy", 503: "not available now"]
        let details = [note[status], words.isEmpty ? nil : words].compactMap { $0 }.joined(separator: " – ")
        return FileError(kind, "\(method) \(path): \(status)" + (details.isEmpty ? "" : " (\(details))"))
    }

    /// What `URLSession` could not do. `overrode`: a certificate the system does not trust had been let through.
    static func error(_ error: Error, url: URL, overrode: Bool) -> FileError {
        guard let error = error as? URLError else { return FileError(.other, error.localizedDescription) }
        let host = url.host ?? url.absoluteString
        let message: String
        switch error.code {
        case .cancelled:
            return FileError(.cancelled, "Cancelled.")
        case .appTransportSecurityRequiresSecureConnection:
            return FileError(.unsupported, "iOS lets this app use http:// only for an IP address, a bare name or *.local, not for \(host). Use https://.",
                             reason: .httpNotAllowed)
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid:
            if overrode {
                return FileError(.unsupported, "iOS takes a certificate it does not trust only from an IP address, a bare name or *.local, not from "
                    + "\(host): the server needs a certificate the system trusts.", reason: .certificateNotAllowed)
            }
            if error.code != .secureConnectionFailed { return FileError(.certificate, "The certificate of \(host) is not trusted.") }
            return FileError(.network, "TLS with \(host) failed: \(error.localizedDescription)", reason: .tlsFailed)
        case .clientCertificateRequired, .clientCertificateRejected:
            return FileError(.unsupported, "\(host) wants a certificate of this device.", reason: .signInMethod)
        case .cannotFindHost, .dnsLookupFailed: message = "The host's name is not known (\(host))."
        case .timedOut: message = "The host did not answer in time (\(host))."
        case .networkConnectionLost: message = "The connection to \(host) broke."
        case .cannotConnectToHost: message = "\(host) takes no connection on this port."
        case .notConnectedToInternet:
            // also what iOS says when the app may not use the local network
            message = "The network cannot be reached, or this app may not use the local network."
        case .badServerResponse, .cannotParseResponse, .zeroByteResource, .cannotDecodeRawData, .cannotDecodeContentData:
            return FileError(.other, "\(host) did not answer as a web server does (http instead of https?).", reason: .noWebDAV)
        case .fileDoesNotExist, .noPermissionsToReadFile, .cannotCreateFile, .cannotOpenFile, .cannotWriteToFile, .cannotMoveFile, .cannotCloseFile,
             .cannotRemoveFile:
            return FileError(.other, "The file on this device: \(error.localizedDescription)", reason: .localFile)
        default: message = "\(host): \(error.localizedDescription)"
        }
        return FileError(.network, message)
    }
}

/// Progress that only grows: a request sent again (after a challenge) starts from nothing.
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64 = -1
    private let progress: @Sendable (Int64) -> Void
    init(_ progress: @escaping @Sendable (Int64) -> Void) { self.progress = progress }
    var highest: Int64 { lock.withLock { value } }
    func report(_ bytes: Int64) {
        let isNew = lock.withLock { () -> Bool in
            guard bytes > value else { return false }
            value = bytes
            return true
        }
        if isNew { progress(bytes) }
    }
}

/// One question to the person after another.
private actor Questions {
    private var last: Task<Void, Error>?
    func one(_ ask: @escaping @Sendable () async throws -> Void) async throws {
        let before = last
        let task = Task { _ = await before?.result; try await ask() }
        last = task
        try await task.value
    }
}
