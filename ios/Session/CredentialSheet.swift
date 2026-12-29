import MatKit
import MatRemoteCore
import SwiftUI

/// What a server asks to sign in (`ScreenHost.credentials`): the user name, the password, the domain – what the request needs. "Passwort speichern"
/// only for an own connection (into the vault of this device); a login Matgate asks for goes to Matgate and nowhere else.
struct CredentialSheet: View {
    let prompt: SessionModel.CredentialPrompt
    let name: String
    let answer: (Credentials?) -> Void

    @State private var userName = ""
    @State private var password = ""
    @State private var domain = ""
    @State private var remember = false
    @FocusState private var focus: Field?

    private enum Field { case user, password, domain }

    private var request: CredentialRequest { prompt.request }

    private var unencrypted: some View {
        Text("The connection is not encrypted: others in the network can read the password.")
            .foregroundStyle(.orange)
            .accessibilityIdentifier("credentialUnencrypted")
    }

    /// Who asks is never the app itself, and another server than the one opened is said.
    private func asks(_ website: SessionModel.CredentialPrompt.Website) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if request.failed {
                Text("The sign-in was refused. Check the user name and password.")
                    .foregroundStyle(.red)
            }
            if let opened = website.opened {
                Text("“\(website.name)” asks for this sign-in, not “\(opened)”.")
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("credentialOtherWebsite")
            } else if !prompt.canRemember && !request.failed {
                Text("“\(website.name)” asks for this sign-in. This device does not keep it.")
            }
            if prompt.isUnencrypted { unencrypted }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if request.need.contains(.username) || !request.userName.isEmpty {
                        TextField("User name", text: $userName)
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focus, equals: .user)
                            .accessibilityIdentifier("credentialUser")
                    }
                    if request.need.contains(.password) {
                        SecureField("Password", text: $password)
                            .textContentType(.password)
                            .focused($focus, equals: .password)
                            .submitLabel(.go)
                            .onSubmit(send)
                            .accessibilityIdentifier("credentialPassword")
                    }
                    if request.need.contains(.domain) || !request.domain.isEmpty {
                        TextField("Domain", text: $domain)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focus, equals: .domain)
                            .accessibilityIdentifier("credentialDomain")
                    }
                } header: {
                    Text(verbatim: name)
                } footer: {
                    if prompt.isDesk {
                        if request.failed {
                            Text("The password was wrong. Try again – after three failed tries the other computer locks for 30 seconds.")
                                .foregroundStyle(.red)
                        } else {
                            Text("The password QuickDesk or MatDesk shows at the other computer.")
                        }
                    } else if let website = prompt.website {
                        asks(website)
                    } else if request.failed {
                        Text("The sign-in was refused. Check the user name and password.")
                            .foregroundStyle(.red)
                    } else if !prompt.canRemember {
                        Text("MatGate asks for this sign-in. This device does not keep it.")
                    } else if prompt.isUnencrypted {
                        unencrypted
                    }
                }
                if prompt.canRemember && request.need.contains(.password) {
                    Section {
                        Toggle("Save password", isOn: $remember)
                            .accessibilityIdentifier("credentialRemember")
                    } footer: {
                        Text("In the keychain of this device; it never leaves it.")
                    }
                }
            }
            .navigationTitle("Sign in")
            .navigationBarTitleDisplayMode(.inline)
            .solidBar()
            .toolbar {
                FittingTitle(title: Text("Sign in"))
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { answer(nil) }
                        .accessibilityIdentifier("credentialCancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sign in", action: send)
                        .disabled(!canSend)
                        .accessibilityIdentifier("credentialSend")
                }
            }
            .gatePage()
        }
        .onAppear {
            userName = request.userName
            domain = request.domain
            focus = request.need.contains(.username) && request.userName.isEmpty ? .user : .password
        }
        .tint(MatTheme.gateText)
    }

    private var canSend: Bool {
        if request.need.contains(.password) && password.isEmpty && !prompt.allowsEmptyPassword { return false }
        return !prompt.allowsEmptyPassword || !userName.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func send() {
        guard canSend else { return }
        answer(Credentials(userName: userName.trimmingCharacters(in: .whitespaces), password: password,
                           domain: domain.trimmingCharacters(in: .whitespaces), remember: prompt.canRemember && remember))
    }
}

/// A database server without encryption: what others in the network could read, before anything is sent. "Abbrechen" first.
struct UnencryptedSheet: View {
    let prompt: OwnDatabase.UnencryptedPrompt
    let answer: (Bool) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Label {
                            Text("No encryption")
                                .font(.headline)
                        } icon: {
                            Image(systemName: "lock.slash.fill")
                                .foregroundStyle(.orange)
                        }
                        Group {
                            if prompt.request.exposure == .password {
                                Text("Others in the network can read your password, your statements and the data.")
                            } else {
                                Text("Others in the network can read your statements and the data, but not your password.")
                            }
                        }
                        .accessibilityIdentifier("unencryptedExposure")
                        if prompt.wasEncrypted {
                            Text("This server was encrypted before. Someone could be listening in.")
                                .foregroundStyle(.red)
                                .accessibilityIdentifier("unencryptedBefore")
                        }
                    }
                    .padding(.vertical, 4)
                } footer: {
                    Text(verbatim: KnownHosts.key(host: prompt.request.host, port: prompt.request.port))
                }

                Section {
                    Button(role: .cancel) {
                        answer(false)
                    } label: {
                        Text("Cancel")
                            .frame(maxWidth: .infinity)
                            .fontWeight(.semibold)
                    }
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                    .accessibilityIdentifier("unencryptedCancel")
                    Button {
                        answer(true)
                    } label: {
                        Text("Connect anyway")
                            .frame(maxWidth: .infinity)
                    }
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                    .accessibilityIdentifier("unencryptedAllow")
                }
            }
            .navigationTitle(Text("Warning"))
            .navigationBarTitleDisplayMode(.inline)
            .solidBar()
            .gatePage()
        }
        .interactiveDismissDisabled(prompt.wasEncrypted)
        .tint(MatTheme.gateText)
    }
}

/// A certificate this device does not know (trust on first use: "Vertrauen", "Nur diesmal", "Abbrechen"), or – a blocking red warning – another one
/// than the one trusted before at this address: someone may be in between. "Abbrechen" first.
struct CertificateSheet: View {
    let prompt: SessionModel.CertificatePrompt
    let answer: (SessionModel.CertificateAnswer) -> Void

    private var certificate: CertificateInfo { prompt.certificate }

    private var changed: Bool {
        if case .changed = prompt.kind { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Label {
                            Group {
                                if changed {
                                    Text("The certificate has changed")
                                } else {
                                    Text("Unknown certificate")
                                }
                            }
                            .font(.headline)
                        } icon: {
                            Image(systemName: changed ? "exclamationmark.octagon.fill" : "lock.trianglebadge.exclamationmark")
                                .foregroundStyle(changed ? .red : .orange)
                        }
                        if changed {
                            Text("This computer’s certificate has changed. Someone could be listening in. Only go on if you know why.")
                                .foregroundStyle(.red)
                        } else if certificate.systemTrusted {
                            Text("You are connecting to this computer for the first time.")
                        } else {
                            Text("Trust this computer only if the fingerprint is right.")
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Certificate") {
                    row("Address", KnownHosts.key(host: certificate.host, port: certificate.port))
                    if !certificate.subject.isEmpty { row("Issued to", certificate.subject) }
                    if !certificate.issuer.isEmpty { row("Issued by", certificate.issuer) }
                    row("SHA-256", KnownHosts.display(certificate.sha256), monospaced: true)
                    if case .changed(let previous) = prompt.kind {
                        row("Trusted before", KnownHosts.display(previous), monospaced: true)
                    }
                }

                Section {
                    Button(role: .cancel) {
                        answer(.cancel)
                    } label: {
                        Text("Cancel")
                            .frame(maxWidth: .infinity)
                            .fontWeight(.semibold)
                    }
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                    .accessibilityIdentifier("certificateCancel")
                    if changed {
                        Button(role: .destructive) {
                            answer(.trust)
                        } label: {
                            Text("Trust the new certificate")
                                .frame(maxWidth: .infinity)
                        }
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                        .accessibilityIdentifier("certificateTrustNew")
                    } else {
                        Button {
                            answer(.trust)
                        } label: {
                            Text("Trust")
                                .frame(maxWidth: .infinity)
                        }
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                        .accessibilityIdentifier("certificateTrust")
                        Button {
                            answer(.once)
                        } label: {
                            Text("Only this time")
                                .frame(maxWidth: .infinity)
                        }
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                        .accessibilityIdentifier("certificateOnce")
                    }
                }
            }
            .navigationTitle(changed ? Text("Warning") : Text("Certificate"))
            .navigationBarTitleDisplayMode(.inline)
            .solidBar()
            .gatePage()
        }
        .questionSheet()
        .interactiveDismissDisabled(changed)
        .tint(changed ? .red : MatTheme.gateText)
    }

    private func row(_ title: LocalizedStringKey, _ value: String, monospaced: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(verbatim: value)
                .font(monospaced ? .footnote.monospaced() : .body)
                .textSelection(.enabled)
        }
    }
}
