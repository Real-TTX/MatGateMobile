import Foundation
import MatRemoteCore

// Matgate Mat.Remote/RdpBackend.cs: RDP for a screen session – MatGate's own RDP client plus what a viewer needs around it: asking for a password
// when the server wants one, the clipboard (text in both directions, pictures and files to the remote desktop), sound (when the session wants it),
// and a desktop that follows the size of the viewer's window (DisplayControl). Pictures and files copied over there are later (docs/MATGATE.md, Deferred).
public final class RdpBackend: ScreenBackend, @unchecked Sendable {
    /// Where to connect and with what (C#: ScreenTarget + RdpOptions). Empty user name or password = none given (the host is asked).
    public struct Target: Sendable {
        public var host: String
        public var port: Int
        /// "user", "DOMAIN\user" or "user@domain"; a separate `domain` wins over one written into the name.
        public var userName: String
        public var password: String
        public var domain: String
        /// Windows' keyboard layout id (KLID), e.g. 0x407 German.
        public var keyboardLayout: UInt32
        /// "fast" asks for 16 bits a pixel and fewer looks (performance flags 0x6F); the others 32 bits.
        public var quality: Quality
        /// "auto" (the viewer's size, resized live through DisplayControl), "native" (as the server likes) or "WxH".
        public var resolution: String
        /// True: every certificate is accepted without asking (connections imported with ignoreCertificate). False: the host decides
        /// (`ScreenHost.trust`, trust on first use).
        public var ignoreCertificate: Bool
        /// The name the server sees for this device.
        public var clientName: String
        /// Whether the remote desktop sends its sound (rdpsnd).
        public var sound: Bool

        public init(host: String, port: Int = 3389, userName: String = "", password: String = "", domain: String = "",
                    keyboardLayout: UInt32 = 0x407, quality: Quality = .auto, resolution: String = "auto",
                    ignoreCertificate: Bool = false, clientName: String = "MatGate", sound: Bool = false) {
            self.host = host; self.port = port; self.userName = userName; self.password = password; self.domain = domain
            self.keyboardLayout = keyboardLayout; self.quality = quality; self.resolution = resolution
            self.ignoreCertificate = ignoreCertificate; self.clientName = clientName; self.sound = sound
        }
    }

    /// How often the host is asked again after a refused sign-in (the C#'s `attempt < 3`).
    static let maxLogonRetries = 3
    static let textFormat = ClipboardFormats.unicodeText
    /// The most the remote side gets of a file with one request (C#: 4 MB).
    static let maxFilePiece = 4 * 1024 * 1024

    public let name = "rdp"
    public let framebuffer = Framebuffer()
    private let target: Target
    private let initialSize: PixelSize
    private let connectTimeout: Duration
    private let connector: RdpConnector?
    private let lock = NSLock()
    private weak var host: ScreenHost?
    /// What the client calls (it keeps its handler weakly): goes on to the backend, which it does not keep alive.
    private var handler: Handler!

    private var client: RdpClient?
    private var connecting: RdpClient?
    private var clipboard: ClipboardChannel?
    private var display: DisplayControlChannel?
    private var sound: SoundChannel?
    private var keysDown: Set<Int> = []
    private var buttonsDown = 0
    private var userClosed = false
    private var cursorHidden = false
    private var toldCapabilities: BackendCapabilities?
    /// Certificates the host trusted while this backend connects: a second connection (the sign-in asked again) does not ask again.
    private var trustedNow: Set<String> = []

    // What the viewer put on the clipboard.
    private enum Local {
        case nothing
        case text(String)
        /// A Windows bitmap (CF_DIB).
        case picture([UInt8])
        case files([ClipboardFile])

        var format: ClipFormat? {
            switch self {
            case .nothing: return nil
            case .text: return ClipFormat(RdpBackend.textFormat)
            case .picture: return ClipFormat(ClipboardFormats.dib)
            case .files: return ClipFormat(FileGroupDescriptor.defaultFormatId, FileGroupDescriptor.formatName)
            }
        }

        /// The data of a format the remote desktop asks for; nil: not what is announced.
        func data(_ format: UInt32) -> [UInt8]? {
            guard format == self.format?.id else { return nil }
            switch self {
            case .nothing: return nil
            case .text(let text): return ClipboardText.encode(text)
            case .picture(let dib): return dib
            case .files(let files): return try? FileGroupDescriptor.encode(files.map { ClipFile(name: $0.name, size: Int64($0.data.count)) })
            }
        }
    }

    private var local = Local.nothing

    // What was copied over there: the format its file list goes by, which copying it was, and the pieces of files that are on their way here.
    private var fileListFormat: UInt32 = 0
    private var remoteToken = ""
    private var pieces: [UInt32: CheckedContinuation<[UInt8]?, Never>] = [:]
    private var lastStream: UInt32 = 0
    private var ended = false
    private var pastePending = false
    private var requestedFormat: UInt32 = 0

    // The size the viewer wants, and how far the server is with it.
    private var wantWidth = 0
    private var wantHeight = 0
    private var askedWidth = 0
    private var askedHeight = 0
    private var lastLayout: ContinuousClock.Instant?
    private var resizedAt: ContinuousClock.Instant?
    private var reactivating = false
    private var settled = false

    /// `initialSize`: the viewer's size in desktop pixels (used when `resolution` is "auto"; else 1280×800 or the WxH asked for).
    /// `connector`: how the connection is made (tests); nil = NetworkTransport.
    public init(target: Target, initialSize: PixelSize, connectTimeout: Duration = .seconds(10), connector: RdpConnector? = nil) {
        self.target = target
        self.initialSize = initialSize
        self.connectTimeout = connectTimeout
        self.connector = connector
        handler = Handler(self)
    }

    /// The desktop follows the viewer's window (DisplayControl) only with the resolution "auto".
    private var followsViewer: Bool { target.resolution.lowercased() == "auto" }

    public var capabilities: BackendCapabilities {
        var capabilities: BackendCapabilities = [.clipboardText, .clipboardFiles, .clipboardPictures, .secureAttention, .sound]
        if followsViewer, lock.withLock({ display })?.isReady == true { capabilities.insert(.canResize) }
        return capabilities
    }

    /// Bytes that came from the server.
    public var bytesReceived: Int64 { currentClient?.bytesReceived ?? 0 }

    /// Bits a pixel the server settled on; 0 before the connection stands.
    public var colorDepth: Int { currentClient?.colorDepth ?? 0 }

    private var currentClient: RdpClient? { lock.withLock { client } }

    public func traffic() async -> Traffic? {
        await currentClient?.traffic()
    }

    /// The size asked for when connecting: the viewer's ("auto"), the one written ("WxH") or 1280 × 800 ("native", or nothing usable).
    var desktopSize: PixelSize {
        func clamped(_ width: Int, _ height: Int) -> PixelSize {
            PixelSize(width: min(max(width, 200), 8192), height: min(max(height, 200), 8192))
        }
        let resolution = target.resolution.lowercased()
        if resolution == "auto" {
            return initialSize.isEmpty ? PixelSize(width: 1280, height: 800) : clamped(initialSize.width, initialSize.height)
        }
        let parts = resolution.split(separator: "x")
        if parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]), width > 0, height > 0 {
            return clamped(width, height)
        }
        return PixelSize(width: 1280, height: 800)
    }

    public func connect(host: ScreenHost) async throws {
        lock.withLock {
            self.host = host
            // A certificate trusted "once" counts for this sign-in only (its second connection when the password is asked again), not for a
            // later connect of the same backend.
            trustedNow.removeAll()
        }
        var userName = target.userName
        var password = target.password
        var domain = target.domain
        let size = desktopSize
        // Colours and looks are asked for once, here: the fastest response wants 16 bits and no wallpaper, animations or smoothed fonts – less
        // for the server to draw and to send.
        let fewer = target.quality == .fast
        var refused = false
        if password.isEmpty {
            // Nothing stored: ask before connecting, so the session signs in by itself – instead of the server's own sign-in screen, or a server
            // that wants the password up front refusing outright.
            guard let first = await host.credentials(CredentialRequest(need: [.username, .password, .domain], userName: userName, domain: domain,
                                                                       failed: false)) else {
                throw ScreenError(.cancelled, "The login was cancelled.")
            }
            userName = first.userName
            password = first.password
            domain = first.domain
        }

        var attempt = 0
        while true {
            if lock.withLock({ userClosed }) { throw ScreenError(.cancelled, "The connection was cancelled.") }
            let clipboard = ClipboardChannel()
            let display = DisplayControlChannel()
            let dynamic = DynamicChannels()
            try? dynamic.register(display)
            var options = RdpOptions(host: target.host)
            options.port = target.port > 0 ? target.port : 3389
            options.userName = userName
            options.password = password
            options.domain = domain
            options.width = size.width
            options.height = size.height
            options.keyboardLayout = target.keyboardLayout
            options.ignoreCertificate = target.ignoreCertificate
            options.certificateCheck = { [weak self, weak host] info in
                guard let self, let host else { return false }
                if self.lock.withLock({ self.trustedNow.contains(info.sha256) }) { return true }
                let accepted = await host.trust(info) != .reject
                if accepted { self.lock.withLock { _ = self.trustedNow.insert(info.sha256) } }
                return accepted
            }
            options.clientName = target.clientName
            options.connectTimeout = connectTimeout
            options.sound = target.sound
            options.colorDepth = fewer ? 16 : 32
            options.performanceFlags = fewer ? 0x6F : 0x180
            options.connector = connector
            let client = RdpClient(options: options, handler: handler, framebuffer: framebuffer, log: { [weak host] message in
                host?.event(.log(message))
            })
            try? client.addChannel(clipboard)
            try? client.addChannel(dynamic)
            let sound: SoundChannel? = target.sound ? SoundChannel() : nil
            if let sound {
                sound.onSamples = { [weak self] pcm, rate, channels in
                    self?.lock.withLock({ self?.host })?.event(.audio(pcm: pcm, rate: rate, channels: channels))
                }
                try? client.addChannel(sound)
            }
            // Windows only sends sound to a client that also has the device channel – with no devices on it.
            if let devices = try? RdpdrChannel(computerName: target.clientName.isEmpty ? RdpdrChannel.defaultComputerName : target.clientName) {
                try? client.addChannel(devices)
            }
            wire(clipboard)
            lock.withLock {
                self.connecting = client
                self.clipboard = clipboard
                self.display = display
                self.sound = sound
            }
            do {
                try await client.connect()
                let closedMeanwhile: Bool = lock.withLock {
                    self.client = client
                    self.connecting = nil
                    return userClosed
                }
                if closedMeanwhile {
                    // Closed while the sign-in finished: the connection goes, and so do the channels (a dynamic channel the server opened
                    // meanwhile keeps its manager alive until it hears `closed()`) – also when nobody calls `run`.
                    client.abort()
                    await client.dispose()
                }
                break
            } catch let error as RdpError where error.isLogonFailure && attempt < Self.maxLogonRetries {
                await client.dispose()
                lock.withLock { self.connecting = nil }
                // The server wants a user name and password before it shows anything, or refused the ones it got. (C#: "failed" only from the
                // second time on; here also the first time when a password was given – it was refused.)
                guard let answer = await host.credentials(CredentialRequest(need: [.username, .password, .domain], userName: userName,
                                                                            domain: domain, failed: refused || !password.isEmpty)) else {
                    throw ScreenError(.cancelled, "The login was cancelled.")
                }
                userName = answer.userName
                password = answer.password
                domain = answer.domain
                refused = true
                attempt += 1
            } catch let error as RdpError {
                await client.dispose()
                lock.withLock { self.connecting = nil }
                throw lock.withLock({ userClosed }) ? ScreenError(.cancelled, "The connection was cancelled.") : error.screenError
            } catch {
                await client.dispose()
                lock.withLock { self.connecting = nil }
                throw ScreenError(.other, "\(error)")
            }
        }

        host.event(.resized(framebuffer.size))
        let capabilities = self.capabilities
        lock.withLock { toldCapabilities = capabilities }
        host.event(.capabilities(capabilities))
    }

    public func run() async -> EndReason {
        guard let client = currentClient else { return .error("The RDP session was not connected.") }
        let following = Task.detached { [weak self] in await self?.followSize(client) }
        let outcome: EndReason
        do {
            let end = try await client.run()
            if lock.withLock({ userClosed }) {
                outcome = .userClosed
            } else if client.endCode == RdpErrorInfo.takenOver {
                outcome = .taken
            } else if let reason = client.endReason {
                outcome = .remoteClosed(reason)
            } else if case let .networkFailure(message) = end {
                outcome = .network(message)
            } else {
                outcome = .remoteClosed(nil)
            }
        } catch let error as RdpError {
            outcome = lock.withLock({ userClosed }) ? .userClosed : .error(error.message)
        } catch {
            outcome = lock.withLock({ userClosed }) ? .userClosed : .error("\(error)")
        }
        following.cancel()
        dropPieces()
        await client.dispose()
        return outcome
    }

    public func close() {
        let (client, connecting): (RdpClient?, RdpClient?) = lock.withLock {
            userClosed = true
            return (self.client, self.connecting)
        }
        connecting?.abort()
        dropPieces()
        if let client {
            client.disconnect()
            Task { await client.dispose() }
        }
    }

    // ---- the picture and the pointer, from the client ---------------------------------------------------------------------------------------

    fileprivate func resized(width: Int, height: Int) {
        let host: ScreenHost? = lock.withLock {
            resizedAt = ContinuousClock.now
            // Whatever the server made of the size asked for is what it is: no asking again for the same.
            settled = true
            return self.host
        }
        host?.event(.resized(PixelSize(width: width, height: height)))
    }

    fileprivate func cursor(_ image: CursorImage?) {
        let (host, wasHidden): (ScreenHost?, Bool) = lock.withLock {
            defer { cursorHidden = false }
            return (self.host, cursorHidden)
        }
        if wasHidden { host?.event(.cursorHidden(false)) }
        host?.event(.cursor(image))
    }

    fileprivate func hideCursor() {
        let host: ScreenHost? = lock.withLock {
            cursorHidden = true
            return self.host
        }
        host?.event(.cursorHidden(true))
    }

    /// The session's pointer moved without this viewer's mouse (a program set it, or somebody steers the session another way): only where it
    /// is – whether it shows is what the session said last.
    fileprivate func pointerMoved(x: Int, y: Int) {
        lock.withLock({ host })?.event(.pointerMoved(x: x, y: y))
    }

    // ---- the size of the viewer's window ----------------------------------------------------------------------------------------------------

    public func resize(to size: PixelSize) {
        lock.withLock {
            if size.width != wantWidth || size.height != wantHeight {
                wantWidth = size.width
                wantHeight = size.height
                settled = false
            }
        }
    }

    // A resize is a round trip: the server takes the layout, deactivates the session and brings it back in the new size. One request at a time
    // – a second one in the middle leaves some servers hanging – and asked again after three seconds when nothing started (xrdp drops requests
    // while a login is still running).
    private func followSize(_ client: RdpClient) async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled { return }

            // The capabilities change once DisplayControl opened (canResize): the viewer hears it.
            let capabilities = self.capabilities
            let (tell, host): (Bool, ScreenHost?) = lock.withLock {
                defer { toldCapabilities = capabilities }
                return (toldCapabilities != capabilities, self.host)
            }
            if tell { host?.event(.capabilities(capabilities)) }

            let active = client.isActive
            let (width, height) = (client.width, client.height)
            let now = ContinuousClock.now
            let ask: (DisplayControlChannel, Int, Int)? = lock.withLock {
                if !active {
                    reactivating = true
                }

                guard let display, display.isReady, wantWidth > 0, !settled, followsViewer, width != wantWidth || height != wantHeight else {
                    return nil
                }

                let inFlight = askedWidth > 0 && (width != askedWidth || height != askedHeight)
                    && lastLayout.map { now - $0 < (reactivating ? .seconds(30) : .seconds(3)) } == true
                if !inFlight && active && lastLayout.map({ now - $0 > .milliseconds(400) }) != false
                    && resizedAt.map({ now - $0 > .milliseconds(600) }) != false {
                    askedWidth = wantWidth
                    askedHeight = wantHeight
                    lastLayout = now
                    reactivating = false
                    return (display, wantWidth, wantHeight)
                }
                return nil
            }
            if let ask {
                ask.0.setSize(width: ask.1, height: ask.2)
            }
        }
    }

    // ---- mouse and keyboard -----------------------------------------------------------------------------------------------------------------

    public func send(_ input: RemoteInput) {
        guard let client = currentClient else { return }
        switch input {
        case let .move(x, y):
            client.mouseMove(x: x, y: y)
        case let .button(button, down):
            let which = button.rawValue
            if which < 0 || which > 4 { return }
            client.mouseButton(which, down: down)
            lock.withLock { buttonsDown = down ? buttonsDown | (1 << which) : buttonsDown & ~(1 << which) }
        case let .wheel(dy, dx):
            client.mouseWheel(dy, horizontal: false)
            client.mouseWheel(dx, horizontal: true)
        case let .key(scancode, extended, _, down, _):
            key(client, Int(scancode), extended: extended, down: down)
        case let .text(text):
            // Text from a phone's keyboard. With Ctrl, Alt or the Windows key held (the key bar), a letter is a shortcut and has to arrive as the
            // key it sits on – a character alone is none. RDP's Unicode events carry UTF-16 units: a character beyond them goes as its two halves.
            let shortcut = shortcutHeld()
            for unit in text.utf16 {
                if shortcut, let scancode = keyOf(unit) {
                    client.key(scancode, extended: false, down: true)
                    client.key(scancode, extended: false, down: false)
                } else {
                    client.unicode(unit)
                }
            }
        case .releaseAll:
            // Nothing may stay down when the viewer looks away.
            let (keys, buttons): ([Int], Int) = lock.withLock {
                defer {
                    keysDown.removeAll()
                    buttonsDown = 0
                }
                return (Array(keysDown), buttonsDown)
            }
            for key in keys {
                client.key(key & 0xFF, extended: key & 0x100 != 0, down: false)
            }
            for which in 0..<5 where buttons & (1 << which) != 0 {
                client.mouseButton(which, down: false)
            }
        }
    }

    private func shortcutHeld() -> Bool {
        lock.withLock {
            // Ctrl on either side, the left Alt (the right one is AltGr and types characters), a Windows key.
            keysDown.contains(0x1D) || keysDown.contains(0x11D) || keysDown.contains(0x38) || keysDown.contains(0x15B) || keysDown.contains(0x15C)
        }
    }

    /// Where a letter or digit sits on the keyboard the server was told this session has.
    func keyOf(_ unit: UInt16) -> Int? {
        let rows = Array("qwertyuiop    asdfghjkl     zxcvbnm")
        guard unit < 0x80 else { return nil }
        var letter = Character(Unicode.Scalar(UInt8(unit)))
        if letter >= "A" && letter <= "Z" {
            letter = Character(letter.lowercased())
        }
        let layout = target.keyboardLayout & 0xFFFF
        if [0x0407, 0x0807, 0x100C, 0x040E].contains(layout) {
            // QWERTZ: Y and Z have changed places.
            letter = letter == "y" ? "z" : letter == "z" ? "y" : letter
        } else if layout == 0x040C || layout == 0x080C {
            // AZERTY.
            switch letter {
            case "a": letter = "q"
            case "q": letter = "a"
            case "z": letter = "w"
            case "w": letter = "z"
            case "m": letter = ";"
            default: break
            }
            if letter.isASCII && letter.isNumber {
                return nil
            }
        }

        if letter == ";" {
            return 0x27
        }

        if let digit = letter.wholeNumberValue, letter.isASCII {
            return digit == 0 ? 0x0B : 0x02 + (digit - 1)
        }

        guard letter >= "a" && letter <= "z", let at = rows.firstIndex(of: letter) else { return nil }
        return 0x10 + at
    }

    private func key(_ client: RdpClient, _ scancode: Int, extended: Bool, down: Bool) {
        if scancode <= 0 || scancode > 0xFF {
            return
        }

        let key = scancode | (extended ? 0x100 : 0)
        lock.withLock {
            if down {
                keysDown.insert(key)
            } else {
                keysDown.remove(key)
            }
        }

        client.key(scancode, extended: extended, down: down)
    }

    /// Ctrl+Alt+Del inside the session: the session's own secure attention (lock, task manager, sign out).
    public func secureAttention() {
        guard let client = currentClient else { return }
        key(client, 0x1D, extended: false, down: true)
        key(client, 0x38, extended: false, down: true)
        key(client, 0x53, extended: true, down: true)
        key(client, 0x53, extended: true, down: false)
        key(client, 0x38, extended: false, down: false)
        key(client, 0x1D, extended: false, down: false)
    }

    // ---- the clipboard ----------------------------------------------------------------------------------------------------------------------

    private func wire(_ clipboard: ClipboardChannel) {
        clipboard.onReady = { [weak self] in self?.announce() }
        clipboard.onRemoteFormats = { [weak self] formats in self?.remoteCopied(formats) }
        clipboard.onFormatsAcknowledged = { [weak self] accepted in self?.acknowledged(accepted) }
        clipboard.onDataRequested = { [weak self] format in self?.remotePastes(format) }
        clipboard.onDataReceived = { [weak self] data in self?.remoteData(data) }
        clipboard.onFileContentsRequested = { [weak self] request in try self?.remoteReads(request) }
        clipboard.onFileContentsReceived = { [weak self] stream, data in self?.arrived(stream, data) }
    }

    /// Tells the remote desktop what this side has on its clipboard.
    private func announce() {
        let (clipboard, formats): (ClipboardChannel?, [ClipFormat]) = lock.withLock {
            (self.clipboard, local.format.map { [$0] } ?? [])
        }
        do {
            try clipboard?.announceFormats(formats)
        } catch {
            lock.withLock({ host })?.event(.log("cliprdr: announcing the formats failed: \(error)"))
        }
    }

    /// Something was copied on the remote desktop: fetch it right away, so the viewer has it when pasting. Text or a picture first: many programs
    /// (Outlook, browsers, editors) offer a file list next to what was really copied; a file list alone is what Explorer copies.
    private func remoteCopied(_ formats: [ClipFormat]) {
        let files = FileGroupDescriptor.findFormat(formats) ?? 0
        let wanted = formats.contains { $0.id == Self.textFormat } ? Self.textFormat
            : formats.contains { $0.id == ClipboardFormats.dib } ? ClipboardFormats.dib : files
        if RdpClient.tracing {
            lock.withLock({ host })?.event(.log("trace: cliprdr: the remote side copied " + formats.map { "\($0.id) \($0.name ?? "")" }.joined(separator: ", ")))
        }
        let clipboard: ClipboardChannel? = lock.withLock {
            // The remote side owns the clipboard now.
            local = .nothing
            fileListFormat = files
            remoteToken = ""
            requestedFormat = wanted
            return self.clipboard
        }

        if wanted != 0 {
            clipboard?.requestData(wanted)
        }
    }

    private func acknowledged(_ accepted: Bool) {
        let (paste, announced, host): (Bool, Bool, ScreenHost?) = lock.withLock {
            defer { pastePending = false }
            return (pastePending, local.format != nil, self.host)
        }

        if !announced {
            // The answer to the empty list every session starts with: nothing the viewer is waiting for.
            return
        }

        if !accepted {
            host?.event(.status("clipfailed", message: nil))
            return
        }

        if paste, let client = currentClient {
            // Ctrl+V where the remote desktop has its focus; it then asks for the data.
            client.key(0x1D, extended: false, down: true)
            client.key(0x2F, extended: false, down: true)
            client.key(0x2F, extended: false, down: false)
            client.key(0x1D, extended: false, down: false)
        }
    }

    /// The remote desktop pastes: it asks for what this side announced.
    private func remotePastes(_ format: UInt32) {
        let (clipboard, data): (ClipboardChannel?, [UInt8]?) = lock.withLock {
            (self.clipboard, local.data(format))
        }
        clipboard?.sendData(data)
    }

    /// The remote desktop reads a file this side offered (Explorer copying it in): its size, or a piece of it.
    private func remoteReads(_ request: FileContentsRequest) throws {
        let (clipboard, data): (ClipboardChannel?, Data?) = lock.withLock {
            guard case .files(let files) = local, files.indices.contains(request.index) else { return (self.clipboard, nil) }
            return (self.clipboard, files[request.index].data)
        }
        guard let clipboard else { return }
        guard let data else {
            clipboard.sendFileContents(request.streamId, nil)
            return
        }
        if request.isSizeRequest {
            try clipboard.sendFileSize(request.streamId, Int64(data.count))
        } else {
            clipboard.sendFileContents(request.streamId, Self.piece(of: data, offset: request.offset, count: request.count))
        }
    }

    /// The bytes asked for, fewer where the file ends (nothing beyond it).
    static func piece(of data: Data, offset: Int64, count: Int) -> [UInt8] {
        guard offset >= 0, offset < Int64(data.count), count > 0 else { return [] }
        let from = data.startIndex + Int(offset)
        return [UInt8](data[from..<min(data.endIndex, from + min(count, maxFilePiece))])
    }

    private func remoteData(_ data: [UInt8]?) {
        let (format, files, host) = lock.withLock { (requestedFormat, fileListFormat, self.host) }
        if RdpClient.tracing {
            host?.event(.log("trace: cliprdr: data for format \(format): \(data.map { "\($0.count) bytes" } ?? "none")"))
        }
        guard let data else { return }
        if format == Self.textFormat {
            host?.event(.clipboardText(ClipboardText.decode(data)))
        } else if format == ClipboardFormats.dib {
            if let picture = DeviceIndependentBitmap.toBmp(data) { host?.event(.clipboardPicture(picture)) }
        } else if files != 0, format == files, let list = FileGroupDescriptor.decode(data), !list.isEmpty, list.count <= Self.maxRemoteFiles {
            let token = UUID().uuidString
            lock.withLock { remoteToken = token }
            host?.event(.clipboardFiles(list.enumerated().map {
                RemoteClipFile(token: token, index: $0.offset, name: $0.element.name, size: $0.element.size, isDirectory: $0.element.isDirectory)
            }))
        }
    }

    static let maxRemoteFiles = 10_000
    /// How much of a file is asked for at once (C#: ReadChunk), and how long one piece may take.
    static let fetchPiece = 256 * 1024
    static let fetchTimeout: Duration = .seconds(60)

    /// A file copied over there, piece by piece. Something else copied meanwhile: the remote desktop refuses the next piece.
    public func fetchFile(_ file: RemoteClipFile, to url: URL) async throws {
        let clipboard: ClipboardChannel? = lock.withLock { client != nil && !remoteToken.isEmpty && remoteToken == file.token ? self.clipboard : nil }
        guard let clipboard, !file.isDirectory else { throw ScreenError.fileGone }
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw ScreenError(.other, "The file could not be written.") }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var offset: Int64 = 0
        while file.size < 0 || offset < file.size {
            try Task.checkCancellation()
            let count = file.size < 0 ? Self.fetchPiece : Int(min(Int64(Self.fetchPiece), file.size - offset))
            guard let data = await remotePiece(clipboard, index: file.index, offset: offset, count: count) else {
                try Task.checkCancellation()
                throw ScreenError.fileGone
            }
            try handle.write(contentsOf: data)
            offset += Int64(data.count)
            // Shorter than asked for: the file ends here. One whose size was said and that ends before it is not whole.
            if data.count < count {
                if file.size >= 0 { throw ScreenError.fileGone }
                break
            }
        }
    }

    /// nil: refused, too late, or the session is over.
    private func remotePiece(_ clipboard: ClipboardChannel, index: Int, offset: Int64, count: Int) async -> [UInt8]? {
        let stream: UInt32 = lock.withLock {
            lastStream &+= 1
            return lastStream
        }
        let late = Task { [weak self] in
            try? await Task.sleep(for: Self.fetchTimeout)
            if !Task.isCancelled { self?.arrived(stream, nil) }
        }
        defer { late.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<[UInt8]?, Never>) in
                let waits: Bool = lock.withLock {
                    guard !ended, !Task.isCancelled else { return false }
                    pieces[stream] = continuation
                    return true
                }
                guard waits else { return continuation.resume(returning: nil) }
                do {
                    try clipboard.requestFileRange(stream, index: index, offset: offset, count: count)
                } catch {
                    arrived(stream, nil)
                }
            }
        } onCancel: {
            arrived(stream, nil)
        }
    }

    private func arrived(_ stream: UInt32, _ data: [UInt8]?) {
        lock.withLock { pieces.removeValue(forKey: stream) }?.resume(returning: data)
    }

    /// The session is over: nothing arrives any more.
    private func dropPieces() {
        let waiting = lock.withLock {
            defer { pieces.removeAll() }
            ended = true
            return Array(pieces.values)
        }
        for piece in waiting { piece.resume(returning: nil) }
    }

    /// What the viewer pasted, to the remote clipboard (and Ctrl+V there once the remote side has it).
    public func setClipboard(_ text: String, paste: Bool) {
        offer(.text(text), paste: paste)
    }

    public func setClipboard(files: [ClipboardFile], paste: Bool) {
        guard !files.isEmpty else { return }
        offer(.files(files), paste: paste)
    }

    public func setClipboard(picture: ClipboardPicture, paste: Bool) {
        offer(.picture(picture.dib()), paste: paste)
    }

    /// The sound of a connection that asked for it is switched at once; one that did not needs a new connection.
    @discardableResult public func setSound(_ on: Bool) -> Bool {
        guard let sound = lock.withLock({ self.sound }) else { return !on }
        sound.isEnabled = on
        return true
    }

    private func offer(_ content: Local, paste: Bool) {
        let (clipboard, host): (ClipboardChannel?, ScreenHost?) = lock.withLock { (client == nil ? nil : self.clipboard, self.host) }
        guard clipboard != nil else {
            host?.event(.status("clipfailed", message: nil))
            return
        }

        lock.withLock {
            local = content
            pastePending = paste
        }

        announce()
    }
}

/// The handler the backend hands its RdpClient (kept by the backend, weakly by the client): everything goes on to the backend.
private final class Handler: RdpHandler {
    private weak var backend: RdpBackend?

    init(_ backend: RdpBackend) { self.backend = backend }

    func updated(x: Int, y: Int, width: Int, height: Int) {
        // The framebuffer has it, marked dirty: the renderer takes it from there.
    }

    func resized(width: Int, height: Int) {
        backend?.resized(width: width, height: height)
    }

    func cursor(hotX: Int, hotY: Int, width: Int, height: Int, rgba: [UInt8]) {
        backend?.cursor(CursorImage(hotX: hotX, hotY: hotY, width: width, height: height, rgba: rgba))
    }

    func cursorHidden() {
        backend?.hideCursor()
    }

    func cursorDefault() {
        backend?.cursor(nil)
    }

    func pointerMoved(x: Int, y: Int) {
        backend?.pointerMoved(x: x, y: y)
    }
}
