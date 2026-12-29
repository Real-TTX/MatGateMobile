import Foundation
import MatDatabase

/// What went wrong with a database of this device, for the person: our sentence, then the server's own words as they are. Shown only – `error.description` is
/// what a log may have.
struct DatabaseProblem: LocalizedError, Equatable {
    var error: DatabaseError
    /// The connection broke behind a statement: nobody knows whether it was carried out.
    var mayBeDone = false

    /// Stopped by the person, and the server said so.
    var isStop: Bool { error.kind == .cancelled && error.reason == nil }
    /// To connect once more is worth a try.
    var isLost: Bool { error.kind == .network }

    var words: String {
        mayBeDone ? String(localized: "The connection was lost. The statement may be carried out nevertheless.") : error.words
    }

    var errorDescription: String? {
        var place: [String] = []
        if let line = error.line { place.append(String(localized: "Line \(line)")) }
        if let code = error.code { place.append(String(localized: "Code \(code)")) }
        return [words, error.serverMessage ?? "", place.joined(separator: " · ")].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}

extension DatabaseError {
    var words: String {
        if let reason { return reason.words(kind) }
        switch kind {
        case .signIn: return String(localized: "The sign-in was refused. Check the user name and password.")
        case .certificate: return String(localized: "The server was not trusted.")
        case .unencrypted: return String(localized: "The server offers no encryption.")
        case .network: return String(localized: "The server cannot be reached.")
        case .timeout: return String(localized: "The server did not finish in time.")
        case .denied: return String(localized: "This account may not do that.")
        case .notFound: return String(localized: "There is nothing of this name.")
        case .statement: return String(localized: "The server refused the statement.")
        case .cancelled: return String(localized: "Canceled.")
        case .unsupported: return String(localized: "This does not work with this server.")
        case .other: return String(localized: "The server’s answer could not be read. Try again.")
        }
    }
}

extension DatabaseError.Reason {
    func words(_ kind: DatabaseError.Kind) -> String {
        switch self {
        case .passwordExpired: return String(localized: "The password has expired. Set a new one on the server.")
        case .accountLocked: return String(localized: "This account is locked on the server.")
        case .signInMethod(let name): return String(localized: "The server wants a way to sign in that MatGate does not have: \(name)")
        case .tlsFailed: return String(localized: "No encrypted connection to this server is possible. Check its TLS settings.")
        case .encryptionGone: return String(localized: "The server was encrypted before and is not any more. Someone could be listening in.")
        case .unknownHost: return String(localized: "There is no computer of this name. Check the address.")
        case .tooManyConnections: return String(localized: "The server has too many connections. Try again later.")
        case .notThisServer: return String(localized: "No such database answers here. Check the kind, address and port.")
        case .serverTooOld(let version): return String(localized: "The server is too old for MatGate (version \(version)).")
        case .tooLarge: return String(localized: "The answer is too large for this device.")
        case .noStatement: return String(localized: "Type a statement first.")
        case .invalidName: return String(localized: "The database cannot have this name.")
        case .notConnected: return String(localized: "The connection is not open. Try again.")
        case .stopUnconfirmed:
            return kind == .timeout
                ? String(localized: "The server did not finish in time. The statement may be carried out nevertheless.")
                : String(localized: "The server did not confirm the stop. The statement may be carried out nevertheless.")
        case .notBuilt: return String(localized: "This does not work with this server.")
        }
    }
}
