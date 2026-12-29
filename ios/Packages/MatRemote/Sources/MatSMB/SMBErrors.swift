import Foundation
import MatFiles
import MatRemoteCore
import Network

/// The connection to the server is gone (or the server forgot the session): the call may go once more over a new one.
struct SMBLost: Error {
    var error: FileError
}

/// The server did not let the account in. `asks`: another name or password may do; not for an account that is locked or expired, where every further try
/// makes it worse.
struct SMBRefused: Error {
    var error: FileError
    var asks: Bool
}

enum SMBStatus {
    static let success: UInt32 = 0
    static let pending: UInt32 = 0x0000_0103
    static let bufferOverflow: UInt32 = 0x8000_0005
    static let noMoreFiles: UInt32 = 0x8000_0006
    static let endOfFile: UInt32 = 0xC000_0011
    static let moreProcessing: UInt32 = 0xC000_0016
    static let stoppedOnSymlink: UInt32 = 0x8000_002D
    static let noSuchFile: UInt32 = 0xC000_000F
    static let accessDenied: UInt32 = 0xC000_0022
    static let nameNotFound: UInt32 = 0xC000_0034
    static let pathNotFound: UInt32 = 0xC000_003A
    static let notSupported: UInt32 = 0xC000_00BB
    static let deletePending: UInt32 = 0xC000_0056

    /// The NT status codes of a file server ([MS-ERREF] 2.3.1) in the words of `FileError`.
    static func error(_ status: UInt32) -> FileError {
        func say(_ kind: FileError.Kind, _ words: String, _ reason: FileError.Reason? = nil) -> FileError {
            FileError(kind, words + " (" + hex(status) + ")", reason: reason)
        }
        switch status {
        case 0xC000_006D, 0xC000_006A, 0xC000_0064: // LOGON_FAILURE, WRONG_PASSWORD, NO_SUCH_USER
            return say(.signIn, "The server does not accept the user name or the password.")
        case 0xC000_006E: return say(.signIn, "The account is restricted (an empty password, or not from here).")
        case 0xC000_006F: return say(.signIn, "The account may not sign in at this time.")
        case 0xC000_0070: return say(.signIn, "The account may not sign in from this device.")
        case 0xC000_0071, 0xC000_0224: return say(.signIn, "The password of the account has expired.")
        case 0xC000_0072: return say(.signIn, "The account is disabled.")
        case 0xC000_015B: return say(.signIn, "The account may not sign in over the network.")
        case 0xC000_0193: return say(.signIn, "The account has expired.")
        case 0xC000_0234: return say(.signIn, "The account is locked.")
        case accessDenied, 0xC000_00CA, 0xC000_0061: // ACCESS_DENIED, NETWORK_ACCESS_DENIED, PRIVILEGE_NOT_HELD
            return say(.denied, "The account may not do that.")
        case 0xC000_0121: return say(.denied, "The file or folder is write-protected.") // CANNOT_DELETE
        case 0xC000_00A2: return say(.denied, "The share is write-protected.") // MEDIA_WRITE_PROTECTED
        case nameNotFound, pathNotFound, noSuchFile, 0xC000_0225, deletePending: // …, NOT_FOUND
            return say(.notFound, "The file or folder is not there.")
        case 0xC000_00CC: return say(.notFound, "There is no share of this name.") // BAD_NETWORK_NAME
        case 0xC000_0035: return say(.exists, "Something of this name is there.") // OBJECT_NAME_COLLISION
        case 0xC000_007F: return say(.full, "The server is full.") // DISK_FULL
        case 0xC000_0044, 0xC000_0802, 0xC000_0904: // QUOTA_EXCEEDED, FILE_TOO_LARGE and the like
            return say(.full, "The space of the account is used up, or the file is too large for the server.")
        case 0xC000_0033, 0xC000_0039, 0xC000_003B, 0xC000_0106: // OBJECT_NAME_INVALID, OBJECT_PATH_INVALID, OBJECT_PATH_SYNTAX_BAD, NAME_TOO_LONG
            return say(.invalidName, "The server does not take this name.")
        case 0xC000_0043, 0xC000_0054, 0xC000_0055: // SHARING_VIOLATION, FILE_LOCK_CONFLICT, LOCK_NOT_GRANTED
            return say(.other, "The file or folder is open in another program.", .openElsewhere)
        case 0xC000_0101: return say(.other, "The folder is not empty.", .folderNotEmpty) // DIRECTORY_NOT_EMPTY
        case 0xC000_00BA: return say(.other, "This is a folder, not a file.", .isFolder) // FILE_IS_A_DIRECTORY
        case 0xC000_0103: return say(.other, "This is a file, not a folder.") // NOT_A_DIRECTORY
        case 0xC000_00D4: return say(.unsupported, "Nothing is moved from one drive to another.") // NOT_SAME_DEVICE
        case stoppedOnSymlink, 0xC000_0257: // …, PATH_NOT_COVERED (a DFS link)
            return say(.unsupported, "This is a link to another place, which MatGate does not follow.", .link)
        case notSupported: return say(.unsupported, "The server does not support that.")
        case 0xC000_0236, 0xC000_00BE, 0xC000_00D0: // CONNECTION_REFUSED, BAD_NETWORK_PATH, REQUEST_NOT_ACCEPTED (too many sessions)
            return say(.network, "The server takes no connection.")
        case 0xC000_005E, 0xC000_018D, 0xC000_018B: // NO_LOGON_SERVERS, TRUSTED_RELATIONSHIP_FAILURE, NO_TRUST_SAM_ACCOUNT
            return say(.network, "The server cannot reach its domain.")
        default:
            return lost.contains(status) ? say(.network, "The server ended the session.") : say(.other, "The server reported an error.")
        }
    }

    /// The server forgot the session, the share or the open file: a new connection does.
    static let lost: Set<UInt32> = [
        0xC000_0203, 0xC000_035C, 0xC000_0128, // USER_SESSION_DELETED, NETWORK_SESSION_EXPIRED, FILE_CLOSED
        0xC000_00C9, 0xC000_020C, 0xC000_020D, 0xC000_00B5, // NETWORK_NAME_DELETED, CONNECTION_DISCONNECTED, CONNECTION_RESET, IO_TIMEOUT
        0x0005_0002, 0x005B_0002, // SMB_BAD_TID, SMB_BAD_UID
    ]

    /// The account itself is the trouble, whatever password is typed.
    static let accountTrouble: Set<UInt32> = [
        0xC000_006E, 0xC000_006F, 0xC000_0070, 0xC000_0071, 0xC000_0072, 0xC000_015B, 0xC000_0193, 0xC000_0224, 0xC000_0234,
    ]

    static func hex(_ status: UInt32) -> String {
        let digits = String(status, radix: 16, uppercase: true)
        return "0x" + String(repeating: "0", count: 8 - digits.count) + digits
    }

    /// What the network or this module threw: `FileError`, `SMBLost`, `SMBRefused` or `CancellationError`.
    static func read(_ error: Error) -> Error {
        switch error {
        case is FileError, is SMBLost, is SMBRefused, is CancellationError:
            return error
        case let error as SMBFailure:
            let problem = Self.error(error.status)
            return lost.contains(error.status) ? SMBLost(error: problem) : problem
        case is StreamClosed:
            return SMBLost(error: FileError(.network, "The connection to the server broke off."))
        case let error as NWError:
            return SMBLost(error: FileError(.network, "The connection to the server broke off: \(error.localizedDescription)"))
        case let error as ScreenError:
            return FileError(error.kind == .network ? .network : .other, error.message)
        default:
            // the file on this device: it is gone, or there is no space left
            let isLocal = [NSCocoaErrorDomain, NSPOSIXErrorDomain].contains((error as NSError).domain)
            return FileError(.other, error.localizedDescription, reason: isLocal ? .localFile : nil)
        }
    }

    /// The same for a caller outside of this module: `FileError` or `CancellationError`.
    static func outside(_ error: Error) -> Error {
        switch read(error) {
        case let lost as SMBLost: return lost.error
        case let refused as SMBRefused: return refused.error
        case let other: return other
        }
    }
}
