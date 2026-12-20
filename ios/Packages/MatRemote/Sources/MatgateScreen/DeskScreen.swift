import Foundation
import MatRemoteCore

// The desk mode of the screen backend (MatGate Desktop `MatgateScreen.Desk.cs`, Matgate's Mat.Remote.Contracts/Desk): a computer shown through a desk
// server (Desk-API v1, `/app/api/desk/<id>/screen`). The wire, the tiles, the pointer, the keys and the acknowledgements are the session on Matgate's
// own; a desk session adds the handshake before the first picture – `desk.hello` to the other computer, its `desk.auth` (is a password needed?), the
// user's `desk.password`, then the question at that computer, then `desk.accepted` or `desk.denied` – and the modes "view" / "control" (feature
// "viewmode": the hello names the wish, `desk.mode` tells the one that counts, `desk.requestControl` asks the person there). No resize, quality or
// clipboard: MatGate Desktop sends none of them to a desk either.

/// The names of the Desk-API (Matgate `DeskOps`).
public enum DeskOps {
    public static let hello = "desk.hello"
    public static let password = "desk.password"
    public static let requestControl = "desk.requestControl"
    public static let auth = "desk.auth"
    public static let accepted = "desk.accepted"
    public static let denied = "desk.denied"
    public static let mode = "desk.mode"
    public static let prefix = "desk."
}

public enum DeskModes {
    public static let view = "view"
    public static let control = "control"

    /// Anything but "view" is control (Matgate `DeskModes.Normalize`).
    public static func normalize(_ mode: String?) -> String { mode?.lowercased() == view ? view : control }
}

public enum DeskDeniedReasons {
    public static let password = "password"
    public static let declined = "declined"
    public static let busy = "busy"
    public static let gone = "gone"
    public static let timeout = "timeout"
    public static let viewUnsupported = "view_unsupported"
}

public enum DeskModeReasons {
    public static let start = "start"
    public static let granted = "granted"
    public static let revoked = "revoked"
    public static let declined = "declined"
    public static let timeout = "timeout"
    public static let unsupported = "unsupported"
    public static let notAllowed = "notallowed"
}

/// Where a desk session is on its way to the picture (MatGate Desktop `DeskPhase`).
public enum DeskPhase: String, Sendable {
    case connecting, greeting, password, waiting, opening, open
}

/// What a desk session is: the session id of the handshake ("d" + 32 hex digits), the mode wished for and whether the server knows modes at all.
public struct DeskOptions: Sendable, Equatable {
    public var session: String
    public var wantedMode: String
    /// The server lists the feature "viewmode": the hello names the wish, `desk.mode` counts. Without it the session is always "control".
    public var modeAware: Bool

    public init(session: String = DeskOptions.newSession(), wantedMode: String = DeskModes.control, modeAware: Bool) {
        self.session = session
        self.wantedMode = DeskModes.normalize(wantedMode)
        self.modeAware = modeAware
    }

    public static func newSession() -> String {
        "d" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }
}

/// The words of a desk session travel as codes (the engine has no languages): the app says them in the person's language.
public enum DeskScreen {
    /// The status events: `.status(phaseEvent, message: <DeskPhase>)` and `.status(modeEvent, message: "<mode>:<reason>")`.
    public static let phaseEvent = "desk.phase"
    public static let modeEvent = "desk.mode"
    /// An end reason (`.authFailed`) / `ScreenError` message: "desk.denied.<reason>", "desk.error.<what>".
    public static let deniedPrefix = "desk.denied."
    public static let errorPrefix = "desk.error."

    public static func deniedCode(_ reason: String) -> String { deniedPrefix + reason }

    /// What the server says when the other computer goes away or cannot share (its English words, Matgate's DeskRelay), as a code; other words stay.
    public static func errorCode(_ message: String) -> String {
        switch message {
        case "The connection to the host was lost.": return deniedPrefix + DeskDeniedReasons.gone
        case "This host does not share its screen.": return errorPrefix + "noscreen"
        case "Cancelled.": return errorPrefix + "cancelled"
        default: return message
        }
    }

    /// `/app/api/desk/<id>/screen?session=…&picture=tiles&fitWidth=…&fitHeight=…` on wss (https) or ws.
    public static func screenURL(server: URL, deskId: String, session: String, fit: PixelSize) -> URL {
        var base = server.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        let digits = deskId.filter(\.isNumber)
        var components = URLComponents(string: base + "/app/api/desk/" + digits + "/screen")!
        components.queryItems = [
            URLQueryItem(name: "session", value: session),
            URLQueryItem(name: "picture", value: "tiles"),
            URLQueryItem(name: "fitWidth", value: String(max(0, fit.width))),
            URLQueryItem(name: "fitHeight", value: String(max(0, fit.height))),
        ]
        components.scheme = components.scheme?.lowercased() == "https" ? "wss" : "ws"
        return components.url!
    }

    /// Watching: nothing reaches the other computer. Controlling: keys, pointer, Ctrl+Alt+Del. Never resize, quality or clipboard.
    public static func capabilities(watching: Bool) -> BackendCapabilities {
        watching ? [.watchOnly] : [.secureAttention]
    }
}

extension MatgateScreenBackend {
    /// A session with the computer `deskId` (nine digits) on the desk server `server`, signed in with the device token of the app "thixdesk".
    public convenience init(deskServer server: URL, deskId: String, token: String, options: DeskOptions, fit: PixelSize) {
        let url = DeskScreen.screenURL(server: server, deskId: deskId, session: options.session, fit: fit)
        self.init(url: url, channel: WebSocketChannel(url: url, token: token), fit: fit, desk: options)
    }

    /// The mode the session is in ("view" / "control"); nil: no desk session.
    public var deskModeNow: String? { desk == nil ? nil : lock.withLock { deskMode } }

    /// The session watches and may ask for control: the server knows the modes and no request waits for its answer.
    public var canRequestControl: Bool {
        guard let desk, desk.modeAware else { return false }
        return lock.withLock { deskMode == DeskModes.view && !deskControlAsked }
    }

    /// "Steuerung anfordern": the person at the other computer is asked; the answer comes as `desk.mode` (`DeskScreen.modeEvent`). False when there
    /// is nothing to ask for.
    @discardableResult
    public func requestControl() -> Bool {
        guard let desk, canRequestControl else { return false }
        lock.withLock { deskControlAsked = true }
        post(DeskOps.requestControl, ["session": .string(desk.session)])
        return true
    }

    func startDesk() {
        guard let desk else { return }
        setDeskPhase(.greeting)
        // A server that knows the modes gets the wish; an older one the hello it always got.
        var hello: [String: ScreenJSON] = ["session": .string(desk.session)]
        if desk.modeAware { hello["mode"] = .string(desk.wantedMode) }
        post(DeskOps.hello, hello)
    }

    func setDeskPhase(_ phase: DeskPhase) {
        lock.withLock { deskPhase = phase }
        emit(.status(DeskScreen.phaseEvent, message: phase.rawValue))
    }

    func handleDesk(_ op: String, _ data: [String: ScreenJSON]) {
        guard let desk else { return }
        switch op {
        case DeskOps.accepted:
            if desk.modeAware {
                // At most what was asked for: the host may give less, never more.
                let given = DeskModes.normalize(data.text("mode") ?? desk.wantedMode)
                changeMode(desk.wantedMode == DeskModes.view ? DeskModes.view : given, reason: DeskModeReasons.start)
            }
            setDeskPhase(.opening)
        case DeskOps.mode:
            guard desk.modeAware else { return }
            let reason = data.text("reason") ?? DeskModeReasons.start
            var mode = DeskModes.normalize(data.text("mode"))
            // Control only ever comes as the answer "granted" (or as the start of a session that asked for it); anything else is not believed.
            if mode == DeskModes.control && reason != DeskModeReasons.granted
                && !(reason == DeskModeReasons.start && desk.wantedMode == DeskModes.control) {
                mode = DeskModes.view
            }
            if reason != DeskModeReasons.start {
                lock.withLock { deskControlAsked = false }
            }
            changeMode(mode, reason: reason)
        case DeskOps.auth:
            answerDeskAuth(data)
        default:
            break
        }
    }

    private func changeMode(_ mode: String, reason: String) {
        lock.withLock {
            deskMode = mode
            if mode == DeskModes.control { deskControlAsked = false }
        }
        emit(.status(DeskScreen.modeEvent, message: mode + ":" + reason))
        emit(.capabilities(lock.withLock { currentCapabilities }))
    }

    // The other computer says whether it wants the password; after a wrong one it asks again (attemptsLeft). The question to the person there
    // is never told: its answer is desk.accepted or desk.denied.
    private func answerDeskAuth(_ data: [String: ScreenJSON]) {
        guard let desk else { return }
        guard data.flag("passwordRequired") else {
            setDeskPhase(.waiting)
            return
        }
        let failed: Bool = lock.withLock {
            let before = deskAskedBefore
            deskAskedBefore = true
            return before
        }
        setDeskPhase(.password)
        guard let host = lock.withLock({ self.host }) else { return }
        let request = CredentialRequest(need: [.password], failed: failed)
        Task { [weak self] in
            let answer = await host.credentials(request)
            guard let self else { return }
            guard let answer else {
                self.finish(.userClosed, ScreenError(.cancelled, "The password was not given."))
                self.channel.close()
                return
            }
            self.setDeskPhase(.waiting)
            self.post(DeskOps.password, ["session": .string(desk.session), "password": .string(answer.password)])
        }
    }
}
