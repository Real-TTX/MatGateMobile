import CoreGraphics
import Foundation
import MatRemoteCore

/// What a side of the session bar shows (docs/MATGATE.md › 7, "Anpassen").
enum BarSlot: String, CaseIterable, Codable, Sendable {
    case keyboard
    case paste
    case keys
    case clipboard
    case pointer
    case wholePicture
    case secureAttention
    case none
}

/// The bar over the picture, or beside it (owner 21.12.2026: "zwei Optionen: einmal über dem Bild … und einmal verkleinert die Leiste das Bild bzw. …
/// den Platz um die Notch nutzen"). The default: over it on the iPhone, beside it on the iPad (the header above the picture).
enum BarPlacement: String, CaseIterable, Sendable {
    case over, beside

    static func resolve(_ raw: String, pad: Bool) -> BarPlacement {
        BarPlacement(rawValue: raw) ?? (pad ? .beside : .over)
    }
}

/// The edge of the picture the bar sits at.
enum BarEdge: String, CaseIterable, Codable, Sendable {
    case bottom, top, leading, trailing

    var vertical: Bool { self == .leading || self == .trailing }
}

/// The session bar of this device (owner 20.12.2026: "die soll nicht weggehen sondern nur kleiner werden … Konfigurieren was die anzeigt"): the two
/// sides of the small bar, the keys of the wide one and their order, and where the small one was put (an edge and the place along it). Kept in the
/// standard defaults of this device – every session shares it.
struct SessionBarLayout: Equatable, Sendable {
    var left: BarSlot = .keyboard
    var right: BarSlot = .paste
    /// The ids of the keys shown (MatRemoteCore's `KeyBar` buttons of `catalogue`), in their order.
    var keys: [String] = SessionBarLayout.defaultKeys
    var edge: BarEdge = .top
    /// Along the edge: 0 the start (left or top), 1 the end.
    var position: Double = 0.5

    static let leftKey = "sessionBar.left"
    /// The keys of the one bar since 21.12.2026 (at the top, with paste): a place and a side kept from the small bar before do not count.
    static let rightKey = "sessionBar.second"
    static let keysKey = "sessionBar.keys"
    static let edgeKey = "sessionBar.at"
    static let positionKey = "sessionBar.along"

    /// Every key the bar can show: MatRemoteCore's defaults for the screen (Esc, Tab, Strg, Alt, Win, Entf, the arrows, Strg+C, Strg+V,
    /// Strg+Alt+Entf), then the function keys, Pos1/Ende, Bild↑/↓, Einfg, Druck, Menü, AltGr.
    static let catalogue: [KeyBarButton] = {
        let screen = KeyBar.defaults().filter { KeyBar.showsIn($0, KeyBar.scopeScreen) }
        let more = (1...12).map { "F\($0)" } + ["Home", "End", "PageUp", "PageDown", "Insert", "PrintScreen", "Menu", "AltGr"]
        return screen + more.map { KeyBarButton(id: $0.lowercased(), keys: [$0]) }
    }()

    /// What everyone has who never chose: today's key bar – both of its pages, without the rare ones.
    static let defaultKeys: [String] = ["esc", "tab", "ctrl", "alt", "win", "delete", "left", "up", "down", "right", "home", "end", "pageup", "pagedown",
                                        "ctrl-c", "ctrl-v", "ctrl-alt-delete"] + (1...12).map { "f\($0)" }

    /// The actions the folded bar does not have, in the order of the unfolded one.
    var others: [BarSlot] {
        [.keyboard, .paste, .keys, .clipboard, .pointer, .wholePicture, .secureAttention].filter { $0 != left && $0 != right }
    }

    static func load(_ defaults: UserDefaults) -> SessionBarLayout {
        var layout = SessionBarLayout()
        if let left = defaults.string(forKey: leftKey).flatMap(BarSlot.init(rawValue:)) { layout.left = left }
        if let right = defaults.string(forKey: rightKey).flatMap(BarSlot.init(rawValue:)) { layout.right = right }
        if let keys = defaults.stringArray(forKey: keysKey) { layout.keys = clean(keys) }
        if let edge = defaults.string(forKey: edgeKey).flatMap(BarEdge.init(rawValue:)) { layout.edge = edge }
        if defaults.object(forKey: positionKey) != nil { layout.position = min(1, max(0, defaults.double(forKey: positionKey))) }
        return layout
    }

    func save(_ defaults: UserDefaults) {
        defaults.set(left.rawValue, forKey: Self.leftKey)
        defaults.set(right.rawValue, forKey: Self.rightKey)
        defaults.set(Self.clean(keys), forKey: Self.keysKey)
        defaults.set(edge.rawValue, forKey: Self.edgeKey)
        defaults.set(min(1, max(0, position)), forKey: Self.positionKey)
    }

    /// Only ids of the catalogue, each once, in the order given.
    static func clean(_ ids: [String]) -> [String] {
        let known = Set(catalogue.map(\.id))
        var seen = Set<String>()
        return ids.filter { known.contains($0) && seen.insert($0).inserted }
    }

    /// The keys shown, as the screen presses them.
    func shownKeys(de: Bool) -> [KeyBar.ScreenButton] {
        let byID = Dictionary(uniqueKeysWithValues: Self.catalogue.map { ($0.id, $0) })
        return KeyBar.forScreen(Self.clean(keys).compactMap { byID[$0] }, de: de)
    }

    /// The keys not shown, in the catalogue's order (the list of "Anpassen" offers them).
    var hiddenKeys: [String] {
        let shown = Set(keys)
        return Self.catalogue.map(\.id).filter { !shown.contains($0) }
    }

    /// Where a bar let go at `point` (its centre) in an area of `size` sits: at the nearest edge, the place along it from 0 to 1.
    static func snap(_ point: CGPoint, in size: CGSize) -> (edge: BarEdge, position: Double) {
        guard size.width > 0, size.height > 0 else { return (.bottom, 0.5) }
        let distances: [(BarEdge, CGFloat)] = [
            (.bottom, size.height - point.y),
            (.top, point.y),
            (.leading, point.x),
            (.trailing, size.width - point.x),
        ]
        let edge = distances.min { $0.1 < $1.1 }!.0
        let along = edge.vertical ? point.y / size.height : point.x / size.width
        return (edge, min(1, max(0, Double(along))))
    }

    /// The centre of a bar of `barSize` at `edge`/`position` in an area of `size`, `inset` away from the edge and never over a corner.
    static func centre(edge: BarEdge, position: Double, barSize: CGSize, in size: CGSize, inset: CGFloat = 10) -> CGPoint {
        func along(_ length: CGFloat, _ bar: CGFloat) -> CGFloat {
            let half = bar / 2 + inset
            guard length > 2 * half else { return length / 2 }
            return min(length - half, max(half, CGFloat(position) * length))
        }
        switch edge {
        case .bottom: return CGPoint(x: along(size.width, barSize.width), y: size.height - inset - barSize.height / 2)
        case .top: return CGPoint(x: along(size.width, barSize.width), y: inset + barSize.height / 2)
        case .leading: return CGPoint(x: inset + barSize.width / 2, y: along(size.height, barSize.height))
        case .trailing: return CGPoint(x: size.width - inset - barSize.width / 2, y: along(size.height, barSize.height))
        }
    }
}
