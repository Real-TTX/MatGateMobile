import MatKit
import SwiftUI

/// The settings: the app at the top (logo, name, version – never a server), the Matgates, the screen, touch, keyboard, clipboard, certificates, the maker's
/// pages and the licences.
struct SettingsView: View {
    /// The pages of the maker (App Store Connect has the same addresses): there without an account and without a server.
    static let privacyPolicy = URL(string: "https://matthix.de/datenschutz#matgate-app")!
    static let help = URL(string: "https://matthix.de/app-support#matgate")!
    static let imprint = URL(string: "https://matthix.de/impressum")!

    @Environment(AppModel.self) private var model
    @AppStorage(Preferences.appearance) private var appearance = ""
    @AppStorage(Preferences.safeArea) private var safeArea = true
    @AppStorage(Preferences.barPlacement) private var barPlacement = ""
    @AppStorage(Preferences.perfSize) private var perfSize = PerfSize.off.rawValue
    @AppStorage(Preferences.perfCorner) private var perfCorner = PerfCorner.topLeft.rawValue
    @AppStorage(Preferences.pointerMode) private var pointerMode = "auto"
    @AppStorage(Preferences.rightClick) private var rightClick = "both"
    @AppStorage(Preferences.holdRing) private var holdRing = true
    @AppStorage(Preferences.holdMs) private var holdMs = 550
    @AppStorage(Preferences.cmdKey) private var cmdKey = "ctrl"
    @AppStorage(Preferences.keyBarAlways) private var keyBarAlways = false
    @AppStorage(Preferences.keysAtKeyboard) private var keysAtKeyboard = true
    @AppStorage(Preferences.universalClipboard) private var universalClipboard = false

    var body: some View {
        Form {
            Section {
                MatAppHeader(logo: Image("Logo"), name: "MatGate", lines: [Self.version])
            }

            ServersSection()

            Section {
                Picker("Appearance", selection: $appearance) {
                    ForEach(AppAppearance.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
                }
                .accessibilityIdentifier("appearance")
                Picker("Session bar", selection: BarPlacement.binding($barPlacement)) {
                    ForEach(BarPlacement.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("barPlacement")
                Toggle("Keep to the safe area", isOn: $safeArea)
                    .accessibilityIdentifier("safeArea")
                Picker("Numbers in the picture", selection: $perfSize) {
                    ForEach(PerfSize.allCases, id: \.self) { size in
                        Text(size.title).tag(size.rawValue)
                    }
                }
                .accessibilityIdentifier("perfSize")
                if perfSize != PerfSize.off.rawValue {
                    Picker("Corner", selection: $perfCorner) {
                        ForEach(PerfCorner.allCases, id: \.self) { corner in
                            Text(corner.title).tag(corner.rawValue)
                        }
                    }
                    .accessibilityIdentifier("perfCorner")
                }
            } header: {
                Text("Screen")
            } footer: {
                Text("The safe area keeps the picture clear of the Dynamic Island and the round corners.")
            }

            Section {
                Picker("Pointer", selection: $pointerMode) {
                    Text("Automatic").tag("auto")
                    Text("Trackpad").tag("touchpad")
                    Text("Tap directly").tag("direct")
                }
                Picker("Right click", selection: $rightClick) {
                    Text("Two fingers or holding").tag("both")
                    Text("Two fingers").tag("two")
                    Text("Holding").tag("long")
                }
                Picker("Holding takes", selection: $holdMs) {
                    Text("Short (0.4 s)").tag(400)
                    Text("Normal (0.55 s)").tag(550)
                    Text("Long (0.85 s)").tag(850)
                }
                Toggle("Show a ring while holding", isOn: $holdRing)
            } header: {
                Text("Touch")
            } footer: {
                Text("Automatic: trackpad on the phone, tapping directly on the tablet.")
            }

            Section {
                Toggle("Keys above the keyboard", isOn: $keysAtKeyboard)
                    .accessibilityIdentifier("keysAtKeyboard")
                Toggle("Always show the terminal’s key bar", isOn: $keyBarAlways)
                    .accessibilityIdentifier("keyBarAlways")
                Picker("Command key", selection: $cmdKey) {
                    Text("Ctrl").tag("ctrl")
                    Text("Windows key").tag("win")
                }
            } header: {
                Text("Keyboard")
            } footer: {
                Text("With a hardware keyboard: ⌘C becomes Ctrl+C on the remote computer.")
            }

            Section {
                Toggle("Allow Universal Clipboard", isOn: $universalClipboard)
            } header: {
                Text("Clipboard")
            } footer: {
                Text("Copied text then also reaches your other Apple devices.")
            }

            Section {
                NavigationLink {
                    KnownHostsView()
                } label: {
                    LabeledContent("Trusted certificates") {
                        Text(verbatim: "\(model.knownHosts.all().count)")
                    }
                }
                .accessibilityIdentifier("knownHosts")
            } header: {
                Text("Certificates")
            }

            Section {
                Link("Privacy policy", destination: Self.privacyPolicy)
                    .accessibilityIdentifier("privacyPolicy")
                Link("Help and support", destination: Self.help)
                    .accessibilityIdentifier("help")
                Link("Imprint", destination: Self.imprint)
                    .accessibilityIdentifier("imprint")
                NavigationLink("Licences") {
                    LicencesView()
                }
                .accessibilityIdentifier("licences")
            } header: {
                Text("About")
            }
        }
        .gatePage()
        .navigationTitle("Settings")
        .settingsPage()
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return String(localized: "Version \(version) (\(build))")
    }
}

/// The certificates this device trusts (trust on first use): forget one, or all.
struct KnownHostsView: View {
    @Environment(AppModel.self) private var model
    @State private var entries: [(key: String, entry: KnownHosts.Entry)] = []
    /// Encrypted once, without a certificate trusted here (`KnownHosts.encryptedOnly`).
    @State private var encrypted: [String] = []
    @State private var askAll = false

    var body: some View {
        Group {
            if entries.isEmpty && encrypted.isEmpty {
                ContentUnavailableView {
                    Label("No trusted certificates yet", systemImage: "checkmark.shield")
                } description: {
                    Text("MatGate asks you about every new certificate.")
                }
            } else {
                List {
                    if !entries.isEmpty {
                        Section {
                            ForEach(entries, id: \.key) { item in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: item.key)
                                        .font(.headline)
                                    if !item.entry.subject.isEmpty {
                                        Text(verbatim: item.entry.subject)
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(verbatim: KnownHosts.display(key: item.key, sha256: item.entry.sha256))
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                    Text("Trusted \(item.entry.trustedAt.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .swipeActions { forget(item.key) }
                            }
                        } footer: {
                            Text("A forgotten certificate is shown and asked for again at the next connection.")
                        }
                    }
                    if !encrypted.isEmpty {
                        Section {
                            ForEach(encrypted, id: \.self) { key in
                                Text(verbatim: key)
                                    .accessibilityIdentifier("encryptedHost")
                                    .swipeActions { forget(key) }
                            }
                        } header: {
                            Text("Encrypted servers")
                        } footer: {
                            Text("MatGate warns you when one of them is no longer encrypted.")
                        }
                    }
                }
            }
        }
        .gatePage()
        .navigationTitle("Certificates")
        .settingsPage()
        .toolbar {
            if !entries.isEmpty || !encrypted.isEmpty {
                Button("Forget all") { askAll = true }
            }
        }
        .alert(Text("Forget every trusted certificate?"), isPresented: $askAll) {
            Button("Forget all", role: .destructive) {
                model.knownHosts.forgetAll()
                reload()
            }
            Button("Cancel", role: .cancel) {}
        }
        .onAppear(perform: reload)
    }

    private func forget(_ key: String) -> some View {
        Button {
            model.knownHosts.forget(key)
            reload()
        } label: {
            Label("Forget", systemImage: "trash")
        }
        .tint(.red)
    }

    private func reload() {
        entries = model.knownHosts.all()
        encrypted = model.knownHosts.encryptedOnly()
    }
}

/// Where the code comes from.
struct LicencesView: View {
    var body: some View {
        Form {
            Section {
                Text("The engines of MatGate (RDP and VNC) are Swift ports of Mat.Remote, the engine of the MatGate server (MIT licence, same maker). VNC's DES is the MatGate server's VncDes, written from the standard (FIPS 46-3).")
                Text("TLS, the network and the cryptography of the sign-ins are those of iOS. The terminal (SSH) uses SwiftNIO SSH (Apache 2.0, with RSA keys added by MatGate; its cryptography is that of iOS) and SwiftTerm (MIT).")
            } header: {
                Text("MatGate")
            }

            Section {
                Text(verbatim: """
                MIT License

                Copyright (c) 2026 Matthix

                Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

                The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

                THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
                """)
                .font(.footnote.monospaced())
            } header: {
                Text(verbatim: "Mat.Remote (MatGate)")
            }

            if let notices = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt").flatMap({ try? String(contentsOf: $0, encoding: .utf8) }) {
                Section {
                    Text(verbatim: notices)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                } header: {
                    Text(verbatim: "SwiftTerm, SwiftNIO SSH")
                }
            }
        }
        .gatePage()
        .navigationTitle("Licences")
        .settingsPage()
    }
}
