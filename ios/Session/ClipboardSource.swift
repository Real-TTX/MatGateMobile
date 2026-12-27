import Foundation
import MatRemoteCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A picture copied on the computer, in memory for this session only.
struct RemotePicture: Equatable {
    let png: Data
    let thumbnail: UIImage
    let date = Date()
}

/// What this device puts on the computer's clipboard besides text, and what a picture from there becomes: files from "Dateien", a picture that was copied (docs/MATGATE.md › 7).
enum ClipboardSource {
    /// A file picked in "Dateien": copied to a place of the app and read from there piece by piece, however large it is. The copy has no name any more
    /// once it is opened – it goes with the last reader.
    static func file(at url: URL) throws -> ClipboardFile {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("clip-" + UUID().uuidString)
        try FileManager.default.copyItem(at: url, to: copy)
        defer { try? FileManager.default.removeItem(at: copy) }
        return ClipboardFile(name: url.lastPathComponent, data: try Data(contentsOf: copy, options: .alwaysMapped))
    }

    /// The text of the card as a file (Matgate's page: textFile).
    static func file(text: String, now: Date = Date()) -> ClipboardFile {
        ClipboardFile(name: "Text-" + stamp(now) + ".txt", data: Data(text.utf8))
    }

    static func file(picture: ClipboardPicture, now: Date = Date()) -> ClipboardFile {
        ClipboardFile(name: "Bild-" + stamp(now) + ".png", data: picture.png)
    }

    private static func stamp(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd-HHmmss"
        return format.string(from: date)
    }

    /// The pixels as they are seen (turned upright, on white: a Windows bitmap has no transparency). The longer side at most `longest`: a photo of
    /// 48 megapixels is 190 MB as a bitmap.
    static func picture(_ image: UIImage, longest: CGFloat = 4096) -> ClipboardPicture? {
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        guard pixels.width >= 1, pixels.height >= 1 else { return nil }
        let factor = min(1, longest / max(pixels.width, pixels.height))
        let width = max(1, Int((pixels.width * factor).rounded())), height = max(1, Int((pixels.height * factor).rounded()))
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = rgba.withUnsafeMutableBytes { bytes -> CGImage? in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
            context.setFillColor(UIColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            // UIKit draws from the top
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(context)
            image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
            UIGraphicsPopContext()
            return context.makeImage()
        }
        guard let drawn, let png = UIImage(cgImage: drawn).pngData() else { return nil }
        return ClipboardPicture(width: width, height: height, rgba: rgba, png: png)
    }

    /// A picture copied on the computer (.bmp or .png) for this device's clipboard: a PNG, and a small one for the card.
    static func picture(from data: Data) -> RemotePicture? {
        guard let image = UIImage(data: data), let picture = picture(image, longest: 8192), let whole = UIImage(data: picture.png) else { return nil }
        let factor = min(1, 264 / max(whole.size.width, whole.size.height))
        let small = CGSize(width: max(1, whole.size.width * factor), height: max(1, whole.size.height * factor))
        return RemotePicture(png: picture.png, thumbnail: whole.preparingThumbnail(of: small) ?? whole)
    }

    /// What the paste button brought. The card (`textFirst` false): the picture when there is one and `pictures` go there, else the text. The bar and ⌘V
    /// (`textFirst`), as Matgate's page does with one tap (pasteNow): the text, else the picture – a mere address beside a picture is where it came from.
    static func pasted(_ providers: [NSItemProvider], pictures: Bool, textFirst: Bool = false) async -> (text: String?, image: UIImage?) {
        if textFirst, let text = await text(of: providers), !(pictures && isAddress(text) && providers.contains(where: hasPicture)) { return (text, nil) }
        if pictures {
            for provider in providers where hasPicture(provider) {
                if let image = await image(of: provider) { return (nil, image) }
            }
        }
        return (await text(of: providers), nil)
    }

    private static func hasPicture(_ provider: NSItemProvider) -> Bool {
        provider.canLoadObject(ofClass: UIImage.self) || provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
    }

    private static func isAddress(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains(where: \.isWhitespace), let scheme = URL(string: text)?.scheme?.lowercased() else { return false }
        return ["http", "https", "file"].contains(scheme)
    }

    /// The picture of one item; a kind UIKit does not hand over itself is read from its bytes.
    private static func image(of provider: NSItemProvider) async -> UIImage? {
        if provider.canLoadObject(ofClass: UIImage.self) {
            let image: UIImage? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: UIImage.self) { object, _ in continuation.resume(returning: object as? UIImage) }
            }
            if let image { return image }
        }
        for type in provider.registeredTypeIdentifiers where UTType(type)?.conforms(to: .image) == true {
            let data: Data? = await withCheckedContinuation { continuation in
                _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in continuation.resume(returning: data) }
            }
            if let data, let image = UIImage(data: data) { return image }
        }
        return nil
    }

    private static func text(of providers: [NSItemProvider]) async -> String? {
        var texts: [String] = []
        for provider in providers where provider.canLoadObject(ofClass: String.self) {
            let text: String? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: String.self) { text, _ in continuation.resume(returning: text) }
            }
            if let text { texts.append(text) }
        }
        let text = texts.joined(separator: "\n")
        return text.isEmpty ? nil : text
    }
}
