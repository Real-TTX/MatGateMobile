import SwiftUI

/// The sign of a connection: the symbol of its kind, white on the colour of the kind – the same symbols and colours on Matgate's page (`--proto-…`), in
/// MatGate Desktop and here (owner, 24.12.2026: "warum haben auf Desktop und Mobile die Verbindungen nicht unterschiedliche, auch farbige Icons wie bei Web?").
struct ProtocolSign: View {
    let kind: RemoteProtocol
    var size: CGFloat = 36
    /// What MatGate does not open: grey.
    var dimmed = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let look = KindLook.of(kind)
        look.image
            .resizable()
            .scaledToFit()
            .frame(width: size * 0.56, height: size * 0.56)
            .foregroundStyle(dimmed ? AnyShapeStyle(.secondary) : AnyShapeStyle(.white))
            .frame(width: size, height: size)
            .background(dimmed ? AnyShapeStyle(Color(.tertiarySystemFill)) : AnyShapeStyle(look.ground(dark: scheme == .dark)),
                        in: RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                // the three databases share a symbol
                if let tag = look.tag, size >= 28 {
                    Text(verbatim: tag)
                        .font(.system(size: size * 0.24, weight: .bold))
                        .foregroundStyle(dimmed ? AnyShapeStyle(.secondary) : AnyShapeStyle(look.colour(dark: scheme == .dark)))
                        .padding(.horizontal, 3)
                        .padding(.vertical, 1)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .offset(x: 5, y: 4)
                }
            }
            .accessibilityHidden(true)
    }
}

/// How a kind of connection looks: its symbol (`Assets/Kinds`, the drawings of Matgate's page) and its colour in the light and the dark appearance.
struct KindLook {
    let image: Image
    let light: UInt32
    let dark: UInt32
    var tag: String?

    static func of(_ kind: RemoteProtocol) -> KindLook {
        switch kind {
        case .rdp: return KindLook("rdp", 0x2F7CF6, 0x5B9BFF)
        case .vnc: return KindLook("vnc", 0xB04BE0, 0xCF7BF5)
        case .ssh: return KindLook("ssh", 0x7A5CF0, 0xA08BFF)
        case .other(let name):
            switch name {
            case "Ssh": return KindLook("ssh", 0x7A5CF0, 0xA08BFF)
            case "Sftp": return KindLook("sftp", 0xE8890C, 0xF5A53A)
            case "Ftp": return KindLook("ftp", 0xD9662B, 0xF0935F)
            case "Smb": return KindLook("smb", 0x12A06A, 0x3FCB92)
            case "WebDav": return KindLook("webdav", 0x0F9F9A, 0x45C9C3)
            case "Web": return KindLook("website", 0x0B93C9, 0x3BB8EA)
            case "MsSql": return KindLook("database", 0xE0483E, 0xF5776E, tag: "MS")
            case "MySql": return KindLook("database", 0x0B8A9E, 0x3FBDD0, tag: "My")
            case "Postgres": return KindLook("database", 0x4A74D9, 0x7FA1F5, tag: "PG")
            case "Desk": return KindLook(image: Image(systemName: "display.2"), light: 0x0A7D57, dark: 0x5BC2A8)
            default: return KindLook(image: Image(systemName: "questionmark"), light: 0x0A7D57, dark: 0x5BC2A8)
            }
        }
    }

    init(image: Image, light: UInt32, dark: UInt32, tag: String? = nil) {
        self.image = image
        self.light = light
        self.dark = dark
        self.tag = tag
    }

    private init(_ name: String, _ light: UInt32, _ dark: UInt32, tag: String? = nil) {
        self.init(image: Image("kind-" + name).renderingMode(.template), light: light, dark: dark, tag: tag)
    }

    func colour(dark isDark: Bool) -> Color { Self.mix(isDark ? dark : light, with: 0, by: 0) }

    /// The ground: the colour from a little lighter to a little darker, in the dark deeper – white stays readable on it.
    func ground(dark isDark: Bool) -> LinearGradient {
        let from = isDark ? Self.mix(dark, with: 0, by: 0.10) : Self.mix(light, with: 1, by: 0.16)
        let to = isDark ? Self.mix(dark, with: 0, by: 0.38) : Self.mix(light, with: 0, by: 0.18)
        return LinearGradient(colors: [from, to], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// A colour with so much white (1) or black (0) in it.
    private static func mix(_ hex: UInt32, with other: Double, by part: Double) -> Color {
        func channel(_ shift: UInt32) -> Double { Double((hex >> shift) & 0xFF) / 255 * (1 - part) + other * part }
        return Color(red: channel(16), green: channel(8), blue: channel(0))
    }
}
