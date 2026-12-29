import MatKit
import SwiftUI
import UIKit

/// Opens the place for a new connection from inside a session (the phone: back to Home while the session keeps running); nil where the library stands beside it.
private struct NewConnectionKey: EnvironmentKey {
    static let defaultValue: (@MainActor () -> Void)? = nil
}

extension EnvironmentValues {
    var goToNewConnection: (@MainActor () -> Void)? {
        get { self[NewConnectionKey.self] }
        set { self[NewConnectionKey.self] = newValue }
    }
}

/// The open sessions as cards with their picture, over a session: one tap on the number in the bar – as Matgate's page has them (owner, 24.12.2026: "die
/// Tab-Ansicht wie bei PWA … auch in der Mobile-App ähnlich handhaben").
struct OpenSessionsSheet: View {
    let manager: SessionManager
    let selected: String
    @Binding var open: Bool
    @Environment(\.goToNewConnection) private var goToNewConnection

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                SessionCards(manager: manager, selected: selected) { session in
                    open = false
                    manager.presented = session.id
                }
                if let goToNewConnection {
                    Button {
                        open = false
                        goToNewConnection()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "plus")
                                .font(.system(size: 16, weight: .semibold))
                                .frame(width: 32, height: 32)
                                .background(MatTheme.gate.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            Text("New connection")
                                .font(.body.weight(.medium))
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(MatTheme.gateText)
                        .padding(12)
                        .background(PageLook.card, in: RoundedRectangle(cornerRadius: SessionCard.radius, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("sessions.new")
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .background(PageLook.ground)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("Open")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: "\(manager.sessions.count)")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(MatTheme.gateText)
                .frame(minWidth: 28, minHeight: 28)
                .background(MatTheme.gate.opacity(0.14), in: Circle())
                .accessibilityHidden(true)
            Spacer(minLength: 0)
            Button {
                open = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .frame(width: 36, height: 36)
                    .background(PageLook.card, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Close"))
            .accessibilityIdentifier("sessions.close")
        }
        .padding(.leading, 20)
        .padding(.trailing, 12)
        .padding(.top, 16)
        .padding(.bottom, 8)
        .background(PageLook.ground)
    }
}

/// "Offen" on Home: the open sessions beside each other, each with its picture and since when, as on Matgate's page; a tap goes there, a long press ends it.
struct OpenNow: View {
    let manager: SessionManager
    @State private var closing: SessionManager.Session?

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 14) {
                ForEach(manager.sessions) { session in
                    OpenNowCard(session: session, manager: manager) {
                        if manager.terminal(session.id)?.phase == .live { closing = session } else { manager.close(session.id) }
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .disconnectQuestion($closing) { manager.close($0) }
    }
}

struct OpenNowCard: View {
    let session: SessionManager.Session
    let manager: SessionManager
    let end: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PageLook.radius, style: .continuous)
        Button {
            manager.presented = session.id
        } label: {
            VStack(spacing: 0) {
                SessionPicture(manager: manager, session: session)
                    .frame(height: 126)
                HStack(spacing: 12) {
                    ProtocolSign(kind: session.target.protocolKind, size: 34)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: session.target.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.primary)
                        Text("since \(session.opened.whenOpened)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    Circle()
                        .fill(manager.isLive(session.id) ? AnyShapeStyle(PageLook.live) : AnyShapeStyle(.tertiary))
                        .frame(width: 9, height: 9)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 13)
            }
            .frame(width: 264)
            .background(PageLook.card)
            .clipShape(shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Show", systemImage: "rectangle.inset.filled") { manager.presented = session.id }
            Button("Disconnect", systemImage: "xmark.circle", role: .destructive, action: end)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: session.target.name))
        .accessibilityValue(Text("since \(session.opened.whenOpened)"))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("session")
    }
}

private extension View {
    /// Asks before a running shell is ended.
    func disconnectQuestion(_ closing: Binding<SessionManager.Session?>, end: @escaping (String) -> Void) -> some View {
        alert(Text("Disconnect “\(closing.wrappedValue?.target.name ?? "")”?"),
              isPresented: Binding(get: { closing.wrappedValue != nil }, set: { if !$0 { closing.wrappedValue = nil } })) {
            Button("Disconnect", role: .destructive) { if let session = closing.wrappedValue { end(session.id) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Running commands are ended.")
        }
    }
}

/// Every open session as a card (the overview over a session, the tab Sitzungen).
struct SessionCards: View {
    let manager: SessionManager
    var selected: String?
    let show: (SessionManager.Session) -> Void
    /// The terminal whose x was tapped while its shell runs.
    @State private var closing: SessionManager.Session?

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 12) {
            ForEach(manager.sessions) { session in
                SessionCard(session: session, manager: manager, selected: session.id == selected) {
                    show(session)
                } end: {
                    if manager.terminal(session.id)?.phase == .live { closing = session } else { manager.closeAndStay(session.id) }
                }
            }
        }
        .disconnectQuestion($closing) { manager.closeAndStay($0) }
    }
}

/// An open session: its sign, its name and where it goes, its picture; the x ends it.
struct SessionCard: View {
    static let radius: CGFloat = 16

    @Environment(AppModel.self) private var model
    let session: SessionManager.Session
    let manager: SessionManager
    var selected = false
    let show: () -> Void
    let end: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        Button(action: show) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    ProtocolSign(kind: session.target.protocolKind, size: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: session.target.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(selected ? MatTheme.gateText : Color.primary)
                        Text(verbatim: place)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 10)
                .padding(.trailing, 42)
                .padding(.vertical, 4)
                .frame(minHeight: 52) // large letters need more
                SessionPicture(manager: manager, session: session)
                    .aspectRatio(16 / 10, contentMode: .fit)
            }
            .background(PageLook.card)
            .clipShape(shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: session.target.name))
        .accessibilityValue(Text(verbatim: place))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("session")
        .overlay {
            shape.strokeBorder(selected ? MatTheme.gateText : Color.primary.opacity(0.08), lineWidth: selected ? 2 : 0.5)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .topTrailing) {
            Button(action: end) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .background(Color(.tertiarySystemFill), in: Circle())
                    .frame(width: 42, height: 52)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Disconnect"))
            .accessibilityIdentifier("closeSession")
        }
    }

    /// "RDP · 192.168.1.20".
    private var place: String {
        if let id = session.target.deskId { return "Desk · " + DeskAPI.formatId(id) }
        let address = session.target.quick == true ? session.target.connectionID.flatMap(model.connection)?.address ?? ""
            : model.tree.allConnections.first { $0.entry.id == session.target.entryID }?.entry.address ?? ""
        return [session.target.protocolKind.label, address].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// The picture of an open session: a desktop's as it is, a terminal's lines – taken again every other second while somebody looks at it.
struct SessionPicture: View {
    let manager: SessionManager
    let session: SessionManager.Session
    @State private var picture: UIImage?

    var body: some View {
        Color(white: 0.06)
            .overlay(alignment: .top) {
                if let picture {
                    Image(uiImage: picture)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "ellipsis")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(Color.white.opacity(0.4))
                        .frame(maxHeight: .infinity)
                }
            }
            .clipped()
            .task(id: session.id) {
                while !Task.isCancelled {
                    if let fresh = await manager.picture(session.id) { picture = fresh }
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
    }
}

extension SessionManager {
    /// Its picture or its shell is there.
    func isLive(_ id: String) -> Bool {
        terminal(id)?.phase == .live || model(id)?.phase == .live
    }

    /// Ends a session chosen among the others: the one on screen makes room for its neighbour, only the last one leads back to the library.
    func closeAndStay(_ id: String) {
        if presented == id, let index = sessions.firstIndex(where: { $0.id == id }), sessions.count > 1 {
            presented = sessions[index + 1 < sessions.count ? index + 1 : index - 1].id
        }
        close(id)
    }

    /// A small picture of a session, nil while it has none.
    func picture(_ id: String) async -> UIImage? {
        if let terminal = terminal(id) { return terminal.picture() }
        guard let framebuffer = model(id)?.backend?.framebuffer else { return nil }
        return await Task.detached(priority: .utility) { () -> UIImage? in
            guard let image = RenderView.image(of: framebuffer) else { return nil }
            let scale = min(1, 900 / CGFloat(max(image.width, 1)))
            let size = CGSize(width: (CGFloat(image.width) * scale).rounded(), height: (CGFloat(image.height) * scale).rounded())
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            return UIGraphicsImageRenderer(size: size, format: format).image { context in
                context.cgContext.interpolationQuality = .medium
                UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
            }
        }.value
    }
}

extension TerminalModel {
    /// The lines the terminal shows; also while its view is in no window.
    func picture() -> UIImage? {
        guard let view = existingTerminalView, view.bounds.width > 20, view.bounds.height > 20 else { return nil }
        view.layer.displayIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        // some air around the lines: on a card they would start right at its edge
        let size = CGSize(width: view.bounds.width + 20, height: view.bounds.height + 20)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            view.nativeBackgroundColor.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            // it scrolls: its layer's coordinates start at the first line of the history
            context.cgContext.translateBy(x: 10 - view.bounds.minX, y: 10 - view.bounds.minY)
            view.layer.render(in: context.cgContext)
        }
    }
}
