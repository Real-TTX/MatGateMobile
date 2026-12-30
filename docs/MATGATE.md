# MatGate for iPhone and iPad – concept

MatGate (`ios/` of MatGateMobile; until 13.12.2026 `Apps/MatGate` of MatMobile) is the remote desktop client of the Mat family on iPhone and iPad: what ThixGate is on Windows and macOS
(Matgate `docs/thixgate-plan.md`). The user's brief (11.12.2026): first a **local client without any server** (connections and passwords on the
device, RDP and VNC directly in the LAN or VPN), and **Matgate as an add-on** (sign in at a Matgate, its connections beside the own ones, the
session through Matgate, which tunnels inside – the credentials stay on Matgate); full screen, on-screen keyboard with special keys, hardware
keyboard and mouse on the iPad, touch as trackpad and as direct tapping, several sessions, reconnecting; iPhone and iPad from the start. RDP and
VNC first.

How this came about: a research pass over Matgate (app API, screen socket, browser touch UX, the Mat.Remote engine), ThixGate, MatKit and the test
infrastructure, then a design panel (three independent proposals – reuse Mat.Remote, mature engines, ship small and layer – scored by three judges
for licences/App Store/security, feasibility on this setup, and user-facing quality). Contested facts were checked on 11.12.2026 against the
sources (`gh api`, the web): ✔ checked, ⚠ still open.

## Status (11.12.2026)

| Piece | State |
|---|---|
| Matgate device sign-in (`/app/api/device/start`, `/poll`, page `/app/device`) | **live**: Matgate 0.74.0 (PR Real-TTX/MatGate#21, tag `v0.74.0`), rolled out on matgate.schmoldt.it 11.12.2026 (user: "Ja, mergen"); the throwaway Matgate runs the branch image (`0.74.0-ci.714`) |
| Throwaway targets | **Removed 11.12.2026** (user: "Räum den Matgate-Teststack auf"; containers, volumes, images and the folder). To build it again: a compose project `matgate-mobile-test` on ve-docker-2 with `ghcr.io/real-ttx/matgate:latest` (0.74.0+ has the device sign-in) on `10.10.238.204:14850` → 8080 and Matgate's test desktop (Matgate `tests/desktop`, its Dockerfile) as the service `desktop` with 3389 → `:14851`, 3390 → `:14852`, 5901 → `:14853`; then `node scripts/test-token.mjs http://10.10.238.204:14850 --seed`. As it was – ve-docker-2 `~/matgate-mobile-test`: Matgate `10.10.238.204:14850` (admin@example.com / Start12345; connections "Test RDP", "Test RDP NLA", "Test VNC", "Test RDP ohne Passwort" in the folder "Labor", made by `node scripts/test-token.mjs <server> --seed`), xrdp `:14851` (TLS, no NLA), FreeRDP shadow with NLA `:14852` (demo / demo-only-pw), TigerVNC `:14853` (password demo-pw1; it locks an address out after 5 wrong logins) – Matgate's own test desktop |
| `MatRemoteCore` (step 0, 2) | **built**: the contract, `Framebuffer`, `Wire`, `ByteStream`, zlib; the transport (`NetworkTransport` + `StartTLSFramer`, the gate of step 2 passed live against xrdp and the NLA server – section 2); `KeyTables`, `KeyBar`, `TouchInterpreter`, `ViewTransform`, `ReconnectPolicy`, `DemoBackend` |
| `MatRDP` (step 4) | **ported, tests green**: Security (NTLM, CredSSP, live NLA sign-in against :14852), Graphics, Orders, Channels; the core (`RdpClient` + `+Connection`/`+Session`/`+Input`, `RdpOptions`, `RdpErrorInfo`, `RdpBackend`) **built**, live against xrdp :14851 and the NLA server :14852 (picture, pointer, a right click opens the menu, keys and text typed, DisplayControl resize, clipboard both ways, a wrong password asked again, a refused certificate, quality "fast" at 16 bits; `LiveRdpTests`, `RdpSessionEndTests`). Open: the FreeRDP shadow server's 32-bit planar picture comes out in vertical stripes – Matgate's C# engine shows the same, cause not found; sound, server redirection, several monitors not tried live; the ARC reconnect cookie not used (a reconnect is a full sign-in) |
| `MatVNC` (step 5) | **built**: the whole of `Mat.Remote/Vnc` + `VncBackend`, live against :14853 (picture, keys, clipboard both ways, SetDesktopSize) |
| `MatgateScreen` (step 6) | **built**: the screen socket, live against the throwaway ("Test RDP" picture and input, "Test RDP ohne Passwort" asks once) |
| App (step 7) | **built**: library, tree, accounts, sign-in, views; the device sign-in **live** against the throwaway (`MatgateSignInTests`, `LiveMatgateAPITests`, 11.12.2026) |
| Session (step 8) | **built**: `SessionModel` (credentials, trust on first use, reconnect, background), `RenderView` (Metal, CoreGraphics fallback), touch/keyboard/mouse input, the key bar, iPad tabs and windows; UI tests live against TigerVNC, xrdp and Matgate ("Test VNC", "Test RDP"). Not checked by a test or on a device yet: a hardware keyboard, mouse and trackpad, ⌘V, a session in a second window, the CoreGraphics path |
| SSH (section 16) | **built** on `feature/matgate-ssh` (11.12.2026): `MatSSH` (SwiftNIO SSH: host key on first use, password, Ed25519/ECDSA/RSA keys with passphrases, PTY, resize) and the terminal (SwiftTerm, key bar, phone and iPad); live against the throwaway SSH server :14854. **SSH through Matgate** (D7, user 11.12.2026 "SSH über Matgate auch einbauen"): built on `feature/matgate-ssh-via-matgate` with Matgate's `/app/api/ssh/{id}/terminal` (Matgate branch `feature/app-ssh`, 0.75.0) – section 16 |

---

## 1. Decision summary

| Area | Choice | Why | Rejected alternatives |
|---|---|---|---|
| Local RDP | **Our own engine: a Swift port of Matgate's `Mat.Remote/Rdp`** (MIT, the same owner) in `ios/Packages/MatRemote` (`MatRDP`) – decided by the user 11.12.2026 ("rdp selbst implementieren ist die bessere wahl – als wir das bei matgate gemacht haben – seitdem ist die verbindung viel schneller und stabiler") | The same engine as Matgate and ThixGate: what is fixed in one is fixed the same way in the others; proven faster and steadier than Guacamole/FreeRDP in Matgate; no C toolchain, no OpenSSL, nothing to cross-compile; Matgate's unit tests are the test vectors | FreeRDP 3.34 xcframework (the panel's first choice: NLA, GFX/H.264, licensing – but a C dependency with its own CVE cadence and a cross-built OpenSSL); .NET NativeAOT of Mat.Remote (experimental on iOS) |
| TLS | **Network.framework**: TCP with `NWProtocolTLS` above a small **STARTTLS framer** (`NWProtocolFramer` below TLS: the plaintext part – RDP's X.224, VNC's VeNCrypt choice – goes through the framer, then it marks itself ready and TLS starts on the same connection); the certificate from `sec_protocol_options_set_verify_block` (SHA-256, trust on first use, the public key for CredSSP) | The system's TLS (1.2/1.3): no TLS library in the app; works the same on macOS for `swift test` | SecureTransport over our own stream (deprecated, TLS 1.2 only – the fallback if the framer fails the first gate); swift-nio-ssl (BoringSSL in the app) |
| Local VNC | **Our own engine too: a Swift port of `Mat.Remote/Vnc`** (`MatVNC`): RFB 3.3–3.8, None, VNC auth, Apple Remote Desktop, **VeNCrypt** (Plain, X509None/Vnc/Plain – only with the certificate checked), Tight, ZRLE, Hextile, RRE, CopyRect, Raw, cursor, DesktopSize/ExtendedDesktopSize/SetDesktopSize, continuous updates, fence, extended clipboard | One family as for RDP (the user's reasoning applies the same); VeNCrypt like Matgate's browser; no archived dependency | RoyalVNCKit fork (MIT, archived, no VeNCrypt, polls the pasteboard); LibVNCClient (GPL) |
| Via Matgate | **Screen socket `/app/api/screen/{id}` only** | Credentials stay on Matgate. Works for ReadOnly and through tunnels. `screen.auth` covers connections with no stored login. | Relay this round: it puts the login on the device and is not needed for done. Deferred behind seams. |
| WebSocket transport | **Network.framework `NWProtocolWebSocket`** with `setAdditionalHeaders` (Bearer) and `maximumMessageSize = 64 MiB` | Header is under our control, not subject to ATS, runs on macOS for host tests | `URLSessionWebSocketTask`: Authorization is a header URLSession reserves (⚠ works in practice, not guaranteed) |
| Sign-in | Device flow added to Matgate: `/app/api/device/start` and `/device/poll`; MatKit `DeviceSignIn` unchanged | Same pattern as the other Mat apps; iOS cannot receive loopback PKCE callbacks | PKCE plus an in-app NWListener (fragile) |
| Rendering | One BGRX `Framebuffer` per session, Metal `CAMetalLayer`, dirty-rect `replace(region:)`, CG fallback in DEBUG | Proven path, headless-testable | IOSurface zero-copy texture: optional later optimisation |
| Engine/test packaging | SPM package `ios/Packages/MatRemote` (`MatRemoteCore`, `MatRDP`, `MatVNC`, `MatgateScreen`; no UIKit) | `swift test` on the Mac host (`scripts/mac-package.sh`) with Matgate's unit tests ported as vectors and live tests against the ve-docker-2 targets – no simulator needed | Everything in the app target |
| Certificates | Verification on by default: TOFU with SHA-256 per host:port, **blocking** warning when it changes | TLS-only RDP sends the password inside TLS | Display-only fingerprint (one-engine), always-accept (ship-and-layer) |
| Export compliance | `ITSAppUsesNonExemptEncryption = NO` | TLS is the operating system's; NTLM's MD4/RC4/HMAC-MD5, VNC's DES challenge and ARD's Diffie-Hellman/AES serve authentication only, which the exemptions cover. SSH and SMB 3 encrypt data in the app, with the system's AES: D8 | `YES` (needed with a bundled TLS library – there is none now) |
| Mac mini | Nothing new: Xcode's Swift only | – | CMake for FreeRDP |

**Notes on the decisions.**
- The panel ranked FreeRDP first for compatibility with real Windows (GFX/H.264, licensing). The user chose our own engine from Matgate's experience;
  the gaps that follow from it are known and listed under Deferred (RDPGFX/H.264, licence exchange with RDS, RD Gateway, Kerberos, bulk compression).
  Matgate's engine is tested against xrdp, a FreeRDP server with NLA and TigerVNC – not yet against a real Windows: the first Windows test is a
  decision of the user (D6).
- Dictation is not offered with plain `UIKeyInput`; Cmd+Tab, Cmd+Space and Globe stay with the system.
- The keychain access group is the plain `group.info.schmoldt.matgate` (as MatDo's), no Team-ID prefix.

---

## 2. Architecture

```
Packages/
  MatKit/                       (+ MatTheme.gate/gateText)
  MatRemote/                    Package.swift: iOS 17, macOS 14; no UIKit
    Sources/CZlib/              the system's zlib (libz)
    Sources/MatRemoteCore/      ScreenBackend.swift (the contract), Framebuffer, Wire (WireReader/WireWriter), ByteStream, Zlib (Inflater),
                                NetworkTransport + StartTLSFramer, KeyTables(+HID), TouchInterpreter, ViewTransform, ReconnectPolicy, DemoBackend
    Sources/MatRDP/             port of Mat.Remote/Rdp: Security/ (NTLM, MD4, RC4, CredSSP, TSRequest DER), RdpClient (+Connection, +Session,
                                +Input), Graphics/, Orders/, Channels/ (static + dynamic, cliprdr, DisplayControl, rdpsnd, rdpdr), RdpBackend
    Sources/MatVNC/             port of Mat.Remote/Vnc: VncClient (+Handshake, +Messages, +Input), VncSecurity, VncDes, ARD (Diffie-Hellman with
                                a small big-integer modpow), Decoders/, VncClipboard, VncBackend
    Sources/MatgateScreen/      ScreenWire, WebSocketChannel (NWConnection + NWProtocolWebSocket), TileDecoder, MatgateScreenBackend
    Tests/…                     Matgate's unit tests ported (Security, Graphics, Orders, Channels, Vnc) + env-gated Live* tests
ios/
  App/      MatGateApp, scenes, Views/{Welcome,Library,Sidebar,ConnectionForm,Settings,SignIn,Licences}
  Session/  SessionManager, SessionModel, SessionScreen, RenderView/Renderer/Shaders.metal, SessionInputView, SessionBar, CertificateSheet,
            CredentialSheet
  Shared/   Library, LibraryStore, LibraryTree, MatgateAccount, MatgateAPI, KnownHosts, KeyboardLayoutId
  Resources/, Tests/, UITests/
scripts/mac-package.sh          swift build/test of a package on the Mac (MAC_PKG_DIR per lane, MATGATE_* go along)
```

**The contract** is `ios/Packages/MatRemote/Sources/MatRemoteCore/ScreenBackend.swift` (Matgate's `IScreenHost`/`IScreenBackend` in Swift):
`ScreenBackend` (`connect(host:)`, `run() -> EndReason`, `send(RemoteInput)`, `resize(to:)`, `setClipboard(_:paste:)`,
`setClipboard(files:paste:)`, `setClipboard(picture:paste:)`, `fetchFile(_:to:)`, `setSound(_:)` (false: only a new connection brings it), `secureAttention()`,
`requestFullUpdate()`, `setQuality(_:)`, `close()`, a `Framebuffer`), `ScreenHost` (`credentials(_:)`, `trust(_:)`, `event(_:)`), `RemoteInput` (the
browser's `t` = m/b/w/k/u/r: pointer in desktop pixels, one button event, wheel in Windows units, key = set-1 scancode + E0 + X11 keysym + AltGr,
text, release all), `BackendEvent`, `EndReason`, `ScreenError`. The `Framebuffer` is BGRX top-down; engines write under its lock and mark dirty
rectangles (≤ 16, else one around them); the renderer takes them.

**Transports.** `NetworkTransport.connect(host:port:timeout:tls:)` → a `StartTLSStream`: TCP through `NWConnection`; with `tls:` the stack is
TLS above `StartTLSFramer` – reads and writes go through the framer in plaintext until `startTLS()` marks it ready, then TLS runs on the same
connection (the system's TLS 1.2+, SNI = the host, the certificate to `TLSSettings.check`, the peer's SubjectPublicKey for CredSSP). VNC opens a
plain connection; when VeNCrypt with TLS is chosen it connects again with `tls:` and the framer replays the VeNCrypt prelude. Matgate: `NWConnection`
with `NWProtocolWebSocket` (`setAdditionalHeaders` Bearer, `maximumMessageSize` 64 MiB). REST: MatKit `MatClient`. Relay later: an RDP/VNC
`ByteStream` over the relay WebSocket (deferred).

**The STARTTLS framer as built** (`Sources/MatRemoteCore/StartTLSFramer.swift`, `NetworkTransport.swift`; the gate of step 2 passed, so the
SecureTransport fallback was never built). There is no C# to port here – Matgate uses `TcpClient` + `SslStream` – so every test is our own.
- **Stack** `[NWProtocolTLS, StartTLSFramer, TCP]`. Network.framework makes the framer itself through `init(framer:)`, without arguments of ours, so
  each connection gets its own `NWProtocolFramer.Options` carrying its `StartTLSLink` under `framer["info.schmoldt.matremote.starttls.link"]`; the
  instance reads it back through `NWProtocolFramer.Instance.options` (iOS 15.4 / macOS 12.3). One framer definition, one link per connection.
- **Before `startTLS()`:** `start` answers `.willMarkReady` (a TLS connection is never `.ready` before TLS); `handleInput` copies what arrives into the
  link's buffer, writes go out with `writeOutput` on the framer's queue. **`startTLS()`:** the framer switches to pass-through both ways and calls
  `markReady()`, then waits for the connection's `.ready`; from then on reads and writes are `connection.receive`/`send`.
- **Windows' own RDP certificate and TLS 1.3** (11.12.2026, "TLS failed: illegal parameter" against a Windows 11 26H2 PC, while Matgate reached
  it): the certificate Windows makes for RDP (`CN=<computer>`, self-signed, RSA) has the key usage "key encipherment, data encipherment" and no
  "digital signature". Windows speaks TLS 1.3 for RDP, where the server SIGNS with that key; the system's TLS (BoringSSL) holds the key usage to it and
  ends the handshake with errSSLIllegalParam (-9830) – before the verify block, so nobody was asked. OpenSSL (Matgate's .NET on Linux, ThixGate's
  FreeRDP) and Schannel (mstsc) do not look (the simulator logs BoringSSL's `KEY_USAGE_BIT_INCORRECT`). In TLS 1.2 Windows picks RSA key exchange
  for that certificate (`TLS_RSA_WITH_AES_256_GCM_SHA384`, 0x9d – it signs nothing, "key encipherment" is enough). So `RdpClient.openTransport`
  tries TLS 1.3 and, on ANY failure of the system's TLS itself (`ScreenError.tlsStatus` set, `NetworkTransport.isTLSHandshakeFailure` – not a
  certificate the check refused, not the network), connects again with `TLSSettings.maximumTLS12` (the X.224 negotiation anew, the certificate
  checked as always) and keeps `host:port` in `RdpClient.tls12Servers` for the app's lifetime (a reconnect goes with 1.2 at once). The first build
  (20261211.1406) tried again only on -9830 – the user still saw the error on the device (the Mac and the simulator got through), hence any code. The
  error names the code ("TLS failed: illegal parameter (-9830)") and, after the second try, "failed with TLS 1.2 too" – so a report says which build
  and which try it was. The TLS 1.2 try offers a list of its own (`NetworkTransport.tls12Suites`: ECDHE first, then RSA key exchange), not the
  system's default – a device whose default leaves RSA key exchange out would get an ECDHE suite signed with that key and -9830 again. A server whose
  certificate has the right key usage keeps TLS 1.3. Tests `RdpTLSFallbackTests`; end to end: `test7LiveRDP` with `MATGATE_LIVE_RDP_TLS` = such a
  Windows PC and an invented account (a LOCAL connection of the library: the certificate sheet, then Windows refusing the sign-in).
- **A bare computer name** (11.12.2026, "host unknown" for `pc-terminal` on the iPhone, while Microsoft's RDP client found it): the network's
  search domain was `Schmoldt.local` (from the router). iOS asks every `*.local` name only by multicast DNS, never the network's DNS server, so
  `pc-terminal.schmoldt.local` is never answered there (the Mac asks the server – the simulator and every test on the Mac found it). Windows 10/11
  and macOS answer `<name>.local` themselves. So `NetworkTransport.connect` tries a bare name (no dot, no colon, not only digits:
  `localName(for:)`) that the system could not resolve once more as `<name>.local`; the certificate, the known hosts and SNI keep the name
  given. Nobody answering that either (multicast DNS waits, it never says "no such name") ends as "The host's name is not known." – after the
  connect timeout. RDP and VNC alike. Tests `LocalNameTests`; checked against a name only multicast DNS knew (`dns-sd -P` on the Mac mini).
  On the user's iPhone neither "pc-terminal" nor "PC-Terminal.local" was found (11.12.2026, build 20261211.1925; the IP worked, Microsoft's RDP
  client found the name): the WLAN does not carry multicast DNS to the wired PC. So FIRST the network's DNS servers are asked directly
  (`UnicastDNS`, the C target `CResolv` over libresolv: `res_ninit` reads the system's servers and search domains, `res_nsearch` sends plain UDP to
  them – the router answers "pc-terminal.schmoldt.local", which iOS itself only asks by multicast), THEN "<name>.local". No entitlement needed.
  `NetworkTransport.systemLookup = false` (tests only) stands for the iPhone: `UnicastDNSTests` (live with `MATGATE_UNICAST_DNS_NAME`), checked on
  macOS and in the iOS 27.2 simulator (its libresolv: server 10.10.0.1 found, RDP to "pc-terminal" up to Windows' sign-in). Not known: whether
  `res_ninit` on a device returns the servers – the message says "no DNS server known" then.
  `.local` is also tried when the lookup of a bare name only hangs until the timeout. RDP's message then names it: "The host name could not be
  resolved (also tried: DNS server 10.10.0.1; pc-terminal.local)." – a report says which build it was (`RdpTLSFallbackTests.testAnUnknownBareNameSaysWhatWasTried`). What
  the simulator cannot show: it resolves with the Mac's resolver (`pc-terminal` via the search domain), so only a name DNS does not know imitates a
  device. The PC answers NetBIOS too (first with its Hyper-V/WSL addresses 172.x) and LLMNR – a query of our own for them would need Apple's multicast
  entitlement (`com.apple.developer.networking.multicast`, granted on request): not done.
- **TLS options:** SNI = the host, at least TLS 1.2 (`minimumTLS12`, default on; at most 1.2 with `maximumTLS12`, see above), no session resumption and no tickets (a resumed session would skip
  the verify block: no certificate for the check, no public key for CredSSP), and a verify block that evaluates the SecTrust (→ `systemTrusted`),
  parses the leaf (`Certificate`: SHA-256, subject, issuer, the subjectPublicKey BIT STRING = `TLSPeer.publicKey`, what CredSSP binds) and asks
  `TLSSettings.check` asynchronously – the handshake timeout pauses while a person decides. `check` always decides (trust on first use); the system's
  verdict is only reported. Keep-alive as Matgate's VNC socket (30 s idle, then every 10 s, 3 tries).
- **Errors:** a refused certificate `.certificate` (the stream is dead), a handshake failure or timeout `.network`, plaintext still unread at
  `startTLS()` `.protocolError`, `startTLS()` on a connection without `tls:` or twice `.other`; ports outside 1…65535 are refused; reads and writes
  after `close()` throw `StreamClosed`; a stream dropped without `close()` cancels its connection (`deinit`).
- **Limits:** no read may be pending while `startTLS()` is called (a plaintext read waiting then never returns – RDP and VNC read one step at a time
  in the handshake, so they are fine); a connection opened with `tls:` that never starts TLS stays on the slightly slower framer path, and its
  plaintext buffer has no backpressure (a flooding server could fill memory before TLS); `serverName` is sent as SNI even for an IP literal (RFC 6066
  does not allow it; xrdp and FreeRDP accept it); `SecTrustEvaluateWithError` may fetch intermediates over the network inside the handshake timeout.
- VNC opens plain and, for VeNCrypt's X509 types only, connects again with `tls:` and replays the prelude (version, type 19, VeNCrypt 0.2, the
  sub-type and its ack) in plaintext before `startTLS()` – plain VNC never depends on the framer.

---

## 3. Local RDP engine

A faithful port of `Mat.Remote/Rdp` (Matgate origin/main, v0.73.1; ~10k lines C# without drive redirection), file by file, keeping its names,
comments and behaviour; its unit tests (`tests/unit/Security.Tests`, `Graphics.Tests`, `Orders.Tests`, `Channels.Tests`, `Rdp.Tests`) ported as the
test vectors. What it is (from Matgate's engine):
- **X.224** with `Cookie: mstshash=`, RDP_NEG_REQ SSL|HYBRID|HYBRID_EX when credentials are given (else SSL); standard RDP security is refused.
- **TLS** on the same connection (the STARTTLS framer), certificate checked by the person (below); **NLA**: CredSSP v6 (server ≥ 5), NTLMv2 with its
  own MD4 and RC4 and CryptoKit's HMAC-MD5/MD5, the public key bound by SHA-256; HYBRID_EX's early user authorisation result.
- **MCS/GCC** (core, security, network, cluster; monitors not this round), licensing as Matgate (STATUS_VALID_CLIENT), the capabilities as Matgate
  (fast-path, bitmaps 32/16 bpp, the few orders, bitmap cache rev2, pointer cache, scancode + Unicode input, horizontal wheel), fast-path in/out.
- **Pictures**: interleaved RLE, planar, uncompressed bitmaps; orders DstBlt, PatBlt/OpaqueRect, ScrBlt, MemBlt, Mem3Blt, MultiOpaqueRect, glyphs;
  pointers (colour, large, cached) → `BackendEvent.cursor`.
- **Channels**: cliprdr (text both ways; files and pictures onto the computer, 24.12.2026 – what is copied there comes later), drdynvc with **DisplayControl** (live resize when the device turns or a window
  changes), rdpsnd (16-bit PCM; asked for at the connect when "Ton" is on), rdpdr (the empty device list so Windows sends sound; drives not on iOS).
- `RdpBackend`: Matgate's `RdpBackend.cs` – input (`t` m/b/w/k/u/r → mouse, wheel in steps of ±255, scancodes, Unicode or layout scancodes while
  Ctrl/Alt/Win are held), resize through DisplayControl (one request at a time, again after 3 s), Ctrl+Alt+Del, paste = clipboard + Ctrl+V, the
  logon failure asks for the credentials again, the quality "fast" asks for 16 bits.
- **Certificate** (trust on first use): `KnownHosts` (`known-hosts.json` in the app group: host:port → SHA-256). Unknown: a sheet with fingerprint,
  subject, issuer – "Vertrauen" / "Nur diesmal" / "Abbrechen"; changed: a blocking red warning, "Abbrechen" first. Connections imported with
  `ignoreCertificate` show the badge "Zertifikat nicht geprüft".

Deferred (what Matgate's engine does not do either): RDPGFX/H.264/RemoteFX, the licence exchange of an RDS farm, server redirection/brokers, RD
Gateway, Kerberos, bulk compression, auto-reconnect cookie, multi-monitor, drives, microphone.

---

## 4. Local VNC engine

A port of `Mat.Remote/Vnc` (2.7k lines C#, tests `tests/unit/Vnc.Tests` with its scripted server as vectors): RFB 3.3/3.7/3.8; security None, VNC
auth (DES, Matgate's `VncDes`), Apple Remote Desktop (Diffie-Hellman with a small big-integer `modpow`, MD5 → AES-128-ECB via CommonCrypto),
VeNCrypt 0.2 (Plain, X509None, X509Vnc, X509Plain) – the X509 ones only with the certificate checked as for RDP; the ranking as Matgate; at most three
logins. SetPixelFormat BGRX; encodings Tight (no JPEG, as Matgate), ZRLE, CopyRect, Hextile, RRE, Raw, cursor, DesktopSize, ExtendedDesktopSize,
LastRect, ContinuousUpdates, Fence, ExtendedClipboard; SetDesktopSize. `VncBackend` as Matgate's: keysyms, AltGr release, Ctrl+Alt+Del
(0xFFE3+0xFFE9+0xFFFF), paste = cut text + Ctrl+V, wheel as buttons 4–7 (at most 10 a step) – and one keysym per Unicode **scalar** (Matgate's
surrogate bug not ported). Unencrypted VNC (no VeNCrypt) shows the badge "unverschlüsselt" and the form says "nur im LAN/VPN".

Deferred: Tight JPEG/quality levels, TightPNG, QEMU extended key events, UltraVNC MS-Logon.

---

## 5. Matgate

**Changes to Matgate** (Matgate 0.74.0: branch `feature/app-device-signin`, merged by PR #21 and live since 11.12.2026; documented in Matgate `docs/thixgate-plan.md`, section "MatGate für iPhone und iPad"):

1. **`Matgate/Services/MatgateDesk.cs`:** `AppClients.Allowed["matgate-ios"] = "MatGate"`, `AppClients.DeviceSignIn = {matgate-ios}`.
   - `/app/authorize` refuses `matgate-ios` (it signs in with a code only).
   - **Least privilege:** `AppClients.MayRelay` – a MatGate token gets 403 on `relay/*`; the session on Matgate is its only way in, so the
     credentials stay on Matgate. Lifted when the relay is wanted.
2. **`Mat.Desk.Server/AppDeviceStore.cs`** (the library that also holds the PKCE codes and the devices): `StartDeviceSignIn` / `FindDeviceSignIn` /
   `AnswerDeviceSignIn` / `PollDeviceSignIn` – in memory, keyed by SHA-256 of the long code; each entry `{userCode, app, deviceName, startedAt,
   startAddress, expires (600 s), state Pending|Allowed(userId)|Denied}`; at most 1000, swept on every start; the allowed entry is taken out
   atomically, so the token comes exactly once. `AddDevice(…, replaceSameName: true)` replaces an earlier device of the same user, app and name.
3. **`Matgate/Web/EndpointMapping.AppDevice.cs`:**
   - `POST /app/api/device/start` (anonymous; policy `device-start`, 20/min per address) `{"client":"matgate-ios","deviceName":"…"}` →
     `{"deviceCode":"<b64url 32B>","userCode":"KQPM-4821","verificationUrl":"<MAT_PUBLIC_URL or request>/app/device?code=KQPM-4821","interval":5,"expiresIn":600}`;
     unknown client → 400 `{"error":"invalid_client","message","field":"client"}`; too many open → 503.
   - `POST /app/api/device/poll` (policy `device-poll`, 300/min per address – phones behind one carrier address; MatKit gives up on a 429)
     `{"deviceCode"}` → 428 `authorization_pending` · 400 `access_denied` / `expired_token` (`{error, message, field:"deviceCode"}`) · 200
     `{"token":"mgd_…","accountName","deviceId","user":{id,userName,displayName}}` once (the user must still exist and be enabled).
   - `GET /app/device?code=` / `POST /app/device` (`decision=allow|deny`, `code`): `.RequireAuthorization()` (password, TOTP, MatIdentity, Entra
     first) and CSRF.
4. **`HtmlViews.App.cs`:** the approval page – "MatGate auf „…“ zulassen?", the code large with "Zeigt die App diesen Code?", "Angefragt am … von
   <address>. Den Gerätenamen hat die App angegeben.", the warning "Nur zulassen, wenn du die Anmeldung gerade selbst auf deinem Gerät gestartet
   hast. Wer dir einen Code schickt, will an deine Verbindungen.", what the app may then do; a code field when the code is missing or stale; a
   last page "Fenster schließen und zur App zurückkehren". Logged like the PKCE sign-in.
5. **Tests:** `tests/unit/Access.Tests/AppDeviceSignInTests.cs` (allow → token once, refuse, unknown/expired code, the short code as typed,
   replacing the same name, the limit, no relay) – Access.Tests 110/110, Desk.Tests 92/92 green.

Not changed: library, screen socket, `/app/api/me`.

**App side (MatKit `MatClient`, base `{server}/app/api`):**
- Recognise a Matgate: `GET {server}/health` must return `app == "matgate"`.
- Sign in: `DeviceSignIn.start(client: "matgate-ios", deviceName: UIDevice.current.name)`, then SafariView, then `waitForToken`.
- Then `GET me` (`MatgateAccounts.signIn`): once Matgate gave the token the device is listed there, so the token is never dropped – `me` is tried
  again after 1 and 2 s, and when it still cannot be read the account is kept with the sign-in's `accountName` (Matgate's display name – never the user
  name; the one signed-out account of that server is reused, else a new one; the next library read fills in the person); only a 401 keeps nothing; an account that cannot be saved restores the keychain and signs the token out at Matgate.
- Library: `GET library` with `If-None-Match: "<revision>"` (304 keeps the cache). Before every read `GET /health`, as ThixGate's
  `RefreshLibraryAsync`: an address that no longer answers `app: "matgate"` gets no token (`notMatgate`), one that cannot be reached – or answers
  `/health` with a 5xx, a Matgate restarting behind its proxy – is not asked further (`unreachable`), the version is noted (`lastVersion`). Refreshed at start, on foreground (at most once a minute), on pull-to-refresh, and
  every 5 min while active.
- The library's JSON is camelCase (`JsonSerializerDefaults.Web`: `revision`, `user`, `folders {path,name,parent}`, `connections {id,name,protocol,
  host,port,…,level,hasStoredLogin}`); the copy keeps the bytes as they came.
- `POST logout`. A 401 anywhere means signed out and the token is deleted.
- Only https in Release, except LAN/`.local`/private-IP hosts, which show a "unverschlüsselt" warning.

**Screen session (`MatgateScreenBackend`).**
- Connect: `wss://{server}/app/api/screen/{id}?quality=&resolution=auto&fitWidth=W&fitHeight=H&picture=h264`. Quality is `auto` on mobile data too, as in the browser; only a desk session (tiles) defaults to `low` when `NWPath.isExpensive`.
- Errors before the upgrade: 401 signed out, 404 gone or no right, 429 busy, 502 host unreachable.
- Framing: `[UInt32 BE headerLen][UTF-8 {"kind":"evt","op":…,"data":{…}}][payload]`, encoded with MatKit `JSONValue`. Text frames are ignored.
- Inbound:
  - `screen.video` (Matgate 0.104.1, `picture=h264`; an older Matgate or one without OpenH264 ignores it and sends tiles): H.264 as Annex B, decoded by `VideoPicture` (VideoToolbox, BGRA) on the reading task, scaled where Matgate made the picture smaller than the desktop; ack after decoding; `screen.key {}` (at most every 400 ms) when there is no key picture to start from or the decoder was lost. Measured on 28.12.2026 with scrolling text in 880x1720 over 20 Mbit/s: 17 pictures a second and about 0.1 s of delay instead of 3 and 1.1 s.
  - `screen.tiles`: reallocate from `screenWidth/Height` even before `screen.ready`; `uncompress()` with libz (RFC 1950) into exactly w·h·4 bytes; blit; markDirty; **send `screen.ack {seq}` immediately** from the decode queue.
  - `screen.ready` (watchOnly), `screen.monitor`, `screen.cursor` (rgba or default), `screen.pointer`.
  - `screen.auth`: credential sheet, answered with `screen.auth {username,password,domain}` or `{cancel:true}`. **Never stored.**
  - `screen.clip {kind:"text"}`, `screen.status`, `screen.stats`.
  - `screen.error`, `screen.ended` (`reason:"taken"` → no reconnect).
- Outbound:
  - `screen.input` (`RemoteInput` written as `{"t":"m|b|w|k|u|r",…}`; integers as written by the browser; both key halves s/e and ks/ag).
  - `screen.config {resolution:"auto",fitWidth,fitHeight}` (debounced 400 ms) or `{quality}`.
  - `screen.key {}` after resume, `screen.sas {}`, `screen.clip.set {kind:"text",paste:true}` + UTF-8.
- To end a session, close the socket (`screen.close` is not in the allow-list).
- Watch-only: the input UI is hidden.
- Audio: off this round.

Every Matgate RDP/VNC item, with or without a stored login, opens through the screen socket. Other protocols are listed greyed out ("in MatGate noch nicht"); a computer with an agent: section 22.

---

## 6. Rendering

- **View.** `RenderView: UIView` with a `CAMetalLayer`. One `bgra8Unorm` texture per session, recreated when `generation` changes.
- **Draw loop.**
  - A `CADisplayLink` with `preferredFrameRateRange(30, 60, 120)`; 120 only with "fast".
  - A tick draws only when there are dirty rects or the transform changed. Then it takes the dirty rects, uploads each with `texture.replace(region:…, withBytes:, bytesPerRow: stride)` under `withLockedPixels`, and draws one quad.
  - The shader forces alpha to 1.
  - Sampling: linear below zoom 2, nearest at zoom 2 or more.
  - The display link pauses when the scene is not foreground-active.
- **`ViewTransform`** (MatRemoteCore, pure, tested on the host):
  - aspect-fit and centred;
  - zoom 1–5 anchored at the finger centre;
  - pan clamped;
  - `viewToRemote` / `remoteToView`;
  - `autoPan(keep:margin: 40)` against the visible rect from `keyboardLayoutGuide`.
- **Cursor.** A CALayer overlay holding a CGImage built from straight-alpha RGBA, anchor at the hotspot.
  - Touchpad mode: shown at the virtual cursor.
  - Direct mode: hidden.
  - With a mouse or trackpad: the system pointer is hidden (`UIPointerStyle.hidden()`) and the remote cursor is drawn at the hover point.
  - Server pointer moves (RDP pointer position, `screen.pointer {server:true}`) move it.
- **Reconnects.** The last frame stays on screen, frozen, under the reconnect overlay.
- **Headless verification.**
  - DEBUG `accessibilityValue` on the session view: `phase=live size=WxH frames=N nonblank=1`, where nonblank is computed from framebuffer variance.
  - `MATGATE_RENDER=cg` switches to a CGImage-backed `layer.contents` path in case Metal content is missing from simulator screenshots.
- **Memory.** On a memory warning, textures of hidden sessions are dropped and re-uploaded in full when shown again. Size is capped at 4096×2304.

---

## 7. Input

All of this sits in MatRemoteCore, without UIKit, with an injected clock; the numbers come from Matgate `AgentScreenPage.cs` (the touch code at
L1651–2083 of 11.12.2026).

**Touch (`TouchInterpreter`).** Default mode is touchpad when the shorter side is under 640 pt (phones) and direct otherwise (iPad). The mode toggle is persisted per connection.

| Gesture | Rule |
|---|---|
| Tap | down for less than holdMs (550 default; 400/850; clamped 300–1500) and not moved. Touchpad: click at the cursor. Direct: move, then click at the finger. |
| Move threshold | touchpad 6 pt, direct 8 pt |
| Touchpad move | relative; gain = remoteW / displayedW × (1 + min(2, \|d\|/15)); at most one move per display frame |
| Direct drag | left drag from the start point |
| Hold | holdMs → right click. The ring appears at `max(200, holdMs/2)` and fills over `max(50, holdMs − that)` (Matgate's current page). `UIImpactFeedbackGenerator(.light)` when it fires. |
| Drag window | a touch within 300 ms of a tap starts a left drag (direct: within 80 pt) – Matgate's current page (600 ms made "tap, then move" drag by mistake). Button goes down after 100 ms or on move/lift. No right click in the window. |
| Two fingers "moved" | distance change > 12 pt or centre move > 8 pt |
| Pinch | distance change > 30 pt, or already zoomed → zoom 1–5 plus pan |
| Two-finger scroll | dy = round(centreΔy × 4), natural direction; direct mode moves the pointer to the centre first |
| Two-finger tap | < 400 ms, not moved → right click |
| Three-finger tap | < 600 ms, each finger < 14 pt → toolbar and key bar |

Right-click style (both/two/long) and the hold ring are local settings.

**Soft keyboard.** `SessionInputView: UIView, UIKeyInput, UITextInputTraits`. Autocorrection, spell checking, smart quotes/dashes/insert and autocapitalisation are all off.
- `insertText` → `.text`; "\n" → an Enter tap (0x1C, keysym 0xFF0D).
- `deleteBackward` → a Backspace tap (0x0E, 0xFF08).
- While a sticky Ctrl, Alt or Win is held, text goes out as layout scancodes.
- Dictation is not supported.

**Session bar** (`Session/SessionBar.swift`, `Shared/SessionBarLayout.swift`). The ONE bar of a desktop session since 21.12.2026 (the owner: "jetzt haben wir zwei
Leisten … ich dachte man nimmt die obere … wenn man es nicht benutzt sieht man nur die 3 Buttons (Ausklappen der Leiste) und Tastatur und Paste … und halb
transparent"). It took over the phone's toolbar and the small bar of 20.12.2026 (which had replaced the key bar below, the keyboard's
`inputAccessoryView`). Never hidden:
- **Folded**: unfold (`bar.menu`), the number of the open sessions (`switchSession`, below), the keyboard and paste (the last two chosen in "Anpassen": `sessionBar.left`/`.second`). Paste is iOS's
  own paste control (`BarPasteControl`, a `UIPasteControl` over the button's whole place – SwiftUI's `PasteButton` is smaller than its place): one tap puts the text on the computer's clipboard and presses Strg+V there, without the question "Allow paste?"; a session without
  a clipboard gets the text typed (`SessionModel.pasteOrType`). A copied picture goes the same way since 27.12.2026 (`SessionModel.paste`, also ⌘V; until then only
  the card took one, and a picture from another app did nothing here): text first, else the picture, as Matgate's page (`pasteNow`); as a file where only files go,
  grey where neither does (VNC). It has to stay opaque: iOS ignores a paste button that is hard to see.
  Its symbol keeps the usual size with large letters, as the bar's others do: a larger one had no room, and iOS drew an empty square (`testThePasteButtonWithLargeLetters`).
- **Unfolded** (`SessionModel.controlsShown`; a tap on the arrow or three fingers; `SessionScreen.card`, the same in both placements): the session – back to
  the library, its name with the state and the numbers below it (`SessionNameLine`), the other sessions –, below it the actions evenly over the whole width –
  keys, clipboard, pointer, whole picture, Strg+Alt+Entf (`SessionBarLayout.others`), display, and disconnect, red, last. It folds itself 8 s after the last
  use while the session is live, not while the display panel or the cards of the sessions are open.
- **The open sessions are always one tap away** (24.12.2026, the owner: "die Tab-Ansicht wie bei der PWA … kann die nicht immer im mobilen Bereich da sein? Auch in der
  App ähnlich"; `Session/OpenSessions.swift`, Matgate from 0.98.0): the number is in the bar from the first session on, folded and unfolded, in both placements, upright and
  across (there it goes while the keyboard is up: three places above the island are all there is). A tap opens `OpenSessionsSheet`: every session as a card – its sign, its name,
  the X and what it shows right now (`SessionPicture`, a new picture every 2 s; a terminal draws its lines) –, below them "Neue Verbindung". The same cards are the tab
  "Sitzungen" and, smaller, the first row of Home. From one session to the next only the content of the page changes (`PhoneSession`), the cover stays.
- **Every button has to work** (22.12.2026, the owner: "die Buttons funktionieren teilweise nicht – check nochmal alle"): 44 points for a finger, all of it
  touched (`BarCell`; in the unfolded line they share the width, 30 to 48); "Ganzes Bild" is grey while the picture is whole (`SessionModel.zoomed`); the
  pointer's way and Strg+Alt+Entf are said for a moment (`SessionBarState.say`); a tap that slips up to 20 points is no drag; at the edge the folded bar lies
  at iOS's own gestures wait (`barEdges`, `defersSystemGestures`). `BarButtonsTests` presses every one once and asks for what it does – in both placements,
  upright and across both ways, with the keyboard up, 14 to 17 points beside the middle –, every key, the clipboard's card, the sessions' list, the iPad's line.
- **Its look** (24.12.2026, the owner: "Leiste neben der Dynamic Island noch nicht hübsch – da ist die PWA schöner"; `Session/BarStyle.swift`): beside the
  picture ONE surface, the colour of the app's cards, light and dark; folded the arrow, the state's dot and the latency are left of the island, the two buttons
  right of it, and unfolded the same surface grows downwards with round corners (until then a black strip with a second, floating card below it). One size of
  symbols, a round spot under a pressed or switched-on button (`BarButtonStyle`). iOS's paste control takes the bar's own colours (`pasteSurface`; made anew
  when the appearance changes – its colours are fixed when it is made), so it is a symbol among the others.
- **The same as Matgate's page on a phone** (24.12.2026, the owner: "können wir die Leisten mehr angleichen, PWA und App – dann ist perfekt"; Matgate
  `Web/HtmlViews.PhoneBar.cs`, from 0.97.0): places, order, symbols, sizes, radius, colours, the glass (`BarStyle.veil`), the number of the open sessions in
  a small square (`SessionSwitchButton`), the cards behind it, a desktop's and a terminal's. **Change both.** What cannot be the same: iOS leaves an installed web app
  no room beside the island (black-translucent shows a dead strip of 62 points at the bottom, iOS 27.2) – its bar begins below it –, and iOS's paste button
  has to be opaque: in a half transparent bar (tried with 0.72, 0.15 and 0.03) a tap on it pastes nothing.
- **Two placements** (`BarPlacement`, `Preferences.barPlacement`; Einstellungen › Bildschirm and the display panel):
  - *Über dem Bild* (the iPhone's default): a half transparent capsule (`BarGlass`) at the top, draggable to any edge (`SessionBarLayout.snap`; on an iPhone with a home button held upright 18 points below the edge – nearer, a drag of it pulls the notification centre down –; the
    defaults `sessionBar.at`/`.along` – new names, so a place kept from the small bar does not count); at the bottom it unfolds upwards and sits above the
    keyboard.
  - *Neben dem Bild* (the iPad's default): on the phone `SessionBarStrip` in the safe area the picture leaves free anyway – upright left and right of the
    Dynamic Island, held across above and below it at the leading side (`BarStrip.of` the safe area; while the keyboard is up all three above it: below it they lay behind
    the keyboard, and nothing sent it away any more) –, so the picture gives nothing away; without an
    island (a home button, a narrow iPad window) a line of 44 points above the picture. With "Sicherer Bereich" off the picture still leaves the bar's side
    free (`BarStrip.free`). On the iPad ONE line above the picture (`SessionScreen.padBar`, 44 points; the owner, 21.12.2026: "nur die obere Leiste
    verkleinert das Bild … nur eine Leiste, die sich halt verändert") in place of the tab strip and the header below it: from 860 points on the tabs, the
    state and every action; narrower it changes – folded the tabs, the keyboard and paste, unfolded (`bar.menu`) the actions in the place of the tabs. Its
    height never changes, so the picture does not either. A terminal's tabs and its few actions share one line the same way.
    **That line is all** (25.12.2026, the owner: "iPad-Ansicht ist blöd, fehlt viel Platz in der Höhe"): `LibrarySplitView` hides the status bar, the page's bar
    and the sidebar while a session is shown, the picture reaches the lower edge below the home indicator, and the line begins with "Home" (`toHome`), which
    brings all of that back. On an 11-inch iPad held across the picture went from 890 × 684 to 1210 × 790 points. `PadLine` keeps clear of the buttons of a
    window (iPadOS 26). `PadHeightTests` measures it. Whether a session is a phone's is `onLibrary != nil`: `SessionView` takes `onLibrary:` and `onHome:` by
    their names, never as a closure behind the brackets (that one went to `onHome`, and the iPhone had the iPad's line).
- The whole session page leaves SwiftUI's keyboard area out (`ignoresSafeArea(.keyboard)` on the page): after the keyboard went, SwiftUI kept its height
  (21.12.2026). The input view says where a DOCKED keyboard begins in the window (`SessionModel.keyboardTop`, from the keyboard's notifications; a floating
  iPad keyboard counts as none) and `KeyboardLift` lifts a bar at the bottom and the panels by what it covers.
- **Keys on the keyboard** (`KeyboardKeyRow`, the keyboard's `inputAccessoryView`; the owner, 22.12.2026: "kann man aber die Tasten auch wieder an der
  Tastatur anzeigen? Tab usw."): while the on-screen keyboard is up, one scrolling row with the keys of "Anpassen" and the button that sends the keyboard
  away; 50 points, 42 on a phone held across. Off: Einstellungen › Tastatur "Tasten über der Tastatur" (`keyboard.keysAtKeyboard`).
- **Tasten**: a panel from the bottom (about half of what the keyboard leaves; its grabber pulled up makes it tall, down closes it) with the keys (sticky
  Strg/Alt/⊞ shown pressed until the next key of the panel or the keyboard – `SessionModel.sticky`/`press`/`tap`), "Anpassen", the keyboard and a cross.
- **Anpassen** (`BarCustomizeView`): the two buttons of the folded bar and which keys of `SessionBarLayout.catalogue` (MatRemoteCore's `KeyBar` buttons by
  id) the panel has, in which order – per device.
- **Zwischenablage** (`ClipboardPanel`): a text field (iOS's own `PasteButton` fills it – no question), "Zum PC" (onto the computer's clipboard, then
  Strg+V there unless "Danach einfügen" is off – `clipboard.pasteAfter`), "Aufs iPhone"/"Aufs iPad" (the computer's last text onto this device again),
  "Als Tastendrücke eintippen" (`SessionModel.typeText`: text, Enter for a line break, Tab – for a sign-in screen where pasting does not work), and the
  last twelve texts both ways (`clipboardHistory`, memory only, gone with the session).
- **Anzeige and Zwischenablage, line by line the same as the web app on a phone** (24.12.2026, the owner; Matgate's `HtmlViews.PhoneCards.cs` is the
  model for order, words and place, the controls are iOS's own). `DisplayPanel`: Auflösung, Skalierung, Qualität, Zahlen im Bild, Ecke, Leiste, Ton
  (`Preferences.sound`, off; `SoundPlayer`: beside other sound, a cushion of 60 ms, what piles up beyond 0.3 s is left out; RDP connects again to switch
  it on), Sicherer Bereich, An Tastatur anpassen (`Preferences.keyboardFit`, off: the picture ends where the keyboard begins), Ganzes Bild. The web page has
  Bildschirm (one of several) and Vollbild besides. `ClipboardPanel`: the paste button takes a picture too (shown in place of the text), "Als Datei",
  "Datei wählen" (`ClipboardSource`: a copy, read piece by piece) – RDP and sessions on Matgate, not VNC. What was sent or fetched closes the card; a word
  over the picture says what it does not show itself.
- **From the computer** (24.12.2026): a picture copied there comes at once, as text does (`BackendEvent.clipboardPicture`, a .bmp or .png; onto the
  pasteboard as a PNG), files are listed (`.clipboardFiles`) and fetched when asked for (`ScreenBackend.fetchFile`: RDP asks piece by piece, a session on
  Matgate over `GET /app/api/screen/{id}/clip`, from Matgate 0.100.0 on – `clipFetch` in `screen.ready`). "Aufs iPhone" brings what was copied last: text and
  pictures, a photo file as a picture, any other file through iOS's share sheet. A photo copied in Explorer is a file, not a picture. The files are there only
  while nothing else was copied since. UI tests: `MATGATE_DEMO_COPIES=1`, the invented desktop copies the next thing after each text it gets.
- Why copy and paste "worked badly or not at all" (20.12.2026): the paste control was a small icon in a bar that went with the keyboard, the toolbar's
  paste button hid with the toolbar, and a copy on the computer reached the device without a sign of it. And a real fault of the VNC engine: a server with
  the Extended Clipboard got only "notify" and asked for the text later – the Ctrl+V sent right after it reached a Windows server first, which pasted the
  OLD clipboard. Now the text goes unasked ("provide") when the server's caps take it at that size, as TigerVNC's viewer does
  (`VncClient.clipboardUnsolicited`; test `testTextGoesUnaskedToAServerThatTakesItThatWay`). Matgate's C# `VncClipboard` has the same fault (to port).
- Tests: `AppearanceTests` (light and dark, the brightness measured), `SessionModelTests.testTheBarsKeys…`, `…TheClipboardCard…`, `DeskTests.testTheBars…`; the tour `test15SessionBar` (60…67), `KeyRowTests` (68: the keys on the keyboard,
  upright and across, iPhone and iPad, switched off), `BarButtonsTests` (every key of that row pressed; the bar beside the picture free above the keyboard AND its row –
  held across 34 points of air on an iPhone 17e, 12 on a 13 mini, the smallest) and the iPad's `test1Light` (`ipad-05b…`: the changed line, the picture as tall as before), the
  screens in `docs/images/session-bar`. Not checked on a device yet: the buttons beside the island under a finger, the drag, an iPad with a hardware keyboard.

The key bar before (kept for the record; the terminal still has its own, `TerminalKeyBarView`). Defaults from `KeyBar.Defaults()`:
- Esc, Tab, Ctrl (sticky), Alt (sticky), Win (E0 0x5B, 0xFFEB), Del (E0 0x53);
- arrows (E0 0x48/0x50/0x4B/0x4D);
- Ctrl+C, Ctrl+V, Ctrl+Alt+Del (`secureAttention`);
- a second page with F1–F12 (0x3B–0x44, 0x57, 0x58; keysyms 0xFFBE+n−1), Home/End/PgUp/PgDn, PrintScreen, Menu, AltGr;
- **Einfügen** as a `UIPasteControl`, keyboard hide, pointer-mode toggle, zoom reset.
Sticky modifiers drop after the next key or text. Layout: one scrolling row on iPhone, two rows on iPad. Every key is ONE line (11.12.2026, the user: "Die Custom Buttons bei dem Keyboard brechen komisch um"): a title of a `UIButton.Configuration` wraps by itself when the stack measures the button narrower than its text ("Strg+" over "V"), so `titleLineBreakMode = .byClipping`, the compression resistance required (the row scrolls, a key keeps its width) and a pressed sticky key changes only its colour, not its weight. `test12SafeArea` (the smallest iPhone width: iPhone 13 mini) and the iPad `test5SafeArea` check that every key of both pages is one line high.

**Hardware keyboard.**
- `pressesBegan/Ended/Cancelled` → `UIKey.keyCode` (HID usage) → `KeyTables.hid` → (set-1 scancode, E0, keysym).
- The tables are Swift literals in `KeyTables.swift` (Matgate's `SCAN`/`EXTENDED`/`KEYSYM` of the screen page, through the standard USB-HID↔DOM-code
  map; no `keys.json`). `KeyTablesTests` embeds the JavaScript and ThixGate `KeyMap.cs` pairs as a parity check, with the known exceptions: NumLock
  E0 0x45 (the browser's; ThixGate without E0), AltRight keysym 0xffea (the browser's; ThixGate 0xFE03 – AltGr on the key bar uses 0xfe03), no
  scancode for Pause, F20–F24 and the Lang keys (as the browser), HID 0x32 (ISO #) = Backslash 0x2B.
- Printable keysyms come from `UIKey.characters`.
- When Option (without Ctrl/Cmd) produces a printable character that differs from the unmodified key, send `.text` instead (German Mac layouts, e.g. Option-L = @).
- Cmd → Ctrl by default; a setting switches it to Win.
- `.releaseAll` on resign-active, scene background and focus loss.
- Cmd+Tab, Cmd+Space and Globe stay with the system.

**Mouse and trackpad** (`UIApplicationSupportsIndirectInputEvents = YES`):
- `UIHoverGestureRecognizer` gives absolute moves, coalesced per frame.
- `.indirectPointer` touches give buttons from `buttonMask` (primary → 0, secondary → 2, button 3 → middle).
- Scroll: `UIPanGestureRecognizer(allowedScrollTypesMask: .all)` with `allowedTouchTypes = []`; Δ × 1.2, accumulated.
- Trackpad pinch zooms the view.
- Pointer lock is deferred.

**Clipboard (text).**
- Remote → device: `UIPasteboard.general.setItems(…, options: [.localOnly: true])`. "Universal Clipboard erlauben" is a setting. Writing never prompts.
- Device → remote: only on explicit actions, never a programmatic read. Either the `UIPasteControl` or the `paste(_:)` responder (hardware Cmd+V) → `setClipboard(text, paste: true)`:
  - RDP: cliprdr plus Ctrl+V.
  - VNC: cut text plus Ctrl+V.
  - Matgate: `screen.clip.set`.

---

## 8. Sessions and iPad

- **`SessionManager`** (@MainActor @Observable, app-wide; outlives scenes):
  - Holds `[SessionID: SessionModel]`. `SessionID` is `local:<uuid>` or `matgate:<account>:<conn>`.
  - One session per connection; opening it again focuses it.
  - Soft caps of 4 sessions (iPhone) and 8 (iPad), with a warning above that.
- **iPhone.** `fullScreenCover`, full screen (`statusBarHidden`, `persistentSystemOverlays(.hidden)`). The auto-hiding toolbar has switch, keyboard, mode, quality, resolution, "Zur Bibliothek" (the session keeps running) and "Trennen". Portrait and landscape.
- **Light and dark** (24.12.2026, the owner: "Dark Bright Theme ist noch nicht gut umgesetzt"): Einstellungen › Bildschirm "Erscheinungsbild" – Wie das Gerät
  (default), Hell, Dunkel (`Preferences.appearance`, `App/Appearance.swift`), given to the WINDOW (`overrideUserInterfaceStyle`): sheets, the session's full
  screen, popovers and the keyboard follow. No page sets an appearance of its own any more (the phone's session forced everything dark: the bar, its panels, the
  keyboard, the host key's sheet). Dark whatever is chosen: the terminal's text and what lies behind the picture when the bar is over it. `AppearanceTests`
  switches the DEVICE (`XCUIDevice.appearance`) and measures the picture of the screen – `MATGATE_APPEARANCE` hides what a page sets for itself.
- **The safe area** (11.12.2026, the user: "dass man die SAFE SPACES (Dynamic Island, rounded corner etc) nicht mitverwendet! Option!"): `Preferences.safeArea` (`screen.safeArea`, default on) – Einstellungen › Bildschirm › "Sicheren Bereich einhalten", and the same switch ("Sicherer Bereich") in the display panel of the phone's session. On: the picture stays clear of the Dynamic Island, the rounded corners and the home indicator (until then the phone drew under them); off: the whole screen. Only the phone's full screen (and an iPad's narrow window, which is the phone's layout): the detail of the iPad's split view reaches the bottom edge already, and ignoring the bottom edge there made the picture 20 points shorter (measured). The keyboard never shrinks the picture by its height (`ignoresSafeArea(.keyboard)`; on the iPad it shrank to a third and resized an "auto" desktop each time the keyboard came; the home indicator's 20 points went too until 27.12.2026). The resolution "auto" follows the area used: `SessionInputView` reports its room, the model resizes 400 ms later. A keyboard never counts, also with "An Tastatur anpassen": while one is up the height is reckoned from the window (`SessionInputView.desktopArea`), only the picture gets smaller (owner, 27.12.2026: "wenn ich die tastatur aufklappe aendert es etwas an der auflosung"; `KeyboardResolutionTests`, iPad and iPhone). Tests `test12SafeArea` (iPhone 13 mini and 18 Pro: the desktop grows when it is off, upright and across) and the iPad's `test5SafeArea`.
- **The key bar always** (13.12.2026, the owner: "dass die Leiste mit Tastatur an / aus immer angezeigt wird. Also drüber ist, so wie eben die PWA"): `Preferences.keyBarAlways` (`keyboard.keyBarAlways`, default off) – Einstellungen › Tastatur › "Tastenleiste immer zeigen", and the switch "Tastenleiste immer" in the display panel of a session. On: the session (`SessionInputView`, the terminal of `TerminalContainer`) stays first responder with an empty `inputView` while the keyboard is off, and the key bar stays its `inputAccessoryView`: iOS lays it out at the bottom edge (above the home indicator), right on the keyboard once it comes, and again after every turn of the device – the system's layout, nothing measured here (the PWA measures the visual viewport and had the bar partly behind the keyboard after a turn, Matgate 0.78.0). The last button of the bar hides the keyboard and, without it, brings it back ("Tastatur einblenden"). The picture leaves the bar's height free like the keyboard's (`keyboardWillChangeFrame`). Not checked on a device yet: the turn with the keyboard up and down, an iPad with a hardware keyboard (the bar then floats as before).
- **Numbers in the picture and the status chips** (11.12.2026, the user: "Können wir auch den Graph anzeigen den Desktop und Web hat? Kann man doch Optionen rein machen."): as Matgate's page (`#perf`, `.perf-graph`) and ThixGate (`SessionView.Status.cs`). Einstellungen › Bildschirm and the display panel: Zahlen im Bild Aus / Klein (one line: fps, latency) / Mittel (two lines: frames sent/shown, latency, data rate; the desktop's size, encoder, ms a picture) / Groß (and the last minute as a graph), the corner. What is measured: the pictures this device drew with something new (every protocol); latency ("12 + 30 ms": to Matgate and on to the remote desktop), data rate, encoder, agent ms and the fps limit only where the backend reports them – a session on Matgate (`screen.stats`). A direct RDP or VNC connection (12.12.2026, as ThixGate's `IScreenMeter`: `BytesReceived`, `RoundTrip`): `NetworkStream` counts every byte the engine read and wrote (inside TLS: the plain bytes, not the records) and, once a second, collects a data transfer report of its `NWConnection` – TCP's smoothed round trip of that second (nil when the system says nothing within a second; the report is started anew each time). `ScreenBackend.traffic()` (RDP: `RdpClient.stream`, VNC: `VncClient.line`; nil for Matgate and the demo) → `SessionModel.measure` → the data rate of two looks at the same connection (a reconnect, the TLS 1.2 retry, VeNCrypt's second connection start at zero: no rate across them). No frames sent and no host RTT there – never a guessed value. Tests `TrafficTests` (loopback), `SessionModelTests.testADirectConnectionsBytesGiveTheDataRateAndItsRoundTripTheLatency`. The status line shows chips while live (fps; the latency green < 60 ms, amber < 150, red; the data rate). The overlay is a SwiftUI layer changed once a second: the remote picture is not drawn again for it.
- **Home** (`HomeView`; 24.12.2026, the owner: "Home ist komisch – warum kann ich da Ordner anlegen, wo legt er an? Warum kann ich bei dem + MatDesk-Server hinzufügen?"):
  "+" makes a new connection and nothing else. Folders are made where they show ("Verbindungen"), servers in the settings.
  **The places are those of Matgate's page, the parts are those of iOS** (24.12.2026, the owner: "native looking, aber Position und Layout wie PWA"): logo and "+" in the
  navigation bar, the greeting as its large title, the field (`pageSearch`: it searches and takes an address), the kinds of a quick connection (`KindButton` →
  `QuickConnectSheet`, nothing is saved), "Offen", "Favoriten" (list or tiles), "Zuletzt" with the time and "Alle". "Verbindungen" lists every folder as a group that
  folds in place. The bar at the bottom stays. New here: a system component first, its place as in `HtmlViews.Home.cs`.
- **The colours of the pages** (`PageLook`, `gatePage()`): the ground is Matgate's `--bg`, the cards are the system's.
- **The sign of a kind of connection** (24.12.2026, the owner: "warum haben auf Desktop und Mobile die Verbindungen nicht unterschiedliche, auch farbige Icons wie bei
  Web?"; `App/Views/ProtocolSign.swift`, the drawings in `Assets/Kinds`): the symbols and colours of Matgate's page (`HtmlViews.Icon`, `--proto-…`) and of MatGate Desktop
  (`Controls/KindSign`). **Change all three.**
- **iPad.**
  - `NavigationSplitView`. "Home" first (`HomeView`, also the first tab of the phone); every list of connections shows rows or tiles (`ViewSwitch`, kept in `ConnectionsAs`). Sidebar sections: "Offene Sitzungen", "Favoriten", "Auf diesem Gerät" (folder tree), one section per Matgate account.
  - The tabs are in the one line above the active session, which has the whole screen (› 7). Turning the iPad gives the sidebar back to the system
    (`columns = .automatic`): it writes into the binding what "automatic" means upright, and that stayed.
  - A page's title stands IN the bar (`pageTitle()`: `inlineLarge`), not in a line of its own below it.
  - "In neuem Fenster öffnen" → `openWindow(id: "session", value: SessionID)` on `WindowGroup(id: "session", for: SessionID.self)`, with `UIApplicationSupportsMultipleScenes = YES`. This gives real Stage Manager and Split View windows.
  - External display: Stage Manager's extended display lets windows be dragged there for free. A dedicated `UIWindowSceneSessionRoleExternalDisplayNonInteractive` scene is deferred.
  - Views only attach to the manager, so moving a session between tab and window keeps it alive.
- **Resolution** (per connection):
  - "An Fenster anpassen" (`auto`, default) with a **scale** as Matgate's page (`matgate.screen.scale.<id>`; user 11.12.2026 "Skalierung … z.B. 50% … so wie eben auf Desktop / Web"): the desktop = the view's points ÷ scale (25–300 %; 100 = one pixel per point, 50 = twice as large, shown smaller), even, clamped 320×200…4096×2304 (Matgate's `WantedSize`). Default 50 % on a phone, 100 % on a tablet (shorter side ≥ 640 pt); kept per connection on the device (`screen.scale.<SessionID>`). Changed live in the display panel (`DisplayPanel`: steps 50–200, slider 25–300 – a resize where the engine can, else a new connection). The panel is a popover, not a menu: the bar does not hide while it is open (hiding it closed a menu under the finger).
  - "Gerät (Retina)": pixels, capped, RDP `DesktopScaleFactor` = scale×100 (100–300), `DeviceScaleFactor` 180.
  - Presets, and "Nativ".
  - On rotation or window resize, debounce 400 ms, then RDP disp, VNC SetDesktopSize or `screen.config`. Letterbox if the server cannot resize.
- **Background.**
  - `beginBackgroundTask` (⚠ about 30 s), `.releaseAll`, rendering paused.
  - On expiry: close and mark `suspended` (`backgroundExpired`).
  - On foreground:
    - RDP: `mg_rdp_reconnect` with the ARC cookie (as upstream iOS commit cf48798e does), falling back to a full connect with the keychain password.
    - VNC: reconnect.
    - Matgate: a new socket plus `screen.key`.
- **Network.** `NWPathMonitor`. When a path change or an IO error hits a live session → `reconnecting` overlay, backoff 1/2/4/8/15 s, give up after 60 s with "Neu verbinden". No retry after `taken`, an auth failure, a certificate rejection or a user close. A Matgate 401 signs the account out.

---

## 9. Data model and keychain

- **`library.json`** in the app group (`group.info.schmoldt.matgate/MatGate/`), ThixGate-compatible `LibraryData`. **Its keys are PascalCase**
  (`Folders`, `Connections`, `Id`, `Name`, `Protocol`, …): ThixGate writes it with System.Text.Json's defaults, so that is the real format, though the
  lists below write the keys in lowercase. MatGate reads any case and writes PascalCase; the test fixture is a file written by ThixGate's own records
  and serializer on .NET 10 (`ios/Tests`), and the round trip is unchanged. Matgate's `/app/api/library` is camelCase – another format.
  - `RemoteFolder {id, name, parentId?, createDate, updateDate}`.
  - `RemoteConnection {id, name, protocol "Rdp"|"Vnc" (other ThixGate cases decode and are kept, shown as unsupported), host, port (0 = 3389/5900), folderId?, credentialId?, userName, domain, notes ≤4000, tags, isFavorite, quality, resolution, ignoreCertificate (new: false; imported items keep theirs), keyboardLayout UInt32 = 0x407, playSound, via, matgateAccountId?, matgateConnectionId?, sessionOnMatgate, lastUsed?, createDate, updateDate}`.
  - MatGate additions: `pointerMode?`, `cmdKey`, `gfxVideo`.
  - Unknown keys survive in a `[String: JSONValue]` side-bag; `credentials`, `tombstones` and `sync` are preserved.
  - `LibraryStore` actor: atomic writes; German validation messages per ThixGate `normalize()`.
- **`accounts.json`:** `MatgateAccount {id, name, serverUrl, userName, displayName, deviceId?, lastVersion, lastChecked, libraryRevision, libraryFetched}`. Library cache in `matgate/<id>.json`. Tree as in ThixGate; Matgate folder id = `SHA256("{accountId:N}/{path.lower}")[0..16]`.
- **`known-hosts.json`:** host:port → sha256.
- **Keychain** (MatKit `KeychainStore(service:accessGroup:"group.info.schmoldt.matgate", accessible: .afterFirstUnlockThisDeviceOnly)`; the `accessible` parameter is a new MatKit option):
  - `info.schmoldt.matgate.vault`, account `conn:<uuid>`: local passwords, saved only through "Passwort speichern".
  - `info.schmoldt.matgate.matgate`, account `<accountId>`: `mgd_` tokens.
  - Never in JSON, UserDefaults, logs or screenshots. Matgate `screen.auth` answers are never stored.
- **First start.** `WelcomeView` with "Auf diesem Gerät starten" (empty library, no account) and "Mit Matgate anmelden".
- **Settings.** First section `MatAppHeader(logo: Image("Logo"), name: "MatGate", lines: [version])`, then "Server" – ONE list of MatGate and MatDesk servers, as on the desktop (24.12.2026; `Shared/ServerEntry.swift`: a Matgate and a desk account with the same address are one server; nothing stored as such) –, Touch, Tastatur, Zwischenablage, Zertifikate (manage known hosts), Über (the maker's pages on matthix.de: Datenschutz, Hilfe, Impressum – Apple's guideline 5.1.1(i) wants the privacy policy within easy reach in the app, here without an account –, and Lizenzen).

---

## 10. Licences, App Store, security

- **Notices** (Settings → Lizenzen): the engines are ported from Matgate's `Mat.Remote` (MIT, Matthix – the same owner); VNC's DES as Matgate's
  `VncDes` (FIPS 46-3, written from the standard). The terminal bundles SwiftNIO SSH and its SwiftNIO packages (Apache 2.0) and SwiftTerm (MIT): their texts in `Resources/ThirdPartyNotices.txt`, shown under Lizenzen. A LICENSE for MatGateMobile stays the user's decision (D5).
- **Export compliance.** `ITSAppUsesNonExemptEncryption = NO`: TLS is the system's; NTLM, CredSSP's key binding, VNC's challenge and ARD's key
  agreement only authenticate. SSH and SMB 3 encrypt data in the app itself, with the system's AES: D8, **for the owner to confirm** before App Review. No questionnaire per build.
- **App Review 4.2.7.** A generic remote-desktop client is fine. External TestFlight and App Review need a demo path: a "Demo-Sitzung" (DemoBackend)
  is planned for round 2.
- **Security baseline.** TOFU with a blocking warning on change; tokens and passwords in the keychain (`afterFirstUnlockThisDeviceOnly`, app group),
  never in JSON, defaults, logs or screenshots; Matgate only through the screen socket (no relay right for `matgate-ios` tokens); the device sign-in's
  anti-phishing page; the engines log no secrets; VeNCrypt's X509 types only with the certificate checked.
- **Info.plist:** `NSLocalNetworkUsageDescription`, `NSAppTransportSecurity.NSAllowsLocalNetworking` (Network.framework sockets are not under ATS;
  the REST calls to a Matgate on a LAN address are) and `NSAllowsArbitraryLoadsInWebContent` (the web view only, › 17), the camera and the microphone (a website's file input), `UIApplicationSupportsIndirectInputEvents`, `UIApplicationSupportsMultipleScenes`, both orientation
  lists, `TARGETED_DEVICE_FAMILY 1,2`.
- **`PrivacyInfo.xcprivacy`:** UserDefaults CA92.1, FileTimestamp C617.1, SystemBootTime 35F9.1 (if `ProcessInfo.systemUptime` is used).

---

## 11. Build steps, in order, with verification

Lanes run in parallel, each with an adversarial review. Every check runs headless over `ssh mac-mini`: the engines with `swift test` on the Mac
(`scripts/mac-package.sh`, a folder per lane), the app with `MAC_DIR=Development/MatGateMobile-<lane>/ios scripts/mac.sh`.

| # | Step | Verification |
|---|---|---|
| 0 | `MatRemoteCore`: the contract, `Framebuffer`, `Wire`, `ByteStream`, zlib | `swift test` green on the Mac – **done** |
| 1 | Infra: `~/matgate-mobile-test` on ve-docker-2 (Matgate's test desktop + a throwaway Matgate); simulators "MatGate iPhone 18 Pro Max" and "MatGate iPad Pro 13 (M5)" | `nc -z` 14850–14853 from the Mac; `/health` – **targets done** |
| 2 | **Gate: transport.** `NetworkTransport` + `StartTLSFramer` | Live: X.224 to xrdp :14851 in plaintext, then TLS on the same connection – certificate with SHA-256 and public key; a plain VNC handshake to :14853 – **done** (MatRemoteCoreTests 30/30 with the live targets; three connections in a row each ask the check; the NLA server :14852 selects HYBRID, then TLS) |
| 3 | Matgate device sign-in (section 5) | tests green – **done**; the throwaway runs the branch image; `scripts/test-token.mjs` prints a token; the app signs in live (`MatgateSignInTests`) |
| 4 | **RDP port** (Security, core, Graphics, Orders, Channels, backend) | Matgate's test vectors green; live against :14851 (TLS) and :14852 (NLA), demo/demo-only-pw: a picture (> 5 % not background) within 15 s, keys and pointer, DisplayControl resize to 1024×768 → `resized`, a wrong password asks again, clean close – Security (live NLA sign-in), Graphics, Orders, Channels, the core and the backend **done** |
| 5 | **VNC port** | Matgate's Vnc tests (scripted server) green; live :14853 (VNC auth demo-pw1): picture, keys, SetDesktopSize 1280×800, cut text both ways – **done** (151 tests) |
| 6 | Matgate screen backend and REST | wire round-trip, tiles before `screen.ready`, an ack per tile, TileDecoder against .NET `ZLibStream` fixtures, library decode, ETag 304 / 401; live: the library of the throwaway, one RDP and one VNC session via `screen.auth` – **done** for the backend (31 tests, live "Test RDP" and "Test RDP ohne Passwort") and the REST (`LiveMatgateAPITests`) |
| 7 | App scaffold: `project.yml` targets, `build.sh`/`mac.sh` (`MATGATE_`)/`testflight.sh` (hooks), check-strings folders, resources (AppIcon from Matgate's mark, Logo, `MatTheme.gate`), model, stores, tree, sign-in, views | `scripts/mac.sh test`: library (ThixGate fixture round-trip), tree, keychain, Matgate API (stub and live); `check-strings` – **done** |
| 8 | Session UI: renderer, input, key bar, SessionManager, scenes, reconnect | TouchInterpreter vectors from Matgate's `touch-pointer.js`/`pan-and-zoom.js`, key-table parity, ViewTransform, reconnect with a fake clock; UI tests: demo session, live local RDP/VNC and a Matgate session in the simulator – **done** |
| 9 | Tours | `ScreenshotTests` + `IPadScreenshotTests` (across/upright, light/dark, narrow), no address visible; `docs/images/matgate/`, `docs/images/ipad/matgate-*` |
| 10 | Docs and release | CLAUDE.md, README, RELEASE.md; `scripts/mac.sh archive` (hooks absent, PrivacyInfo, build number); one `testflight` at a time (`pgrep -fl testflight`), upload (the user said yes, 11.12.2026) |

---

## 12. Deferred

- **Matgate relay** (own engine over `/app/api/relay`, credentials on the device) – and lifting the relay refusal for `matgate-ios`.
- **Matgate app-session resume** on the server (today a new socket = a new sign-in of the session).
- **RDP**: RDPGFX/H.264/RemoteFX, RDS licensing, brokers, RD Gateway, Kerberos/Entra, bulk compression, auto-reconnect cookie, multi-monitor, drives,
  microphone, smartcard. **VNC**: Tight JPEG, QEMU key events, UltraVNC logins.
- **Clipboard and audio**: pictures and files; sound on by default (RDP rdpsnd, Matgate PCM) once tested live.
- **iPad extras**: a scene for an external display, pointer lock, Bonjour discovery. **Input**: dictation (UITextInput diffing).
- **Library**: Matgate write-back and "Übernehmen", ThixCloud `gate` sync, `.rdp` / `.thixgate.json` import. Touch settings and key bar from Matgate.
- **SSH** (section 16): keyboard-interactive, port forwarding. **Release**: CI build of MatGate, the App Review demo mode.

---

## 13. Risks and open decisions

**Decisions for the user**
- **D2.** Apple: App ID `info.schmoldt.matgate`, the app group and the App Store Connect app exist (10.12.2026).
- **D3.** The `/app/api/device/*` prefix differs from APPS.md's `/api/app/v1` rule – Matgate's app API lives under `/app/api` already.
- **D4.** ~~Merging and deploying the Matgate branch `feature/app-device-signin`~~ – done 11.12.2026 (user: "Ja, mergen"): Matgate 0.74.0 live, MatGate signs in at any Matgate from 0.74.
- **D5.** A LICENSE for MatGateMobile.
- **D6.** A first test against a real Windows (pc-terminal with the real account, or a test VM).
- **D7.** SSH through Matgate: decided 11.12.2026 – built (section 16) and live: matgate.schmoldt.it runs 0.77.0 (13.12.2026); on `main` and in TestFlight as MatGate 0.1.0 (20261212.2358).
- **D8.** Export compliance with SSH: SSH encrypts the session itself (AES-GCM, key exchange), with CryptoKit of iOS through swift-crypto – encryption of the operating system, so `ITSAppUsesNonExemptEncryption = NO` was kept; App Store Connect's questionnaire is the user's to confirm.
  Since 27.12.2026 SMB 3 too: file data is encrypted with CryptoKit's AES-GCM, and for servers that have only that with AES-CCM (RFC 3610), whose mode is built in the app
  (`SMBCrypto`) on the AES of the system's CommonCrypto. The answer was kept for the same reason – standard algorithms, the AES iOS's own –, but **it was never confirmed for
  this case**: the owner has to, before the build goes to App Review.

**Risks**
1. **No real Windows target**, and our engine has no GFX/H.264: busy Windows desktops cost more bandwidth than with FreeRDP. Matgate's experience
   (faster and steadier than before) is the basis of the decision; the engine is the same in all three, so an improvement helps all three.
2. **The STARTTLS framer** (TLS below which a framer does the plaintext part) is the gate of step 2; fallback: SecureTransport over our own stream.
3. **Port fidelity**: 12k lines of C# become Swift; Matgate's tests as vectors and the live tests catch what differs.
4. **Headless simulator**: Metal in screenshots – a probe of the framebuffer (`frames`, `varietyShare`) and a CoreGraphics fallback for the tours.
5. **Memory with several sessions**: one framebuffer each (4 MB at 1280×800, 33 MB at 4096×2048); caps of 4 (iPhone) / 8 (iPad) sessions.
6. **Shared infrastructure**: ve-docker-2 has about 2 GB free; the Mac mini is shared (one TestFlight at a time); production on ve-docker-1 and Docker
   Desktop on pc-terminal are not touched.
7. **Device-code phishing**: the wording, time and address on the page, full sign-in with TOTP, single use, 10 minutes, devices revocable.
8. **Matgate's tiles on cellular**: solved by H.264 (section 5). Desk sessions still get tiles, with `quality=low` on expensive paths.

---

## 14. Maintenance: where each module comes from

The engines are ports: **a fix in one belongs in the other** (Matgate's `Mat.Remote`, ThixGate, here). Matgate paths are of the Matgate repository
(origin/main, v0.73.1–0.74.0); the tests were ported from `tests/unit/<X>.Tests` with the same names and vectors.

| MatRemote | Ported from | Tests (ported) | What differs on purpose |
|---|---|---|---|
| `MatRemoteCore/ScreenBackend.swift`, `Framebuffer`, `Wire`, `Zlib` | `Mat.Remote/ScreenBackend.cs` (`IScreenHost`/`IScreenBackend`), `Rdp/RdpWire.cs` | `WireTests` | BGRX top-down, 64-byte aligned, `stride == width*4`; ≤ 16 dirty rects |
| `NetworkTransport`, `StartTLSFramer`, `Certificate` | nothing (Matgate: `TcpClient` + `SslStream`) | own: `StartTLSTests`, `LoopbackTLSTests` (a PKCS#12 test identity), `LiveTLSTests`, `StreamEndTests`, `CertificateTests` | the check always decides (TOFU); the C# accepted only `SslPolicyErrors.None`; `ScreenError.tlsStatus` (also named in the message) and `maximumTLS12` for RDP's TLS 1.2 fallback (§ 2: Windows' own RDP certificate) – the C# needs none |
| `KeyTables`, `KeyBar` | Matgate `Agent/AgentScreenPage.cs` (`SCAN`/`EXTENDED`/`KEYSYM`), `Matgate/Models/KeyBar.cs` (screen part); ThixGate `src/ThixGate/Sessions/KeyMap.cs` | `KeyTablesTests`, `KeyBarTests` (`KeyBar.Tests`) | AltGr is a key of MatGate's bar (not a modifier: it cannot be sticky); label length in graphemes |
| `TouchInterpreter`, `ViewTransform` | `AgentScreenPage.cs` (`touch-pointer.js`, `pan-and-zoom.js` inside it) | vectors of both scripts | positions clamped to the desktop (`clamped: false` for the raw value); the touchpad cursor kept on a smaller desktop |
| `ReconnectPolicy`, `DemoBackend` | no C# (concept § 8) | own | retries only `EndReason.mayReconnect` (network, server closed without reason); waits 1, 2, 4, 8, 15, 15, 15 s, gives up after 60 s |
| `MatRDP/Security` | `Mat.Remote/Rdp/Security/*` (Md4, Rc4, Ntlm*, TsRequest, CredSspClient) | `Security.Tests` (incl. the recorded FreeRDP/pyspnego exchanges, live `NlaServerTests`) | a hand-written BER reader for `System.Formats.Asn1`; `ToUpperInvariant` as .NET's simple mapping (ß stays, ı stays, ᾀ → ᾈ); workstation "MatGate"; zeroing secrets is best effort |
| `MatRDP/Graphics`, `Orders` | `Mat.Remote/Rdp/Graphics/*`, `Rdp/Orders/*` | `Graphics.Tests` (FreeRDP's 2548 bitmap and 126 pointer vectors, as xz instead of Brotli – same bytes), `Orders.Tests` (MS-RDPEGDI § 4 dumps) | plain loops for `System.Numerics.Vector`; an unaligned framebuffer is refused, not read; the allocation tests (GC counters) are not ported |
| `MatRDP/Channels` | `Mat.Remote/Rdp/Channels/*` (without `DriveDevice`) | `Channels.Tests` (without `DriveTests`) | events are single `on…` closures; an open dynamic channel keeps its manager (as the C#): the core must call `closed()` on every channel when a session ends |
| `MatRDP/RdpBackend` (+ `RdpClient`) | `Mat.Remote/RdpBackend.cs`, `Rdp/RdpClient*.cs` | `Rdp.Tests` (ColourDepth, Monitor, PointerPosition) + `RdpInputTests`, `RdpSessionEndTests`, `RdpTLSFallbackTests`, `LiveRdpTests` | TLS 1.3 refused for Windows' own RDP certificate → once more with TLS 1.2 (§ 2; the C#'s TLS does not refuse it); `firstOf` instead of a task group where the C# raced a timer (a task group waits for all its children); the framebuffer lock per bitmap, not per update; channels closed by the read loop when it ends (else by `dispose`, else by `deinit`); "trust once" reset at each `connect`; `failed: true` already the first time a given password is refused; clipboard text only |
| `MatVNC` | `Mat.Remote/Vnc/*`, `Vnc/Decoders/*`, `Mat.Remote/VncBackend.cs` | `Vnc.Tests` (scripted server; `ServerTests.cs` replaced by `LiveVncTests`) | VeNCrypt X509 only with a certificate check, over a second connection; one keysym per Unicode scalar (Matgate's surrogate bug not ported); the wheel accumulated to 120s, ≤ 10 notches; the read loop on a thread of its own; `HandlerProxy` holds the backend weakly (no cycle) |
| `MatgateScreen` | ThixGate `src/ThixGate.Core/Business/MatgateScreen.cs`; the wire of Matgate's screen socket | ThixGate's session-on-Matgate test; .NET `ZLibStream` tile vectors | `ScreenJSON` (MatRemote cannot use MatKit's `JSONValue`); input, clipboard and Ctrl+Alt+Del not sent while watch-only; no `screen.close` (not in the allow-list) – the socket is closed; a refused upgrade is diagnosed by a second plain request (Network.framework only says "aborted") |

App side (`ios/Shared`): `Library`/`LibraryStore` = ThixGate `src/ThixGate.Core/Models/Library.cs` + its `Normalize`/`Validate`;
`LibraryTree` = ThixGate's `LibraryService.Tree` and `LibraryTreeRow.MatgateFolderId`; `MatgateAccount`/`MatgateAPI` = ThixGate's
`Business/MatgateService.cs` (accounts, `CheckAsync`, `RefreshLibraryAsync`, `SignOutAsync`) over Matgate's `Web/EndpointMapping.App.cs` and
`.AppDevice.cs`.

**Known open points of the port** (from the lanes' reviews, 11.12.2026): a VNC resize goes into the framebuffer in two locked steps (a black frame is
possible); `VncInflater` and the core's `Inflater` pass `&stream` of a class property to zlib (works for a final class, not guaranteed);
CredSSP v2–5 only against the recorded exchange and the fake server (no pyspnego server); VeNCrypt X509 never ran over real TLS (no target offers
it); nothing of the channels ran live yet (needs the RDP core).

---

## 15. Testing against the throwaway

- **A token:** `MATGATE_TEST_DEVICE="MatGate-<lane>" node scripts/test-token.mjs http://10.10.238.204:14850 [--seed] > <scratchpad>/token.txt`
  signs in as admin@example.com / Start12345 (`/login?local=1`), starts a device sign-in of `matgate-ios`, allows it on `/app/device` and prints
  ONLY the token (keep it in a scratchpad, never in a log or a commit). Matgate keeps one device per person, app and name: every run revokes the
  previous token of that device name – parallel work uses a name each. `--seed` first makes the four connections in "Labor" (passwords stored in
  Matgate; kept when they exist): "Test RDP" `8fbccea2-f2b8-46e4-8c68-f2ced6fbeb26`, "Test RDP NLA" `20859be7-b09a-4ccc-ad2e-f1d2315766bc`,
  "Test VNC" `062dc545-5b7d-4053-a48c-99a4280b0a2c`, "Test RDP ohne Passwort" `1dd6412d-c360-49fe-baff-bb64c104b2f7`.
- **Engines** (`scripts/mac-package.sh MatRemote test --filter <Module>Tests`, every `MATGATE_*` goes along; skipped without):
  - `MATGATE_LIVE_RDP_TLS=10.10.238.204:14851`, `MATGATE_LIVE_RDP_NLA=10.10.238.204:14852` (`LiveTLSTests`), `MATGATE_LIVE_VNC=10.10.238.204:14853`
    (+ `MATGATE_LIVE_VNC_PASSWORD`, default demo-pw1; `LiveTransportTests`, `LiveVncTests` – its wrong-password test costs one of TigerVNC's five tries).
  - `MATGATE_NLA_TEST_HOST=10.10.238.204:14852`, `MATGATE_NLA_TEST_USER=demo`, `MATGATE_NLA_TEST_PASSWORD=demo-only-pw` (+ `_DOMAIN`;
    `NlaServerTests`), `MATGATE_NLA_TEST_SECOND_HOST` (a pyspnego server – none set up).
  - `MATGATE_LIVE_SERVER=http://10.10.238.204:14850`, `MATGATE_LIVE_TOKEN`, `MATGATE_LIVE_CONNECTION` (= "Test RDP"), `MATGATE_LIVE_CONNECTION_ASK`
    (= "Test RDP ohne Passwort") – `LiveMatgateScreenTests`.
  - `MATGATE_GRAPHICS_BENCHMARK=1` (`SpeedTests`, best in release: `test -c release -Xswiftc -enable-testing`).
- **App** (`scripts/mac.sh test|screenshots`): `MATGATE_SERVER` + `MATGATE_TOKEN` → `LiveMatgateAPITests` (health, me, the library
  and its 304, the store; a device signed in by the test itself and revoked by `logout` = `signedOut` everywhere – `MATGATE_REVOKE_DEVICE` names it;
  a refused code ends the wait with 400); `MATGATE_SIGNIN_SERVER` + `SCREENSHOT_CLASS=MatgateSignInTests` → the UI test of the device sign-in (the
  test allows the code on `/app/device` itself, `Tests/MatgateWebSignIn.swift`) – its screenshots show the address: never into the docs.

Research: `C:/Users/Matthias/AppData/Local/Claude-Data/…/matgate-ios/understand.md` and `design.md` (the session's notes, not in the repo).

---

## 16. SSH (a terminal)

The user asked on 11.12.2026: "Und baust du kurzfristig noch SSH ein?" Built on the branch `feature/matgate-ssh`: a terminal for an **own SSH
connection** (stored on this device, no Matgate). **SSH through Matgate** followed the same day (below): the terminal runs on Matgate, as in its browser.

**Libraries** (checked 11.12.2026, licences in Settings › Lizenzen, `Resources/ThirdPartyNotices.txt`):
- **SwiftNIO SSH 0.15.4** (Apache 2.0; since 27.12.2026 our copy with RSA in `ios/Packages/swift-nio-ssh`, its `MATGATE.md`) with SwiftNIO 2.x, **NIO Transport Services** 1.28 (Network.framework – the same transport as the
  other engines, no BSD sockets) and their dependencies (swift-crypto, which on Apple platforms is CryptoKit; atomics, collections, system, asn1 –
  all Apache 2.0). In `ios/Packages/MatRemote` as its own product **`MatSSH`**, so only it pulls in SwiftNIO; `swift test` on the Mac as the other engines.
- **SwiftTerm 1.10.1** (MIT, `exactVersion` in `project.yml`): the emulator (xterm-256color, colours, UTF-8, bracketed paste, OSC 52, mouse
  reporting) and its iOS view with the hardware keyboard and selection. 1.10.1 (Feb 2026) is the last release without SwiftPM build plugins –
  1.11 and later run a build-info plugin, which an XcodeGen project would have to trust on every build (`-skipPackagePluginValidation`).
- Not taken: Citadel (MIT, builds on a personal fork of swift-nio-ssh 0.3), libssh2/NMSSH (C, OpenSSL to cross-build).

**What SwiftNIO SSH can and cannot** (and so MatGate): key exchange curve25519/ECDH, AES-GCM, host keys Ed25519 and ECDSA (servers have one of
them besides RSA) and, in our copy, RSA; user keys Ed25519, ECDSA and RSA (below); **no keyboard-interactive** (a server with only that, e.g. a PAM one-time code, cannot be
signed in to – the session says so); no agent, no port forwarding (SFTP: section 19). No AES-GCM, no connection (a Dropbear of Alpine has none, checked 27.12.2026). Deferred:
keyboard-interactive, an upload from the terminal (Matgate's has a paste-a-file one), port forwarding, mosh-like roaming.

**RSA** (27.12.2026, branch `feature/rsa`; the owner: websites, RSA keys and SMB 3 for connections on the device). Upstream has neither RSA nor an API for keys of
one's own (0.15.5, `main`), so `ios/Packages/swift-nio-ssh` is a copy of 0.15.4 with it; its `MATGATE.md` lists the changes and how to update.
- Signatures `rsa-sha2-512` and `rsa-sha2-256` (RFC 8332), never SHA-1; 2048 to 8192 bits; the mathematics is Security.framework's.
- **User keys** (`RSAKeyFile`): OpenSSH's format (with a passphrase too), PKCS#1, PKCS#8; the numbers are tried with one signature on reading. The client sends
  `ext-info-c`; the server's `server-sig-algs` chooses the algorithm, without it 512 and then 256 are tried (two refusals at the server for a key it does not
  know). An older OpenSSH (seen with 7.7) told to take `rsa-sha2-256` only still names both: the key is refused there, as with `ssh` itself.
- **Host keys**: the type a server is known by is asked for first, as `ssh` does (`KnownHosts.subject` → `knownHostKey` of the target → `knownHostKeyType` in our
  copy): a server that gets a key of another type besides is no changed one. The others follow in the usual order, RSA last. Checked: the numbers' form, the size, an odd
  exponent of 3 to 32 bits, the algorithm agreed on in the signature. An OpenSSH before 7.2 with an RSA host key alone cannot be reached.

**The engine** (`ios/Packages/MatRemote/Sources/MatSSH`, our own – no C# to port; Matgate's `EndpointMapping.Ssh.cs` is the reference of behaviour):
- `SSHTerminal` (`connect(host:columns:rows:)`, `run() -> EndReason`, `send`, `resize`, `close`, `onOutput`): `NIOTSConnectionBootstrap`
  (connect timeout 15 s, `waitForActivity` off, keep-alive 30/10/3 as the other sockets) → `NIOSSHHandler` → a session channel (half-closure on)
  with a PTY request (`xterm-256color`, the view's columns and rows, no reply wanted) and a shell (reply wanted: `ChannelSuccessEvent` = live).
  Window changes as `WindowChangeRequest` (only when the size changed). The end: `exit N` → `.remoteClosed("exit N")`, a signal →
  `.remoteClosed("signal X")` (neither reconnects by itself), the connection lost → `.network`, `close()` → `.userClosed`.
- **Sign-in** (`SignIn`, as Matgate's terminal and OpenSSH): no user name stored → asked first (with the password when nothing else is there);
  the **key** first when there is one (its passphrase stored, else asked – three tries; `wrongPassphrase` asks again with `failed`); then the
  **stored password** once, then the password asked, **three times** (each ask after a refusal with `failed: true`). Cancel = `.cancelled`;
  out of tries = `.logonFailure`. When it gives up, MatGate closes the connection itself (SwiftNIO SSH would wait for the server's LoginGraceTime,
  two minutes).
- **Host key** (`HostKeyCheck`, `SSHHostKey`): the SHA-256 of the key blob, as hex for the known hosts and as OpenSSH writes it ("SHA256:…" – what
  `ssh-keygen -lf` shows on the server; the tests compare with `ssh-keygen`). Asked through `SSHHost.trust` before the sign-in.
- **Key files** (`SSHPrivateKey`): OpenSSH (`openssh-key-v1`, `ssh-keygen`'s default) without and with a passphrase – `bcrypt_pbkdf` ported from
  OpenBSD (`BcryptPBKDF`, Blowfish's tables generated from π: `BlowfishConstants.swift`; the reference vector of Blowfish in the tests) and AES
  128/192/256 CTR/CBC through CommonCrypto; PKCS#8 (`BEGIN PRIVATE KEY`), SEC1 (`BEGIN EC PRIVATE KEY`, parsed by hand) and PKCS#1 (`BEGIN RSA PRIVATE KEY`); CRLF
  and indentation are fine. DSA → `unsupportedType`, an RSA key of another size → `rsaSize`, an encrypted PKCS#8 or PEM → `unsupportedCipher`.

**The app** (`ios/`):
- `RemoteProtocol.ssh` (ThixGate's "Ssh", number 2; `isTerminal`); `LibraryRules.normalize` keeps `KeyFile` on an SSH connection (it is the NAME of
  the key here – ThixGate keeps a path on the desktop); an SSH connection never runs "on Matgate".
- **Secrets** (`Vault`): the private key's TEXT under `key:<uuid>`, its passphrase under `passphrase:<uuid>` (only with "Passphrase speichern"),
  the password as before; a new key drops the old passphrase; "Im Schlüsselbund speichern" off forgets only the password (`forgetPassword`), deleting
  the connection forgets all three. `AppModel.save(…, key: KeyChange)` (`.keep`/`.set(text)`/`.remove`).
- **Known hosts**: the same `known-hosts.json`, an SSH host key under `ssh://host:port` (a key is no certificate; one server may have both);
  Settings › Zertifikate shows it as "SHA256:…" (`KnownHosts.display(key:sha256:)`), the algorithm as the subject ("Ed25519").
- **Form** (`ConnectionForm`): RDP | VNC | SSH; for SSH user, password + "Im Schlüsselbund speichern", the section **Schlüssel** – "Schlüsseldatei
  importieren" (`fileImporter`, ≤ 64 KB), "Einfügen" (`PasteButton`: no question of iOS), "Schlüssel entfernen"; a public key, rubbish or an RSA key that is too short
  is said at once (`keyProblem`); ThixGate's path of a key not on this device is shown with a hint. No quality/resolution for SSH.
- **Session** (`Session/TerminalModel.swift`, `TerminalSessionView.swift`, `DemoTerminal.swift`; `SessionModel`/`SessionView` only got a branch):
  `SessionManager` keeps a `TerminalModel` per SSH target beside the desktop models (`terminal(_:)`; the same `sessions`, soft caps, background).
  The model OWNS SwiftTerm's view (`MatTerminalView`): screen and scrollback stay while views come and go; one view shows it at a time (`claim`),
  a `TerminalContainer` re-parents it. Phases waiting/connecting/authenticating/hostKey/live/suspended/ended. Sheets: `CredentialSheet`
  (reused), `PassphraseSheet`, `HostKeySheet` (unknown: Vertrauen/Nur diesmal/Abbrechen; changed: the blocking red warning with the key trusted
  before). What was typed is used again by "Neu verbinden" (a new shell under a dim line "— Neue Verbindung —"; a broken connection is not reopened by
  itself: a new connection is a new shell). Background: suspended when iOS's time is up, connected again on return. Output: `OutputPump` gathers
  NIO's pieces into one main-thread hop per turn.
- **Screen**: phone – the bar of a desktop beside its picture (`SessionBarStrip`, › 7; 24.12.2026): folded unfold, the state, keyboard and paste around the
  island; unfolded Zur Bibliothek, the name with the state or the shell's title, the open sessions, and below them the keys without the keyboard (`bar.keys` =
  `Preferences.keyBarAlways`), smaller and larger letters (9–28 pt, kept in `terminal.fontSize`) and Trennen; it folds after 8 s or with a touch on the
  terminal. The terminal has what the keyboard leaves free; iPad – the tab strip (`SessionTabStrip`, desktops and terminals) and the actions in one line,
  "In neuem Fenster öffnen", the text size as a menu. The **size follows**: SwiftTerm's `sizeChanged` → `WindowChangeRequest` (turning, a window, the
  keyboard, the text size); `syncSize` tells the engine again after every layout and before every key if the size it has differs (a belt to
  SwiftTerm's callback). The keyboard is switched in the next turn, never inside `updateUIView` (a first-responder change there made SwiftUI
  loop in an AttributeGraph cycle after "Trennen"); the cursor is steady (a blinking one is an endless animation). **Key bar** (`TerminalKeyBarView`, the `inputAccessoryView`): Esc, Tab, Ctrl and Alt (sticky – SwiftTerm's
  `controlModifier`/`metaModifier`, the buttons follow its reset notifications), ← ↓ ↑ → (application cursor mode honoured), | ~ / -, page 2 Pos1,
  Ende, Bild↑/↓, Entf, F1–F12 (an iPad shows all in one row), "Einfügen" (`UIPasteControl` → `paste(itemProviders:)`, bracketed when the shell
  wants it), Tastatur ausblenden. Hardware keyboard: SwiftTerm's; **Option is left to the layout** (`optionAsMetaKey = false`: a German Mac
  keyboard types @ | { } with it). OSC 52 → this device's clipboard (local unless Universal Clipboard is allowed), links open in Safari, the bell is
  a light haptic.
- **Turning never hangs** (28.12.2026; seen on an iPhone 16 Plus of iOS 27.2, across → upright, 98 % CPU for good): while a phone turns with the keyboard up,
  iOS may say for a moment that the keyboard of the way it was held before covers the page (732 of 932 points on a 16 Plus: 141 are left). The bar with its card is higher;
  the page's frame had only a largest size, so it grew with the bar, centred, into the safe area – and there the safe area was measured that gives the bar its
  height (`BarStrip.of`): from 59 points each answer came half as far from 53.666… as the one before, and there it went back and forth by the last bit of the number, a layout each time.
  It was arithmetic, not the simulator, and **not only the Plus and the Pro Max**: whether the page came to rest depended on the points left. Measured with the
  old frame and the bar unfolded, in steps of 3 points: top inset 47 (iPhone 14, 14 Plus) hung with 137 to 143 points free, 50 (13 mini) between 131 and 146, 59
  (16 Plus) between 113 and 155, 62 (18 Pro Max) between 107 and 158; 44 and 48 not once. With other room the bar stood in the wrong place (across even above the screen).
  `SessionPage` (desktop and terminal) is exactly as large as its room (`minHeight: 0`, content from the top), so nothing in it moves what is measured. A
  desktop had the same frame but leaves the keyboard's area out, so its page never got that small; files, databases and websites measure nothing. Tests:
  `SessionPageTests` (the real pages in windows of five iPhones, notch and island, with that safe area; before the change none of the five came to rest) and
  UI `TurnTests`.
- DEBUG: `MATGATE_DEMO` opens "NAS-Konsole" as `DemoTerminal` (an invented host key asked first, a greeting, `ls`, `uptime`, `df`, `stty size`,
  `exit`); `MATGATE_LIVE_SSH=host:port` (+ `_USER`, `_PASSWORD`) adds "Live SSH"; the terminal's `accessibilityValue` is
  `phase=… size=CxR text=<the last lines>` (`MatTerminalView.probe`).

**Tests** (11.12.2026, all green):
- `MatSSHTests` (`MAC_PKG_DIR=Development/MatRemote-ssh scripts/mac-package.sh MatRemote test --filter MatSSHTests`): `SSHKeyTests` – keys made
  by `ssh-keygen` of the Mac each run (Ed25519 with and without passphrase, the ciphers aes128-ctr/aes192-ctr/aes256-cbc, ECDSA 256/384/521,
  PKCS#8 and SEC1 rewritten by `ssh-keygen -p -m`, Ed25519 PKCS#8 as OpenSSL writes it, RSA in every size and format, with wrong numbers and too short, rubbish refused, CRLF), fingerprints against
  `ssh-keygen -l`, Blowfish's reference vector; `LiveSSHTests` (below): password, host key, shell, `stty size` 30×100 → resize → 40×132, UTF-8,
  `exit 3`; a wrong password asked again, cancel; a stored wrong one + three refusals = logon failure (no two-minute wait); a refused host key ends
  before the sign-in; no user name stored; keys Ed25519/P-256/P-521, Ed25519 and P-384 with a passphrase (a wrong one first), a stored passphrase;
  port 1 = network. `LiveRSATests` (`MATGATE_LIVE_RSA` = the host, `_PASSWORD`, `_KEYS` = the folder of the test keys on the Mac; 27.12.2026, throwaway servers on
  ve-docker-2 :14886–14894): keys of 2048 to 8192 bits, with a passphrase, PKCS#1 and PKCS#8, servers that take `rsa-sha2-256` only, RSA host keys alone,
  OpenSSH 10.3 and 7.7, each with the terminal and SFTP; the host key a server is known by; the password after an unknown key and with OpenSSH 6.8 (SHA-1 only); a host key of 1024 bits refused.
- App: `TerminalModelTests` (a fake backend: the request from the vault, the demo, typing and resize, the password sheet – saved only when asked,
  reused by "Neu verbinden" with its line –, passphrase and password remembered, cancel, the host key unknown → trusted under `ssh://` → known,
  changed → warning → cancel = `certificateRejected`, background, the manager, OSC 52, the end texts, a Matgate SSH entry not opened, `normalize`
  and the vault, ThixGate's "Ssh"/2 round trip); `LibraryTests`/`LibraryTreeTests` changed (SSH opens now).
- UI, live: `RSAKeyTests` (`MATGATE_LIVE_RSA`, `MATGATE_LIVE_RSA_KEYS` = the whole path): RSA keys of 8192 bits and with a passphrase pasted into the form, the RSA
  host key asked, signed in without a password.
- UI (`ScreenshotTests.test9Terminal`, `test10LiveSSH`; `IPadScreenshotTests.test4Terminal`): the demo shell's host key, `ls`, Ctrl+C from the bar,
  page 2, the text size, across (the probe's `sent` = its size, `stty size` its columns – XCUITest types with hardware key events, so iOS hides
  the on-screen keyboard while it types and the rows differ for that moment), exit and "Neu verbinden", the SSH form; live: host key "Nur diesmal", a command,
  `stty size` upright and across, exit; iPad: a desktop and a terminal in two tabs, across and upright, light and dark.

**The throwaway SSH server** – **removed 11.12.2026** (container, image, folder); to build it again: a compose project `matgate-ssh-test` in
ve-docker-2 `~/matgate-ssh-test` with `lscr.io/linuxserver/openssh-server` (`USER_NAME=demo`, `USER_PASSWORD=demo-ssh-pw`, `PASSWORD_ACCESS=true`,
`PUBLIC_KEY_FILE` = `keys/authorized_keys` mounted), port `10.10.238.204:14854` → 2222. As it was (ve-docker-2 `~/matgate-ssh-test`, compose project `matgate-ssh-test`, `lscr.io/linuxserver/openssh-server`,
`10.10.238.204:14854` → 2222): user `demo`, password `demo-ssh-pw`, password and key logins; `keys/authorized_keys` = the public halves of the Mac
mini's throwaway test keys `~/matgate-ssh-test/keys` (id_ed25519, id_ed25519_pass, id_p256, id_p384_pass, id_p521, id_rsa; passphrase
`test-passphrase` – throwaway keys for this server only). Variables: `MATGATE_LIVE_SSH=10.10.238.204:14854`, `MATGATE_LIVE_SSH_USER=demo`,
`MATGATE_LIVE_SSH_PASSWORD=demo-ssh-pw`, `MATGATE_LIVE_SSH_KEYS='~/matgate-ssh-test/keys'` (the engine's key tests). To remove:
`ssh ve-docker-2 'cd ~/matgate-ssh-test && docker compose down && cd && rm -rf matgate-ssh-test'`.

**SSH through Matgate – built 11.12.2026** (MatMobile `feature/matgate-ssh-via-matgate`, Matgate `feature/app-ssh` → 0.75.0), as proposed here:
- Matgate: `/app/api/ssh/{id}/terminal` (`EndpointMapping.AppSsh.cs`: Bearer device token, `AppLibrary.CanOpenTerminal` = SSH with ReadOnly or more,
  the tunnel, no Origin check, logged "App terminal opened/closed"), the body of the browser's socket moved into `ServeSshTerminalAsync` and shared;
  `/app/api/me` names `features` (`screen`, `terminal`). The library is unchanged: an SSH connection is listed with Connect or more.
- MatRemote: `MatgateScreen/MatgateTerminal` (the wire below; `connect` waits for `ready`, `attached` = a kept shell; `detach()` closes the socket and
  leaves the shell, `close()` sends `kill`), `WebSocketChannel.receiveMessage`/`sendText` (text frames).
- App: `MatgateAccount.hasTerminals` (`lastVersion` ≥ 0.75.0) → `MatgateConnectionItem.opensTerminal` (set by the tree) → `isSupported`; `TerminalRequest.matgate`
  (server, connection, token, `TerminalModel.matgateSession` – one id per terminal); no sheets (Matgate asks in the terminal, its host keys are its own);
  the background `detach`es, the return attaches the same shell (a RIS first, then Matgate's backlog redraws it); a 401 signs the account out.
  The shell outlives the socket only with the person's Matgate setting Konto › Sitzung "Weiterlaufen lassen" (default off: then the return opens a
  new shell, under "— Neue Verbindung —").
- Tests: Matgate `AppStage3Tests` (rights, features); `MatgateTerminalTests` (wire, fake channel) and `LiveMatgateTerminalTests` (`MATGATE_LIVE_SERVER`,
  `MATGATE_LIVE_TOKEN`, `MATGATE_LIVE_SSH_CONNECTION` = "Test SSH": a command, `stty size`, away and back to the same shell with its backlog, the new
  size, `exit`); `TerminalModelTests` (the request, detach and the same session, Trennen, signed out, the version); UI `test11MatgateSSH`
  (`MATGATE_SERVER` + `MATGATE_TOKEN` + `MATGATE_LIVE_SSH_PASSWORD`: "Test SSH" with Matgate's login, "Test SSH ohne Passwort" asked in the terminal).
  `test-token.mjs --seed` adds "Test SSH" and "Test SSH ohne Passwort" (`MATGATE_TEST_SSH`, default the throwaway :14854) and sets
  "Weiterlaufen lassen" to 5 minutes. Throwaway Matgate of the branch (**removed 11.12.2026** with its volume and image; built again the same way from a branch's `git archive` with
  `MATGATE_ADMIN_EMAIL=admin@example.com` / `MATGATE_ADMIN_PASSWORD=Start12345`): ve-docker-2 `~/matgate-app-ssh-test` (compose project `matgate-app-ssh-test`, built
  from the branch's source, :14850; remove: `cd ~/matgate-app-ssh-test && docker compose down -v --rmi local && cd && rm -rf matgate-app-ssh-test`).

The proposal as it was. What Matgate had (origin/main 0.74.0, read 11.12.2026): SSH runs in Matgate itself
(SSH.NET, `EndpointMapping.Ssh.cs`) behind the browser page `/ssh/{id}/terminal` and the WebSocket `/api/ssh/{id}/terminal-socket` – both
`.RequireAuthorization()` with the **cookie** of a signed-in browser (plus an Origin check), so a device token gets 401/403. The app API offers
`/app/api/screen/{id}` only for RDP/VNC (`Protocol = vnc ? "vnc" : "rdp"`), and `/app/api/relay/{id}` refuses `matgate-ios` (`AppClients.MayRelay`:
the credentials stay on Matgate). `/app/api/library` already lists SSH connections, so MatGate shows them – dimmed, "In MatGate noch nicht".
The smallest addition, for the user to decide (Matgate is not changed on this branch):
1. Matgate: `app.Map("/app/api/ssh/{id:guid}/terminal", AppSshTerminalAsync)` in `EndpointMapping.AppScreen.cs` – authenticated as
   `AppScreenAsync` (`AppUserAsync`: Bearer device token; `AppLibrary.CanWatch` + `Protocol == Ssh`; `ResolveServerForUserAsync` for a tunnel;
   no Origin check – no cookie), then the SAME code as `SshTerminalSocketAsync` from `var cols = …` on (move it into a shared
   `ServeSshTerminalAsync(socket, user, server, query, context)`): `SshTerminal` with `WatchOnly`, `SshShells` (the shell kept and taken over
   by `session` – a phone that comes back from the background gets its shell back, which a local SSH connection cannot), the same wire. Logged like
   "App screen opened". About 40 lines plus a test in `Access.Tests` (a device token opens it; another user's connection = 404; read-only = no
   input). Credentials stay on Matgate, as for the screen socket.
2. MatGate: `MatgateTerminal: TerminalBackend` – a WebSocket (`NWProtocolWebSocket`, Bearer – `WebSocketChannel` needs text frames for the
   control messages) speaking that wire: binary frames = the terminal's bytes both ways; text JSON from the app `{"type":"resize","cols","rows"}`,
   `{"type":"kill"}` (Trennen); from Matgate `{"type":"ready","attached"}`, `{"type":"error","message"}`, `{"type":"exit","code"}`. Matgate asks
   "login as:" / "password:" IN the terminal when it has no stored login (as in the browser) – no sheets. `?cols=&rows=&session=<id per device and
   connection>`; on return from the background the same `session` reattaches (Matgate keeps the shell as its "keep session" setting says). Then
   `ConnectionEntry.isSupported` lets Matgate's SSH entries open (for a Matgate ≥ the version that has it: `MatgateAccount.lastVersion`). About
   150 lines and the tests against the throwaway Matgate.

---

## 17. Databases and websites through Matgate

The owner asked on 13.12.2026: "können wir noch ‚Websites' und Datenbanken unterstützen?" – and chose "über Matgate": the login stays on Matgate, as for
the sessions and terminals. From **Matgate 0.80.0** on (`MatgateAccount.hasDataViews`, `/app/api/me` lists the features `database` and `website`) a
Matgate's database (SQL Server, MySQL/MariaDB, PostgreSQL) and website open IN the app – not as a session: `ConnectionEntry.opensInApp`,
`AppModel.browsing` (`BrowseTarget`), full screen over the library on the phone and the iPad (`View.browsing()` on the library's `NavigationStack` and on
the split view). The own library's websites and databases open too, from the device itself (below).

**Matgate** (`Web/EndpointMapping.AppData.cs`, device token as Bearer):
- `GET /app/api/db/{id}/databases|objects|rows|table`, `POST …/query|cancel` – the database browser's own endpoints (`EndpointMapping.Database.cs`) for
  the device: Matgate signs in with the stored login; without one it answers **401 with `needsLogin`** (the app asks; `X-Matgate-Db-User` /
  `X-Matgate-Db-Password` with every request, never in the address, kept nowhere). Any other 401 = signed out. "Nur lesen" holds as in the browser.
- `POST /app/api/website/{id}/open` → `{available, url, address}` or `{available: false, reason: "remoteBrowser" | "noAddress"}`. With host names for
  websites (`MATGATE_WEBSITE_HOST`) the url is the website's own address with its ticket; without, `/app/website/enter?t=…`: a ticket for one minute
  and one use that signs THAT web view in with a cookie whose session reaches only `/website/{id}/…` (`UseAppWebsiteScope`; everything else 403),
  ends with the device, the user or after eight hours, and goes straight to a tab of its own (`/website/{id}/{guid}/proxy/` – the page's script would
  make up a tab id that is no GUID where `crypto.randomUUID` is missing, a Matgate on http).

**The app** (`Shared/MatgateData.swift` – `MatgateDataAPI`, the `MatgateDataSource` protocol, `DatabaseValue/Object/Result/Batch`, `WebsiteOpening`;
`App/Views/DatabaseBrowserView.swift`, `WebsiteView.swift`; DEBUG `App/DemoData.swift`):
- **Database browser**: the databases (the connection's first) → tables and views by schema, a search → a table's rows, 100 a page ("n weitere Zeilen
  laden"), a tap on a column sorts, a tap on a row shows it as a list → SQL: a statement (or several – every result), Ausführen / Stopp (`cancel`),
  the rows changed, the time; the statement is kept while the browser is open, never stored. `ResultGrid` scrolls both ways, the header pinned, a
  column as wide as its longest value of the first rows (64–340 pt), NULL dimmed. A login asked for: `DatabaseLoginSheet` – no username/password
  content types, so the system does not offer to save what is kept nowhere.
- **Website**: a new ticket for every opening ("Neu öffnen"); `WKWebView` with a non-persistent data store (the website's cookies and Matgate's go with
  the view), back/forward, links to other schemes to the system; a failed load is shown with its reason. A website Matgate shows in its remote browser
  (browser farm) says so ("Nicht in der App").
- Tests: `MatgateDataTests` (the answers as the test Matgate wrote them, the login in headers, 401 with and without `needsLogin`, the form of a query,
  the ticket, the tree from 0.80.0 on, never a `SessionTarget`); UI `test16DataViews` (the demo's "Warenwirtschaft" and "Router-Verwaltung", 50…55),
  `test17LiveData` (the throwaway below), the iPad's `test8DataViews` (ipad-60, ipad-61).
- **Throwaway** (13.12.2026): ve-docker-2 `~/matgate-dbweb-test` – Matgate of the branch at `10.10.238.204:14850` (admin@example.com / Start12345), a
  PostgreSQL `shop` (240 customers), a MariaDB `lager`, an nginx page; the connections "Test PostgreSQL", "… ohne Passwort", "Test MariaDB", "Test
  Website" in "Labor". `docker compose down -v` there removes it.
- Not yet: editing rows, designing tables, export, a plan (Matgate's page has them).

### Websites of this device

27.12.2026, the owner wanted what MatGate Desktop has: a website is a kind of connection of the own library ("Web", `RemoteProtocol.website`). `Url` is the
address as the Desktop writes it (`LibraryRules.webAddress`: https:// where no scheme was typed), `Host` and `Port` follow it. Only http and https; no user name
or password in the address, it would stand in the file. Home takes "https://…" as a website (WebDAV only when chosen); one opened that way keeps nothing.

`WebsiteView` (one view for both), `WebsiteWebView` (`WKWebView`, dialogs, downloads), `App/OwnWebsite.swift` (what the server asks), `Shared/WebsiteRules.swift`
(the rules, tested), `WebsiteData.swift`, `ProxmoxSignIn.swift`.
- **The login** answers HTTP Basic, Digest and NTLM of the website's own scheme, host and port, once; refused, the person is asked. Another server is only asked about
  when the page itself went there, never with the saved login; a part of a page from elsewhere gets nothing. The sheet names who asks, and for another server
  also the website that was opened – never the app itself. A refused login is not sent again by itself; after "Abbrechen", "Neu laden" asks once more. Over http the sheet says that others can read it. A login
  form in the page is the page's own: nothing is filled in.
- **Proxmox** VE (8006) and Backup Server (8007): the login gets a ticket (`/api2/json/access/ticket`, the realms pam, then pve or pbs), set as its cookie before the page
  opens. Over our own TLS – URLSession would refuse Proxmox's own certificate on a full name. With a second factor the page asks.
- **Certificates**: what the system trusts is fine. Else only for the website's own host (any port): the switch "Zertifikat nicht prüfen", or the question and the known hosts of
  the sessions. The web view is told no at once and the page asked for again after "Vertrauen". Any other host is refused; as the page itself, with a message.
- **What it keeps**: a `WKWebsiteDataStore(forIdentifier:)` per connection. It goes with the connection (or when it becomes another kind) and with "Website-Daten löschen" in the
  view. The system refuses to delete a store in use, and sometimes writes one just closed once more: `WebsiteData` looks after 2 s, tries again, also at the next start.
  `WKWebsiteDataStore.remove` ends the app (SIGSEGV, iOS 27.2) while WebKit was not used yet: a store is made first.
- An IP address is kept as browsers write it (`WebsiteOrigin.canonical`: 192.168.001.010 is 192.168.1.8), else the web view's host would never be the website's own.
- **The form**: with another kind the address typed last goes along (`RemoteConnection.carryAddress`), whole for WebDAV, only the computer for the others.
- A page of the system over the view (the camera of a file input, a film) makes SwiftUI's view go and come back: it opens the website once and closes it only when it is left
  (`testAPageOfTheSystemOverItKeepsTheWebsite`).
- New windows open in the same view. Files come through the share sheet; a file input takes photos, files and the camera. A page may not film (`getUserMedia` is denied).
- **App Transport Security**: `NSAllowsArbitraryLoadsInWebContent` beside `NSAllowsLocalNetworking`. Only the web view may open http and untrusted certificates on full names;
  URLSession stays as strict as before (`testLiveTheAppsOwnRequestsStayStrict`: http to an IP address works, to example.com not). App Review may ask for a reason: the app
  opens the person's own servers and devices, whose web pages often have http or a certificate of their own.
- Tests: `WebsiteTests`; how it looks, without a server: `LayoutTests` `test35`, `test36` (`UITests/TestWebsite.swift` answers on the loopback); UI `WebsiteUITests` against `scripts/test-website.mjs` (its head says how to start it) with `MATGATE_LIVE_WEB` + `_PASSWORD`; `MATGATE_LIVE_WEB_URL` = one address of
  the internet (http://example.com, https://self-signed.badssl.com). NTLM and Proxmox's ticket only against that script (`MATGATE_LIVE_PROXMOX`: its port 14885 led to
  a port 8006). Not tried: a real Proxmox, the camera (the simulator has none; a page of the same kind over the website is tested).

### Databases of this device

28.12.2026: PostgreSQL, MySQL/MariaDB and SQL Server are kinds of connection of the own library and open straight from the device. Look at everything, sort, page, run SQL,
stop it – no editing of rows, no designing of tables, no export (the owner's decision).

- **The library** is the Desktop's: `Protocol` `Postgres`, `MySql`, `MsSql`; `Host`, `Port` (0: the kind's own), `UserName`, `Database` (≤ 128, empty: none chosen), `IgnoreCertificate`. Its
  default there is true, so such a connection of a Desktop's file comes unchecked and the list says "Zertifikat nicht geprüft"; one made here checks. `Domain` of SQL Server makes the sign-in
  Windows' – **the Desktop has no such field for it: it reads the file, but drops the domain when the connection is saved there**. No quick connect: Matgate's page has none for databases.
- **The form**: another kind takes the address along, not the port. With "Zertifikat nicht prüfen" it says that such a server can ask for the readable password.
- **`App/OwnDatabase.swift`** is the browser's `MatgateDataSource` over one `DatabaseEngine`; it connects at the first call. What the engine asks are sheets, one after the other, with the sessions'
  known hosts. The stored password is sent once; refused, the person is asked, and after "Abbrechen" the next try asks first. "Passwort speichern" is kept when the server took it, not before.
  A domain cleared in the sheet is gone (SQL Server then signs in with its own login).
  Without encryption `UnencryptedSheet` says what others can read (`.data`, `.password`) before anything is sent, and in red when this server was encrypted before; a yes holds while the
  browser is open. "Before" is `KnownHosts.wasEncrypted`: every server a sign-in went to inside TLS (`encrypted-hosts.json`, host and port only), also when the system trusted its
  certificate or it was not checked. "Alle vergessen" under the certificates empties it too. There they are listed too ("Verschlüsselte Server") and can be forgotten one by one.
- **An instance** (`SQL01\SQLEXPRESS`) cannot be entered: the library's address is the Desktop's, which knows no such name either. The form says to give the computer name and the instance's port.
- **The view** is Matgate's, with the server below the title (and a sign: unencrypted, certificate not checked). A table too large to count has "Weitere Zeilen laden" as long as the last page was full.
  What the server says beside its results (NOTICE, PRINT, warnings) stands below them. A column the server cannot sort by (`json`, `xml` …) is said below the rows, which stay in their order.
- **A statement** runs on when its page is left or the app goes to the background (iOS gives it some time), and is there with its result; closing the browser asks first and then stops it on the server.
  An unconfirmed stop (`.stopUnconfirmed`) and a connection lost behind a statement say "Die Anweisung wird vielleicht trotzdem ausgeführt" – after the browser was left as a message of the app.
  "Neu verbinden" only connects: nothing is sent twice.
- **It lives in `AppModel`** until `browsing` changes, not in the view: a page of the system over it, or another layout of the window, ends neither the connection nor the statement.
- **Errors**: `DatabaseErrorWords.swift`, a sentence for every `Kind` and `Reason`, below it the server's own words, line and code. Shown, never logged.
- Tests: `OwnDatabaseTests` (a fake engine that keeps the contract); how every page looks, without a server: `LayoutTests` `test27`…`test34` with `MATGATE_DEMO_OWN=1` (`DemoEngine`: only the password "demo"; a statement with "warten", "weg", "gibtsnicht"); UI `DatabaseUITests` with `MATGATE_LIVE_DB=<host>` + `_PASSWORD` (user and database `demo`; PostgreSQL 14840, 14841 without TLS,
  MariaDB 14842, 14843 without TLS; tables `kunden` with 240 rows, `zaehler` with one 0, the schema `lager`) and `MATGATE_LIVE_MSSQL=<host:port>` (user sa, the same password).

### The engines of the databases

27.12.2026: the package product **`MatDatabase`** (`ios/Packages/MatRemote/Sources/MatDatabase`). State: the three engines
stand and are tested against real servers (PostgreSQL 18, MariaDB 11.8, SQL Server 2022).

**The contract** (`DatabaseEngine.swift`; its doc comments are the requirements): `DatabaseEngine` (`connect(host:)`, `security`, `databases`, `objects`,
`rows`, `query(_:database:id:)`, `cancel(id:)`, `close`), `DatabaseEngines.make(DatabaseTarget)`, `DatabaseHost` (login, certificate, unencrypted – the
first two are `FileHost`'s), the values `DbDatabases/DbObject/DbResult/DbBatch/DbMessage` (the gateway's names: the app has its own `DatabaseResult` …),
`DatabaseLimits`, `DatabaseError`. The server's own words are only in `serverMessage`: shown, never logged (they may name values); `message` and
`description` are ours. A printed `DatabaseTarget` has no password.

**Shared by the engines** (`Shared/`): `DatabaseSession` (the calls and their stopping, the three tries of the sign-in, the certificate question, the
question about an unencrypted connection – the rules of security stand here once), `Dialect` (Matgate's SQL and quoting), `DbText` (values as
`DatabaseGateway.Text`), `ResultCollector` (splits a batch into its results and holds the limits), `databaseRace`/`databaseTimed`. An engine has a folder
of its own (`Postgres/`, `MySQL/`, `SqlServer/`, the same below `Tests/MatDatabaseTests`) and names its types after itself, so the lanes do not meet.

**Own code, no package.** PostgresNIO and MySQLNIO are MIT, but bring NIOSSL (a BoringSSL of its own in the app), swift-crypto and more; our
certificate question would have to be built a second time on it, and for SQL Server there would still be nothing. What the scope needs of the three protocols is small, and the
core has the transport: PostgreSQL's and MySQL's request for TLS inside the protocol is just what `StartTLSFramer` does. SQL Server wraps the handshake
in its own packets – its lane needs a framer of its own (or a small sans-I/O TLS as in `FTPTLS.swift`); NTLM is `MatRDP`'s `NtlmClient`.

**What differs from the gateway on purpose**
- The certificate is checked for all three (the gateway: SQL Server only), and a server without TLS is asked about: `.data` when the password goes only as
  a proof, `.password` when it could be read – cleartext, TDS Login7, and MySQL's full authentication with the server's RSA key, which an impostor could
  have made. A server that was encrypted once is refused without TLS.
- Dates and times are ISO everywhere. The gateway shows PostgreSQL's `date` and `time` in .NET's invariant short form and an array as its type's name –
  accidents; here a date is `2026-12-27`, an array the server's text.
- A phone's limits: 32 MiB of values per batch, 100 messages; NOTICE, PRINT and warnings are kept (the gateway drops them).
- The whole batch runs also behind a cut result, as with the gateway. The rest of a cut result is read past at worst; an engine that can ask the server for
  fewer rows without touching the other statements does (PostgreSQL: `Execute` with a row limit).

**The order of a page** (`Shared/RowOrder.swift`, 28.12.2026; not in the gateway, whose pages have the fault): a server gives equal values of the column chosen in another order for every
page, so rows came twice and others never (measured with PostgreSQL: 4222 of 5000 rows came). Behind the column stands the primary key – also when none was chosen, the pages are then in its order. Without a key:
PostgreSQL `tableoid, ctid`, for a view or a foreign table the whole row as text; MySQL a SHA-1 over the hashes of all columns (many long columns would be more than `sort_buffer_size` holds);
SQL Server the columns of plain types, the narrow ones first, up to 8000 bytes: rows that differ only in the others may still be mixed up. It costs one more statement of the catalogue a
page. Without a key and without a column chosen it stays the server's own order.

**Tests**: `scripts/mac-package.sh MatRemote test --filter MatDatabaseTests`; `Shared/FakeDatabaseHost` is the person for all engines.

#### PostgreSQL

Built 27.12.2026, live against PostgreSQL 18.7. Protocol 3.0, a connection per call. What it shares with MySQL is in `TextProtocol/`: `TextEngine` (the calls of
the contract), `databaseStoppable` (a stop goes to the server, again after a moment, and after eight seconds the connection is closed), `DatabaseReader`.

**Stopped is only what the server says is stopped**: the statement ends with an error of the server's, or the server took the KILL. Else – no second connection for the
word (`MAX_USER_CONNECTIONS`, `max_connections`), no key from a pooler, an answer that came all the same – the error is `.cancelled` with the reason
**`.stopUnconfirmed`**: a closed connection alone stops nothing, the statement may be carried out. The app has to say so. The word goes to the address the first
connection really has, not to the name again.

- **Sign-in**: SCRAM-SHA-256, inside TLS bound to the certificate (`-PLUS`, `tls-server-end-point`), the server's proof demanded; MD5; the password itself (without TLS
  only after the question `.password`). Not: GSS, SSPI, client certificates, direct TLS (`sslnegotiation=direct`). `28P01` asks for the password again; `28000` (pg_hba,
  a role that may not log in) is `.denied`: no other password helps.
- **One statement or several**: the text first goes to `Parse`. One statement: `Execute` for 1001 rows, and the rest runs through on the server with `MOVE` – its
  functions have their effect and its errors come, but no rows. The price: PostgreSQL runs a statement it is asked only a part of without parallel workers, so a heavy
  report typed alone takes longer than through the gateway (`EXPLAIN` still shows the workers; with a second statement behind it they work). The engine's own – the count,
  the catalogue, a page – are asked for whole and run in parallel. Several: `Parse` refuses them before anything ran, and they go through the simple protocol, where all
  rows are sent and read past. Nothing here takes SQL apart. Both are one transaction: an error takes everything back.
- **Stop**: CancelRequest over a second connection, encrypted when the first is. The server does not answer it: the statement's own end (`57014`) says that it worked.
- **Values** are the server's text, except: bool, float and bytea as the gateway, a timestamp at midnight only its date, the offset of a `timestamptz` in full (`+01:00`; the gateway
  shows UTC without saying so). `interval`, `bit`, `money` and arrays are the server's text (the gateway: a .NET span that knows no months, a bool or a type's name).
  `DateStyle` is set to ISO when a role has another, and `extra_float_digits` to 3: before PostgreSQL 12 (or by a role's setting) numbers come rounded.
- **Errors**: message, detail and hint in `serverMessage`; the line counts in the whole text typed. COPY from or to the client is refused.

#### MySQL and MariaDB

Built 27.12.2026, live against MariaDB 11.8.10 only; **a real MySQL 8 or 9 was never tried** (no image on the test host). Its `caching_sha2_password` ran against MariaDB's.
Protocol 10 with texts, a connection per call.

- **Sign-in**: `mysql_native_password`, `caching_sha2_password` and `sha256_password` (inside TLS the password, without it sealed with the server's RSA key – after the question
  `.password`, as an impostor's key would do too), `mysql_clear_password` (PAM, LDAP). Not: `client_ed25519` (the system's Ed25519 does not take its keys), `parsec`,
  `dialog`, GSSAPI, the old passwords before 4.1 – `.signInMethod` names them.
- The server hangs up ten seconds after the connection began (`connect_timeout`). So a question to the person is answered first, and then the sign-in begins anew.
- **Stop**: `KILL <id>` over a second connection, not `KILL QUERY`: that one would miss a batch between two of its statements. What was not committed is taken back.
  The number holds for one server only, and an address may lead to several (HAProxy before a Galera cluster): KILL goes out only where the server's names (`hostname`, `port`,
  `server_uuid`/`server_uid`) and the row of the process list (number, where the connection comes from) are those of the sign-in; else the next try may find it. A proxy with
  numbers of its own (ProxySQL): no KILL, the stop stays `.stopUnconfirmed`.
- **All rows are sent**, also of a result that is cut: MySQL has no way to ask for fewer without changing the statement.
- **Values** as the gateway: `tinyint(1)` true/false (another number in it stays a number), BIT as a number, TIME as a .NET span (`-34.22:59:59`), binary data and geometry as hex.
  ZEROFILL keeps its zeros, and a zero date is shown (the gateway fails on it).
- An UPDATE counts the rows it found, also those that had the value before (as the gateway). Warnings are the last statement's (`SHOW WARNINGS`).
- **Line** of an error only for the first statement of a batch: the server counts each from its own beginning.
- `LOAD DATA LOCAL` is not offered; a server that asks for a file nevertheless gets a closed connection.

**Live tests of both**: `MATGATE_LIVE_DB=<host> scripts/mac-package.sh MatRemote test --filter 'LivePostgres|LiveMySQL'` against throwaway servers – PostgreSQL 14840 (TLS, self-signed) and
14841 (`ssl=off`), MariaDB 14842, 14843 and 14844 (the last two `--skip-ssl`; a `Relay` on the loopback leads one address to both), invented logins in `LiveDatabase.swift` and the tests. The containers need the users `clear_user`, `md5_user`, `umlaut`, `few`,
`nolog` and `sha2_user`, `locked`, `expired`, `plainless`; MariaDB the plugin `auth_mysql_sha2` with an RSA key.

#### SQL Server

`SqlServer/`, 27.12.2026: TDS 7.4 after MS-TDS (SQL Server 2012 and newer, Azure SQL; the wire of 2005 is still read, but the pages' `OFFSET … FETCH` needs 2012).
Every call is a connection of its own; `SqlServerConnection` opens it and runs batches, `SqlServerResponse` reads the tokens, `SqlServerType` the values.

- **Encryption**: always asked for as a whole (`ENCRYPT_ON`), never only for the login. TDS 7 packs the TLS handshake into PRELOGIN packets, so `SqlServerTLSStream` runs
  Secure Transport on bytes we carry ourselves (as `FTPTLS.swift`): **TLS 1.2** – TDS 7 has no 1.3, and a server that has only 1.0 (unpatched 2014 and older) says `.tlsFailed`.
  One TDS packet per TLS record: SQL Server hangs up on two in one. A server without encryption: `.password` is asked for its own logins, `.data` for Windows'.
  A server that hangs up on the first readable byte is tried once more with **TDS 8** ("strict": TLS first, ALPN `tds/8.0`) – checked against our own fake only: the 2022
  container refuses it for lack of "a valid TLS certificate", to Microsoft's sqlcmd too.
- **Sign-in**: SQL Server's own, or Windows' by **NTLMv2** (`MatRDP`'s `NtlmClient`, SPN `MSSQLSvc/host:port`) when a domain is given or the name is `DOMAIN\user`. No Kerberos, no
  Entra ID, no channel binding (a server with "Extended Protection: Required" refuses). A thinking person may outlast the server's minute for a login: then it connects once more.
  `HOST\INSTANCE` without a port asks the SQL Server Browser (UDP 1434; the engine only: the app's library has no such address) – with a port the instance is only a name, as with SqlClient; Matgate always names a port. A routing token
  (Azure, listeners) is followed, five times at most, each place with its own certificate.
- **Values** as the gateway's; beside it: `decimal` in all 38 digits (.NET ends at 28), `geometry`, `geography`, `hierarchyid` as hex. `char`/`varchar` by the collation's code page
  (`SqlServerCodePage`, held against the server: every upper byte of the one-byte pages, every pair of the East Asian ones – the system's tables lack € there), UTF-8
  collations by the login's feature. What Windows maps to private use for the user's own characters shows as U+FFFD.
- **Stopping**: ATTENTION on the same connection, then the answer is read until the server said it stopped (10 s, else the connection is closed); the connection can be used on.
  A typed batch the server had whole and did not confirm as stopped, or finished before the stop came, is `.stopUnconfirmed`.
  Stopped while the batch still goes out, its last packet is kept back and the connection closed: the server runs nothing it has only a part of. A connection that breaks
  behind an error the batch may have gone on after is `.network` with the server's words beside it, not `.statement`.
- **A batch goes as typed**: `GO` is not split, as in Matgate – the server refuses it or takes it for a column's name. An error of severity 11 and more throws, with all the errors' words; the line
  only when it is one of what was typed, not of a procedure. Rows behind the limit are read past, not stopped: the statements after them have to run. Only the page of a table
  sets `TEXTSIZE`, so that the server does not send megabytes for a cell.
- **Tests**: `FakeSqlServer` (in memory: encryption, NTLM, routing, broken and changed bytes); `LiveSqlServerTests` with `MATGATE_LIVE_MSSQL=host:port` and
  `MATGATE_LIVE_MSSQL_PASSWORD` against a throwaway server (it makes a database and logins).

## 18. Desk (remote support by Desk-ID)

20.12.2026, the owner: "Mach auch dass man von Mobile Desk verwenden kann. MatGate Mobile und MatGate Desktop sollten die gleichen Funktionen abdecken."
A port of MatGate Desktop's connection type "Desk" (`DeskServers.cs`, `MatgateScreen.Desk.cs`, `Models/DeskAccount.cs`, `Pages/DeskPages.cs`):

- **Servers** (`Shared/Desk.swift`, `Shared/DeskAccounts.swift`): a desk server is a MatGate server from 0.66 on or a MatDesk that answers
  `GET /app/api/desk/info` with `api >= 1`. "Server hinzufügen" (Einstellungen › Server; one form for both kinds since 24.12.2026) asks the address what it is – a MatDesk goes
  on to its browser sign-in, a MatGate to the code, and then offers "Für die Fernwartung anmelden" (the second sign-in: the Desk-API takes only its own token) – (https only;
  plain http only for this device), then signs in. `desk-accounts.json` in the app group; the token in the keychain (`info.schmoldt.matgate.matgate`,
  account `desk:<id>`), never in the file. A 401 signs the account out here (it stays, "Anmelden").
- **Sign-in** (`App/DeskSignIn.swift`): the Desk-API takes only tokens of the app `thixdesk`, and a desk server hands its one-time code only to a
  loopback address (`AppDeviceStore.IsLoopbackRedirect`; the device sign-in of `/app/api/device/*` is `matgate-ios`'s, whose token the Desk-API does
  not take). So the app listens on `http://127.0.0.1:<port>/` (`LoopbackListener`, `NWListener`) while `ASWebAuthenticationSession` shows the
  server's `/app/authorize?client_id=thixdesk&…&code_challenge=…` (PKCE S256); the code comes back to the listener, the session closes, the code and the
  verifier go to `POST /app/api/token`. Not tried against a real server from a device yet.
- **The library**: every desk server is a section of its own ("Support · Fernwartung", below the connections of the same server; on the iPad the same items in the sidebar): **Neue
  Verbindung** (a Desk-ID, nine digits shown 3·3·3; "Steuern"/"Nur ansehen" where the server knows the modes; optionally kept in "Meine Computer"),
  **Warteschlange** with a red count of the waiting QuickDesk hosts (`GET /app/api/desk/sessions`: name, note of the invitation, waiting since, who
  is helping; installed devices below; read again every 10 s while it shows; a tap connects, the context menu "Nur ansehen"), **Meine Computer**
  (`GET /app/api/desk/computers`, feature "computers"; swipe deletes), **Einladungen** (`POST /app/api/desk/invites` with a note → the code and the
  share sheet of the link `/desk/quick/<code>`; feature "invites": the valid ones, "Zurückziehen" = `DELETE …/invites/<code>`).
- **The session** (`MatgateScreen/DeskScreen.swift`): MatgateScreen's backend in its desk mode – the socket `/app/api/desk/<id>/screen?session=d…&
  picture=tiles&fitWidth&fitHeight` with the device token, then `desk.hello` (with the wished mode when the server knows "viewmode"), `desk.auth` →
  the password sheet (`CredentialSheet` with `isDesk`: never kept), `desk.password`, the question at the other computer, `desk.accepted` (the mode
  that counts: never more than asked for) or `desk.denied` (ends with its reason in words, never tried again); `desk.mode` (only "granted" gives
  control) and "Steuerung anfordern" (`desk.requestControl`) on the small bar while watching; the mode as a pill in the toolbar and a note when it
  changes. As on the desktop: no resize, quality or clipboard to a desk. The engine's words travel as codes (`desk.denied.<reason>`), the app says them.
- **Demo** (`MATGATE_DEMO`): the invented server "Support" (`DebugHooks.demoDeskID`) with two waiting hosts and a device; its computers open the
  invented desktop. Tests: `DeskScreenTests` (MatgateScreen: the handshake, password, modes, denied), `DeskTests` (address, id, the API's JSON as a
  server writes it, the store and the keychain, the loopback answer), `SessionModelTests.testADeskComputer…`, the tour `test18Desk` (70…74,
  `docs/images/desk`).
- Not yet: the H.264 picture (tiles only), the desk clipboard, files, sound, USB, LAN/PyroWave, anonymous connections without an account, saved
  computers' groups and profiles beyond the list.

## 19. Files (SFTP, FTP, SMB, WebDAV)

26.12.2026, the owner: "MatGate Mobile fehlt SMB, WEBDAV, FTP, SFTP". An own connection of these kinds is opened by this device itself; one of a Matgate
goes through Matgate (0.102.0), whose login stays there. Both show the same browser, full screen over the library.

**The contract** (`MatFiles/RemoteFileSystem.swift`; its doc comments are the requirements): `RemoteFileSystem` – connect, list, download, upload, createFolder,
delete, move, capabilities, close –, `RemoteFile`, `FileTarget` (Matgate's `Mat.Remote/Files/FileTarget.cs`), `FileHost` (what a server asks), `FileError` with a
`kind`, and a `reason` where the engine knows more, that the app says in the person's language (`FileErrorWords.swift`; without a reason `message` is the
server's words), `FilePath`. Paths are virtual: "/" is the root of the connection, "..", "." and control characters are refused.
Everything is streamed from and to files; a dropped connection is opened again by the engine once, without asking.

**The engines** (`Packages/MatRemote`): `MatSSH.SFTPFileSystem` over the terminal's sign-in, `MatFiles.FTPFileSystem` and `WebDAVFileSystem`, `MatSMB.SMBFileSystem`
(our own SMB, its own product). `Session/Files/FileSystems.swift` picks one by the kind of the connection.

- **SFTP**: our own version 3 client (up to 64 blocks of 32 KB on their way); an empty start folder is the home folder. An overwrite goes to a neighbour
  `.matgate-….part` and is swapped in; only a folder that takes no new names has the file written in place. A link is deleted itself, never what it leads to.
- **SMB** 2.0.2, 2.1, 3.0, 3.0.2 and 3.1.1, our own from [MS-SMB2] (below), never SMB 1. No share in the connection = "/" lists the shares. An overwrite puts the old file aside (`.matgate-….old`) and back when it fails.
- **FTP**: EPSV/PASV, MLSD or LIST, AUTH TLS whenever offered and never back to plain. TLS is Secure Transport (1.2), only here: servers want the control connection's session
  resumed on the data connections, and Network.framework never did (tried with 1.2 and 1.3). No implicit FTPS (990).
- **WebDAV**: URLSession; Basic and Digest are signed by us (URLSession sent an upload's body unsigned first), NTLM by the system. No password goes to another host on a redirect.
  iOS (App Transport Security, `NSAllowsLocalNetworking`) lets http:// and untrusted certificates through only for an IP address, a bare name or *.local; for a full DNS
  name (nas.fritz.box) the app says so. Only `NSAllowsArbitraryLoads` INSTEAD of that key would lift it (with both keys it is ignored) – for the whole app, and Apple asks why.
- An overwrite over FTP and WebDAV writes straight over the file: broken off, the old content may be gone. An overwrite over SFTP or SMB that can be neither finished nor
  taken back leaves both files and names them (`FileError.Reason.notReplaced`).
- **SMB 3** (27.12.2026): until then the package SMBClient (MIT) did SMB 2; it has no SMB 3, its `Session` builds, signs and sends a message in one private piece, and it reads
  answers without looking at their length. Nothing could be put in between, so `MatSMB` has its own lowest level and the package is gone: `SMBSession` (messages, credits, the
  share), `SMBDoor` (the negotiation), `SMBProtection` (keys, signatures, encryption), `SMBCrypto` (CMAC and CCM on the system's AES; the rest is CryptoKit). NTLMv2 is MatRDP's.
  - *Encrypted whenever the server can*, also where it does not ask (3.0/3.0.2: AES-128-CCM; 3.1.1 in this order: AES-128-GCM, 256-GCM, 128-CCM, 256-CCM), else signed (AES-GMAC,
    AES-CMAC, HMAC-SHA256). SMB 2 is signed where the server demands it. "Unverschlüsselt" stands over the files only with SMB 2, a server without encryption, and guests.
  - An answer that is not encrypted or signed as agreed, or was changed, ends the connection (`FileError.Reason.notGenuine`), never a second try by itself. Only "I forgot your
    session" may come without: a new connection signs in again. 3.1.1 proves its negotiation with the hash over it; below, FSCTL_VALIDATE_NEGOTIATE_INFO asks after every tree
    connect, signed, also when SMB 2.1 was agreed (a server without SMB 3 may say it does not know the question, but signed). A guest has no key: neither signed nor encrypted,
    refused where encryption is demanded, and never taken for the sign-in of somebody who gave a name and a password.
  - Speed, a Mac mini and a Samba without fast GCM, 130 MB: 2.1 bare 237 MB/s, signed 130, AES-128-GCM 120, AES-128-CCM 150 – the server's processor; the Mac encrypts 50 MB with
    GCM in 0.02 s. More than Wi-Fi brings, so nothing is switched off for it.
  - An answer to a change that cannot be read is no "no": like a lost one it may have been done, so a rename is settled by looking at the names over a new connection and a
    half upload is cleared away. With too few credits for a rename or a listing in one packet, its requests go one by one.
  - Not there: Kerberos, several connections per session (multichannel), compression, leases, SMB over QUIC, DFS.
  - Tests: `SMB3CryptoTests` (RFC 4493, RFC 3610, Microsoft's published examples, every bit flipped), `SMB3SessionTests` (`FakeSMBServer` in every version, somebody in between).
    Live: `scripts/test-samba.sh` starts Sambas on 14860–14879 and 14895, one per set of rules; `MATGATE_LIVE_SMB3=<host>` for `LiveSMB3Tests`, `MATGATE_LIVE_SMB_PORT` for the
    whole `LiveSMBTests` over one of them. Tried with Samba 4.23 and 4.12.
- Live tests: `MATGATE_LIVE_FILES=<host> MATGATE_LIVE_FILES_PASSWORD=… scripts/mac-package.sh MatRemote test --filter 'MatFilesTests|MatSMBTests|MatSSHTests'` against throwaway
  servers (user demo): SFTP 14861 (OpenSSH, /data), FTP 14862 and FTPS 14863 (vsftpd, session reuse required), SMB 14864 (Samba, signing mandatory, shares "Data" and "Zweite
  Freigabe"), WebDAV 14865 (Digest), 14866 (https, self-signed, Basic), 14867 (Basic). Removed after 27.12.2026. Never tried: a real Windows server, NAS, IIS, Nextcloud.

**Through Matgate** (`Session/Files/MatgateFiles.swift`): the endpoints of the web's file manager for the device token, `/app/api/files/{id}/`
- `GET list?path=` → `{path, parentPath, readOnly, entries: [{name, path, isDirectory, size, modifiedAt}]}`; `GET download?path=`. A "+" in a path is sent as `%2B`.
- `POST upload`: multipart, the fields `path` (the folder) and `overwrite` before the part `file` (the name as it is and as `filename*`). The body is a file on
  disk while it goes. `POST mkdir {path, name}`, `rename {path, name}`, `move` and `copy {paths, destinationPath}`, `delete {paths}`.
- 401 = the device was signed out (`AppModel.filesSignedOut`: the browser closes, the account asks to sign in again), 409 `exists`, 404 `notFound`, 403 `readOnly`,
  400 `{error}` = Matgate's own words, shown as they are.
- Matgate renames in place or moves with the name kept. Both at once is a rename and a move; the rename is taken back when the move fails. A name that is free in the
  target but taken where the file comes from is given last: the file goes as `<name>.matgate-…`, renamed before and after the move.

**The model** (`FilesModel.swift`, `FileTransfers.swift`; `FilesContext` injects what it needs):
- Connecting uses the sheets, the keychain and the known hosts of the sessions: a host key under `ssh://host:port` (shared with the terminal), a certificate under
  `host:port`; known silently, unknown asks, changed warns. "Speichern" only for a connection that is in the library. What was typed serves a second try.
- Folders are kept as read, shown at once when one comes back to them, and read again after 15 s, after a change and when pulled. Sorted folders first, by name (as
  the Files app: numbers count as numbers), date or size; the order and "Versteckte Dateien" are kept (`files.sort`, `files.sort.reversed`, `files.hidden`).
- One queue per connection, one file after another. What is through leaves it, what failed stays with its reason until it is tried again or hidden. The screen
  stays on; when iOS's time in the background is up, the running file goes back into the queue and starts anew when the app returns.
- A name that is taken: Ersetzen (two folders: Zusammenführen), Beide behalten ("name 2.ext"), Überspringen, "Für alle" while more may follow. A move never
  replaces. A name taken after the folder was looked at is asked about when the upload meets it. Several may ask at once: the questions wait for one another
  (`questions`), and a sheet that goes answers only its own. Replaced once, a name counts as taken by the new file: a second one of it in the same pick gets a "2".
- Copying: a Matgate copies itself; else every file comes to this device and goes back. A move the server cannot do (from one share to another) is such a copy and
  then a delete; when only the delete fails, "Erneut versuchen" does only that. Links to folders are not followed into: they may lead in a circle; a folder with such a link is copied without it and not moved that way.
- `FileTemp`: tmp/MatGateFiles, a folder per open browser, protected while the device is locked, removed when the browser closes and emptied at the start of the app.
- `FilesWindow`: the files open in ONE window, with their model; `browsingFiles()` stands once per window at `LibraryRoot`, above the switch between tabs and sidebar. So a window
  that changes its width keeps the browser with what is on its way, and two windows of an iPad have nothing to do with each other.

**The browser** (`FileBrowserView.swift`, `FileFolderPage.swift`, `FileSheets.swift`, `FilePreview.swift`): a `NavigationStack` with a level per folder. In the bar
Schließen at the left, "+" (Neuer Ordner, Fotos – the originals –, Dateien – also folders) and "…" (Auswählen, the order, Versteckte Dateien) at the right. A tap
fetches a file and shows it with QuickLook; what QuickLook does not know is shown as text when its first 4 KB are text, else it offers to save it. A long press:
Öffnen, Teilen, In Dateien sichern, Umbenennen (the name without its extension is selected), Verschieben, Kopieren, Info, Löschen (an alert). Selecting puts the
actions for several at the bottom. The line at the bottom is what is on its way; a tap opens the list. On the iPad files can be dropped in (they load
while the drop is handled, iOS keeps them no longer) and dragged out (the other app always hears of the end). A share sheet that is due while something lies over the
page waits for it (`FilesOut`). Closing asks while files are on their way or still being read.
"Unverschlüsselt" and "Nur lesen" stand once, over the first folder; there without actions that change something, as on the level of the shares of an SMB server.

**Demo and tests**: `DemoFiles` (DEBUG) is an invented tree for the file connections of `MATGATE_DEMO` – not for the live targets ("Live …") –;
`MATGATE_FILES_DEMO=1` opens it at the start, `MATGATE_FILES_SLOW=1` makes every file take eight seconds,
`MATGATE_FILES_PLAIN=1` is a connection without encryption, `MATGATE_NARROW=upright` an iPad window that is narrow while held upright. `FilesModelTests` (on `MemoryFiles`), `MatgateFilesTests`
(on `MatgateStub`), UI `FilesTests` (`SCREENSHOT_CLASS=FilesTests scripts/mac.sh screenshots`).

Not yet: packing and unpacking archives, copying from one connection to another, editing a text, transfers that go on while the app is closed.

---

## 20. Changing the connections of a Matgate

Owner, 27.12.2026: "auch würde ich gerne von den clients aus - connections editieren und pflegen können also mobile und desktop - und nicht nur die lokalen
verbindungen". Matgate 0.102.0 takes the changes, 0.103.0 passwords and keys as well.

**The API** (device token): `POST /app/api/connections` (201), `PUT /app/api/connections/{id}` (200), both with the library item as the answer, `DELETE` (204). Body:
`name`, `protocol`, `host`, `port` (0 = the default), `userName`, `domain`, `folder` ("Labor/Linux"), `notes`, `keyboardLayout`, `ignoreCertificate`, `shared` (only a new
one), `url`, `rootPath`, `database`; from 0.103.0 `password`, `privateKey`: absent = as it is, `""` = removed, text = set. Refused: `{"error","field"}` – 400 `required`,
`too_long`, `invalid`, `protocol`, `protocol_fixed`, `credential` (it signs in with stored credentials), `invalid_request`; 403 `forbidden`; 404 `not_found`; 401 signed out.
The library says what may be done: `user.canCreatePrivate/canCreateShared`, `level` (Edit, Manage), `canDelete`, and that there is a password or key
(`hasPassword`, `hasPrivateKey`) – never which.

**The app**
- Only what was changed is sent, so a copy that is not fresh never undoes somebody else's change. The library is read again behind a form that opens; what was
  not touched follows it.
- `/health` first, as before every read: neither the token nor a password goes to an address that is no Matgate. An app sends password and key only to
  0.103.0 and later (`hasConnectionLogin`); before, the form says that the server needs an update and keeps the rest.
- A password or key goes to the server and nowhere else: not into the keychain, a file or a log, and iOS is not asked to keep it.
- While it is saved the form is locked and cannot be swiped away: a refusal needs it. "Abbrechen" breaks the request off.
- "Schlüssel entfernen" first takes back a key just taken in the form; the one on the server stays. Only without such a one it goes, and the form says so.
- A folder nobody touched is not sent, also when the server has it in two spellings; its case can be corrected.
- The answer stands in every list at once; the library is read again behind it, in full (the copy has no revision any more).
- A connection that is gone already counts as deleted. A 401 signs the account out.

**The form** (`MatgateConnectionForm`): the fields of `ConnectionForm` as far as the server has them, plus databases, a website's address and "Sichtbar für" (only a new one, where both are
allowed). The kind of an existing one is fixed. With stored credentials the sign-in is only shown. A folder is chosen or typed; it goes with its last connection. Not here:
stored credentials, rights, tunnels, renaming a server's folder – that is the browser's.

**"Speichern auf"** (`NewConnection`): each place has a draft of its own, and leaving a form hands over what was changed in it – also the key, the keyboard
layout and a certificate's switch set by hand (a server's usual "nicht prüfen" for RDP never comes to this device). What only one place has waits there: the
folder (per server), the favourite, "Im Schlüsselbund speichern" as it was chosen. A key this device cannot use stays with the server, and the form says why.

**Ways in**: a long press and a swipe on a server's connection; "+" at the server's title and in its folders; "Speichern auf" in the form of every new
connection, once a server takes one. Without a server nothing is different.

**Demo and tests**: `DemoMatgate` (DEBUG) takes the changes of `MATGATE_DEMO` in memory (`MATGATE_EDIT_SLOW=1`: after eight seconds). `MatgateChangeTests` (on `MatgateStub`), UI `MatgateEditTests` (iPhone and iPad). Not run
against a real Matgate 0.103.0 yet.

## 21. Widgets

The extension `MatGateWidgets` (`info.schmoldt.matgate.widgets`, in the app group) has two: **"Verbindungen"** (medium, large: the favourites, then what was used last, then
the others by name) and **"Verbindung"** (small and on the lock screen: one connection, chosen in the widget; until then the first of the list).

- They read `widget.json` in the app group (`ConnectionBoard`), which the app writes when it has read its library and when it is left (`AppModel.shareWithWidgets`). In it are ids, names,
  kinds and the name of the server – never an address, a user or a password. They ask no server.
- A tap is `matgate://open?id=<ConnectionEntry.id>`. `AppModel.follow` opens the connection as if it were tapped in the list; an id this device does not have opens nothing. Files on their
  way in the window and a statement that runs in an own database are not broken off: then the tap only brings MatGate to the front. So it does when the connection is open already.
- `matgate-desk` stays the scheme of the desk sign-in.
- Tests: `WidgetTests`; `MATGATE_WIDGET_GALLERY=1` (DEBUG) shows the widgets in the app, UI `WidgetGalleryTests`.

## 22. Agents

Owner, 29.12.2026: can the app get at a computer with a MatGate agent? The agent is Matgate's own program on a PC, a Mac or a Linux computer: its screen, its files and terminals without RDP,
VNC or SSH. Matgate 0.107.0 opens them for apps; the app has no way of its own to an agent, and it does not install one.

**The API** (device token; Matgate `EndpointMapping.AppAgent.cs`)
- `GET /app/api/library?agents=1` lists them too (`protocol: "agent"`, the host may be empty). An older Matgate does not look at the question: it has none for the app, and nothing is said about it.
- `GET /app/api/agent/{id}`: `online`, `platform` (the agent's program: `win-x64`, `osx-arm64`, `linux-x64` …), `services` (`kind` screen/files/terminal, `id`, `title`, `watchOnly`) in the order they are offered; or
  `offline` (`notConnected`, `unreachable`). Matgate waits for the computer itself, so the app waits up to 40 s.
- `WS /app/api/agent/{id}/screen` and `/terminal?plugin=…`, files through `/app/api/files/{id}/…` (section 19).

**What opens** (`App/AgentOpening.swift`, `Shared/MatgateAgent.swift`)
- A tap asks first (the sign of the connection turns meanwhile; opening anything else breaks it off), then opens the first service. A session of that computer that runs is shown at once.
- The other services are a tap away: a line of its own in the phone's unfolded bar, symbols in the iPad's line (one menu where that is narrow), over the files at the
  bottom of the phone and in the iPad's bar. Several terminals are a menu.
  A long press on the connection offers them without the screen before.
- One sentence when nothing opens: not connected, not reached by the server, nothing offered, no files, no terminal.
- The session of the screen has the id of the connection, a terminal `…#<plugin>`: both run beside each other. The phone shows one page over the library at a time, so the session leaves the
  screen before the files come (`Covers.gone`) and goes on behind them.
- A window of its own on the iPad has no other services: they would open in the window behind it.
- Its form has a name, a folder, an address and a note; there is no sign-in. The app makes no agents.

**Its screen** (`MatgateScreen/AgentScreen.swift`; the wire is section 5's)
- Resolution, in the words of Matgate's page: "An Fenster anpassen" (`native`, the default: the computer keeps its size) or "Auflösung des PCs anpassen" (`auto`: it takes the size of the
  view at the scale chosen, follows when the device turns and gets its own size back at the end). A Mac with agent 0.29.9 or newer takes exactly that size, a Windows PC the nearest it has. Kept per
  computer on this device (`resolution.<id>`); every size goes out with `fitUser`. Not offered while only watching or with all monitors in one picture.
- With more than one monitor the display panel chooses one or all of them (`screen.config {monitor}`).
- Quality "Flüssig", "Mittel", "Sparsam". The pointer comes as a PNG. Ctrl+Alt+Del only for Windows.
- A Mac that does not let its agent use mouse and keyboard says so in `screen.ready` (`input: "blocked"`): the session tells the person which switch it is.
- `screen.ready` may come a second time (after `switching`: Windows changed to its sign-in).

**Demo and tests**: "Müller Werkstatt" (everything) and "Müller Kasse" (off) in the folder Kunden of the demo's Matgate. `AgentTests`, `AgentScreenTests` (MatRemote), UI `AgentUITests` and
`LayoutTests` 39 and 40. Live: `MATGATE_SERVER` + `MATGATE_TOKEN` + `MATGATE_LIVE_AGENT=<name>` run `AgentUITests/testLive` against a throwaway Matgate with the agent of Matgate's
`tests/agent-linux` (its folder "Freigabe" with `hallo.txt`, its terminal "Shell") – run on 29.12.2026 against 0.107.0 on iPhone and iPad.
