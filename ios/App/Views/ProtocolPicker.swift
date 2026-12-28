import MatKit
import SwiftUI

/// The kind of a connection in a form: a row with the sign of the one chosen; its menu has all of them in the two groups of Matgate's form ("Fernzugriff",
/// "Dateien"), the databases and a website, each with its coloured sign. So many do not fit a segmented control.
struct ProtocolPicker: View {
    @Binding var selection: RemoteProtocol
    /// Not for an address that is opened without being kept: Matgate's own page has none there either.
    var hasDatabases = true
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // the whole row opens the menu
        Menu {
            Section("Remote access") { choices(RemoteProtocol.remoteAccess) }
            Section("Files") { choices(RemoteProtocol.files) }
            if hasDatabases {
                Section("Databases") { choices(RemoteProtocol.databases) }
            }
            Section { choices([.website]) }
        } label: {
            HStack(spacing: 8) {
                Text("Protocol")
                    .foregroundStyle(Color.primary)
                Spacer(minLength: 8)
                ProtocolSign(kind: selection, size: 24)
                Text(verbatim: selection.label)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.medium))
            }
            // as the other pickers of a form
            .foregroundStyle(MatTheme.gateText)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // the order of the page, also where the menu opens upwards
        .menuOrder(.fixed)
        .accessibilityLabel(Text("Protocol"))
        .accessibilityValue(Text(verbatim: selection.label))
        .accessibilityIdentifier("connectionProtocol")
    }

    private func choices(_ kinds: [RemoteProtocol]) -> some View {
        ForEach(kinds, id: \.self) { kind in
            // a toggle in a menu is an entry with a check mark
            Toggle(isOn: Binding(get: { selection == kind }, set: { _ in selection = kind })) {
                Label {
                    Text(verbatim: kind.label)
                } icon: {
                    Image(uiImage: MenuSigns.sign(kind, dark: scheme == .dark))
                }
            }
        }
    }
}

/// The signs as pictures: a menu shows no views, and pictures in its own colour unless they say otherwise. Each is drawn once.
@MainActor
private enum MenuSigns {
    private static var drawn: [String: UIImage] = [:]

    static func sign(_ kind: RemoteProtocol, dark: Bool) -> UIImage {
        let key = kind.name + (dark ? ".dark" : "")
        if let sign = drawn[key] { return sign }
        let renderer = ImageRenderer(content: ProtocolSign(kind: kind, size: 24).environment(\.colorScheme, dark ? .dark : .light))
        renderer.scale = 3
        let sign = renderer.uiImage?.withRenderingMode(.alwaysOriginal) ?? UIImage()
        drawn[key] = sign
        return sign
    }
}
