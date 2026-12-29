import Foundation
import Network
import UIKit

/// A website inside the test itself, on the loopback the simulator shares: for the pages and sheets of `WebsiteView` without a server (a real one:
/// scripts/test-website.mjs). `MATGATE_LIVE_WEB_URL` leads the app here.
final class TestWebsite {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "test website")
    private(set) var port: UInt16 = 0

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: queue)
            read(connection, "")
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 10) == .success, let port = listener.port else { throw URLError(.cannotConnectToHost) }
        self.port = port.rawValue
    }

    deinit { listener.cancel() }

    private func read(_ connection: NWConnection, _ before: String) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self, let data, error == nil else { return connection.cancel() }
            let text = before + String(decoding: data, as: UTF8.self)
            guard text.contains("\r\n\r\n") else { return isComplete ? connection.cancel() : read(connection, text) }
            answer(connection, text)
        }
    }

    private func answer(_ connection: NWConnection, _ request: String) {
        let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        var status = "200 OK", more = "", body = Self.page(port)
        switch path {
        case "/login" where !request.lowercased().contains("\r\nauthorization:"):
            status = "401 Unauthorized"
            more = "WWW-Authenticate: Basic realm=\"Verwaltung\"\r\n"
            body = "<h1>Kein Zutritt</h1>"
        case "/bild":
            body = "<!doctype html><meta name='viewport' content='width=device-width'><img alt='Lageplan' width=240 src='data:image/png;base64,\(Self.picture)'>"
        case "/bericht":
            // announced as large and never finished: the download stays on the page until it is stopped
            let head = "HTTP/1.1 200 OK\r\nContent-Type: application/zip\r\nContent-Disposition: attachment; filename=\"Sicherung des Routers im Erdgeschoss 2026-12-28.zip\"\r\nContent-Length: 90000000\r\n\r\n"
            return connection.send(content: Data(head.utf8) + Data(count: 200_000), completion: .contentProcessed { _ in })
        default: break
        }
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\n\(more)Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
    }

    private static let picture = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 120)).pngData { context in
        UIColor.systemTeal.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 120, height: 120))
    }.base64EncodedString()

    private static func page(_ port: UInt16) -> String {
        """
        <!doctype html><html lang="de"><meta name="viewport" content="width=device-width"><title>Verwaltung des Routers im Erdgeschoss – Übersicht aller Geräte</title>
        <style>:root{color-scheme:light dark}body{font:17px -apple-system,sans-serif;margin:20px;line-height:1.5}a,button{font:inherit;display:block;margin:10px 0}</style>
        <h1>Übersicht</h1><a href="/login">Anmelden</a><a href="http://localhost:\(port)/login">Anderer Server</a><a href="/bericht">Herunterladen</a>
        <a href="http://127.0.0.1:64999/">Geht nicht</a><button onclick="prompt('Wie heißt du?','Anna')">Eingabe</button>
        \((1...30).map { "<p>Gerät \($0): im Netz</p>" }.joined())<a href="/unten">Ganz unten</a></html>
        """
    }
}
