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
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: SessionCard.radius, style: .continuous))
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
        .background(Color(.systemGroupedBackground))
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("Open sessions")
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
                    .background(Color(.secondarySystemGroupedBackground), in: Circle())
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
        .background(Color(.systemGroupedBackground))
    }
}

/// Every open session as a card (the overview over a session, the tab Sitzungen, Home – there `compact`).
struct SessionCards: View {
    let manager: SessionManager
    var selected: String?
    var compact = false
    let show: (SessionManager.Session) -> Void
    /// The terminal whose x was tapped while its shell runs.
    @State private var closing: SessionManager.Session?

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: compact ? 155 : 300), spacing: 12)], spacing: 12) {
            ForEach(manager.sessions) { session in
                SessionCard(session: session, manager: manager, selected: session.id == selected, compact: compact) {
                    show(session)
                } end: {
                    if manager.terminal(session.id)?.phase == .live { closing = session } else { manager.closeAndStay(session.id) }
                }
            }
        }
        .alert(Text("Disconnect “\(closing?.target.name ?? "")”?"), isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } })) {
            Button("Disconnect", role: .destructive) { if let closing { manager.closeAndStay(closing.id) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Running commands are ended.")
        }
    }
}

/// An open session: its sign, its name and where it goes, its picture; the x ends it.
struct SessionCard: View {
    static let radius: CGFloat = 16
    /// On Home, among the tiles of the connections.
    static let compactRadius: CGFloat = 26

    @Environment(AppModel.self) private var model
    let session: SessionManager.Session
    let manager: SessionManager
    var selected = false
    var compact = false
    let show: () -> Void
    let end: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: compact ? Self.compactRadius : Self.radius, style: .continuous)
        Button(action: show) {
            VStack(spacing: 0) {
                HStack(spacing: compact ? 8 : 10) {
                    ProtocolSign(kind: session.target.protocolKind, size: compact ? 24 : 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: session.target.name)
                            .font(compact ? .footnote.weight(.semibold) : .subheadline.weight(.semibold))
                            .foregroundStyle(selected ? MatTheme.gateText : Color.primary)
                        if !compact {
                            Text(verbatim: place)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.leading, compact ? 12 : 10)
                .padding(.trailing, 42)
                .frame(height: compact ? 46 : 52)
                SessionPicture(manager: manager, session: session)
                    .aspectRatio(16 / 10, contentMode: .fit)
            }
            .background(Color(.secondarySystemGroupedBackground))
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
                    .frame(width: compact ? 26 : 30, height: compact ? 26 : 30)
                    .background(Color(.tertiarySystemFill), in: Circle())
                    .frame(width: 42, height: compact ? 46 : 52)
                    .padding(.trailing, compact ? 3 : 0)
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
        let address = model.tree.allConnections.first { $0.entry.id == session.id }?.entry.address ?? ""
        return [session.target.protocolKind.label, address].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// The picture of an open session: a desktop's as it is, a terminal's lines – taken again every other second while somebody looks at it.
struct SessionPicture: View {
    let manager: SessionManager
    let session: SessionManager.Session
    @State private var picture: UIImage?

    var body: some View {
        Color(white: 0.07)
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
        return UIGraphicsImageRenderer(size: view.bounds.size, format: format).image { context in
            (view.backgroundColor ?? .black).setFill()
            context.fill(CGRect(origin: .zero, size: view.bounds.size))
            // it scrolls: its layer's coordinates start at the first line of the history
            context.cgContext.translateBy(x: -view.bounds.minX, y: -view.bounds.minY)
            view.layer.render(in: context.cgContext)
        }
    }
}
