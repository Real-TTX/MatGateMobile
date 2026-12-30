# CLAUDE.md

Guidance for working in this repository. Keep it in sync with the code. The commands and the paths of code below are relative to `ios/` (`cd ios`);
`docs/` is at the root of the repository.

## What this is

MatGate for iOS (native SwiftUI, iOS 17+, iPhone and iPad) in `ios/` – the remote desktop client of [Matgate](https://github.com/Real-TTX/Matgate) on
iPhone and iPad (what ThixGate is on Windows and macOS); `android/` is a placeholder. It connects to computers itself (RDP, VNC, SSH – our own engines in
the Swift package `ios/Packages/MatRemote`) and, as an add-on, to a Matgate (device sign-in, its library, a session through Matgate). Until 13.12.2026 the
app lived in MatMobile (`Apps/MatGate`, `Packages/MatRemote`, `docs/MATGATE.md`; history kept, MatMobile archived). Shared code is the Swift package
**MatKit** ([github.com/Real-TTX/MatKit](https://github.com/Real-TTX/MatKit), its CLAUDE.md says what is in it), taken by its tag in `ios/project.yml`
(0.2.0: `KeychainStore(accessible:)`, `MatTheme.gate`; 0.3.3: `MatSignInButton`, the filled "Weiter" below the address); `MATKIT_LOCAL=1 scripts/mac.sh …` builds with the checkout of MatKit beside this repository
(`Development/MatKit`) instead – for changing both together (then tag MatKit and raise `from:` here). The UI tests' base `IPadScreenshotCase` is MatKit's
product `MatTestSupport`.

Bundle ID `info.schmoldt.matgate`, the app group, App Store Connect and TestFlight are those of before (the repository plays no part in them).

thirds of a split; an iPhone held across is wide but low and stays the phone, so do Slide Over and a third of the iPad. Wide: a `NavigationSplitView`
with a sidebar instead of the `TabView` (the pages are the tabs' views, each with its own `NavigationStack`; held upright iPadOS 26 keeps the sidebar
beside the page too), forms and lists of settings no wider than a page (`.matReadableWidth()` after a `Form`/`List`: `MatLayout.readableWidth` 680
centred by `safeAreaPadding` – NOT `contentMargins`: on iPadOS 26 the page reaches under the floating sidebar, whose safe area swallowed the leading
margin; the width measured is `size.width`, which already leaves the sidebar out), grids more columns of the phone's tile size (`MatLayout.columns`:
4 → 8 upright, 11 across). A narrow window keeps exactly the phone's layout. Sheets are form sheets on the iPad by themselves. **Texts that name the
iPhone** say "iPad" there: `node scripts/device-strings.mjs` writes for every key of a German table whose English text names the iPhone a variant per
device into the stringsdicts of en.lproj and de.lproj (`NSStringDeviceSpecificRuleType`, between `<!-- device: begin/end -->`; format specifiers
work; the folder "iPhone" of a phone's backup is kept) – the code keeps its one key; `check-strings.mjs` says when they are stale. A page that loads in
`.task` must take a cancelled load quietly: the split view makes a detail page anew when it is chosen (on the phone the `TabView` kept it).

## MatGate (`ios/`)

The remote desktop client of the gate family (Matgate on the server, ThixGate on Windows and macOS): RDP and VNC with OUR OWN engines (Swift ports of
Matgate's `Mat.Remote` in `Packages/MatRemote`, user 11.12.2026: "rdp selbst implementieren ist die bessere wahl"), first without any server, Matgate as
an add-on. The concept, the engines and the build steps: `docs/MATGATE.md`. Bundle `info.schmoldt.matgate`, app group `group.info.schmoldt.matgate`
(also the keychain access group), extension `info.schmoldt.matgate.widgets` (`docs/MATGATE.md` › 21: code of both in `WidgetShared`, no address and no secret in its file), Matgate device client `matgate-ios`, iPhone and iPad, iOS 17, `UIApplicationSupportsIndirectInputEvents`,
`UIApplicationSceneManifest.UIApplicationSupportsMultipleScenes` (sessions in windows of their own: `WindowGroup(id: "session", for: String.self)`),
`ITSAppUsesNonExemptEncryption` NO (TLS is the system's; SSH and SMB 3: docs/MATGATE.md D8, the owner's to confirm). Accent: `MatTheme.gate` #0a7d57 (Matgate's MatUi accent, `MatgatePlatform.Accent`) only as a
FILL, `gateText` (#176b5b light / #5bc2a8 dark – Matgate's own palette) for text, symbols and the tint; AccentColor the same, `LaunchBackground` #0a7d57.

- **Scale** (11.12.2026, as Matgate's page): "An Fenster anpassen" (`auto`) takes `SessionModel.scale` (25–300 %, default 50 % phone / 100 % tablet, `screen.scale.<SessionID>` in the defaults): `fit` = view ÷ scale, `fitSize` clamps 320×200…4096×2304. The bar's display button opens `DisplayPanel` (a popover: the bar's placement, quality, resolution, scale steps + slider, the numbers in the picture and their corner, the safe area on the phone, Ganzes Bild); the bar stays while it is open; on a phone held across the panel scrolls (`ViewThatFits`). Tests: `SessionModelTests.testTheScaleOfFitToWindow…`, tour `test4DemoSession` (33, 33b, 34b).
- **Engines** (`Packages/MatRemote`, iOS 17 / macOS 14, no UIKit, no MatKit; tested with `swift test` on the Mac, not in a simulator). PORTS of
  Matgate's `Mat.Remote` (and of ThixGate where noted) with their names, comments and unit tests as vectors – **change both** (Matgate and here; the
  table of origins and deviations is `docs/MATGATE.md` › 14):
  - `MatRemoteCore`: the contract `ScreenBackend.swift` (Matgate `Mat.Remote/ScreenBackend.cs`), `Framebuffer` (BGRX top-down, 64-byte aligned,
    `stride == width*4`, dirty rects ≤ 16 taken by the renderer), `Wire`, `ByteStream`, `Zlib` (`Inflater` over the system's libz, `CZlib`);
    `UnicastDNS` (`CResolv` over libresolv: the network's DNS servers asked directly when the system's resolver – iOS sends *.local only by
    multicast – does not find a name; then `<name>.local`; MATGATE.md › 2);
    `NetworkTransport` + `StartTLSFramer` + `Certificate` (our own – Matgate uses `SslStream`: TCP, a framer below TLS for the plaintext part, then
    `startTLS()` on the same connection; the certificate to `TLSSettings.check`, `TLSPeer.publicKey` for CredSSP; no resumption; MATGATE.md › 2 has its
    design and limits); `KeyTables`/`KeyBar` (Matgate `Agent/AgentScreenPage.cs` tables, `Matgate/Models/KeyBar.cs`; ThixGate `Sessions/KeyMap.cs` as
    parity), `TouchInterpreter`/`ViewTransform` (the touch and pan-and-zoom code of `AgentScreenPage.cs`), `ReconnectPolicy`, `DemoBackend` (no C#).
  - `MatRDP`: `Security/` (`Mat.Remote/Rdp/Security`: MD4, RC4, NTLMv2, TsRequest DER, CredSSP v6), `Graphics/` and `Orders/` (`Rdp/Graphics`,
    `Rdp/Orders`), `Channels/` (`Rdp/Channels` without drives: static/dynamic, cliprdr, DisplayControl, rdpsnd, rdpdr), `RdpBackend` (`RdpBackend.cs`
    + `Rdp/RdpClient*.cs`: `RdpClient` with `+Connection` (X.224, STARTTLS – once more with TLS 1.2 when the system's TLS 1.3 refuses Windows' own RDP certificate, MATGATE.md › 2 –, CredSSP, MCS/GCC, Client Info), `+Session` (licence, Demand/Confirm Active, fast-path, bitmaps and orders under the framebuffer lock per bitmap, pointers, error info), `+Input`; `RdpOptions`, `RdpErrorInfo`; a running read loop closes the channels when it ends, else `dispose`, else `deinit` – an open dynamic channel keeps its manager alive).
  - `MatVNC`: `Mat.Remote/Vnc/*` + `Mat.Remote/VncBackend.cs` (RFB 3.3–3.8, VNC auth, ARD, VeNCrypt – X509 only with the certificate checked, over a
    second connection –, Tight/ZRLE/Hextile/RRE/CopyRect/Raw, cursor, desktop size, fence, extended clipboard).
  - `MatgateScreen`: Matgate's screen socket `/app/api/screen/{id}` as ThixGate `ThixGate.Core/Business/MatgateScreen.cs` (`MatgateScreenBackend`,
    `WebSocketChannel` – `NWProtocolWebSocket` with the Bearer header –, `ScreenWire`, `TileDecoder`, `ScreenJSON`).
  - `MatSSH` (its own product – only it pulls in SwiftNIO; our own, no C# – Matgate's `EndpointMapping.Ssh.cs` is the reference of behaviour):
    `SSHTerminal` on SwiftNIO SSH 0.15.4 (Apache 2.0; our copy with RSA, `Packages/swift-nio-ssh`, see its `MATGATE.md`) over NIO Transport Services (Network.framework): host key → `SSHHost.trust`
    (`SSHHostKey`: SHA-256 hex + OpenSSH's "SHA256:…"), sign-in key first (passphrase asked, three tries) then the stored password once then asked
    three times (cancel = `.cancelled`, out of tries = `.logonFailure`; MatGate closes the connection itself when it gives up), a PTY
    (`xterm-256color`) and a shell, `resize` = window change, `exit N`/signal = `.remoteClosed("exit N")` (never reconnected by itself).
    `SSHPrivateKey`: OpenSSH files (bcrypt_pbkdf ported from OpenBSD – `BcryptPBKDF`, `BlowfishConstants` from π – AES CTR/CBC), PKCS#8, SEC1, PKCS#1;
    Ed25519, ECDSA and RSA (`RSAKeyFile`: 2048–8192 bits, `rsa-sha2-512`/`-256` as the server's `server-sig-algs` says, never SHA-1; the host
    key type a server is known by is asked for first – `knownHostKey` –, else RSA last), no keyboard-interactive (docs/MATGATE.md › 16).
    `SSHConnection` is what the terminal and SFTP share (TCP, host key, sign-in, one session channel). `SFTPFileSystem` (`RemoteFileSystem` of
    `MatFiles`) is our own SFTP 3 client: `SFTPWire` (packets; a server's lengths are checked, ≤ 256 KB a packet), `SFTPSession` (requests by number,
    30 s of silence = dead), 64 × 32 KB on the way, one new connection by itself without questions, an overwrite through a neighbour `.matgate-….part`
    and posix-rename (else in place), a move never with it. Tests: `FakeSSHServer` (SwiftNIO SSH's server and a tree in memory on the loopback),
    `LiveSFTPTests` (`MATGATE_LIVE_FILES`, `_PASSWORD`, `_KEY` = the path of a key file on the Mac).
  - **The contract**: `ScreenBackend` (`connect(host:)`, `run() -> EndReason`, `send(RemoteInput)`, `resize(to:)`, `setClipboard(_:paste:)`,
    `secureAttention()`, `requestFullUpdate()`, `setQuality(_:)`, `close()`, `framebuffer`, `capabilities`), `ScreenHost` (`credentials`, `trust`,
    `event`), `RemoteInput` (the browser's `t` = m/b/w/k/u/r), `BackendEvent`, `EndReason`, `ScreenError`. The app talks to the engines only through it.

- **Library** (`Shared/Library.swift`, `LibraryStore.swift`): ThixGate's `library.json` (ThixGate `src/ThixGate.Core/Models/Library.cs`, written by
  System.Text.Json with its defaults and string enums): PascalCase keys (read in any case), lowercase GUIDs, `null` written, moments as .NET writes them
  (`NetDate` keeps the text it came as while unchanged – seven digits of a second, the offset), enums by name (numbers read too). `RemoteFolder`,
  `RemoteConnection` with ALL of ThixGate's fields (monitors, drives, key file, URL … kept) and MatGate's own `PointerMode`/`CmdKey`/`GfxVideo`/`FtpPlain` (written
  only when set), unknown keys of every record in `others`; `LibraryData` keeps ThixGate's credentials, tombstones and sync marks as they came.
  `RemoteProtocol`: `rdp`, `vnc` (`isScreen`), `ssh` (`isTerminal`), `sftp`, `ftp`, `smb`, `webdav` (`isFiles`), `website` (`isWebsite`, "Web"), the databases (`isDatabase`, `databases`: `MsSql`, `MySql`, `Postgres`), `other(name)` – a protocol the app does not know is kept and shown dimmed ("In MatGate noch nicht"); an SSH or SFTP connection (`hasKey`) keeps `KeyFile` (the NAME of the key here, its text in the vault). `LibraryRules` =
  ThixGate's `Normalize` + `Validate` (name ≤ 120, its host pattern, port, resolution `auto|native|WxH`, notes ≤ 4000, folders: no twin names on a
  level, no folder in itself) with English keys (German "du"); `NextStamp`; deleting a folder moves its content up; deletes leave ThixGate's tombstones.
  `LibraryStore` is an actor writing atomically into `MatGate/` of the app group; a broken file is kept as `library.json.broken-<time>`. A connection
  made in MatGate checks its certificate (`ignoreCertificate` false; ThixGate's default stays true for read files).
- **File connections in the library** (26.12.2026, owner: "MatGate Mobile fehlt SMB, WEBDAV, FTP, SFTP"; docs/MATGATE.md › 19): the fields as ThixGate's –
  `RootPath` = the root of the connection ("/home/anna", SMB "share/folder") –; WebDAV's `Host` may be a whole URL (`LibraryRules.isWebAddress`: http/https,
  no user, no query; it has its own port, so `Port` is 0), a name alone is https at 443 and http at any other port (Matgate's `WebDavBaseUri`);
  `FtpPlain` = never TLS. `LibraryRules.normalize` empties what the kind does not have (a changed kind keeps nothing hidden of the one before).
  `isUnencrypted`/`skipsCertificate` make the badges and the hints of the form. Never a `SessionTarget`: `AppModel.open` and `connect(to:as:)` set
  `FilesWindow` (`FilesTarget`), `fileTarget(for:)` gives the engine's `FileTarget` with the password, key and passphrase of the vault. A Matgate's open
  from Matgate 0.102.0 on (`MatgateAccount.hasFiles` → item `opensFiles` → `ConnectionEntry.opensFiles`); what an older Matgate has not for the app
  (terminal, database, website, files: `needsNewerMatgate`) says "Dieser MatGate-Server braucht ein Update". The kinds: `ProtocolPicker` (a menu in the
  two groups of Matgate's form, signs as pictures of `ProtocolSign`), Home's row `WrappingRow` in the order of Matgate's page (`QuickAddress.kinds`);
  `QuickAddress` reads sftp://, ftp://, smb://, dav(s)://, "smb nas", `\\server\share` with the path as the start folder, and http(s):// as a website. DEBUG: "Netzlaufwerk" (SMB) and
  "Webserver" (SFTP) of the demo, "Zentrale Ablage" (WebDAV) of its Matgate; `MATGATE_LIVE_FILES=host` (+ `_PASSWORD`, user demo) adds "Live SFTP/FTP/SMB/
  WebDAV" (ports 14861, 14862, 14864, 14866; `DebugHooks.liveIDs` go to their server also in the demo). Tests `FileConnectionTests`, `QuickAddressTests`,
  UI `FileFormTests`.
- **Tree** (`Shared/LibraryTree.swift`): ThixGate's `LibraryService.Tree` – own folders, then connections, by name; then one section per SIGNED-IN
  Matgate from the copy of its library (the folders of the library and the paths of its connections, protocols ThixGate knows), Matgates by name; a search
  keeps the matches and the folders above them. Matgate folder ids = ThixGate's `LibraryTreeRow.MatgateFolderId` (SHA-256 of `"{accountId:N}/{path.lower}"`,
  the first 16 bytes read as .NET's `new Guid(bytes)` – vectors computed by .NET in the tests). `ConnectionEntry` (`local:<uuid>` /
  `matgate:<account>:<connection>` = the SessionID), `SessionTarget`.
- **Secrets** (`Shared/AppGroup.swift`): MatKit `KeychainStore(…, accessible: .afterFirstUnlockThisDeviceOnly)` – `Vault` (service
  `info.schmoldt.matgate.vault`, account `conn:<uuid>`, only with "Im Schlüsselbund speichern") and the Matgate tokens (`info.schmoldt.matgate.matgate`,
  account `<accountId>`). Never in a file, the defaults or a screenshot. `MemorySecrets` for the tests and `MATGATE_RESET`/`MATGATE_DEMO`.
- **Certificates** (`Shared/KnownHosts.swift`): `known-hosts.json`, `host:port` (lowercase, IPv6 in brackets) → SHA-256 (+ subject, trusted at);
  `verdict` = known / unknown / changed(previous). Thread-safe (the sessions ask while they connect). Settings › Zertifikate forgets one or all, also a server that was only
  encrypted (`encryptedOnly`: nobody was asked about its certificate).
- **Matgate** (`Shared/MatgateAPI.swift`, `MatgateAccount.swift`): MatKit `MatClient` on `<server>/app/api`; `health` (`GET <server>/health`, `app ==
  "matgate"`), `startSignIn` (`device/start`, client `matgate-ios`), `waitForToken`, `me`, `library(revision:)` (`If-None-Match: "<revision>"` → 304 =
  `.notModified`; its own `URLSession` without a cache), `logout`; every 401 = `MatgateError.signedOut`. `MatgateAccounts` (actor): `accounts.json`
  (`MatgateAccount`, never the address as the default name: "Matgate", "Matgate 2"), the copies `matgate/<id>.json` (the bytes as Matgate sent them), a
  sign-in of the same server and person keeps the account; `signIn` (the end of a device sign-in: `me`, tried again after 1 and 2 s – when it still
  cannot be read the account is KEPT with the token and the sign-in's `accountName` – Matgate's DISPLAY name, shown, never taken as the user name;
  the one signed-out account of that server is reused, else a new one –, because Matgate lists the device from that moment; only a 401 keeps nothing; an account not saved restores the keychain and signs the token out); `refresh` (`/health` first, as ThixGate's
  `RefreshLibraryAsync`: no token to an address that is no Matgate (`notMatgate`), `unreachable` (also a 5xx of `/health`: a Matgate restarting
  behind its proxy) without asking further, the version into
  `lastVersion`; 304 keeps the copy; 401 deletes token and copy, the account stays signed out), `signOut` (`POST logout`, best effort).
  **Changing a Matgate's connections** (27.12.2026, owner: "connections editieren und pflegen … und nicht nur die lokalen verbindungen"; docs/MATGATE.md › 20):
  `Shared/MatgateChange.swift` – `MatgateDraft` (the form's fields; `change(from:login:)` = ONLY what differs, nil = as it is; `follow` = somebody else changed it
  meanwhile), `MatgateConnectionChange` (the body), `MatgateRefusal` (code + field → words). `AppModel.save(_:as:on:)`/`delete(_:on:)` → `MatgateAccounts` (`/health` first, then
  the change, the answer into the copy in memory at once, the library read again behind it). Rights: `canEdit`, `canDelete`, `user.canCreate`; password and key
  only with `hasConnectionLogin` (0.103.0). **A password or key typed for a server goes to the server and nowhere else**: no keychain, no file, no log, no
  `.password` content type. Demo: `DemoMatgate` (in memory). Tests `MatgateChangeTests`, UI `MatgateEditTests`.
  `AppModel.refreshAll`: at the start, on returning (at most once a minute), pull to refresh, every 5 min. Matgate's library JSON is camelCase;
  ThixGate's `library.json` PascalCase.
- **Views** (`App/`): `WelcomeView` ("Auf diesem Gerät loslegen" first, "Mit Matgate anmelden"), `SignInView` ("Server hinzufügen": address → MatGate or MatDesk → the code or the browser; the code
  step never shows the address; `SFSafariViewController` unless `MATGATE_NO_BROWSER`), phone: `PhoneRootView` tabs Home (`HomeView`: open sessions as cards, favourites, used last; "+" = new connection only) · Verbindungen · Sitzungen · Einstellungen
  (`LibraryHome`: Favoriten, Auf diesem Gerät, one section per Matgate, a search over all; `ScopeView` = a level; the session full screen), wide
  (`@WideLayout`): `LibrarySplitView` – sidebar Home, Offene Sitzungen, Favoriten, Auf diesem Gerät (folder tree, `OutlineGroup`), one section per Matgate, the
  settings as a sheet; detail = a `ScopeView` or the session. `ConnectionRow` (tap = connect; context menu Verbinden, In neuem Fenster öffnen (iPad),
  Bearbeiten, Favorit, Löschen; swipes; badges Unverschlüsselt (VNC, FTP without TLS, WebDAV and websites over http), Zertifikat nicht geprüft, Nur ansehen, In MatGate noch nicht). `LibraryEditor` +
  `libraryEditing()` (the form, folder names, the questions before deleting – presented at the root of the window). `ConnectionForms` shows `ConnectionForm` (this device) or
  `MatgateConnectionForm` (a server); a new one may change between them with "Speichern auf", what was typed goes along (`NewConnection`: a draft per place, `leave` hands over what was changed – a new field of either form belongs there). `ConnectionForm` (name, kind,
  host, port, start folder (files), user, domain (RDP, SMB), password + "Im Schlüsselbund speichern" – typing a password switches it on unless it was set by hand (11.12.2026:
  a typed password was thrown away with the switch off and asked for again) –, folder, quality, resolution, keyboard layout and certificate (RDP), notes,
  favourite). `SettingsView` (`MatAppHeader` – logo, name, version only –, `ServersSection`: MatGate and MatDesk servers in one list → `ServerView` (`Shared/ServerEntry.swift` joins accounts of one address), Touch, Tastatur, Zwischenablage – the keys
  in `Shared/Preferences.swift` –, Zertifikate → `KnownHostsView`, Über: the pages on matthix.de (`privacyPolicy`, `help`, `imprint`), Lizenzen → `LicencesView`). Every Form/List `.matReadableWidth()`.
- **Sessions** (`Session/`, docs/MATGATE.md › 6–8): `SessionManager` (one `SessionModel` per target, kept across scenes; `open(_:present:)`,
  `close`, `sessions`, `presented`, `session(_:)`, `model(_:)`; soft caps 4/8 = `capWarning`; the background task and `NWPathMonitor` – a new path
  reconnects live sessions). `SessionContext` injects everything (connections, Matgate tokens, vault, known hosts, defaults, `SessionClock`,
  `makeBackend` → `BackendRequest` → `SessionBackends.make`: `RdpBackend`, `VncBackend`, `MatgateScreenBackend`, `DemoBackend`). `SessionModel`
  (@MainActor @Observable; each backend gets a `SessionHost` bound to its generation – it holds the model weakly, so a closed
  session is freed, and drops what a backend replaced by a reconnect or of a closed session still asks or says): phases waiting/connecting/authenticating/certificate/live/reconnecting/suspended/ended; the view's size in
  points, even, 640×400…4096×2304 (`fitSize`), "auto" resized 400 ms after the last change; credentials → `CredentialSheet` ("Passwort speichern" only
  for own connections, into the vault; what was typed is used again on a reconnect, never kept for Matgate); trust → `KnownHosts` (known: silently,
  unknown: `CertificateSheet` Vertrauen/Nur diesmal/Abbrechen, changed: a blocking red warning, Abbrechen first); reconnect by `ReconnectPolicy`
  (1/2/4/8/15 s, ≤ 60 s; never after taken, a refused sign-in or certificate, a close); background: `.releaseAll`, no drawing, suspended when iOS's
  time is up, connected again (+ `requestFullUpdate`) on return. `RenderView` (Metal from a source string – no .metal file –, one bgra8Unorm texture,
  only dirty rects, alpha forced 1, linear < zoom 2 ≤ nearest; CoreGraphics without Metal or with `MATGATE_RENDER=cg`). `SessionInputView` (touches →
  `TouchInterpreter` with the settings right click, hold ring and `Preferences.holdMs` 400/550/850, iPad mouse/trackpad: hover, `.indirectPointer` buttons, scroll ×1.2, pinch; hardware keys → `KeyTables.hardwareKey` with ⌘ = Ctrl
  or Win and ⌥-characters as text; `UIKeyInput`; paste via the clipboard card's `PasteButton`/⌘V only; the remote cursor layer, the hold ring; a `CADisplayLink`;
  DEBUG `accessibilityValue` "phase=… size=WxH frames=N variety=0.xx … view=WxH" of `sessionScreen`). the session bar (`Session/SessionBar.swift`,
  docs/MATGATE.md › 7: the ONE bar, never hidden – folded `bar.menu`, `switchSession` (the number → `OpenSessionsSheet`, the cards of `Session/OpenSessions.swift`), `bar.keyboard`, `bar.paste`; unfolded also `toLibrary`/`display`/
  `disconnect` and `bar.keys`/`clipboard`/`pointer`/`wholePicture`/`secureAttention`; `SessionBarHost` over the picture, `SessionBarStrip` beside it around the
  island – a terminal's as well; the SAME bar as Matgate's page on a phone (Matgate `Web/HtmlViews.PhoneBar.cs`, 24.12.2026): change both –; panels `keyPanel` (sticky modifiers in `SessionModel.sticky`) and `ClipboardPanel` – Zum PC / Aufs iPhone / Als Tastendrücke eintippen / the
  session's history –; `BarCustomizeView`); `SessionBarLayout` (`sessionBar.*` defaults). `SessionView` (phone: full screen, `onLibrary:`; iPad: the whole screen
  as well since 25.12.2026, `onHome:` – no status bar, sidebar or page's bar (`LibrarySplitView.showsSession`), Home and the tabs `sessionTabs` in the one line above the session (`PadLine`),
  both closures always by their names, "In neuem Fenster öffnen"; one view shows a session at a time – `claim`; a window that closes hands it back to the tab on screen; black only behind the picture – painted into
  the safe areas it greyed the light window under iPadOS 26's glass). DEBUG: `MATGATE_DEMO` opens every
  invented connection as `DemoBackend` ("NAS-Konsole" as `DemoTerminal`, an invented shell that asks an invented host key); `MATGATE_LIVE_VNC` (+ `_PASSWORD`), `MATGATE_LIVE_RDP_TLS` (+ `_USER`, `_PASSWORD`) and `MATGATE_LIVE_SSH` (+ `_USER`, `_PASSWORD`) add "Live VNC"/"Live
  RDP"/"Live SSH" to the demo library (`DebugHooks.liveConnections`).
- **Terminals (SSH)** (`Session/TerminalModel.swift`, `TerminalSessionView.swift`, `DemoTerminal.swift`; docs/MATGATE.md › 16): an own SSH
  connection opens a `TerminalModel` (the manager keeps it beside the desktop models: `terminal(_:)`, the same `sessions`, caps and background) –
  `SessionView` only branches to `TerminalScreen`. The model OWNS SwiftTerm's view (`MatTerminalView`, SwiftTerm 1.10.1, MIT – the last release
  without build plugins): screen and scrollback stay while views come and go (`TerminalContainer` re-parents it; `claim` as for desktops); a
  steady cursor (a blinking one keeps XCUITest from ever seeing the app idle); Option left to the keyboard layout (`optionAsMetaKey = false`).
  Sheets: `CredentialSheet` (reused), `PassphraseSheet`, `HostKeySheet` (the known hosts under `ssh://host:port`, "SHA256:…"). The size in
  characters follows the view (turning, keyboard, text size 9–28 pt `terminal.fontSize`) → a window change. `TerminalKeyBarView`: Esc, Tab, Ctrl/Alt
  sticky (SwiftTerm's modifiers), arrows, | ~ / -, page 2 Pos1/Ende/Bild/Entf/F1–F12 (iPad: one row of all), `UIPasteControl` →
  `paste(itemProviders:)` (bracketed), hide. "Neu verbinden" = a new shell under "— Neue Verbindung —"; no reconnect by itself (a new connection is
  a new shell); suspended when iOS's time is up, connected again on return. The form: SSH and SFTP with the section Schlüssel (import a file, paste, remove;
  `Vault` `key:<uuid>`, `passphrase:<uuid>`; `AppModel.save(…, key: KeyChange)`). A Matgate's SSH connections open as a terminal ON Matgate from Matgate
  0.75.0 on (`MatgateAccount.hasTerminals` → `opensTerminal`; `MatgateScreen/MatgateTerminal` on `/app/api/ssh/{id}/terminal`: Matgate's login or its
  questions in the terminal, no sheets; the background detaches, the return gets the same shell when Matgate keeps it; docs/MATGATE.md › 16); older
  ones stay dimmed. Licences: `Resources/ThirdPartyNotices.txt` under Lizenzen.
- **Databases and websites** (13.12.2026, owner: "können wir noch ‚Websites' und Datenbanken unterstützen?" – "über Matgate"; docs/MATGATE.md › 17):
  a Matgate's database or website opens in the app from Matgate 0.80.0 on (`hasDataViews` → `opensData` → `ConnectionEntry.opensInApp`; never a
  `SessionTarget`): `AppModel.browsing` (`BrowseTarget`) full screen (`View.browsing()`), `AppModel.dataSource` = `MatgateDataAPI` (`Shared/MatgateData.swift`,
  `/app/api/db/{id}/…`, `/app/api/website/{id}/open`) or DEBUG `DemoData` for the demo Matgate (`MatgateAccount.demoWithData`). `DatabaseBrowserView`
  (databases → objects → rows 100 a page / SQL with every result and Stopp; `ResultGrid`; a login asked on 401 `needsLogin`, sent as headers, kept
  only while open) and `WebsiteView` (a ticket per opening, `WKWebView` with a non-persistent store, a DEBUG-readable trace as the accessibility value).
  Tests `MatgateDataTests`, `test16DataViews` (50…55), `test17LiveData`, iPad `test8DataViews`.
- **Websites of this device** (27.12.2026; docs/MATGATE.md › 17): `Url` is the address, `Host`/`Port` follow it (`LibraryRules.webAddress`/`websiteURL`, ThixGate's rules).
  `BrowseTarget.source` `.local` → `WebsiteView` with `OwnWebsite` (login, certificate, with the sessions' sheets and known hosts), `WebsiteWebView` (dialogs, downloads, new windows in
  the same view), `WebsiteRules` (**the saved login only to the website's own scheme, host and port; the switch and the question of a certificate only for its own host** – a
  change here needs a test; a refused login is never sent again by itself), `ProxmoxSignIn` (ticket cookie over our own TLS), `WebsiteData` (a `WKWebsiteDataStore` per connection, deleted with it, tried again at the next start;
  never `WKWebsiteDataStore.remove` elsewhere: without WebKit started it ends the app). ATS: `NSAllowsArbitraryLoadsInWebContent`, the web view only. An address typed on Home keeps
  nothing. DEBUG: `MATGATE_LIVE_WEB=host` (+ `_PASSWORD`, user demo; `scripts/test-website.mjs`) adds "Live http/TLS/ohne Prüfung/Klartext Basic/Basic/Digest/Weiter/Umleitung TLS/NTLM",
  `MATGATE_LIVE_WEB_URL` "Live URL", `MATGATE_LIVE_PROXMOX` "Live Proxmox". Tests `WebsiteTests`, UI `WebsiteUITests`.
- **Databases of this device** (28.12.2026; docs/MATGATE.md › 17): the engines are `MatDatabase` (PostgreSQL, MySQL/MariaDB, SQL Server; its contract's comments are requirements), the
  browser is the same `DatabaseBrowserView`. `OwnDatabase` is its `MatgateDataSource` over a `DatabaseEngine` and answers the engine's questions (sign-in, certificate, unencrypted: one sheet
  at a time). **A refused password is never sent again by itself, one is kept only when it was wanted and the server took it, no statement is ever sent twice, and
  `.stopUnconfirmed` or a connection lost behind a statement is always said** – also after the browser was left (`AppModel.notice`); a change here needs a test. The browser's model lives in
  `AppModel` until `browsing` changes, not in the view: a page of the system over it ends nothing. `DatabaseErrorWords.swift` has the sentence of every `Kind` and `Reason`; the server's own words
  are shown, never logged. DEBUG: `MATGATE_LIVE_DB=host` (+ `_PASSWORD`, user demo; ports 14840–14843) adds "Live PostgreSQL/MariaDB", each also "Klartext", "ohne Passwort", "falsches Passwort";
  `MATGATE_LIVE_MSSQL=host:port` "Live SQL Server". `DatabaseRows` (sorting, pages) and `DatabaseQuery` hold what a page shows. A page of a table always needs an order
  that tells equal rows apart (`DatabaseKind.rowOrder`), else rows come twice and others never. Tests `OwnDatabaseTests`, UI `DatabaseUITests`.
- **Files** (26.12.2026, owner: "MatGate Mobile fehlt SMB, WEBDAV, FTP, SFTP"; docs/MATGATE.md › 19): a `FilesTarget` full screen, open in one window
  (`FilesWindow` with the model, given to `AppModel.open(_:in:)`; `View.browsingFiles()` once at `LibraryRoot`, never inside a layout), everything in `Session/Files/`. `FileSystems.make` → the engine of an own connection (`MatSSH.SFTPFileSystem`,
  `MatFiles.FTPFileSystem`/`WebDAVFileSystem`, `MatSMB.SMBFileSystem`), `MatgateFiles` (`/app/api/files/{id}/…`, Matgate 0.102.0) or DEBUG `DemoFiles` – all behind the
  contract `MatFiles.RemoteFileSystem` (its comments are requirements). `FilesModel` (the connection with the sessions' sheets and known hosts, folders, names that are
  taken) and `FileTransfers` (the queue, one at a time; every file that comes or goes is one, also a copy) do the work, the pages only show it;
  `FilesPages` holds the sheets, questions and pickers, which stand once at the stack, not at a row. New work on a file goes through `enqueue`, never past the
  queue; files on this device only below `FileTemp`. SMB 2.0.2 to 3.1.1 is our own (`SMBSession`, `SMBProtection`; encrypted whenever the server can; an answer that is not signed or
  encrypted as agreed ends the connection – never soften that for a server that misbehaves). Errors are said by `FileError.words` (a `reason` in `FileErrorWords.swift`, both languages). Tests `FilesModelTests`, `MatgateFilesTests`, UI `FilesTests`
  (`MATGATE_FILES_DEMO`, `MATGATE_FILES_SLOW`; also in the pattern of `testflight.sh`).
- **Agents** (29.12.2026; docs/MATGATE.md › 22): a computer with a MatGate agent on a Matgate from 0.107.0 on (`RemoteProtocol.agent`, `library?agents=1`; never an own connection). `AppModel.openAgent`
  (`App/AgentOpening.swift`) asks `/app/api/agent/{id}` and opens the first service: the screen (`SessionTarget.agent`, `MatgateScreenBackend(server:agent:…)`), files (`FilesTarget` of the kind
  agent) or a terminal (`…#<plugin>`, `MatgateTerminal(plugin:)`). Whether a session is a terminal says `SessionTarget.isTerminal`, never its `protocolKind`; the connection of a session is
  `entryID`, not `id`. The other services: `AgentServices` in the bars, `AgentServiceButtons` over the files (phone: at the bottom).
  Its computer keeps its size (`native`) unless "Auflösung des PCs anpassen" (`auto`, kept as `resolution.<id>`) is chosen in the display panel; back to its own size is `keepOwnSize()`. Tests `AgentTests`, `AgentScreenTests`, UI `AgentUITests`, `LayoutTests` 39, 40.
- **Safe area** (11.12.2026, user: "dass man die SAFE SPACES … nicht mitverwendet! Option!"): `Preferences.safeArea` (`screen.safeArea`, default
  on) – Einstellungen › Bildschirm "Sicheren Bereich einhalten" and the same switch ("Sicherer Bereich") in the display panel of the phone's session: on, the picture keeps
  clear of the Dynamic Island, the rounded corners and the home indicator (until then the phone drew under them); off, the whole screen. The phone's
  full screen only (also an iPad's narrow window): on the iPad the picture always reaches the lower edge (25.12.2026, the home indicator goes by
  itself; `PadHeightTests` measures it). The keyboard never shrinks the picture by its height (the whole session page `ignoresSafeArea(.keyboard)` – SwiftUI kept the keyboard's height after it went, 21.12.2026 –, the bar lifts itself by `SessionModel.keyboardTop`, `KeyboardLift`).
  **The keyboard never changes the resolution** (27.12.2026, owner: "wenn ich die tastatur aufklappe aendert es etwas an der auflosung auf meinem ipad"), also with "An Tastatur
  anpassen" and turned while it is up: `SessionInputView.desktopArea` reckons the height from the window then (`KeyboardResolutionTests`, iPad and iPhone). "auto" follows the area used (the
  view's room → `viewSizeChanged`; the DEBUG probe has `view=WxH`). Tests `test12SafeArea` (iPhone 13 mini – the smallest width – and 18 Pro:
  the desktop grows when it is off, upright and across; the key bar one line high on both pages) and the iPad's `test5SafeArea`.
- **Light and dark** (24.12.2026, owner: "Dark Bright Theme ist noch nicht gut umgesetzt"; docs/MATGATE.md › 8): `Preferences.appearance` ("" as the device –
  the default –, `light`, `dark`; Einstellungen › Bildschirm "Erscheinungsbild"), `App/Appearance.swift` gives it to the WINDOW (`overrideUserInterfaceStyle`).
  Never `preferredColorScheme`, `.environment(\.colorScheme, …)` or a fixed white/black in a view: system colours, materials, `.primary`/`.secondary`, and
  the bar's own `Session/BarStyle.swift` (`surface`, `BarButtonStyle`). Dark on purpose: the terminal's text, `PerformanceOverlay`, the ground behind the
  picture with the bar over it. A filled button takes `.tint(MatTheme.gate)` (white on the tint's light green of the dark appearance cannot be read).
  Test `AppearanceTests` (switches the device's appearance and measures the brightness; a simulator that stays light: shut it down and boot it again).
- **Buttons never lie over one another** (26.12.2026, user, first in MatDo: "teilweise sind die buttons in der ios app übereinander oder an der falschen stelle").
  Since iOS 26 the buttons of a bar are glass that floats over the rows. *The bar has a ground* (`App/Views/PageLook.swift`): every form, sheet and page with a
  small title gets `.solidBar()`, every page with a large one `.pageBar()` (iOS's hard edge – a ground would cover that title; `pageTitle()` brings it along; a sheet whose title stands between two words adds `FittingTitle`), a page of
  the settings `.settingsPage()` (a tab on the phone, on an iPad a sheet with a small title: `\.isSheet`). *No segmented control in a bar* (it has a glass of its own). *Nothing wide in a bar*: what has no room there goes into a "…" with its neighbours. *A question is an
  `.alert`* with its own "Cancel": a `confirmationDialog` is a popover at the view it hangs on, without a way back. *The field of a search is always there* on the
  phone (`pageSearch`, `listSearch`). `UITests/LayoutCheck.swift` measures it (the file is the same in every app of the family), `LayoutTests` goes through every page
  at its top, scrolled and at its end, usual and large letters, iPhone and iPad (`SCREENSHOT_CLASS=LayoutTests`; `MATGATE_APPEARANCE=dark` for the dark pictures;
  `<name>.layout.txt` beside each picture says what lies over what) and fails on two controls over one another and on one off the screen; what only shows through
  under a bar is seen on the pictures. `MATGATE_DEMO_NAME` = another name for the invented Matgate (`test9LongName`).
  28.12.2026, the databases and websites of this device: a title with a second line (who one is talking to) is `TwoLineTitle`, never a stack of its own – smaller before it is cut, in the
  middle; *what lies at the bottom of a website stands below the page, not over it* (its own buttons may be there): on a phone the page ends above the bar, a download has a line of its own.
  *No button in the bar of the keyboard* (`placement: .keyboard` is glass over the page): a line of its own (`editingDone`). *A question with its answers at the end of a sheet* gets
  `.questionSheet()`: the form sheet of an iPad ended above them. The columns and rows of `ResultGrid` grow with the letters. In a question a "Stop" is "Stoppen", beside "Abbrechen" for the way back. No server is needed for `test25`…`test38`:
  `MATGATE_DEMO_OWN=1` = invented database servers (`App/DemoDatabase.swift`: certificate new and changed, no encryption, refused, lost, running) and a key with a passphrase;
  the website is served by the test itself (`UITests/TestWebsite.swift`, loopback).
- **Session bar** (21.12.2026, owner: "jetzt haben wir zwei Leisten … ich dachte man nimmt die obere", "zwei Optionen: über dem Bild … verkleinert die Leiste das
  Bild bzw. den Platz um die Notch nutzen", "halb transparent"; docs/MATGATE.md › 7): one bar at the top, folded four half transparent buttons (the number of the open sessions is always there, 24.12.2026);
  `Preferences.barPlacement` over (iPhone) / beside (iPad: `SessionScreen.padBar`, one line of tabs and actions – below 860 points it changes between the two –; iPhone: around the Dynamic Island). It holds the toolbar's actions and the desktop
  session's keys, keyboard, pointer mode and clipboard; the keys also lie on the on-screen keyboard (`KeyboardKeyRow`, the `inputAccessoryView` of `SessionInputView`, 22.12.2026, `Preferences.keysAtKeyboard` default on, `KeyRowTests`; `KeyButtonStyle` keeps the terminal's key look). `Preferences.keyBarAlways` now only concerns the terminal's `TerminalKeyBarView`. The VNC engine
  sends clipboard text unasked when the server's Extended Clipboard caps allow it (the Ctrl+V after a mere "notify" pasted the old text on Windows).
  Beside the picture it is one surface that grows when it unfolds (24.12.2026, as Matgate's page on a phone).
  **The page of a session is as large as its room, never as what it holds** (`SessionPage`, 28.12.2026): the safe area says where the bar goes, so it is measured
  on a frame the bar cannot push (`minWidth: 0, minHeight: 0`) – a terminal turned with the keyboard up hung for good otherwise (docs/MATGATE.md › 16).
  Whoever measures a view (`onGeometryChange`) and lays out its content by it needs the same. Tests `SessionPageTests` (15 s), UI `TurnTests`.
  **The terminal ends at UIKit's `keyboardLayoutGuide`, not at SwiftUI's keyboard** (28.12.2026): with only the row of keys (a hardware keyboard, "Tastenleiste immer
  zeigen") SwiftUI keeps the height of before when the device is turned (`testATerminalWithOnlyItsKeys` shows it without a hardware keyboard).
  Every button is pressed by `BarButtonsTests` (a new button belongs in there: pressed once, its effect asked for, never only "hittable").
  Text in a field is replaced with `replaceText(with:)` (`UITests/Typing.swift`: the simulator ignores the first Cmd+A now and then), iOS's late "Passwort sichern?" answered with `declineSavingThePassword`.
  Test `test15SessionBar` (60…67, docs/images/session-bar; turned back upright the desktop is upright again, the keyboard gone the panel is at the
  bottom and the picture full height). DEBUG `MATGATE_DEMO` resets the bar's layout. **The engine's host**: the RDP, VNC and demo engines hold their
  `ScreenHost` weakly, so `SessionModel.backendHost` keeps the current one – until 21.12.2026 nobody did, and everything they said after `connect`
  (a new desktop size, the cursor, the PC's clipboard) was lost (`SessionModelTests.testWhatABackendThatHoldsItsHostWeaklySaysLaterStillArrives`).
- **Desk** (20.12.2026, owner: "Mach auch dass man von Mobile Desk verwenden kann"; docs/MATGATE.md › 18): desk servers (`Shared/Desk.swift` `DeskAPI`,
  `DeskAccounts` – tokens `desk:<id>` in the Matgate keychain service), sign-in `App/DeskSignIn.swift` (ASWebAuthenticationSession + a loopback
  listener, client `thixdesk`, PKCE), one section per server in the library and the iPad sidebar (`App/Views/DeskViews.swift`: Neue Verbindung,
  Warteschlange with a red count, Meine Computer, Einladungen), sessions `SessionTarget.Kind.desk` (`desk:<account>:<deskId>`) → `BackendRequest.desk` →
  `MatgateScreenBackend(deskServer:…)` (`MatgateScreen/DeskScreen.swift`: hello/auth/password/accepted/denied/mode, request control). DEBUG demo
  server "Support" (`DebugHooks.demoDeskID`). Tests `DeskScreenTests`, `DeskTests`, `test18Desk` (70…74, docs/images/desk).
- **Numbers in the picture** (11.12.2026, user: "Können wir auch den Graph anzeigen den Desktop und Web hat?"; Matgate `AgentScreenPage.cs`
  `#perf`, ThixGate `SessionView.Status.cs`): `Preferences.perfSize` (`screen.perf`: off – the default –, small = one line, medium = two lines, large =
  two lines and the last minute as a graph) and `perfCorner` (`screen.perfCorner`), in Einstellungen › Bildschirm and the display panel.
  `SessionMeter` (one per `SessionModel`, a sample a second by the view that owns the session, 60 kept): the pictures with something new this device
  drew (`RenderView.pictures` → `meter.pictures`, every protocol) and what the backend reports – only Matgate's `screen.stats` (fps sent, rtt to
  Matgate + `hostRtt` on to the remote desktop as "12 + 30 ms", kbps, encoder, agentMs, fpsLimit; `SessionStats` carries them, stale after 5 s).
  Direct RDP/VNC (12.12.2026): `NetworkStream` counts the bytes read and written and asks the system for TCP's smoothed round trip since the last
  look (`startDataTransferReport`, `Traffic`/`TrafficCounting`, `ScreenBackend.traffic()` through `RdpClient`/`VncClient`); `SessionModel.measure`
  makes the data rate of two looks at the same connection (a reconnect or the TLS 1.2 retry starts anew) – no frames sent, no host RTT; nothing
  guessed. Tests `TrafficTests`, `SessionModelTests.testADirectConnectionsBytes…`.
  `PerformanceOverlay` (Matgate's colours, monospaced, `allowsHitTesting(false)`, a SwiftUI layer: the remote picture is not drawn again) +
  `PerformanceGraph` (Canvas: fps line against the limit, latency on its own scale, data rate as a faint area); on the phone inside the safe area and
  below the toolbar while it shows, on the iPad over the picture. The status line shows chips while live (fps, the latency green < 60 / amber < 150 /
  red, the data rate); its dot takes the latency's colour. The display is a panel (`DisplayPanel` in a popover, with the scale of "fit to window"): the
  toolbar stays while it is open (it hid and closed the `Menu` under the finger). Tests `test13Performance`/`test14PerformanceDark` (39…39c),
  the iPad's `test6Performance`/`test7PerformanceDark` (ipad-50, ipad-51).
- DEBUG hooks (`App/DebugHooks.swift`): `MATGATE_RESET=1` (a first start; everything in a throwaway folder and memory), `MATGATE_HOUR=9` (the hour of the greeting), `MATGATE_DEMO=1` (an invented
  library – Büro, Zuhause/Werkstatt, RDP, VNC, an SSH, an SMB and an SFTP one – and the invented Matgate "Matgate Büro" with its library, never refreshed; seeded anew each
  start), `MATGATE_SERVER` + `MATGATE_TOKEN` (the test Matgate as account `DebugHooks.testAccountID`, kept only with `MATGATE_KEEP=1`),
  `MATGATE_APPEARANCE`, `MATGATE_NARROW=1`, `MATGATE_NO_BROWSER=1` (the sign-in opens no page: the tests allow the code themselves),
  `MATGATE_NAME`/`MATGATE_ACCOUNT` (the test account's name and person). `testflight.sh` refuses a Release binary with `MATGATE_(RESET|KEEP|HOUR|SERVER|
  TOKEN|NO_BROWSER|APPEARANCE|NARROW|DEMO|RENDER|LIVE_…)`, `MATGATE_FILES_…` or `gate.example.invalid`.
- **Live variables** (only for the TEST Matgate and the throwaway targets of `docs/MATGATE.md` › 15; never a real Matgate): the app's tests read
  `MATGATE_SERVER` + `MATGATE_TOKEN` (`LiveMatgateAPITests`; `MATGATE_REVOKE_DEVICE` names the device it signs in and revokes) and
  `MATGATE_SIGNIN_SERVER` (`MatgateSignInTests`); `MATGATE_LIVE_SSH` (+ `_USER`, `_PASSWORD`; `test10LiveSSH`; the engine's `LiveSSHTests` also
  `MATGATE_LIVE_SSH_KEYS`, the Mac's throwaway keys `~/matgate-ssh-test/keys`) = the throwaway SSH server ve-docker-2 `~/matgate-ssh-test`
  (`10.10.238.204:14854`, demo / demo-ssh-pw – removed 11.12.2026, docs/MATGATE.md › 16 says how to build it again); the engines' tests `MATGATE_LIVE_RDP_TLS`, `MATGATE_LIVE_RDP_NLA`, `MATGATE_LIVE_VNC`
  (+ `_PASSWORD`), `MATGATE_NLA_TEST_HOST`/`_USER`/`_PASSWORD`/`_DOMAIN`/`_SECOND_HOST`, `MATGATE_LIVE_SERVER`/`_TOKEN`/`_CONNECTION`/
  `_CONNECTION_ASK`, `MATGATE_GRAPHICS_BENCHMARK`. The token comes from `MATGATE_TEST_DEVICE="MatGate-<name>" node scripts/test-token.mjs
  http://10.10.238.204:14850 [--seed]` (signs in as admin@example.com / Start12345, allows a `matgate-ios` device, prints ONLY the token; one device
  per name – a second run revokes the first token; keep it in a scratchpad, never print or commit it).
- Strings: English keys, `Resources/de.lproj` ("du"); `check-strings.mjs` checks `App`, `Shared` and `Session`. Texts say "device", never "iPhone".
- Hints are one short sentence, two at most, and only where the label does not say it already: no paragraphs with background, exceptions or menu paths
  (24.12.2026). A warning (a changed certificate, a changed host key) keeps its three parts: what changed, what it may mean, when to go on.
- Icon: MatGate's icon, the icon of the Matthix icon system (Matthix.Apps `docs/ICONS.md`, 11.12.2026: one main colour as the tile, the motif in white: a gate with an arrow on #0a7d57) – the same icon on web, desktop and iOS. Source: `Matthix.Apps/proposals/icon-system/icons/MatGate-bleed.svg` (full bleed; once the product's own repository has `branding/icon-bleed.svg`, that one), rendered with `node Matthix.Apps/tools/icon-system/render.mjs MatGate --png bleed 1024 AppIcon.png --rgb` (1024 px, RGB without alpha) and `… --png bleed 256 Logo.png --rgb` (`Logo.imageset`, 256 px). Never drawn by hand here (no CoreGraphics, no own SVG): when the icon changes, render both again.


## Build / test

- The project is generated: `xcodegen generate` (`project.yml`); never commit `*.xcodeproj`.
- **On the Mac mini** (`ssh mac-mini`, key `~/.ssh/mac-mini`, user `administrator`): from the PC `scripts/mac.sh <build|test|run|screenshots|archive|testflight>`
  copies `ios/` to `~/Development/MatGateMobile/ios` and runs `scripts/build.sh` there; every `MATGATE_*`, `SCREENSHOT_*`, `SIM_UDID`, `LAUNCH_ARGS` and
  `MATKIT_LOCAL` goes along. `run` opens the simulator on the Mac's screen (Xcode 27: DeviceHub, there is no Simulator.app any more). A second checkout
  (a worktree) builds in a folder of its own: `MAC_DIR=Development/MatGateMobile-<name>/ios` (not on `/Volumes/Data`: a UI test hangs there when it writes its first screenshot).
- The Mac mini has no Homebrew: XcodeGen is its release in `~/opt/xcodegen` behind the wrapper `~/bin/xcodegen` (a symlink loses its setting presets);
  `build.sh` puts `~/bin` on the PATH. Without a simulator runtime `build.sh build` still compiles (`generic/platform=iOS Simulator`).
- **MatGate**: `scripts/mac.sh test|screenshots|run|archive`; its own simulators "MatGate iPhone 18 Pro Max"
  (`SIM_UDID=0E0E172D-63E4-438E-B289-E8B2698A04B4`) and "MatGate iPad Pro 13 (M5)" (`SIM_UDID=8CE75E6A-3313-4F49-9A5D-43629776D371`, iOS 27.2); a
  worktree builds in `MAC_DIR=Development/MatGateMobile-<name>/ios`. Unit tests (`Tests`): `LibraryTests` (a library.json written by ThixGate's own
  records and serializer on .NET 10 as the fixture: every field, an unchanged round trip, unknown keys and other cases kept, enums as numbers, the rules,
  the store), `LibraryTreeTests` (own and Matgate folders, ThixGate's folder ids, search), `KnownHostsTests` (+ vault, the keychains), `MatgateAPITests`
  (`MatgateStub` URLProtocol: health, the device sign-in, me, library 200/304 with If-None-Match, the accounts – copy, 304, 401 signs out, logout),
  `MatgateSignInStoreTests` (the token kept when `me` fails, asked again, a 401 keeps nothing, no token to an address that is no Matgate) and
  `LiveMatgateAPITests` (`MATGATE_SERVER` + `MATGATE_TOKEN`: health, me, the library and its 304, the store, a revoked token = signed out
  everywhere, a refused code; skipped without). The live sign-in: `MATGATE_SIGNIN_SERVER=http://10.10.238.204:14850
  SCREENSHOT_CLASS=MatgateSignInTests scripts/mac.sh screenshots` (Welcome → Mit Matgate anmelden → the address → the code, allowed by the test on
  `/app/device` through `Tests/MatgateWebSignIn.swift` – also compiled into the UI tests – → the section Matgate with "Labor" and its four
  connections; its screenshots show the address: never into the docs). Pass the token through a variable read from the scratchpad and filter it
  out of the output (`sed "s/$T/<token>/g"`).
  Screenshots: `ScreenshotTests` (`test1FirstStart` with `MATGATE_RESET`: welcome, sign-in, empty, the form, the first connection; `test2Library` /
  `test3LibraryDark` with `MATGATE_DEMO`: library, the Matgate, a folder, the menu, the form, a session, sessions, settings, search;
  `test4DemoSession`/`test5DemoSessionDark`: a picture, a click, typing, the key bar and its second page, the display menu, held across;
  `test6LiveVNC`, `test7LiveRDP` (needs the RDP engine), `test8Matgate` ("Test VNC", "Test RDP" of the test Matgate), `test9Terminal` (the demo shell:
  host key, `ls`, Ctrl+C from the bar, page 2, text size, across, exit and "Neu verbinden", the SSH form – 40…46), `test10LiveSSH` – skipped without their
  variables, their screens `live-*` never for the docs), `SessionModelTests` (a fake backend and clock), `TerminalModelTests` (a fake SSH backend) and
  `SCREENSHOT_CLASS=IPadScreenshotTests` on the iPad simulator (sidebar, a folder, the Matgate, a session across and upright, settings – light and dark –,
  `test4Terminal` a desktop and a terminal in two tabs,
  `test3Narrow`). The engines are tested with `swift test` on the Mac (no simulator): `MAC_PKG_DIR=Development/MatRemote-<name>
  scripts/mac-package.sh MatRemote test --filter <Module>Tests` (MatRemoteCoreTests, MatRDPTests, MatVNCTests, MatgateScreenTests, MatSSHTests; every `MATGATE_*`
  goes along; `MAC_TAIL` lines of output; a release run: `test -c release -Xswiftc -enable-testing`). Parallel work: a Mac folder each
  (`MAC_DIR`, `MAC_PKG_DIR`), one build at a time per folder; the two MatGate simulators are shared – check `ssh mac-mini "pgrep -fl xcodebuild"`
  first, else `xcrun simctl create "MatGate <name> iPhone" com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro-Max
  com.apple.CoreSimulator.SimRuntime.iOS-27-2` and delete it afterwards.
- **iPad**: the simulator "MatMobile iPad Pro 11 (iPad-Layouts)" (`SIM_UDID=FC26D5EB-E0CE-4DC2-924F-838D232841B7`, iPad Pro 11" M5, iOS 27.2; for
  the tests and screenshots of the iPad of every app – not the person's) and "MatMobile iPhone 18 Pro Max (iPad-Layouts)" (`BB1688DE-58D0-4E35-9FE7-B7ACACFF4559`)
  to check that the phone stayed as it was. `SCREENSHOT_CLASS=IPadScreenshotTests` (every app has one, on MatKit's `MatTestSupport` (`IPadScreenshotCase`) –
  a dependency of the UI-test target in project.yml –; skipped on an iPhone, the phone's tours do not
  run on an iPad – they tap the tab bar): across and upright (`XCUIDevice.orientation`), light and dark (`<APP>_APPEARANCE`), and a narrow window
  (`MATGATE_NARROW=1`, DEBUG: the horizontal size class compact – XCUITest cannot make Slide Over).
  XCUIScreen gives a device held across as the upright panel: `upright` turns the picture before it is written. `scripts/ipad-shots.sh <folder>
  <names…>` makes JPEGs (≤ 1400 px, sips on the Mac) in `../docs/images/ipad/` (`matgate-…`) – never one with the address of a server (no settings, no sign-in).
- CI: `.github/workflows/ios.yml` (macos-26 with its newest Xcode – 26.6 on 13.12.2026, older than the Mac mini's 27.2: an expression its compiler
  cannot type-check is split up –; MatRemote's `swift test` and MatGate's unit tests, in `ios/`; dispatch and pull requests; GitHub's macOS runners
  sometimes get no machine – dispatch again).
- **Release** (`docs/RELEASE.md`): `scripts/mac.sh archive` = an unsigned Release archive checked (the app and its widgets – with `PrivacyInfo.xcprivacy`, one build
  number, no `MATGATE_*` of the DEBUG hooks in the binary) – run it after a change of `project.yml` or of a DEBUG hook (`DebugHooks` outside `#if DEBUG` compiles in every test and
  not in Release: only this shows it); `scripts/mac.sh testflight` = signed
  (automatic signing with the team key of App Store Connect, `-allowProvisioningUpdates`) and uploaded (`scripts/testflight.sh`). Over SSH the login
  keychain is locked: the script uses `matmobile-build.keychain` (its own password in `~/.appstoreconnect/keychain-password`) as the default while it
  runs. The key (`~/.appstoreconnect/private_keys/AuthKey_<id>.p8`) lies only there (chmod 600) – never in the repo, a log or a chat, never print it; `matmobile.env` holds TEAM_ID and
  ASC_ISSUER_ID. A new use of an API with a required reason (UserDefaults, free space, file times, uptime …) goes into the privacy manifests.
- **TestFlight lock**: `scripts/testflight.sh` takes `~/.appstoreconnect/testflight.lock` on the Mac (a folder with the pid), so only one upload runs at a
  time – for every app repository (they share the keychain of the builds and the key). A lock whose process is gone is taken over.
