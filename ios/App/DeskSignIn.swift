import AuthenticationServices
import CryptoKit
import Foundation
import Network
import UIKit

/// The sign-in of this device at a desk server (MatGate Desktop `AppSignIn`, docs/MATGATE.md › 18): the server's question "MatDesk zulassen?" opens in
/// the system's sign-in browser (`ASWebAuthenticationSession`, the server's own page: password, second factor, MatIdentity, Entra); the server sends a
/// one-time code back to `http://127.0.0.1:<port>/` – the only kind of address a desk server hands a code to (RFC 8252 7.3; `client_id=thixdesk`, whose
/// token is the only one the Desk-API takes) – where this app listens while the sign-in is open (the app stays in front under the sheet). The code,
/// with the PKCE verifier only this app knows, is traded for the device token. Five minutes at most.
@MainActor
final class DeskSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var listener: LoopbackListener?

    /// Runs the sign-in; the answer of `/app/api/token`.
    static func run(server: URL, deviceName: String) async throws -> DeskTokenAnswer {
        let signIn = DeskSignIn()
        return try await signIn.start(server: server, deviceName: deviceName)
    }

    private func start(server: URL, deviceName: String) async throws -> DeskTokenAnswer {
        let verifier = Self.base64URL(Self.random(32))
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let state = Self.base64URL(Self.random(16))

        let listener = LoopbackListener()
        self.listener = listener
        defer {
            listener.stop()
            self.listener = nil
        }
        let port = try await listener.start()
        let redirect = "http://127.0.0.1:\(port)/"

        var components = URLComponents(url: server, resolvingAgainstBaseURL: false)!
        components.path = (components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path) + "/app/authorize"
        components.queryItems = [
            URLQueryItem(name: "client_id", value: DeskAPI.clientId),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "device", value: deviceName),
        ]
        guard let authorize = components.url else { throw DeskError.invalidAddress }

        // the browser sheet: its own end (Abbrechen) cancels the wait; the code arrives at the listener
        let browser = ASWebAuthenticationSession(url: authorize, callbackURLScheme: "matgate-desk") { _, error in
            if error != nil { listener.cancel() }
        }
        browser.presentationContextProvider = self
        browser.prefersEphemeralWebBrowserSession = false
        session = browser
        defer {
            session?.cancel()
            session = nil
        }
        guard browser.start() else { throw DeskError.signInFailed }

        let answer = try await withThrowingTaskGroup(of: [String: String].self) { group in
            group.addTask { try await listener.callback() }
            group.addTask {
                try await Task.sleep(nanoseconds: 300 * 1_000_000_000)
                throw DeskError.signInFailed
            }
            let first = try await group.next() ?? [:]
            group.cancelAll()
            return first
        }

        guard answer["state"] == state else { throw DeskError.signInFailed }
        if let error = answer["error"] {
            throw error == "access_denied" ? DeskError.signInDeclined : DeskError.signInFailed
        }
        guard let code = answer["code"], !code.isEmpty else { throw DeskError.signInFailed }
        return try await DeskAPI(server: server).token(code: code, verifier: verifier, redirectUri: redirect)
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let active = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return active?.windows.first { $0.isKeyWindow } ?? active?.windows.first ?? ASPresentationAnchor()
    }

    nonisolated static func random(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }

    nonisolated static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// A one-shot HTTP listener on 127.0.0.1 (the redirect of the sign-in): the first request's query, answered with a page that says it is done.
final class LoopbackListener: @unchecked Sendable {
    private let lock = NSLock()
    private var listener: NWListener?
    private var waiter: CheckedContinuation<[String: String], Error>?
    private var result: Result<[String: String], Error>?
    private let queue = DispatchQueue(label: "info.schmoldt.matgate.desk-signin")

    /// Starts listening on a free port of 127.0.0.1; the port.
    func start() async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        parameters.acceptLocalOnly = true
        let listener = try NWListener(using: parameters)
        lock.withLock { self.listener = listener }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            var resumed = false
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if !resumed, let port = listener.port?.rawValue {
                        resumed = true
                        continuation.resume(returning: port)
                    }
                case .failed(let error):
                    if !resumed {
                        resumed = true
                        continuation.resume(throwing: error)
                    }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    /// The query of the request that came back (state, code or error).
    func callback() async throws -> [String: String] {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[String: String], Error>) in
                let ready: Result<[String: String], Error>? = lock.withLock {
                    if let result { return result }
                    waiter = continuation
                    return nil
                }
                if let ready { continuation.resume(with: ready) }
            }
        } onCancel: {
            self.finish(.failure(CancellationError()))
        }
    }

    /// The browser was closed without an answer.
    func cancel() {
        finish(.failure(DeskError.signInDeclined))
    }

    func stop() {
        lock.withLock { listener }?.cancel()
    }

    private func finish(_ outcome: Result<[String: String], Error>) {
        let waiting: CheckedContinuation<[String: String], Error>? = lock.withLock {
            if result != nil { return nil }
            result = outcome
            let waiting = waiter
            waiter = nil
            return waiting
        }
        waiting?.resume(with: outcome)
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, _, _ in
            guard let self else { return }
            let request = String(decoding: data ?? Data(), as: UTF8.self)
            let query = Self.query(ofRequest: request)
            // a request without the answer (the browser asking for its icon) gets a plain "not found"
            guard query["state"] != nil else {
                Self.reply(connection, status: "404 Not Found", body: "")
                return
            }
            let done = String(localized: "Done – you can close this window and go back to MatGate.")
            Self.reply(connection, status: "200 OK", body: "<!doctype html><meta charset=utf-8><meta name=viewport content=\"width=device-width\">"
                + "<body style=\"font:17px -apple-system;text-align:center;padding:48px\">" + done + "</body>")
            self.finish(.success(query))
        }
    }

    /// The query of the first line of an HTTP request ("GET /?code=…&state=… HTTP/1.1").
    static func query(ofRequest request: String) -> [String: String] {
        guard let line = request.split(separator: "\r\n", maxSplits: 1).first ?? request.split(separator: "\n").first else { return [:] }
        let parts = line.split(separator: " ")
        guard parts.count >= 2, let components = URLComponents(string: "http://127.0.0.1" + parts[1]) else { return [:] }
        var result: [String: String] = [:]
        for item in components.queryItems ?? [] {
            result[item.name] = item.value ?? ""
        }
        return result
    }

    private static func reply(_ connection: NWConnection, status: String, body: String) {
        let bytes = Data(body.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bytes.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + bytes, completion: .contentProcessed { _ in connection.cancel() })
    }
}
