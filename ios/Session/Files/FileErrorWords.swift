import MatFiles

extension FileError.Reason {
    /// In the person's language, with what to do where something can be done.
    var words: String {
        switch self {
        case .notReplaced(let old, let new):
            return String(localized: "The file was not replaced. The old one is now called “\(old)”, the new one “\(new)”.")
        case .folderNotEmpty: return String(localized: "The folder is not empty.")
        case .openElsewhere: return String(localized: "Another program has the file open. Close it there first.")
        case .changedWhileReading: return String(localized: "The file changed on the server meanwhile. Try again.")
        case .incomplete: return String(localized: "The file did not arrive whole. Try again.")
        case .isFolder: return String(localized: "This is a folder, not a file.")
        case .notAFile: return String(localized: "This is not an ordinary file.")
        case .link: return String(localized: "This does not work with a link.")
        case .intoItself: return String(localized: "A folder cannot go into itself.")
        case .betweenShares: return String(localized: "Nothing can be moved from one share to another. Copy it instead.")
        case .noCommonSMB: return String(localized: "No version of SMB fits. Allow SMB 3 with encryption on the server.")
        case .notGenuine: return String(localized: "An answer of the server was not genuine. Try again in another network.")
        case .unreadable: return String(localized: "The server’s answer could not be read. Try again.")
        case .onlySMB1: return String(localized: "The server only has the unsafe SMB 1. Switch on SMB 2 there.")
        case .noFileServer: return String(localized: "No file server (SMB) answers here. Check the address and port.")
        case .noSFTP: return String(localized: "The server offers no SFTP. Switch it on there.")
        case .noWebDAV: return String(localized: "There is no WebDAV here. Check the address.")
        case .needsTLS: return String(localized: "The server demands encryption. Set it to “Automatic” in the connection.")
        case .tlsFailed: return String(localized: "No encrypted connection to this server is possible. Check its TLS settings.")
        case .dataConnection: return String(localized: "The files do not get through. Check the server’s passive ports and its firewall.")
        case .signInMethod: return String(localized: "The server wants a way to sign in that MatGate does not have.")
        case .httpNotAllowed:
            return String(localized: "iOS does not allow http to this name. Use the server’s IP address, or https with a trusted certificate.")
        case .certificateNotAllowed:
            return String(localized: "iOS does not accept this certificate for this name. Use the server’s IP address, or https with a trusted certificate.")
        case .shareListDenied: return String(localized: "The server does not show its shares. Enter the share in the connection.")
        case .localFile: return String(localized: "The file cannot be read or saved on this device.")
        }
    }
}
