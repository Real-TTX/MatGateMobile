import Foundation
import MatSSH

/// Where a new connection is kept.
enum ConnectionPlace: Hashable {
    case device
    case matgate(UUID)
}

/// What stands in the form of this device (`ConnectionForm`).
struct DeviceDraft {
    var connection = RemoteConnection()
    /// As it is typed; empty: the default of the kind.
    var port = ""
    var password = ""
    var keepPassword = false
    /// The person set "Im Schlüsselbund speichern" by hand: a password no longer switches it on.
    var keepPasswordChosen = false
    var key = KeyChange.keep
    /// Why this device does not take the key, or cannot use it.
    var keyProblem: String?
}

/// A new connection while its form may still change the place ("Speichern auf"). Each place keeps a draft of its own; leaving a form hands what was changed
/// there to the other one. So nothing typed is lost, also what the other place does not have – and only the form's memory ever has the password and the key.
struct NewConnection {
    private(set) var device = DeviceDraft()
    private var server = MatgateDraft()
    /// A folder is one of its server.
    private var folders: [UUID: Folder] = [:]

    private struct Folder {
        var path = ""
        var isTyped = false
    }

    /// The fields that are the same text on both sides (the address: `host(_:)`).
    private static let texts: [(WritableKeyPath<RemoteConnection, String>, WritableKeyPath<MatgateDraft, String>)] = [
        (\.name, \.name), (\.userName, \.userName), (\.domain, \.domain), (\.rootPath, \.rootPath), (\.url, \.url), (\.notes, \.notes),
    ]

    /// `account`, `path`: the folder of a server the form was asked for in.
    init(folderID: UUID? = nil, account: UUID? = nil, path: String = "") {
        device.connection.folderId = folderID
        // a connection made here checks the certificate (trust on first use); ThixGate's own default is to ignore it
        device.connection.ignoreCertificate = false
        if let account { folders[account] = Folder(path: path) }
    }

    /// As the form of this server begins.
    func draft(for account: UUID) -> MatgateDraft {
        var draft = server
        draft.folder = folders[account]?.path ?? ""
        draft.typesFolder = folders[account]?.isTyped ?? false
        return draft
    }

    /// The form of this device is left.
    mutating func leave(_ new: DeviceDraft) {
        let old = device
        device = new
        for (here, there) in Self.texts where new.connection[keyPath: here] != old.connection[keyPath: here] {
            server[keyPath: there] = new.connection[keyPath: here]
        }
        if new.connection.host != old.connection.host { server.host = new.connection.host }
        if new.port != old.port { server.port = new.port }
        if new.password != old.password { server.password = new.password }
        if new.connection.keyboardLayout != old.connection.keyboardLayout, let layout = KeyboardLayoutId.all.first(where: { $0.id == new.connection.keyboardLayout }) {
            server.keyboardLayout = layout.matgateName
        }
        if new.key != old.key {
            server.key = new.key
            server.keyName = (new.connection.keyFile as NSString).lastPathComponent
        }

        let kind = new.connection.protocolKind
        // (a kind only a server has shows as RDP here: untouched, it is still there)
        if kind != old.connection.protocolKind {
            server.kind = kind
            server.ignoreCertificate = MatgateDraft.ignoresCertificate(kind)
        }
        if server.kind == kind, let chosen = Self.certificate(old.connection.protocolKind, old.connection.ignoreCertificate, kind, new.connection.ignoreCertificate, usual: false) {
            server.ignoreCertificate = chosen
        }
    }

    /// The form of a server is left.
    mutating func leave(_ new: MatgateDraft, of account: UUID) {
        let old = server
        server = new
        folders[account] = Folder(path: new.folder, isTyped: new.typesFolder)
        for (there, here) in Self.texts where new[keyPath: here] != old[keyPath: here] {
            device.connection[keyPath: there] = new[keyPath: here]
        }
        if Self.host(new) != Self.host(old) { device.connection.host = Self.host(new) }
        if new.port != old.port { device.port = new.port }
        if new.password != old.password {
            device.password = new.password
            if !device.keepPasswordChosen { device.keepPassword = !new.password.isEmpty }
        }
        if new.keyboardLayout != old.keyboardLayout, let layout = KeyboardLayoutId.id(matgateName: new.keyboardLayout) {
            device.connection.keyboardLayout = layout
        }
        if new.key != old.key { takeKey(of: new) }

        // a database of a server is not opened by the device itself
        let kind = new.kind.isSupported ? new.kind : .rdp
        if kind != device.connection.protocolKind {
            device.connection.protocolKind = kind
            device.connection.ignoreCertificate = false
        }
        let usual = MatgateDraft.ignoresCertificate(kind)
        if new.kind == kind, let chosen = Self.certificate(old.kind, old.ignoreCertificate, kind, new.ignoreCertificate, usual: usual),
           // what a server does by itself is no reason for this device not to check
           !(chosen && usual) {
            device.connection.ignoreCertificate = chosen
        }
    }

    /// The certificate's switch as it was set by hand; nil: it stands as it did, or as the kind has it.
    private static func certificate(_ oldKind: RemoteProtocol, _ old: Bool, _ kind: RemoteProtocol, _ new: Bool, usual: Bool) -> Bool? {
        new == (oldKind == kind ? old : usual) ? nil : new
    }

    /// The computer a server's draft is about: a website has it in its address.
    private static func host(_ draft: MatgateDraft) -> String {
        draft.kind.isWebsite ? URL(string: draft.url)?.host ?? draft.url : draft.host
    }

    /// A server uses more kinds of keys than this device: one it cannot take stays with the server's draft, and the form says why.
    private mutating func takeKey(of draft: MatgateDraft) {
        device.key = .keep
        device.keyProblem = nil
        device.connection.keyFile = ""
        guard case .set(let text) = draft.key else { return }
        let answer = KeyText.forDevice(text)
        device.keyProblem = answer.problem
        guard answer.isTaken else { return }
        device.key = draft.key
        device.connection.keyFile = draft.keyName.isEmpty ? "id_key" : draft.keyName
    }
}
