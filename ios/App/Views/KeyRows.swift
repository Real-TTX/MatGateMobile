import MatSSH
import SwiftUI

/// The rows of a form about a private key (SSH, SFTP): the one there is, importing a file, pasting, what is wrong. `ConnectionForm` and
/// `MatgateConnectionForm` have them; where the key is kept is theirs.
struct KeyRows: View {
    /// The connection has a key now (kept, or chosen in the form).
    let hasKey: Bool
    /// Its name; without a key the name of one that is not on this device.
    let name: String
    let problem: String?
    let remove: () -> Void
    let importFile: () -> Void
    let paste: (String) -> Void

    var body: some View {
        if hasKey {
            LabeledContent("Key") {
                Text(verbatim: name)
                    .accessibilityIdentifier("connectionKeyName")
            }
            Button("Remove key", role: .destructive, action: remove)
                .accessibilityIdentifier("removeKey")
        } else if !name.isEmpty {
            LabeledContent("Key") {
                Text(verbatim: name)
                    .foregroundStyle(.secondary)
            }
        }
        Button(action: importFile) {
            Label(hasKey ? "Import another key file" : "Import key file", systemImage: "doc.badge.plus")
        }
        .accessibilityIdentifier("importKey")
        PasteButton(payloadType: String.self) { texts in
            let text = texts.joined(separator: "\n")
            Task { @MainActor in paste(text) }
        }
        .accessibilityIdentifier("pasteKey")
        if let problem {
            Label(problem, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
                .font(.footnote)
                .accessibilityIdentifier("keyProblem")
        }
    }
}

/// The text of a key file, as the forms take it.
enum KeyText {
    /// The text of a file someone picked; nil: not one of a key.
    static func read(_ url: URL) -> String? {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), data.count < 64 * 1024 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Whether this device takes a key, and what is wrong with it. A kind it cannot use is taken all the same, and said.
    static func forDevice(_ text: String) -> (isTaken: Bool, problem: String?) {
        guard SSHPrivateKey.looksLikeKey(text) else { return (false, refusal(text)) }
        guard !SSHPrivateKey.isEncrypted(text) else { return (true, nil) }
        do {
            _ = try SSHPrivateKey(text: text)
            return (true, nil)
        } catch SSHPrivateKey.ParseError.unsupportedType(let type) {
            return (true, String(localized: "MatGate cannot use \(type) keys. Take an Ed25519, ECDSA or RSA key."))
        } catch SSHPrivateKey.ParseError.rsaSize(let bits) {
            return (true, String(localized: "This RSA key has \(String(bits)) bits. MatGate takes 2048 to 8192."))
        } catch {
            return (false, String(localized: "The key cannot be read."))
        }
    }

    /// What is said about a text that is no private key.
    static func refusal(_ text: String) -> String {
        text.hasPrefix("ssh-") ? String(localized: "This is a public key. MatGate needs the private key (the file without .pub).")
            : String(localized: "The file is no private key.")
    }
}
