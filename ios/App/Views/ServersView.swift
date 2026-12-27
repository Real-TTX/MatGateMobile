import MatKit
import SwiftUI
import UIKit

/// The servers in the settings: one line each, whatever it offers – connections, remote support or both –, and "Server hinzufügen".
struct ServersSection: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false

    var body: some View {
        Section {
            ForEach(model.servers) { server in
                NavigationLink {
                    ServerView(id: server.id)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "server.rack")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(MatTheme.gate, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: server.name)
                            if server.isSignedIn {
                                Text(verbatim: server.people.isEmpty ? server.kind : server.people)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("Signed out")
                                    .font(.footnote)
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                }
                .accessibilityIdentifier("serverRow")
            }
            Button {
                adding = true
            } label: {
                Label("Add server", systemImage: "plus")
            }
            .accessibilityIdentifier("addServer")
            // on the button: a sheet of the section would be one for each of its rows
            .sheet(isPresented: $adding) {
                SignInView { adding = false }
                    .environment(model)
            }
        } header: {
            Text("Server")
        } footer: {
            Text("A MatGate or MatDesk gives you its connections and remote support.")
        }
    }
}

/// A server: its name and address, one sign-in for each thing it offers, its library; signing out and removing mean the whole server.
struct ServerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// Its address: the server stays the same while a part of it comes or goes.
    let id: String
    @State private var name = ""
    @State private var signIn = false
    @State private var busy = false
    @State private var problem: String?
    @State private var askSignOut = false
    @State private var askRemove = false

    private var server: ServerEntry? { model.servers.first { $0.id == id } }

    var body: some View {
        Form {
            if let server {
                Section("Name") {
                    TextField("Name", text: $name)
                        .onSubmit { rename() }
                }

                Section {
                    LabeledContent("Address") {
                        Text(verbatim: server.url.map(MatServer.display) ?? server.serverUrl)
                    }
                    LabeledContent("Server") {
                        Text(verbatim: server.kind)
                    }
                }

                Section {
                    if server.isMatgate {
                        part(Text("Connections"), signedIn: server.matgate?.isSignedIn == true,
                             person: [server.matgate?.displayName, server.matgate?.userName], id: "server.connections") { signIn = true }
                    }
                    if server.hasDesk {
                        part(Text("Remote support"), signedIn: server.desk?.isSignedIn == true,
                             person: [server.desk?.displayName, server.desk?.userName], id: "server.desk") { signInDesk(server) }
                    }
                    if let problem {
                        Text(verbatim: problem)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Sign-in")
                }

                if let account = server.matgate, account.isSignedIn {
                    library(account)
                }

                Section {
                    if server.isSignedIn {
                        Button("Sign out", role: .destructive) { askSignOut = true }
                            .accessibilityIdentifier("server.signOut")
                    }
                    Button("Remove server", role: .destructive) { askRemove = true }
                        .accessibilityIdentifier("server.remove")
                }
            }
        }
        .gatePage()
        .navigationTitle(Text(verbatim: server?.name ?? ""))
        .settingsPage()
        .onAppear { name = server?.name ?? "" }
        .onDisappear(perform: rename)
        .alert(Text("Sign out of this server?"), isPresented: $askSignOut) {
            Button("Sign out", role: .destructive) {
                if let server { Task { await model.signOut(server) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its connections disappear from this device until you sign in again.")
        }
        .alert(Text("Remove this server?"), isPresented: $askRemove) {
            Button("Remove server", role: .destructive) {
                guard let server else { return }
                Task {
                    await model.remove(server)
                    dismiss()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This device signs out and forgets the server.")
        }
        .sheet(isPresented: $signIn) {
            SignInView(server: server?.url) { signIn = false }
                .environment(model)
        }
    }

    /// One thing the server offers: who is signed in for it, or the button that does.
    @ViewBuilder
    private func part(_ title: Text, signedIn: Bool, person: [String?], id: String, signIn: @escaping () -> Void) -> some View {
        LabeledContent {
            if signedIn {
                Text(verbatim: person.compactMap { $0 }.first { !$0.isEmpty } ?? "✓")
            } else if busy {
                ProgressView()
            } else {
                Button("Sign in", action: signIn)
                    .buttonStyle(.borderless)
                    .fontWeight(.medium)
                    .accessibilityIdentifier(id + ".signIn")
            }
        } label: {
            title
        }
    }

    private func library(_ account: MatgateAccount) -> some View {
        Section {
            LabeledContent("Connections") {
                Text(verbatim: "\(model.matgateLibraries[account.id]?.connections.count ?? 0)")
            }
            if let fetched = account.libraryFetched {
                LabeledContent("Read") {
                    Text(fetched, format: .relative(presentation: .named))
                }
            }
            if let problem = model.problems[account.id] {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            Button {
                Task { await model.refresh(account.id) }
            } label: {
                HStack {
                    Text("Read the library again")
                    Spacer()
                    if model.refreshing.contains(account.id) { ProgressView() }
                }
            }
        } header: {
            Text("Library")
        }
    }

    private func rename() {
        guard let server, !name.trimmingCharacters(in: .whitespaces).isEmpty, name != server.name else { return }
        let name = name
        Task { await model.rename(server, to: name) }
    }

    private func signInDesk(_ server: ServerEntry) {
        busy = true
        problem = nil
        Task {
            defer { busy = false }
            do {
                try await model.signInDesk(server)
            } catch is CancellationError {
            } catch DeskError.signInDeclined {
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}
