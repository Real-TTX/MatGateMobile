import Foundation

/// A file of this device for the other computer's clipboard. `data` may be mapped from a file: it is read piece by piece, when the other side does.
public struct ClipboardFile: Sendable, Equatable {
    public var name: String
    public var data: Data

    /// Only the last part of a name counts: a path of this device says nothing over there. A name longer than Windows takes keeps its ending.
    public init(name: String, data: Data) {
        self.name = Self.cleaned(name)
        self.data = data
    }

    /// The last part of a path as a name both sides take: never a way up, nothing Windows refuses.
    static func cleaned(_ name: String) -> String {
        let last = name.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        let clean = String(String.UnicodeScalarView(last.unicodeScalars.filter { $0.value >= 32 && !"<>:\"|?*".unicodeScalars.contains($0) }))
            .trimmingCharacters(in: .whitespaces)
        return shortened(clean == "." || clean == ".." ? "" : clean)
    }

    private static func shortened(_ name: String) -> String {
        guard !name.isEmpty else { return "Datei" }
        guard name.utf16.count > 200 else { return name }
        let ending = name.split(separator: ".", omittingEmptySubsequences: false).last.map { "." + $0 } ?? ""
        let end = ending.utf16.count <= 16 && ending.utf16.count < name.utf16.count ? ending : ""
        var stem = String(name.dropLast(end.count))
        while stem.utf16.count + end.utf16.count > 200 { stem.removeLast() }
        return stem + end
    }
}

/// A file lying on the other computer's clipboard: `ScreenBackend.fetchFile` brings it here, as long as nothing else is copied there.
public struct RemoteClipFile: Sendable, Equatable, Identifiable {
    /// Which copying it belongs to, and its place in that list.
    public var token: String
    public var index: Int
    /// As the other computer calls it, a path inside a copied folder with "/".
    public var name: String
    /// -1: not said.
    public var size: Int64
    public var isDirectory: Bool

    public init(token: String, index: Int, name: String, size: Int64, isDirectory: Bool = false) {
        self.token = token; self.index = index
        self.name = name.replacingOccurrences(of: "\\", with: "/")
        self.size = size; self.isDirectory = isDirectory
    }

    public var id: String { token + "/" + String(index) }
    /// The name to keep it under on this device.
    public var fileName: String { ClipboardFile.cleaned(name) }
}

/// A picture of this device for the other computer's clipboard: the pixels (R first, opaque, top row first) and the same picture as a PNG file.
public struct ClipboardPicture: Sendable, Equatable {
    public var width: Int
    public var height: Int
    public var rgba: [UInt8]
    public var png: Data

    /// nil when the pixels are not width × height.
    public init?(width: Int, height: Int, rgba: [UInt8], png: Data) {
        guard width > 0, height > 0, width <= 32767, height <= 32767, rgba.count == width * height * 4 else { return nil }
        self.width = width; self.height = height; self.rgba = rgba; self.png = png
    }

    /// As a Windows bitmap without the file's head (CF_DIB: header and pixels, bottom row first, B first) – what RDP's clipboard carries
    /// (Matgate's page: toDib).
    public func dib() -> [UInt8] {
        let row = width * 4
        var data = [UInt8](repeating: 0, count: 40 + row * height)
        func put(_ value: Int, _ at: Int, _ count: Int) {
            for index in 0..<count { data[at + index] = UInt8(truncatingIfNeeded: value >> (8 * index)) }
        }
        put(40, 0, 4)
        put(width, 4, 4)
        put(height, 8, 4)
        put(1, 12, 2)
        put(32, 14, 2)
        put(row * height, 20, 4)
        rgba.withUnsafeBufferPointer { source in
            data.withUnsafeMutableBufferPointer { target in
                for y in 0..<height {
                    var from = (height - 1 - y) * row
                    var to = 40 + y * row
                    for _ in 0..<width {
                        target[to] = source[from + 2]
                        target[to + 1] = source[from + 1]
                        target[to + 2] = source[from]
                        target[to + 3] = 255
                        from += 4
                        to += 4
                    }
                }
            }
        }
        return data
    }
}
