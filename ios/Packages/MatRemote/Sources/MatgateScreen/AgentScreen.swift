import CoreGraphics
import Foundation
import ImageIO
import MatRemoteCore

// The agent mode of the screen backend (MatGate Desktop `MatgateScreen.ForAgent`; Matgate `EndpointMapping.AppAgent.cs`): the screen of a computer with a
// MatGate agent, `/app/api/agent/<connection>/screen`. The wire is the session on Matgate's own; the computer keeps its size
// unless the person wants it to take the size of the view (`resolution=auto`), its pointer comes as a PNG, and one of its monitors is shown at a time, or all of them.

/// What the app knows of the agent before its screen opens.
public struct AgentOptions: Sendable, Equatable {
    /// Ctrl+Alt+Del has a meaning there (Windows).
    public var secureAttention: Bool

    public init(secureAttention: Bool = false) { self.secureAttention = secureAttention }

    func capabilities(watchOnly: Bool) -> BackendCapabilities {
        // Whoever only watches does not change the computer's resolution (Matgate takes it out).
        if watchOnly { return [.liveQuality, .sound, .watchOnly] }
        var capabilities: BackendCapabilities = [.canResize, .liveQuality, .sound, .clipboardText, .clipboardFiles, .clipboardPictures]
        if secureAttention { capabilities.insert(.secureAttention) }
        return capabilities
    }
}

public enum AgentScreen {
    /// `.status(inputBlocked, …)`: a Mac that does not let its agent use mouse and keyboard yet.
    public static let inputBlocked = "noinput"

    /// `wss://<server>/app/api/agent/<connection>/screen?quality=&resolution=native&picture=h264`; with a size (`fit`, not zero) `resolution=auto&fitWidth=&fitHeight=`:
    /// the computer takes that size, or the nearest it has.
    public static func screenURL(server: URL, connection: String, quality: Quality, fit: PixelSize = .zero) -> URL {
        var components = MatgateScreenBackend.appComponents(server: server, "agent", connection, "/screen")
        components.queryItems = [
            URLQueryItem(name: "quality", value: quality.rawValue),
            URLQueryItem(name: "resolution", value: fit.isEmpty ? "native" : "auto"),
            URLQueryItem(name: "picture", value: VideoPicture.format),
        ]
        if !fit.isEmpty {
            components.queryItems! += [URLQueryItem(name: "fitWidth", value: String(fit.width)), URLQueryItem(name: "fitHeight", value: String(fit.height))]
        }
        return components.url!
    }

    /// The largest pointer taken, a side.
    static let largestCursor = 512

    /// The pointer's PNG; nil (the plain arrow) when it is none.
    static func cursor(_ png: [UInt8], hotX: Int, hotY: Int) -> CursorImage? {
        guard !png.isEmpty, let source = CGImageSourceCreateWithData(Data(png) as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...largestCursor).contains(width), (1...largestCursor).contains(height),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = rgba.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        // CoreGraphics only draws premultiplied, a CursorImage is straight
        for pixel in stride(from: 0, to: rgba.count, by: 4) {
            let alpha = Int(rgba[pixel + 3])
            guard alpha > 0, alpha < 255 else { continue }
            for channel in pixel..<(pixel + 3) { rgba[channel] = UInt8(min(255, (Int(rgba[channel]) * 255 + alpha / 2) / alpha)) }
        }
        return CursorImage(hotX: min(max(0, hotX), width - 1), hotY: min(max(0, hotY), height - 1), width: width, height: height, rgba: rgba)
    }
}

extension MatgateScreenBackend {
    /// The screen of the agent `connection` (its id in Matgate's library). `fit`: the size the computer is to take; zero = it keeps its own.
    public convenience init(server: URL, agent connection: String, token: String, quality: Quality, options: AgentOptions, fit: PixelSize = .zero) {
        let url = AgentScreen.screenURL(server: server, connection: connection, quality: quality, fit: fit)
        self.init(url: url, channel: WebSocketChannel(url: url, token: token), fit: fit, agent: options, token: token)
    }

    public func showMonitor(_ index: Int) {
        guard agent != nil else { return }
        post("screen.config", ["monitor": .int(Int64(index))])
    }

    func agentReady(_ data: [String: ScreenJSON], watchOnly: Bool) {
        tellMonitors(data)
        if !watchOnly, data.text("input") == "blocked" { emit(.status(AgentScreen.inputBlocked, message: nil)) }
    }

    /// The monitors come with screen.ready, with every change of the picture (screen.monitor) and on their own when one came or went (screen.monitors).
    func tellMonitors(_ data: [String: ScreenJSON]) {
        guard agent != nil, let items = data["monitors"]?.items else { return }
        let list = items.compactMap(\.fields).map {
            ScreenMonitors.Monitor(index: $0.number("index"), width: $0.number("width"), height: $0.number("height"))
        }
        emit(.monitors(ScreenMonitors(list: list, shown: data.number("monitor"), offersAll: data.flag("allMonitors"))))
    }
}
