import Foundation
import MatRemoteCore

/// "Sitzung auf Matgate" (ThixGate MatgateScreen, Matgate's docs/thixgate-plan.md stage 3): the remote desktop runs in Matgate – with Matgate's
/// login, the one only Matgate knows – and this backend shows it. It is a ScreenBackend like the engines' own RDP and VNC clients, so the session
/// view does not know the difference. The WebSocket (`/app/api/screen/<connection>`) speaks Matgate's screen protocol (ScreenWire: frames of a
/// 4-byte header length, a JSON header and a payload); the picture comes as "screen.video" – H.264, as Matgate's page in the browser gets it – or,
/// from a Matgate before 0.104.1 and in a desk session, as "screen.tiles" – pieces of the screen, BGRX rows in zlib, many times the data – each
/// acknowledged once it is drawn, which paces Matgate. Keys and pointer go as "screen.input" in the engine's own form; for a connection the user may only
/// watch, Matgate passes nothing on (and this backend sends nothing). Matgate asks for a login it does not have ("screen.auth"): the answer goes to
/// Matgate, never into the app's keychain. The clipboard goes both ways: text at once, pictures and files to the remote desktop in pieces
/// ("screen.clip.begin" … "screen.clip.end"), pictures from there at once too, files when they are fetched (over HTTP, `fetchFile`);
/// the quality and the size change while it runs ("screen.config"), the sound comes when it is asked for ("screen.audio"). The session ends with the socket.
public final class MatgateScreenBackend: ScreenBackend, @unchecked Sendable {
    public let name = "matgate"
    public let framebuffer = Framebuffer()
    public let url: URL
    let channel: ScreenChannel
    /// The device token, for what does not go over the socket (a file copied over there).
    private let token: String
    private let download: @Sendable (URLRequest) async throws -> (URL, URLResponse)
    let lock = NSLock()
    private let configQueue = DispatchQueue(label: "info.schmoldt.matgate.screen-config")

    var host: ScreenHost?
    private var reading: Task<Void, Never>?
    private var ready = false
    private var readyWaiter: CheckedContinuation<Void, Error>?
    private var readyFailure: ScreenError?
    private var endReason: EndReason?
    private var endWaiters: [CheckedContinuation<EndReason, Never>] = []
    private var closing = false
    private var _watchOnly = false
    private var _colours = 0
    /// What Matgate said this session takes (screen.ready): files, how a picture ("dib", "png" or "none"), whether it has sound.
    private var _files = false
    private var _pictures = "none"
    private var _sound = false
    /// The session's name at Matgate when files copied over there can be fetched (screen.ready's clipFetch), else empty.
    private var _fetchSession = ""
    private var soundWanted = false
    private var _received: Int64 = 0
    private var authCancelled = false
    /// The decoder of "screen.video" and when a key picture was asked for last; only the task that reads touches them.
    private let video = VideoPicture()
    private var videoShown = false
    private var keyAsked: ContinuousClock.Instant?
    private var fit: PixelSize
    private var resizeGeneration = 0
    private var pendingFit: PixelSize?
    /// A desk session (Desk-API v1): the handshake before the first picture and the mode (`DeskScreen.swift`). Under the lock.
    let desk: DeskOptions?
    var deskMode = DeskModes.control
    var deskAskedBefore = false
    var deskControlAsked = false
    var deskPhase: DeskPhase?
    /// The screen of a computer with a MatGate agent (`AgentScreen.swift`).
    let agent: AgentOptions?

    /// How long a new size waits for the next one (a window being dragged, the device turning) before Matgate is asked.
    public static let resizeDelay: Duration = .milliseconds(400)

    /// A session of the connection `connection` (its id in Matgate's library) on the Matgate at `server` (https://… or http://…, with a path
    /// base if it has one), signed in with the device token `token` (mgd_…), sized for `fit` (the view in desktop pixels; zero = Matgate's
    /// default).
    public convenience init(server: URL, connection: String, token: String, quality: Quality = .auto, resolution: String = "auto",
                            fit: PixelSize) {
        let url = Self.screenURL(server: server, connection: connection, quality: quality, resolution: resolution,
                                 fitWidth: fit.width, fitHeight: fit.height)
        self.init(url: url, channel: WebSocketChannel(url: url, token: token), fit: fit, token: token)
    }

    /// Over any channel (the tests' fake).
    public init(url: URL, channel: ScreenChannel, fit: PixelSize = .zero, desk: DeskOptions? = nil, agent: AgentOptions? = nil, token: String = "",
                download: @escaping @Sendable (URLRequest) async throws -> (URL, URLResponse) = { try await files.download(for: $0) }) {
        self.url = url
        self.token = token
        self.download = download
        self.channel = channel
        self.fit = fit
        self.desk = desk
        self.agent = agent
        if let desk { deskMode = desk.wantedMode }
    }

    /// `wss://<server>/app/api/screen/<connection>?quality=&resolution=&fitWidth=&fitHeight=` (ThixGate's ScreenUri): https becomes wss,
    /// anything else ws.
    public static func screenURL(server: URL, connection: String, quality: Quality, resolution: String, fitWidth: Int, fitHeight: Int) -> URL {
        var components = appComponents(server: server, "screen", connection)
        components.queryItems = [
            URLQueryItem(name: "quality", value: quality.rawValue),
            URLQueryItem(name: "resolution", value: resolution),
            URLQueryItem(name: "fitWidth", value: String(max(0, fitWidth))),
            URLQueryItem(name: "fitHeight", value: String(max(0, fitHeight))),
            // a Matgate that does not know it sends tiles
            URLQueryItem(name: "picture", value: VideoPicture.format),
        ]
        return components.url!
    }

    /// A WebSocket of Matgate's app API: `/app/api/<kind>/<connection><rest>`, wss for https, else ws.
    static func appComponents(server: URL, _ kind: String, _ connection: String, _ rest: String = "") -> URLComponents {
        var base = server.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        // The id is ONE path segment (C#: a Guid): a "/" or "?" in it must not reach another endpoint.
        var segment = CharacterSet.urlPathAllowed
        segment.remove(charactersIn: "/;")
        var components = URLComponents(string: base + "/app/api/" + kind + "/" + (connection.addingPercentEncoding(withAllowedCharacters: segment) ?? "") + rest)!
        components.scheme = components.scheme?.lowercased() == "https" ? "wss" : "ws"
        return components
    }

    // MARK: - What the session view reads

    /// Only to watch: Matgate passes no key and no pointer on (screen.ready's watchOnly).
    public var watchOnly: Bool { lock.withLock { _watchOnly } }

    /// Bits a pixel as the remote desktop sends them (screen.ready's colours).
    public var colourDepth: Int { lock.withLock { _colours } }

    /// Bytes of Matgate's messages (the picture comes compressed).
    public var bytesReceived: Int64 { lock.withLock { _received } }

    public var capabilities: BackendCapabilities {
        lock.withLock { currentCapabilities }
    }

    /// Under the lock.
    var currentCapabilities: BackendCapabilities {
        if desk != nil { return DeskScreen.capabilities(watching: deskMode == DeskModes.view) }
        if let agent { return agent.capabilities(watchOnly: _watchOnly) }
        var capabilities = Self.capabilities(watchOnly: _watchOnly)
        if _sound { capabilities.insert(.sound) }
        if !_watchOnly {
            if _files { capabilities.insert(.clipboardFiles) }
            if _pictures != "none" { capabilities.insert(.clipboardPictures) }
        }
        return capabilities
    }

    /// Under the lock: a desk session that only watches sends nothing to the other computer.
    var watchingDesk: Bool { desk != nil && deskMode == DeskModes.view }

    static func capabilities(watchOnly: Bool) -> BackendCapabilities {
        // While watching Matgate takes only ack, key, config, audio and auth: the size and the quality still change.
        watchOnly ? [.canResize, .liveQuality, .watchOnly] : [.canResize, .liveQuality, .clipboardText, .secureAttention]
    }

    // MARK: - Connecting and running

    public func connect(host: ScreenHost) async throws {
        lock.withLock { self.host = host }
        try await withTaskCancellationHandler {
            do {
                try await channel.open()
            } catch {
                // Refused before the session began (401, 404, 429, 502, no network): a `run` returns the same.
                let failure = error as? ScreenError ?? ScreenError(.network, "\(error)")
                finish(Self.endReason(for: failure), failure)
                throw failure
            }
            // the hello before the first look at what the other side says: a question already there was answered before it (24.12.2026)
            if desk != nil { startDesk() }
            let task = Task { [weak self] in
                guard let self else { return }
                await self.read()
            }
            lock.withLock { reading = task }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let settled: Result<Void, Error>? = lock.withLock {
                    if ready { return .success(()) }
                    if let readyFailure { return .failure(readyFailure) }
                    readyWaiter = continuation
                    return nil
                }
                if let settled { continuation.resume(with: settled) }
            }
        } onCancel: {
            self.close()
        }
    }

    static func endReason(for error: ScreenError) -> EndReason {
        switch error.kind {
        case .signedOut: return .signedOut
        case .cancelled: return .userClosed
        case .network: return .network(error.message)
        case .certificate: return .certificateRejected
        case .logonFailure: return .authFailed(error.message)
        case .protocolError, .other: return .error(error.message)
        }
    }

    public func run() async -> EndReason {
        await withCheckedContinuation { (continuation: CheckedContinuation<EndReason, Never>) in
            let ended: EndReason? = lock.withLock {
                if let endReason { return endReason }
                endWaiters.append(continuation)
                return nil
            }
            if let ended { continuation.resume(returning: ended) }
        }
    }

    public func close() {
        lock.withLock { closing = true }
        finish(.userClosed, ScreenError(.cancelled, "The session was closed."))
        channel.close()
    }

    // MARK: - To Matgate

    public func send(_ input: RemoteInput) {
        guard lock.withLock({ ready && !_watchOnly && !watchingDesk && endReason == nil }) else { return }
        post("screen.input", Self.inputData(input))
    }

    /// The browser's screen.input (AgentScreenPage): m {x,y}, b {b,d}, w {dy,dx}, k {s,e,d,ks,ag}, u {text}, r {}.
    public static func inputData(_ input: RemoteInput) -> [String: ScreenJSON] {
        switch input {
        case .move(let x, let y):
            return ["t": "m", "x": .int(Int64(x)), "y": .int(Int64(y))]
        case .button(let button, let down):
            return ["t": "b", "b": .int(Int64(button.rawValue)), "d": .bool(down)]
        case .wheel(let dy, let dx):
            return ["t": "w", "dy": .int(Int64(dy)), "dx": .int(Int64(dx))]
        case .key(let scancode, let extended, let keysym, let down, let altGr):
            return ["t": "k", "s": .int(Int64(scancode)), "e": .bool(extended), "d": .bool(down), "ks": .int(Int64(keysym)), "ag": .bool(down && altGr)]
        case .text(let text):
            return ["t": "u", "text": .string(text)]
        case .releaseAll:
            return ["t": "r"]
        }
    }

    /// Matgate resizes the remote desktop (RDP: Display Control, VNC: SetDesktopSize) and answers with screen.monitor and a key tile. Sizes
    /// that come quickly one after the other are sent once, the last one, after `resizeDelay`.
    public func resize(to size: PixelSize) {
        // A desk session shows the other computer's screen as it is (ThixGate: Resize sends nothing for a desk).
        guard !size.isEmpty, desk == nil else { return }
        let generation: Int = lock.withLock {
            resizeGeneration += 1
            return resizeGeneration
        }
        configQueue.asyncAfter(deadline: .now() + .milliseconds(WebSocketChannel.milliseconds(Self.resizeDelay))) { [weak self] in
            self?.sendFit(size, generation: generation)
        }
    }

    private func sendFit(_ size: PixelSize, generation: Int) {
        let send: Bool = lock.withLock {
            guard generation == resizeGeneration, endReason == nil else { return false }
            // Before screen.ready Matgate drops it: it goes when the session is there. Back at the size of the address = nothing to send
            // (an earlier size held must not go either).
            guard ready else {
                pendingFit = size == fit ? nil : size
                return false
            }
            guard size != fit else { return false }
            fit = size
            return true
        }
        if send { postFit(size) }
    }

    private func postFit(_ size: PixelSize) {
        var wish: [String: ScreenJSON] = ["resolution": "auto", "fitWidth": .int(Int64(size.width)), "fitHeight": .int(Int64(size.height))]
        // An agent waits with a size that changed by itself; here it is always the person's (chosen, or the device turned), as on a phone in the browser.
        if agent != nil { wish["fitUser"] = .bool(true) }
        post("screen.config", wish)
    }

    /// The computer of an agent goes back to its own size; a size still waiting is not sent any more.
    public func keepOwnSize() {
        guard agent != nil else { return }
        let send: Bool = lock.withLock {
            resizeGeneration += 1
            pendingFit = nil
            fit = .zero
            return ready && endReason == nil
        }
        if send { post("screen.config", ["resolution": "native", "fitUser": .bool(true)]) }
    }

    public func setClipboard(_ text: String, paste: Bool) {
        // The clipboard of a desk session comes later (ThixGate sends none either).
        guard desk == nil, lock.withLock({ ready && !_watchOnly && endReason == nil }) else { return }
        post("screen.clip.set", ["kind": "text", "paste": .bool(paste)], payload: Array(text.utf8))
    }

    /// The bytes of one piece of a file (Matgate's page: CHUNK).
    static let filePiece = 192 * 1024

    public func setClipboard(files: [ClipboardFile], paste: Bool) {
        guard !files.isEmpty, lock.withLock({ _files }) else { return }
        upload(files, kind: "files", paste: paste)
    }

    public func setClipboard(picture: ClipboardPicture, paste: Bool) {
        switch lock.withLock({ _pictures }) {
        case "dib": upload([ClipboardFile(name: "image.dib", data: Data(picture.dib()))], kind: "image", paste: paste)
        case "none": break
        default: upload([ClipboardFile(name: "Bild.png", data: picture.png)], kind: "image", paste: paste)
        }
    }

    /// The files in pieces, each once the network took the one before.
    private func upload(_ files: [ClipboardFile], kind: String, paste: Bool) {
        guard desk == nil, lock.withLock({ ready && !_watchOnly && endReason == nil }) else { return }
        let id = ScreenJSON.string(UUID().uuidString.lowercased())
        Task { [weak self] in
            await self?.postAndWait("screen.clip.begin", ["id": id, "kind": .string(kind), "paste": .bool(paste), "files": .array(files.map {
                .object(["name": .string($0.name), "size": .int(Int64($0.data.count))])
            })])
            for (index, file) in files.enumerated() {
                var offset = 0
                while offset < file.data.count {
                    guard let self, !self.over else { return }
                    let from = file.data.startIndex + offset
                    let piece = [UInt8](file.data[from..<min(file.data.endIndex, from + Self.filePiece)])
                    await self.postAndWait("screen.clip.chunk", ["id": id, "index": .int(Int64(index)), "offset": .int(Int64(offset))], payload: piece)
                    offset += piece.count
                }
            }
            await self?.postAndWait("screen.clip.end", ["id": id])
        }
    }

    /// Without cookies or a cache that outlive the app.
    public static let files = URLSession(configuration: .ephemeral)

    /// The address of a copied file: the session's own, over http(s), with "/clip".
    static func clipURL(_ screen: URL, session: String, file: RemoteClipFile) -> URL? {
        guard var components = URLComponents(url: screen, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = components.scheme?.lowercased() == "wss" ? "https" : "http"
        components.percentEncodedPath += "/clip"
        components.queryItems = [URLQueryItem(name: "session", value: session), URLQueryItem(name: "token", value: file.token),
                                 URLQueryItem(name: "index", value: String(file.index))]
        return components.url
    }

    public func fetchFile(_ file: RemoteClipFile, to url: URL) async throws {
        let session = lock.withLock { endReason == nil ? _fetchSession : "" }
        guard !session.isEmpty, !file.isDirectory, let address = Self.clipURL(self.url, session: session, file: file) else { throw ScreenError.fileGone }
        var request = URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let (place, response) = try await download(request)
        // Matgate says 404 when the file is no longer there; a transfer that ends early is an error of the download.
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            try? FileManager.default.removeItem(at: place)
            throw ScreenError.fileGone
        }
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: place, to: url)
    }

    private var over: Bool { lock.withLock { endReason != nil } }

    private func postAndWait(_ op: String, _ data: [String: ScreenJSON], payload: [UInt8] = []) async {
        if over { return }
        await channel.sendAndWait(ScreenWire.encode(op, data, payload: payload))
    }

    /// Matgate sends the sound only while it is asked for; asked before the session is there, it goes with screen.ready.
    @discardableResult public func setSound(_ on: Bool) -> Bool {
        let ask: Bool = lock.withLock {
            guard soundWanted != on else { return false }
            soundWanted = on
            return ready && _sound
        }
        if ask { postSound(on) }
        return true
    }

    private func postSound(_ on: Bool) {
        post("screen.audio", on ? ["on": true, "codec": "pcm"] : ["on": false])
    }

    public func secureAttention() {
        guard lock.withLock({ ready && !_watchOnly && !watchingDesk && endReason == nil }) else { return }
        post("screen.sas", [:])
    }

    /// A whole key tile again (after the app comes back).
    public func requestFullUpdate() {
        post("screen.key", [:])
    }

    /// Another picture quality while the session runs: Matgate changes its pace at once.
    public func setQuality(_ quality: Quality) {
        guard desk == nil else { return }
        post("screen.config", ["quality": .string(quality.rawValue)])
    }

    func post(_ op: String, _ data: [String: ScreenJSON], payload: [UInt8] = []) {
        if lock.withLock({ endReason != nil }) { return }
        channel.send(ScreenWire.encode(op, data, payload: payload))
    }

    // MARK: - Matgate's messages

    private func read() async {
        var reason = EndReason.remoteClosed(nil)
        var failure = ScreenError(.other, "MatGate ended the session.")
        do {
            while true {
                guard let message = try await channel.receive() else { break }
                lock.withLock { _received += Int64(message.count) }
                let decoded = try ScreenWire.decode(message)
                if decoded.op == "screen.ended" {
                    if let message = decoded.data.text("message") {
                        reason = .remoteClosed(message)
                        failure = ScreenError(.other, message)
                    } else if decoded.data.text("reason") == "taken" {
                        reason = .taken
                        failure = ScreenError(.other, "The session is now shown somewhere else.")
                    }
                    break
                }
                if desk != nil, decoded.op == DeskOps.denied {
                    // The other computer (or the server) said no before there was a picture: never tried again by itself.
                    let code = DeskScreen.deniedCode(decoded.data.text("reason") ?? DeskDeniedReasons.declined)
                    failure = ScreenError(.logonFailure, code)
                    reason = .authFailed(code)
                    break
                }
                if decoded.op == "screen.error" {
                    let message = decoded.data.text("message") ?? "MatGate could not open the session."
                    let cancelled = lock.withLock { authCancelled }
                    failure = ScreenError(cancelled ? .cancelled : .other, desk == nil ? message : DeskScreen.errorCode(message))
                    // The user cancelled the login: the session ends as closed by the user, as a cancelled connect does (endReason(for:)).
                    reason = Self.endReason(for: failure)
                    break
                }
                try handle(decoded)
            }
        } catch {
            if !lock.withLock({ closing }) {
                let detail = (error as? ScreenError)?.message ?? (error as? ProtocolError)?.message ?? "\(error)"
                reason = .network("The connection to MatGate broke (\(detail)).")
                failure = ScreenError(.network, "The connection to MatGate broke (\(detail)).")
            }
        }
        if lock.withLock({ closing }) {
            reason = .userClosed
        }
        finish(reason, failure)
        channel.close()
    }

    private func handle(_ message: ScreenMessage) throws {
        let data = message.data
        if desk != nil, message.op.hasPrefix(DeskOps.prefix) {
            handleDesk(message.op, data)
            return
        }
        switch message.op {
        case "screen.ready":
            let watchOnly = data.flag("watchOnly")
            // The first H.264 picture may have come before: its screen.monitor said the size, and a new one would make it black again.
            let resized = videoShown ? nil : TileDecoder.allocate(framebuffer, width: data.number("width"), height: data.number("height"))
            let (waiter, fitLater, sound): (CheckedContinuation<Void, Error>?, PixelSize?, Bool) = lock.withLock {
                _watchOnly = watchOnly
                _colours = data.number("colours")
                // An agent takes all of it and says nothing about it.
                _files = agent != nil || data.flag("clipFiles")
                _pictures = data.text("clipImage") ?? (agent != nil ? "png" : "none")
                _sound = agent != nil || data.flag("audio")
                _fetchSession = data.flag("clipFetch") ? data.text("session") ?? "" : ""
                ready = true
                let waiter = readyWaiter
                readyWaiter = nil
                let fitLater = pendingFit
                pendingFit = nil
                if let fitLater { fit = fitLater }
                return (waiter, fitLater, _sound && soundWanted)
            }
            if let resized { emit(.resized(resized)) }
            emit(.capabilities(lock.withLock { currentCapabilities }))
            if desk != nil { setDeskPhase(.open) }
            if agent != nil { agentReady(data, watchOnly: watchOnly) }
            waiter?.resume()
            if let fitLater { postFit(fitLater) }
            if sound { postSound(true) }
        case "screen.monitor":
            if let resized = TileDecoder.allocate(framebuffer, width: data.number("width"), height: data.number("height")) {
                emit(.resized(resized))
            }
            tellMonitors(data)
        case "screen.monitors":
            tellMonitors(data)
        case "screen.tiles":
            // Acknowledged whatever became of it: Matgate holds back once too many are unacknowledged.
            defer { post("screen.ack", ["seq": .int(data["seq"]?.integer ?? 0)]) }
            let outcome = try TileDecoder.apply(data, payload: message.payload, to: framebuffer)
            if let resized = outcome.resized { emit(.resized(resized)) }
        case "screen.video":
            // Acknowledged when it is decoded, and whatever became of it.
            defer { post("screen.ack", ["seq": .int(data["seq"]?.integer ?? 0)]) }
            let (width, height) = (data.number("width"), data.number("height"))
            if framebuffer.size.isEmpty, let resized = TileDecoder.allocate(framebuffer, width: width, height: height) { emit(.resized(resized)) }
            if video.decode(message.payload, width: width, height: height, into: framebuffer) == .shown {
                videoShown = true
            } else {
                askForKeyPicture()
            }
        case "screen.cursor":
            if agent != nil {
                emit(.cursor(AgentScreen.cursor(message.payload, hotX: data.number("x"), hotY: data.number("y"))))
            } else if data.text("format") == "rgba" {
                let (width, height) = (data.number("width"), data.number("height"))
                // width * height * 4 of two Int32 numbers can pass Int64 (C# wraps, Swift traps): only a product that fits is a picture.
                let (pixels, overflowed) = width.multipliedReportingOverflow(by: height)
                let (count, overflowed4) = pixels.multipliedReportingOverflow(by: 4)
                if width > 0, height > 0, !overflowed, !overflowed4, message.payload.count >= count {
                    emit(.cursor(CursorImage(hotX: data.number("x"), hotY: data.number("y"), width: width, height: height,
                                             rgba: Array(message.payload[0..<count]))))
                }
            } else {
                emit(.cursor(nil))
            }
        case "screen.pointer":
            if data.flag("server") {
                // The remote desktop moved the pointer itself.
                emit(.pointerMoved(x: data.number("x"), y: data.number("y")))
            } else {
                emit(.cursorHidden(data["visible"] == .bool(false) || data["visible"] == .int(0)))
            }
        case "screen.audio":
            if message.payload.count >= 4 {
                emit(.audio(pcm: message.payload, rate: 48000, channels: 2))
            }
        case "screen.status":
            emit(.status(data.text("state") ?? "", message: data.text("message")))
        case "screen.stats":
            emit(.stats(SessionStats(fps: data["fps"]?.number ?? 0, kbps: data["kbps"]?.number ?? 0, rttMs: data["rtt"]?.number,
                                     hostRttMs: data["hostRtt"]?.number, agentMs: data["agentMs"]?.number, encoder: data.text("encoder"),
                                     fpsLimit: data["fpsLimit"]?.number)))
        case "screen.clip":
            switch data.text("kind") {
            case "text": emit(.clipboardText(String(decoding: message.payload, as: UTF8.self)))
            case "image" where !message.payload.isEmpty: emit(.clipboardPicture(message.payload))
            case "files" where !lock.withLock({ _fetchSession.isEmpty }):
                let token = data.text("token") ?? ""
                emit(.clipboardFiles((data["files"]?.items ?? []).enumerated().map { index, item in
                    let file = item.fields ?? [:]
                    return RemoteClipFile(token: token, index: index, name: file.text("name") ?? "", size: file["size"]?.integer ?? -1,
                                          isDirectory: file.flag("folder"))
                }))
            default: break
            }
        case "screen.auth":
            answer(data)
        default:
            break
        }
    }

    /// The decoder needs a key picture; asked for again only when the one before had time to come.
    private func askForKeyPicture() {
        let now = ContinuousClock.now
        if let keyAsked, now - keyAsked < .milliseconds(400) { return }
        keyAsked = now
        post("screen.key", [:])
    }

    // Matgate asks for what is missing to sign in; the answer goes to Matgate (which signs in), never into the app's keychain.
    private func answer(_ data: [String: ScreenJSON]) {
        let need = Set((data["need"]?.items ?? []).compactMap { $0.text.flatMap(CredentialField.init(rawValue:)) })
        let request = CredentialRequest(need: need, userName: data.text("username") ?? "", domain: data.text("domain") ?? "",
                                        failed: data.flag("failed"))
        guard let host = lock.withLock({ self.host }) else { return }
        Task { [weak self] in
            let answer = await host.credentials(request)
            guard let self else { return }
            self.lock.withLock { self.authCancelled = answer == nil }
            if let answer {
                self.post("screen.auth", ["username": .string(answer.userName), "password": .string(answer.password), "domain": .string(answer.domain)])
            } else {
                self.post("screen.auth", ["cancel": true])
            }
        }
    }

    func emit(_ event: BackendEvent) {
        lock.withLock { host }?.event(event)
    }

    /// The end, once: `run` returns `reason`, a `connect` still waiting throws `failure`.
    func finish(_ reason: EndReason, _ failure: ScreenError) {
        let (waiter, waiters): (CheckedContinuation<Void, Error>?, [CheckedContinuation<EndReason, Never>]) = lock.withLock {
            if endReason != nil { return (nil, []) }
            endReason = reason
            if !ready { readyFailure = failure }
            let waiter = readyWaiter
            readyWaiter = nil
            let waiters = endWaiters
            endWaiters = []
            return (waiter, waiters)
        }
        waiter?.resume(throwing: failure)
        for waiter in waiters { waiter.resume(returning: reason) }
    }
}
