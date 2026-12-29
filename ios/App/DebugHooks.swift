#if DEBUG
import Foundation
import MatKit
import MatRemoteCore
import UIKit

/// The DEBUG hooks of the tests and screenshots (never in a Release build: `scripts/testflight.sh` looks for them in the binary):
///   MATGATE_RESET=1      a first start: nothing known, everything added kept in a folder thrown away and in memory
///   MATGATE_DEMO=1       an invented library (folders, RDP, VNC, SSH, SMB and SFTP connections – the SSH one opens the invented shell) and an invented Matgate
///                        "Matgate Büro" with its library – seeded anew every start, nothing kept (MATGATE_DEMO_NAME=…: another name for it)
///   MATGATE_DEMO_OWN=1   with it: databases of this device on invented servers that ask everything a server can (`DemoEngine`)
///   MATGATE_SERVER + MATGATE_TOKEN   the test Matgate (a token of a device sign-in of a TEST Matgate with admin@example.com) as the account
///                        `DebugHooks.testAccountID`; with MATGATE_KEEP=1 (`build.sh run`) the token goes into the keychain and the account is kept
///   MATGATE_APPEARANCE=dark|light, MATGATE_NARROW=1 (a narrow window on the iPad; =upright: narrow while held upright), MATGATE_NO_BROWSER=1 (the sign-in opens no page)
enum DebugHooks {
    static let testAccountID = UUID(uuidString: "6d617467-6174-4500-8000-000000000001")!
    static let demoAccountID = UUID(uuidString: "6d617467-6174-4500-8000-0000000000de")!
    /// The invented desk server of MATGATE_DEMO ("MatDesk · desk.example.invalid", docs/MATGATE.md › 18).
    static let demoDeskID = UUID(uuidString: "6d617467-6174-4500-8000-0000000000d5")!

    static var environment: [String: String] { ProcessInfo.processInfo.environment }

    static func flag(_ name: String) -> Bool {
        environment["MATGATE_" + name] == "1"
    }

    /// `MATGATE_DEMO_COPIES`: after each text it gets, the invented desktop copies the next of these: a picture, a photo as a file, two documents
    /// and a folder.
    static func demoCopies() -> [DemoBackend.Copy] {
        guard flag("DEMO_COPIES") else { return [] }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 1280, height: 720), format: format).pngData { context in
            let colours = [UIColor(red: 0.11, green: 0.29, blue: 0.57, alpha: 1).cgColor, UIColor(red: 0.94, green: 0.71, blue: 0.16, alpha: 1).cgColor]
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colours as CFArray, locations: nil)!
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 1280, y: 720), options: [])
        }
        func document(_ name: String, _ size: Int) -> ClipboardFile { ClipboardFile(name: name, data: Data(repeating: 0x20, count: size)) }
        return [
            .picture([UInt8](picture)),
            .files([(ClipboardFile(name: "IMG_2041.png", data: picture), false)]),
            .files([(document("Angebot 2026-118.txt", 318_204), false), (document("Baustelle Nord.csv", 48_211), false), (document("Fotos", 0), true)]),
        ]
    }

    /// A model for the tests, nil without any hook (the app as it runs).
    @MainActor
    static func model() -> AppModel? {
        let server = environment["MATGATE_SERVER"].flatMap { $0.isEmpty ? nil : MatServer.normalize($0) }
        let token = environment["MATGATE_TOKEN"].flatMap { $0.isEmpty ? nil : $0 }
        if flag("RESET") {
            return AppModel(folder: throwaway(), accountSecrets: MemorySecrets(), vaultSecrets: MemorySecrets(), temporary: true, started: false)
        }

        if flag("DEMO") {
            // the terminal's text size of an earlier run is not the demo's
            UserDefaults.standard.removeObject(forKey: TerminalModel.fontSizeKey)
            // nor the session bar of an earlier run (its sides, keys and edge)
            for key in [SessionBarLayout.leftKey, SessionBarLayout.rightKey, SessionBarLayout.keysKey, SessionBarLayout.edgeKey, SessionBarLayout.positionKey, Preferences.barPlacement,
                        Preferences.safeArea, Preferences.sound, Preferences.keyboardFit, Preferences.pasteAfter, ConnectionsAs.home, ConnectionsAs.library, Folded.key] {
                UserDefaults.standard.removeObject(forKey: key)
            }
            let folder = throwaway()
            let secrets = MemorySecrets()
            let model = AppModel(folder: folder, accountSecrets: secrets, vaultSecrets: MemorySecrets(), temporary: true, started: true)
            let seeded = DispatchSemaphore(value: 0)
            let library = model.library, accounts = model.accountStore, desks = model.deskStore
            var data = DemoLibrary.library()
            if flag("DEMO_OWN") { DemoEngine.seed(model.knownHosts) }
            for (connection, password) in liveConnections() + (flag("DEMO_OWN") ? DemoEngine.connections() : []) {
                data.connections.append(connection)
                if !password.isEmpty { model.vault.setPassword(password, for: connection.id) }
            }
            let seededData = data
            Task.detached {
                try? await library.replace(seededData)
                try? await accounts.seed(DemoLibrary.account(), library: DemoLibrary.matgateLibrary())
                await desks.seed(DemoLibrary.deskAccount(), token: "mgd_demo")
                if let server, let token {
                    _ = try? await accounts.signedIn(server: server, token: token, me: testMe(), version: "", name: "MatGate", id: testAccountID)
                }
                seeded.signal()
            }
            seeded.wait()
            return model
        }

        guard let server, let token else {
            return nil
        }

        // the test Matgate beside what the app has; kept only with MATGATE_KEEP=1
        let keep = flag("KEEP")
        let model = keep
            ? AppModel(folder: AppGroup.folder, accountSecrets: AppGroup.matgateKeychain, vaultSecrets: AppGroup.vaultKeychain, temporary: false)
            : AppModel(folder: throwaway(), accountSecrets: MemorySecrets(), vaultSecrets: MemorySecrets(), temporary: true, started: true)
        let seeded = DispatchSemaphore(value: 0)
        let accounts = model.accountStore
        Task.detached {
            _ = try? await accounts.signedIn(server: server, token: token, me: testMe(), version: "", name: environment["MATGATE_NAME"] ?? "MatGate",
                                                   id: testAccountID)
            seeded.signal()
        }
        seeded.wait()
        return model
    }

    static let liveVncID = UUID(uuidString: "6d617467-6174-4500-8000-0000000000f1")!
    static let liveRdpID = UUID(uuidString: "6d617467-6174-4500-8000-0000000000f2")!
    static let liveSshID = UUID(uuidString: "6d617467-6174-4500-8000-0000000000f3")!
    static let liveSftpID = UUID(uuidString: "6d617467-6174-4500-8000-0000000000f4")!
    static let liveFtpID = UUID(uuidString: "6d617467-6174-4500-8000-0000000000f5")!
    static let liveSmbID = UUID(uuidString: "6d617467-6174-4500-8000-0000000000f6")!
    static let liveWebDavID = UUID(uuidString: "6d617467-6174-4500-8000-0000000000f7")!
    /// Every live target: these go to a server also in the demo.
    static let liveIDs: Set<UUID> = [liveVncID, liveRdpID, liveSshID, liveSftpID, liveFtpID, liveSmbID, liveWebDavID]

    /// The throwaway targets of the live UI tests as own connections (beside the invented library of `MATGATE_DEMO`), their passwords in the vault
    /// of this run: `MATGATE_LIVE_VNC=host:port` (+ `MATGATE_LIVE_VNC_PASSWORD`, default demo-pw1) = "Live VNC", `MATGATE_LIVE_RDP_TLS=host:port` (+
    /// `MATGATE_LIVE_RDP_USER`, `MATGATE_LIVE_RDP_PASSWORD`) = "Live RDP". The VNC one keeps the desktop's own size ("native"): the test desktop is
    /// shared with the tests of the engines. `MATGATE_LIVE_SSH=host:port` (+ `MATGATE_LIVE_SSH_USER`, default demo, `MATGATE_LIVE_SSH_PASSWORD`) = "Live SSH".
    /// `MATGATE_LIVE_FILES=host` (+ `MATGATE_LIVE_FILES_PASSWORD`, user demo) = "Live SFTP", "Live FTP", "Live SMB", "Live WebDAV" at the ports of the
    /// throwaway file servers (WebDAV: https with a certificate of its own).
    /// `MATGATE_LIVE_WEB=host` (+ `MATGATE_LIVE_WEB_PASSWORD`, user demo) = "Live http", "Live TLS", … at the ports of `scripts/test-website.mjs`;
    /// `MATGATE_LIVE_WEB_URL` = "Live URL", any other address; `MATGATE_LIVE_PROXMOX` = "Live Proxmox", its port 14885 led to a port 8006.
    /// `MATGATE_LIVE_DB=host` (+ `MATGATE_LIVE_DB_PASSWORD`, user demo) = "Live PostgreSQL", "Live MariaDB" (a certificate of their own) and the same "Klartext" (no
    /// TLS) and "ohne Passwort" (none saved) at the ports 14840 to 14843; `MATGATE_LIVE_MSSQL=host:port` = "Live SQL Server" (user sa, the same password).
    static func liveConnections() -> [(RemoteConnection, String)] {
        func split(_ address: String) -> (String, Int)? {
            guard let colon = address.lastIndex(of: ":"), let port = Int(address[address.index(after: colon)...]) else { return nil }
            return (String(address[..<colon]), port)
        }
        var result: [(RemoteConnection, String)] = []
        if let address = environment["MATGATE_LIVE_VNC"], let (host, port) = split(address) {
            var c = RemoteConnection()
            c.id = liveVncID
            c.name = "Live VNC"
            c.protocolKind = .vnc
            c.host = host
            c.port = port
            c.resolution = "native"
            c.ignoreCertificate = false
            result.append((c, environment["MATGATE_LIVE_VNC_PASSWORD"] ?? "demo-pw1"))
        }
        if let address = environment["MATGATE_LIVE_RDP_TLS"], let (host, port) = split(address) {
            var c = RemoteConnection()
            c.id = liveRdpID
            c.name = "Live RDP"
            c.protocolKind = .rdp
            c.host = host
            c.port = port
            c.userName = environment["MATGATE_LIVE_RDP_USER"] ?? "demo"
            c.ignoreCertificate = false
            result.append((c, environment["MATGATE_LIVE_RDP_PASSWORD"] ?? ""))
        }
        if let address = environment["MATGATE_LIVE_SSH"], let (host, port) = split(address) {
            var c = RemoteConnection()
            c.id = liveSshID
            c.name = "Live SSH"
            c.protocolKind = .ssh
            c.host = host
            c.port = port
            c.userName = environment["MATGATE_LIVE_SSH_USER"] ?? "demo"
            result.append((c, environment["MATGATE_LIVE_SSH_PASSWORD"] ?? ""))
        }
        if let host = environment["MATGATE_LIVE_FILES"], !host.isEmpty {
            for (id, kind, address, port, root) in [(liveSftpID, RemoteProtocol.sftp, host, 14861, "/data"), (liveFtpID, .ftp, host, 14862, ""),
                                                    (liveSmbID, .smb, host, 14864, ""), (liveWebDavID, .webdav, "https://\(host):14866", 0, "")] {
                var c = RemoteConnection()
                c.id = id
                c.name = "Live " + kind.label
                c.protocolKind = kind
                c.host = address
                c.port = port
                c.rootPath = root
                c.userName = "demo"
                c.ignoreCertificate = false
                result.append((c, environment["MATGATE_LIVE_FILES_PASSWORD"] ?? ""))
            }
        }
        if let host = environment["MATGATE_LIVE_WEB"], !host.isEmpty {
            let password = environment["MATGATE_LIVE_WEB_PASSWORD"] ?? ""
            for (name, address, login, ignore) in [("http", "http://\(host):14880/", "", false), ("TLS", "https://\(host):14881/", "", false),
                                                   ("ohne Prüfung", "https://\(host):14881/", "", true), ("Klartext Basic", "http://\(host):14882/", password, false),
                                                   ("Basic", "https://\(host):14883/", password, true), ("Digest", "https://\(host):14884/", "", true),
                                                   ("Weiter", "http://\(host):14880/weiter?nach=http://\(host):14882/", password, false),
                                                   ("Umleitung TLS", "https://\(host):14881/weiter?nach=https://\(host):14883/", password, true),
                                                   ("NTLM", "http://\(host):14886/", password, false)] {
                result.append((website("Live " + name, address, ignore: ignore), login))
            }
        }
        if let host = environment["MATGATE_LIVE_DB"], !host.isEmpty {
            let password = environment["MATGATE_LIVE_DB_PASSWORD"] ?? ""
            for (name, kind, port, login) in [("PostgreSQL", RemoteProtocol.postgres, 14840, password), ("PostgreSQL Klartext", .postgres, 14841, password),
                                              ("MariaDB", .mySQL, 14842, password), ("MariaDB Klartext", .mySQL, 14843, password),
                                              ("ohne Passwort", .postgres, 14840, ""), ("falsches Passwort", .mySQL, 14842, "falsch")] {
                result.append((database("Live " + name, kind, host, port), login))
            }
        }
        if let address = environment["MATGATE_LIVE_MSSQL"], let (host, port) = split(address) {
            result.append((database("Live SQL Server", .sqlServer, host, port, user: "sa"), environment["MATGATE_LIVE_DB_PASSWORD"] ?? ""))
        }
        if let address = environment["MATGATE_LIVE_PROXMOX"], !address.isEmpty {
            result.append((website("Live Proxmox", address, ignore: true), environment["MATGATE_LIVE_WEB_PASSWORD"] ?? ""))
        }
        if let address = environment["MATGATE_LIVE_WEB_URL"], !address.isEmpty { result.append((website("Live URL", address, ignore: true, user: ""), "")) }
        return result
    }

    private static func database(_ name: String, _ kind: RemoteProtocol, _ host: String, _ port: Int, user: String = "demo") -> RemoteConnection {
        var c = RemoteConnection()
        c.name = name
        c.protocolKind = kind
        c.host = host
        c.port = port
        c.userName = user
        c.database = "demo"
        c.ignoreCertificate = false
        return LibraryRules.normalize(c)
    }

    private static func website(_ name: String, _ address: String, ignore: Bool, user: String = "demo") -> RemoteConnection {
        var c = RemoteConnection()
        c.name = name
        c.protocolKind = .website
        c.url = address
        c.userName = user
        c.ignoreCertificate = ignore
        return LibraryRules.normalize(c)
    }

    /// Whether a session opens the invented desktop (`MATGATE_DEMO`): every connection of the invented library and the invented Matgate – not
    /// the live targets and not the test Matgate.
    @MainActor
    static func opensDemo(_ target: SessionTarget) -> Bool {
        guard flag("DEMO") else { return false }
        if let id = target.connectionID, liveIDs.contains(id) { return false }
        if target.matgateAccountID == testAccountID { return false }
        return true
    }

    private static func testMe() -> MatgateMe {
        let user = environment["MATGATE_ACCOUNT"] ?? "admin@example.com"
        return MatgateMe(user: MatgateMe.User(id: "", userName: user, displayName: user), deviceId: "test", deviceName: nil, version: nil)
    }

    /// A folder of this run only.
    private static func throwaway() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MatGate-test-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}

/// The invented library of the screenshots (`MATGATE_DEMO=1`): no real host, no real person.
enum DemoLibrary {
    /// The invented names in the language of the app (the pictures of the App Store are taken in both).
    static func text(_ german: String, _ english: String) -> String {
        Locale.preferredLanguages.first?.hasPrefix("en") == true ? english : german
    }

    static func library() -> LibraryData {
        let now = Date()
        let office = RemoteFolder(id: UUID(uuidString: "11111111-0000-4000-8000-000000000001")!, name: DemoLibrary.text("Büro", "Office"))
        let home = RemoteFolder(id: UUID(uuidString: "11111111-0000-4000-8000-000000000002")!, name: DemoLibrary.text("Zuhause", "Home"))
        let lab = RemoteFolder(id: UUID(uuidString: "11111111-0000-4000-8000-000000000003")!, name: DemoLibrary.text("Werkstatt", "Workshop"), parentId: home.id)

        func connection(_ name: String, _ kind: RemoteProtocol, _ host: String, folder: RemoteFolder?, user: String = "", favorite: Bool = false,
                        port: Int = 0, root: String = "", notes: String = "", used: TimeInterval? = nil) -> RemoteConnection {
            var c = RemoteConnection()
            c.name = name
            c.protocolKind = kind
            c.host = host
            c.port = port
            c.rootPath = root
            c.folderId = folder?.id
            c.userName = user
            c.isFavorite = favorite
            c.notes = notes
            c.ignoreCertificate = false
            c.lastUsed = used.map { NetDate(now.addingTimeInterval(-$0)) }
            return c
        }

        var data = LibraryData(folders: [office, home, lab])
        data.connections = [
            connection(DemoLibrary.text("Arbeitsplatz Anna", "Anna’s desk"), .rdp, "192.168.10.21", folder: office, user: "anna", favorite: true, notes: DemoLibrary.text("Der Rechner am Fenster", "The computer by the window"), used: 3600),
            connection(DemoLibrary.text("Buchhaltung", "Accounts"), .rdp, "buchhaltung.local", folder: office, user: "anna"),
            connection(DemoLibrary.text("Terminalserver", "Terminal server"), .rdp, "ts01.buero.local", folder: office, user: "anna", port: 3390, used: 7200),
            connection(DemoLibrary.text("Mediacenter", "Media centre"), .vnc, "192.168.1.40", folder: home, favorite: true, used: 86_400),
            connection("Raspberry Pi", .vnc, "raspberrypi.local", folder: lab, port: 5901, used: 172_800),
            connection(DemoLibrary.text("3D-Drucker", "3D printer"), .vnc, "192.168.1.77", folder: lab),
            connection(DemoLibrary.text("Laptop Ben", "Ben’s laptop"), .rdp, "laptop-ben.local", folder: nil, user: "ben"),
            connection(DemoLibrary.text("NAS-Konsole", "NAS console"), .ssh, "nas.local", folder: nil, user: "admin"),
            // files: after "NAS-Konsole" by name, so nothing the UI tests open moves down
            connection(DemoLibrary.text("Netzlaufwerk", "Shared drive"), .smb, "nas.local", folder: nil, user: "anna", root: DemoLibrary.text("Daten", "Data")),
            connection(DemoLibrary.text("Webserver", "Web server"), .sftp, "web01.example.invalid", folder: nil, user: "deploy", root: "/var/www"),
        ]
        // a known id: the UI test of the widgets opens it by its address
        data.connections[0].id = UUID(uuidString: "22222222-0000-4000-8000-000000000001")!
        return data
    }

    static func account() -> MatgateAccount {
        // the invented Matgate opens its database, website and files with invented answers (its version stays the one of the screenshots)
        MatgateAccount.demoWithData = DebugHooks.demoAccountID
        var account = MatgateAccount(id: DebugHooks.demoAccountID, name: DebugHooks.environment["MATGATE_DEMO_NAME"] ?? DemoLibrary.text("MatGate Büro", "MatGate Office"),
                                     serverUrl: "https://gate.example.invalid")
        account.userName = "anna"
        account.displayName = DemoLibrary.text("Anna Beispiel", "Anna Sample")
        account.deviceId = "demo"
        account.lastVersion = "0.74.0"
        account.libraryRevision = "demo-1"
        account.libraryFetched = Date()
        return account
    }

    static func deskAccount() -> DeskAccount {
        DeskAccount(id: DebugHooks.demoDeskID, name: "Support", serverUrl: "https://desk.example.invalid", kind: "matdesk", version: "0.9.0",
                    features: ["screen", "viewmode", "computers", "invites"], userName: "anna", displayName: DemoLibrary.text("Anna Beispiel", "Anna Sample"), deviceId: "demo")
    }

    /// The hosts of the invented desk server: two QuickDesk hosts waiting (one with a note, one taken by a colleague) and an installed device.
    static func deskSessions() -> [DeskSessionEntry] {
        let now = Date()
        return [
            DeskSessionEntry(deskId: "482913570", name: "Praxis Dr. Weber – Empfang", os: "Windows 11", kind: "quick", since: now.addingTimeInterval(-240),
                             invite: "Drucker druckt nicht", viewMode: true),
            DeskSessionEntry(deskId: "731004982", name: "MacBook Frau Kaya", os: "macOS 26", kind: "quick", since: now.addingTimeInterval(-60), viewMode: true,
                             takenBy: "Ben"),
            DeskSessionEntry(deskId: "905118244", name: "Kasse 2", os: "Windows 11", kind: "device", since: now.addingTimeInterval(-86_400), viewMode: true),
        ]
    }

    static func matgateLibrary() -> MatgateLibrary {
        var user = MatgateLibraryUser()
        user.userName = "anna"
        user.displayName = DemoLibrary.text("Anna Beispiel", "Anna Sample")
        user.canCreatePrivate = true
        user.canCreateShared = true
        var library = MatgateLibrary(
            revision: "demo-1",
            user: user,
            folders: [MatgateFolderItem(path: "Server"), MatgateFolderItem(path: "Server/Linux", parent: "Server"), MatgateFolderItem(path: DemoLibrary.text("Kunden", "Customers"))],
            connections: [
                MatgateConnectionItem(id: UUID(uuidString: "22222222-0000-4000-8000-000000000001")!, name: DemoLibrary.text("Dateiserver", "File server"), protocolName: "rdp", host: "fs01.intern",
                                      folder: "Server", hasStoredLogin: true),
                MatgateConnectionItem(id: UUID(uuidString: "22222222-0000-4000-8000-000000000002")!, name: DemoLibrary.text("Build-Server", "Build server"), protocolName: "vnc", host: "build.intern",
                                      folder: "Server/Linux", hasStoredLogin: true),
                MatgateConnectionItem(id: UUID(uuidString: "22222222-0000-4000-8000-000000000003")!, name: DemoLibrary.text("Empfang", "Reception"), protocolName: "rdp", host: "empfang.intern",
                                      level: "ReadOnly", hasStoredLogin: true),
                MatgateConnectionItem(id: UUID(uuidString: "22222222-0000-4000-8000-000000000004")!, name: DemoLibrary.text("Kunde Müller", "Miller Ltd"), protocolName: "rdp", host: "10.8.0.12",
                                      folder: DemoLibrary.text("Kunden", "Customers")),
                MatgateConnectionItem(id: UUID(uuidString: "22222222-0000-4000-8000-000000000005")!, name: "Router", protocolName: "ssh", host: "router.intern",
                                      folder: "Server/Linux"),
                MatgateConnectionItem(id: DemoData.shop, name: DemoLibrary.text("Warenwirtschaft", "Stock control"), protocolName: "postgres", host: "db.intern", port: 5432,
                                      hasStoredLogin: true),
                MatgateConnectionItem(id: DemoData.router, name: DemoLibrary.text("Router-Verwaltung", "Router admin"), protocolName: "website", host: "router.intern"),
                MatgateConnectionItem(id: UUID(uuidString: "22222222-0000-4000-8000-000000000008")!, name: DemoLibrary.text("Zentrale Ablage", "Team files"), protocolName: "webdav",
                                      host: "https://cloud.intern/dav", hasStoredLogin: true),
                MatgateConnectionItem(id: DemoMatgate.workshop, name: DemoLibrary.text("Müller Werkstatt", "Miller workshop"), protocolName: "agent", host: "",
                                      folder: DemoLibrary.text("Kunden", "Customers"), level: "Edit"),
                MatgateConnectionItem(id: DemoMatgate.till, name: DemoLibrary.text("Müller Kasse", "Miller till"), protocolName: "agent", host: "",
                                      folder: DemoLibrary.text("Kunden", "Customers")),
            ])
        // what Anna may do: manage some, change some, only use the others ("Kunde Müller") or watch ("Empfang")
        for index in library.connections.indices {
            var item = library.connections[index]
            let name = item.name
            let manages = [text("Dateiserver", "File server"), "Router", text("Warenwirtschaft", "Stock control"), text("Router-Verwaltung", "Router admin")].contains(name)
            if manages || item.protocolName == "vnc" || item.protocolName == "webdav" { item.level = manages ? "Manage" : "Edit" }
            item.canDelete = manages
            if item.protocolName == "website" { item.url = "http://router.intern/" }
            if item.protocolName == "webdav" {
                // the sign-in of the team, kept once for several connections
                item.credentialName = text("Team-Zugang", "Team sign-in")
                item.userName = "team"
            } else {
                item.hasPassword = item.hasStoredLogin
            }
            item.ignoreCertificate = item.protocolName == "rdp"
            library.connections[index] = item
        }
        return library
    }
}
#endif
