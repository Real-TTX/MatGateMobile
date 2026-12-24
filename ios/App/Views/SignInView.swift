import MatKit
import SafariServices
import SwiftUI

/// The first start: on this device first (no server, no account), then a Matgate.
struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @State private var signIn = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 12) {
                        Image("Logo")
                            .resizable()
                            .frame(width: 88, height: 88)
                            .clipShape(RoundedRectangle(cornerRadius: 88 * 0.2237, style: .continuous))
                            .accessibilityHidden(true)
                        Text(verbatim: "MatGate")
                            .font(.largeTitle.bold())
                        Text("Your computers by RDP and VNC – straight in your network or VPN, or through your MatGate.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .listRowBackground(Color.clear)

                Section {
                    Button {
                        model.startLocal()
                    } label: {
                        Label("Start on this device", systemImage: "desktopcomputer")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .listRowBackground(MatTheme.gate)
                    .accessibilityIdentifier("startLocal")
                } footer: {
                    Text("No account and no server: your connections and passwords stay on this device.")
                }

                Section {
                    Button {
                        signIn = true
                    } label: {
                        Label("Add server", systemImage: "server.rack")
                    }
                    .accessibilityIdentifier("signInMatgate")
                } footer: {
                    Text("A MatGate or MatDesk gives you its connections and remote support.")
                }
            }
            .matReadableWidth()
            .sheet(isPresented: $signIn) {
                SignInView { signIn = false }
            }
        }
    }
}

/// "Server hinzufügen", and the sign-in at a server there is already (docs/MATGATE.md › 5): the address is asked what it is. A MatDesk opens its question in the
/// browser (`DeskSignIn`). A MatGate starts the device sign-in (client `matgate-ios`): the code is shown and Matgate's page opens in the app; the app waits until
/// the person allowed it there, then reads `me` and the library; a new server that offers remote support as well offers that sign-in last. The code step never
/// shows the address (it is on screenshots a person shares).
struct SignInView: View {
    @Environment(AppModel.self) private var model
    var server: URL?
    let onDone: () -> Void

    @State private var address = ""
    @State private var code: String?
    @State private var page: URL?
    @State private var busy = false
    @State private var error: String?
    @State private var showPage = false
    @State private var waiting: Task<Void, Never>?
    /// The connections are there; the server's remote support has a sign-in of its own.
    @State private var remote: ServerEntry?

    init(server: URL? = nil, onDone: @escaping () -> Void) {
        self.server = server
        self.onDone = onDone
    }

    var body: some View {
        NavigationStack {
            Form {
                if let remote {
                    remoteSection(remote)
                } else if let code {
                    codeSection(code)
                } else {
                    Section {
                        TextField("gate.example.com", text: $address)
                            .textContentType(.URL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.go)
                            .onSubmit(connect)
                            .accessibilityIdentifier("server")
                        Button(action: connect) {
                            HStack {
                                Text("Continue")
                                Spacer()
                                if busy { ProgressView() }
                            }
                        }
                        .disabled(busy || MatServer.normalize(address) == nil)
                        .accessibilityIdentifier("connect")
                    } header: {
                        Text("Address")
                    } footer: {
                        Text("You allow this device in the browser. The app never sees your password.")
                    }
                }

                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
            }
            .matReadableWidth()
            .navigationTitle(server == nil ? Text("Add server") : Text("Sign in"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if remote == nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            waiting?.cancel()
                            onDone()
                        }
                    }
                } else {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", action: onDone)
                            .accessibilityIdentifier("signInDone")
                    }
                }
            }
            .onAppear {
                if let server, address.isEmpty {
                    address = MatServer.display(server)
                }
            }
            .sheet(isPresented: $showPage) {
                if let page {
                    SafariView(url: page).ignoresSafeArea()
                }
            }
        }
    }

    private func codeSection(_ code: String) -> some View {
        Section {
            VStack(spacing: 10) {
                Text("Your code")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(verbatim: code)
                    .font(.system(size: 36, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
                    .accessibilityIdentifier("userCode")
                Text("Open MatGate, check that it shows this code and allow the device. The app goes on by itself.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                ProgressView()
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)

            Button {
                showPage = true
            } label: {
                Label("Open MatGate", systemImage: "safari")
            }
            .accessibilityIdentifier("openPage")

            Button("Cancel", role: .cancel) {
                waiting?.cancel()
                self.code = nil
            }
        }
    }

    /// The connections are there: the server's other half, for whoever wants it.
    private func remoteSection(_ server: ServerEntry) -> some View {
        Section {
            Label {
                Text("Your connections are there.")
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
            Button {
                signInRemote(server)
            } label: {
                HStack {
                    Text("Sign in for remote support")
                    Spacer()
                    if busy { ProgressView() }
                }
            }
            .disabled(busy)
            .accessibilityIdentifier("signInRemote")
        } footer: {
            Text("This server offers remote support as well.")
        }
    }

    private func signInRemote(_ server: ServerEntry) {
        busy = true
        error = nil
        waiting = Task {
            defer { busy = false }
            do {
                try await model.signInDesk(server)
                onDone()
            } catch is CancellationError {
            } catch DeskError.signInDeclined {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// What an address is besides a MatGate: nil when no desk server answers there.
    private static func deskInfo(_ server: URL) async -> DeskInfo? {
        guard let url = try? DeskAPI.normalize(server.absoluteString) else { return nil }
        return try? await DeskAPI(server: url).info()
    }

    private func connect() {
        guard let server = MatServer.normalize(address), !busy else { return }
        busy = true
        error = nil
        waiting?.cancel()
        let deviceName = UIDevice.current.name
        waiting = Task {
            defer { busy = false }
            do {
                let api = MatgateAPI(server: server, token: nil)
                async let asked = Self.deskInfo(server)
                async let answered = api.health()
                let desk = await asked
                if desk?.kind == "matdesk" {
                    // it may answer /health too, but it is no MatGate
                    _ = try? await answered
                    let known = model.servers.first { ServerEntry.sameAddress($0.serverUrl, server.absoluteString) }
                    try await model.signInDesk(known ?? ServerEntry(address: server.absoluteString))
                    onDone()
                    return
                }
                let health = try await answered
                let start = try await api.startSignIn(deviceName: deviceName)
                address = MatServer.display(server)
                code = start.userCode
                // only a web page (SFSafariViewController stops the app on any other scheme): the page of THIS Matgate, else its /app/device
                page = Self.page(start.verificationUrl, server: server, code: start.userCode)
                busy = false
                #if DEBUG
                // the tests open the page themselves (a fresh simulator shows no browser)
                if ProcessInfo.processInfo.environment["MATGATE_NO_BROWSER"] != "1" { showPage = page != nil }
                #else
                showPage = page != nil
                #endif
                let token = try await api.waitForToken(start)
                showPage = false
                try await model.signedIn(server: server, token: token.token, accountName: token.accountName, version: health.version ?? "")
                if self.server == nil, desk != nil,
                   let added = model.servers.first(where: { ServerEntry.sameAddress($0.serverUrl, server.absoluteString) }), added.desk?.isSignedIn != true {
                    self.code = nil
                    remote = added
                } else {
                    onDone()
                }
            } catch is CancellationError {
                return
            } catch DeskError.signInDeclined {
                return
            } catch DeviceSignInError.expired {
                reset(String(localized: "The code expired. Please sign in again."))
            } catch MatgateError.server(let status, _) where status == 404 {
                reset(String(localized: "This MatGate cannot sign in a device with a code yet (it is too old for the app)."))
            } catch MatgateError.server(let status, let message) where status == 400 {
                reset(message.isEmpty ? String(localized: "The sign-in was refused or has expired. Please sign in again.") : message)
            } catch let failure as MatAPIError where failure.status == 400 {
                reset(String(localized: "The sign-in was refused or has expired. Please sign in again."))
            } catch {
                reset(error.localizedDescription)
            }
        }
    }

    /// The page where the person allows the device: the `verificationUrl` Matgate sent when it is an http(s) page on the Matgate's own host (a
    /// Matgate behind a proxy may name another scheme or port), else `<server>/app/device?code=` – never a page elsewhere, never another scheme.
    static func page(_ verificationUrl: String, server: URL, code: String) -> URL? {
        if let url = URL(string: verificationUrl), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
           let host = url.host?.lowercased(), host == server.host?.lowercased() {
            return url
        }

        var components = URLComponents(url: server.appendingPathComponent("app").appendingPathComponent("device"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "code", value: code)]
        guard let url = components?.url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            return nil
        }

        return url
    }

    private func reset(_ message: String) {
        showPage = false
        code = nil
        error = message
    }
}

/// Matgate's page inside the app: the app stays in front and goes on by itself once the device is allowed.
struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.preferredControlTintColor = UIColor(MatTheme.gateText)
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
