<p align="center"><img src="ios/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="MatGate" width="96"></p>

# MatGateMobile

The mobile apps of [Matgate](https://github.com/Real-TTX/Matgate): **`ios/`** – MatGate, native SwiftUI for iPhone and iPad – and `android/` (later).
The shared Swift package is [MatKit](https://github.com/Real-TTX/MatKit); MatGate's engines (RDP, VNC, SSH) are the package `ios/Packages/MatRemote`.
Until 13.12.2026 the app lived in MatMobile (archived; history kept).

## Varianten

| | Repo |
|---|---|
| Web (Server, PWA) – das Haupt-Repo | [Matgate](https://github.com/Real-TTX/Matgate) |
| Desktop (Windows, macOS) | [MatGateDesktop](https://github.com/Real-TTX/MatGateDesktop) |
| iOS, später Android | **MatGateMobile** (dieses Repo: `ios/`, `android/`) |

## MatGate for iOS

<p align="center">
  <img src="docs/images/05-home.png" width="190" alt="Home: a field for names and addresses, the kinds, the favourites, the last ones">
  <img src="docs/images/05b-home-dark.png" width="190" alt="Home, dark">
  <img src="docs/images/10-library.png" width="190" alt="The connections: favourites, the last ones, on this device, a MatGate">
  <img src="docs/images/17-sessions.png" width="190" alt="The open sessions">
</p>

<p align="center">
  <img src="docs/images/30-session.png" width="190" alt="A session: the remote desktop with the toolbar">
  <img src="docs/images/31-keyboard.png" width="190" alt="The keyboard with the key bar: Esc, Tab, Strg, Alt, Windows">
  <img src="docs/images/34-session-across.png" width="190" alt="A session held across">
</p>

<p align="center">
  <img src="docs/images/session-bar/66-bar-beside.png" width="190" alt="The session bar beside the Dynamic Island">
  <img src="docs/images/session-bar/66c-bar-beside-unfolded.png" width="190" alt="The session bar unfolded: the session and its actions">
  <img src="docs/images/session-bar/66e-bar-beside-dark.png" width="190" alt="The session bar beside the Dynamic Island, dark">
  <img src="docs/images/session-bar/66d-bar-beside-unfolded-dark.png" width="190" alt="The session bar unfolded, dark">
</p>

<p align="center">
  <img src="docs/images/01-welcome.png" width="190" alt="The first start: start on this device or sign in with Matgate">
  <img src="docs/images/11-library-matgate.png" width="190" alt="The connections of a Matgate">
  <img src="docs/images/14-form.png" width="190" alt="A connection: RDP or VNC, host, user, password in the keychain">
  <img src="docs/images/33-display.png" width="190" alt="Quality and resolution of a session">
  <img src="docs/images/18-settings.png" width="190" alt="The settings: Matgate, touch, keyboard">
</p>

<p align="center">
  <img src="docs/images/41-terminal.png" width="190" alt="An SSH terminal with the key bar: Esc, Tab, Ctrl, Alt, arrows">
  <img src="docs/images/40-host-key.png" width="190" alt="An unknown SSH host key: its SHA-256 fingerprint, trust on first use">
  <img src="docs/images/46-form-ssh.png" width="190" alt="An SSH connection: user, password, a key file in the keychain">
</p>

<p align="center">
  <img src="docs/images/51-tables.png" width="190" alt="A database of a MatGate: its tables and views by schema">
  <img src="docs/images/52-rows.png" width="190" alt="The rows of a table, a page at a time">
  <img src="docs/images/54-query.png" width="190" alt="A statement and its result">
  <img src="docs/images/55-website.png" width="190" alt="A website of a MatGate in the app">
</p>

The remote desktop client of the gate family – what ThixGate is on Windows and macOS, and Matgate in the browser – for the iPhone and the iPad. RDP and
VNC with our own engines (Swift ports of Matgate's engine, `ios/Packages/MatRemote`), first **without any server**: the connections and their passwords stay
on the device; a **Matgate** is an add-on – its connections beside your own, their sessions run on Matgate and its passwords stay there. The concept:
[docs/MATGATE.md](docs/MATGATE.md).

| | |
|---|---|
| **Library** | Folders and connections (RDP, VNC, SSH, SFTP, FTP, SMB, WebDAV, websites, databases) on this device in ThixGate's `library.json` format. Home has the order of Matgate's page: one field that searches and takes an address, what is open, favourites, used last. Context menus and swipes. |
| **Matgate** | Sign in with a code you allow on Matgate's page (`/app/device`) – tried live against a test Matgate; its library (read again only when it changed, the address checked at `/health` first) as a section of its own, folders included. A Matgate that signs the device out drops its connections here. |
| **Sessions** | One per connection, several at once; full screen on the iPhone, in the sidebar or in a window of its own on the iPad. The picture drawn with Metal, touch as a trackpad or a finger, one half transparent bar (folded: unfold, keyboard, paste) with the actions and the keys Ctrl/Alt/Win/Esc/F-keys, over the picture or beside it around the Dynamic Island, a hardware keyboard, mouse and trackpad on the iPad, the clipboard both ways; certificates trusted on first use; reconnects after a lost network or the background. |
| **Engines** | `ios/Packages/MatRemote`, Swift ports of Matgate's `Mat.Remote` with its unit tests: `MatRemoteCore` (the contract, the framebuffer, TCP with STARTTLS through Network.framework, keys, touch, reconnecting), `MatRDP` (NTLM/CredSSP, bitmaps, orders, channels, the RDP client), `MatVNC` (RFB 3.3–3.8, VeNCrypt, Tight/ZRLE …), `MatgateScreen` (a session on Matgate), `MatDatabase` (PostgreSQL, MySQL/MariaDB, SQL Server). Tested with `swift test` on the Mac, live against throwaway xrdp, FreeRDP (NLA), TigerVNC and Matgate. |
| **Terminal (SSH)** | An SSH connection on this device opens a terminal (SwiftNIO SSH + SwiftTerm): password or key (Ed25519, ECDSA, RSA; OpenSSH files with a passphrase), the host key trusted on first use, the key bar with Esc/Tab/Ctrl/Alt/arrows, the size following the screen. Not yet through Matgate (its app API has no terminal for a device) – docs/MATGATE.md › 16. |
| **Databases and websites** | From Matgate 0.80.0 on a Matgate's databases (SQL Server, MySQL/MariaDB, PostgreSQL) open in a database browser – tables, rows, your own statements – and its websites in the app's web view, both through Matgate with its stored login. A website of your own opens straight from the device, with its login, certificate and cookies kept for itself; so does a database of your own, encrypted whenever the server can (docs/MATGATE.md › 17). |
| **Files (SFTP, FTP, SMB, WebDAV)** | A file browser over the server's folders: look at files, upload photos, files and folders, save to Files, share, rename, move, copy, delete, with one queue of transfers. An own connection goes straight from the device; one of a Matgate goes through Matgate, from 0.102.0 on. SMB 2 and 3 (encrypted whenever the server can), FTP with TLS 1.2 – docs/MATGATE.md › 19. |
| **Settings** | Matgate accounts, touch, keyboard, clipboard, the certificates this device trusts (trust on first use), privacy policy, help, imprint and the licences. |

**On the iPad** the tabs become a sidebar: the open sessions, favourites, the folders on this device and one section per Matgate. A session has
the whole screen with one line above it – Home, the tabs, the actions –, or a window of its own (Stage Manager, an external display); a mouse, trackpad and hardware
keyboard work as on a computer (⌘ as Ctrl, chosen in the settings).

<p align="center">
  <img src="docs/images/ipad/matgate-04c-tabs-light.jpg" width="400" alt="iPad across: a session on the whole screen, two of them as tabs">
  <img src="docs/images/ipad/matgate-01-library-across-light.jpg" width="400" alt="The connections in the sidebar and a folder">
</p>
<p align="center">
  <img src="docs/images/ipad/matgate-03-matgate-across-dark.jpg" width="400" alt="The connections of a Matgate, dark">
  <img src="docs/images/ipad/matgate-05-session-upright-dark.jpg" width="300" alt="A session upright, dark">
</p>
<p align="center">
  <img src="docs/images/ipad/matgate-40-terminal-across-light.jpg" width="400" alt="iPad across: a desktop and an SSH terminal as tabs">
  <img src="docs/images/ipad/matgate-41-terminal-upright-dark.jpg" width="300" alt="The terminal upright, dark">
</p>

The screenshots come from the UI tests with an invented library (`MATGATE_DEMO=1`, a drawn desktop); the sessions themselves are tested live against
xrdp, a FreeRDP server with NLA, TigerVNC and a test Matgate.

| | |
|---|---|
| Bundle | `info.schmoldt.matgate`, app group `group.info.schmoldt.matgate` |
| Sign-in | Matgate's `/app/api/device/start` + `poll`, client `matgate-ios` |
| iOS | 17 and later, iPhone and iPad (Stage Manager windows, hardware keyboard and mouse) |
| Tests | `scripts/mac.sh test` (with `MATGATE_SERVER` + `MATGATE_TOKEN` of a test Matgate also live), `scripts/mac-package.sh MatRemote test` (in `ios/`) for the engines |
## Building

The Xcode project is generated from `ios/project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen); it is not committed. In `ios/`:

```bash
brew install xcodegen
bash scripts/build.sh test          # on the Mac: MatGate's unit tests in the simulator
bash scripts/build.sh run           # builds, installs and starts MatGate in the simulator
```

From the PC (Git Bash) on the Mac mini in the network (`ssh mac-mini`):

```bash
scripts/mac.sh test
MATGATE_DEMO=1 scripts/mac.sh screenshots && scripts/mac.sh fetch-screenshots
scripts/mac-package.sh MatRemote test       # the engines: swift test on the Mac
```

TestFlight: `scripts/mac.sh archive` checks MatGate as it ships (Release, unsigned), `scripts/mac.sh testflight` signs and uploads it – the account,
the API key of App Store Connect and every step: [docs/RELEASE.md](docs/RELEASE.md).
