import MatKit
import SwiftUI

/// The settings: the app at the top (logo, name, version – never a server), the Matgates, the screen, touch, keyboard, clipboard, certificates, licences.
struct SettingsView: View {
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
                Text("Session bar: over the picture, half transparent – or beside it, around the Dynamic Island, so it covers nothing. Without an island the picture gets a little smaller.")
                    + Text(verbatim: "\n\n")
                    + Text("On: the remote picture stays clear of the Dynamic Island, the rounded corners and the home indicator. Off: it fills the whole screen. With the resolution “This screen” the remote computer gets the size of the area used. Also in the display menu of a session.")
                    + Text(verbatim: "\n\n")
                    + Text("Numbers in the picture: the pictures shown a second on this device; a session on MatGate adds the frames sent, the latency and the data rate. Large shows the last minute as a graph.")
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
                Text("Automatic: a trackpad on a phone, tapping directly on a tablet. Each connection can choose its own in the session.")
            }

            Section {
                Toggle("Keys above the keyboard", isOn: $keysAtKeyboard)
                    .accessibilityIdentifier("keysAtKeyboard")
                Toggle("Always show the key bar", isOn: $keyBarAlways)
                    .accessibilityIdentifier("keyBarAlways")
                Picker("Command key", selection: $cmdKey) {
                    Text("Ctrl").tag("ctrl")
                    Text("Windows key").tag("win")
                }
            } header: {
                Text("Keyboard")
            } footer: {
                Text("Keys above the keyboard: Esc, Tab, Ctrl and the others in a desktop session – chosen in the session under Keys › Customize.")
                    + Text(verbatim: "\n\n")
                    + Text("Always show the key bar: the terminal's, with the keyboard right above it, without it at the bottom edge.")
                    + Text(verbatim: "\n\n")
                    + Text("With a hardware keyboard: ⌘C becomes Ctrl+C on the remote computer.")
            }

            Section {
                Toggle("Allow Universal Clipboard", isOn: $universalClipboard)
            } header: {
                Text("Clipboard")
            } footer: {
                Text("Text copied on the remote computer comes into the clipboard of this device; with Universal Clipboard also onto your other devices. MatGate reads the clipboard only when you paste.")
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
                NavigationLink("Licences") {
                    LicencesView()
                }
                .accessibilityIdentifier("licences")
            }
        }
        .matReadableWidth()
        .navigationTitle("Settings")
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
    @State private var askAll = false

    var body: some View {
        Group {
            if entries.isEmpty {
                ContentUnavailableView {
                    Label("No trusted certificates yet", systemImage: "checkmark.shield")
                } description: {
                    Text("When MatGate meets a certificate for the first time it shows it and asks you.")
                }
            } else {
                List {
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
                            .swipeActions {
                                Button {
                                    model.knownHosts.forget(item.key)
                                    reload()
                                } label: {
                                    Label("Forget", systemImage: "trash")
                                }
                                .tint(.red)
                            }
                        }
                    } footer: {
                        Text("A forgotten certificate is shown and asked for again at the next connection.")
                    }
                }
            }
        }
        .navigationTitle("Certificates")
        .toolbar {
            if !entries.isEmpty {
                Button("Forget all") { askAll = true }
            }
        }
        .confirmationDialog(Text("Forget every trusted certificate?"), isPresented: $askAll, titleVisibility: .visible) {
            Button("Forget all", role: .destructive) {
                model.knownHosts.forgetAll()
                reload()
            }
        }
        .onAppear(perform: reload)
    }

    private func reload() {
        entries = model.knownHosts.all()
    }
}

/// Where the code comes from.
struct LicencesView: View {
    var body: some View {
        Form {
            Section {
                Text("The engines of MatGate (RDP and VNC) are Swift ports of Mat.Remote, the engine of the MatGate server (MIT licence, same maker). VNC's DES is the MatGate server's VncDes, written from the standard (FIPS 46-3).")
                Text("TLS, the network and the cryptography of the sign-ins are those of iOS. The terminal (SSH) uses SwiftNIO SSH (Apache 2.0, its cryptography is CryptoKit of iOS) and SwiftTerm (MIT).")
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
        .matReadableWidth()
        .navigationTitle("Licences")
    }
}
