import MatRemoteCore
import MatSSH
import SwiftUI
import XCTest
@testable import MatGate

/// The place of the bar comes from the safe area of the session's page (`SessionPage`, `BarStrip`), and that never from the bar: turned with the keyboard up, a
/// phone leaves the page for a moment less room than the bar with its card needs, and the app laid it out again and again without end (28.12.2026). The real
/// pages of a terminal and a desktop, in windows as large as the iPhones, with the notch (47 points) and the islands (59 and 62) – on an iPad too.
@MainActor
final class SessionPageTests: XCTestCase {
    /// A shell that is there and says nothing.
    private final class Shell: TerminalBackend, @unchecked Sendable {
        var onOutput: (@Sendable ([UInt8]) -> Void)?
        private let ended = AsyncStream<Void>.makeStream()
        func connect(host: SSHHost, columns: Int, rows: Int) async throws {}
        func run() async -> EndReason {
            for await _ in ended.stream {}
            return .userClosed
        }
        func send(_ bytes: [UInt8]) {}
        func resize(columns: Int, rows: Int) {}
        func close() { ended.continuation.finish() }
    }

    /// Counts how often the page is laid out, and takes one that never comes to rest off the screen: the test ends where the app did not.
    private final class Host: UIHostingController<SessionView> {
        var layouts = 0 { didSet { last = CACurrentMediaTime() } }
        private(set) var last = CACurrentMediaTime()
        var endless: Bool { layouts > 300 }
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            layouts += 1
            if endless { view.window?.rootViewController = nil }
        }
    }

    private struct Phone {
        let name: String
        let size: CGSize
        /// The island or the notch: above, and held across at both sides.
        let island: CGFloat
        /// The home indicator, held across.
        let across: CGFloat
    }

    private let phones = [
        Phone(name: "13 mini", size: CGSize(width: 375, height: 812), island: 50, across: 21),
        Phone(name: "14", size: CGSize(width: 390, height: 844), island: 47, across: 21),
        Phone(name: "14 Plus", size: CGSize(width: 428, height: 926), island: 47, across: 21),
        Phone(name: "16 Plus", size: CGSize(width: 430, height: 932), island: 59, across: 20),
        Phone(name: "18 Pro Max", size: CGSize(width: 440, height: 956), island: 62, across: 20),
    ]

    private var placement: Any?

    override func setUp() async throws {
        placement = UserDefaults.standard.object(forKey: Preferences.barPlacement)
        UserDefaults.standard.set(BarPlacement.beside.rawValue, forKey: Preferences.barPlacement)
    }

    override func tearDown() async throws { UserDefaults.standard.set(placement, forKey: Preferences.barPlacement) }

    func testATerminalsPageComesToRest() async throws { try await pages(.ssh) }
    func testADesktopsPageComesToRest() async throws { try await pages(.vnc) }

    /// Upright and across: without a keyboard, with one, and with what a turn leaves for a moment – the keyboard of the way the phone was held before, which
    /// covers all but a strip. (With 140 points free none of these phones came to rest; a little more or less, and those with a notch did, in the wrong place.)
    private func pages(_ kind: RemoteProtocol) async throws {
        for phone in phones {
            for unfolded in [false, true] {
                let across = CGSize(width: phone.size.height, height: phone.size.width)
                try await check(kind, "\(phone.name) upright", size: phone.size, unfolded: unfolded, insets: ([phone.size.height, 260, 200, phone.island + 140, 150] as [CGFloat]).map {
                    UIEdgeInsets(top: phone.island, left: 0, bottom: max(34, phone.size.height - $0), right: 0)
                })
                try await check(kind, "\(phone.name) across", size: across, unfolded: unfolded, insets: ([across.height, 200, 100] as [CGFloat]).map {
                    UIEdgeInsets(top: 0, left: phone.island, bottom: max(phone.across, across.height - $0), right: phone.island)
                })
            }
        }
    }

    private func check(_ kind: RemoteProtocol, _ name: String, size: CGSize, unfolded: Bool, insets: [UIEdgeInsets]) async throws {
        var connection = RemoteConnection()
        connection.name = "Werkstatt"
        connection.protocolKind = kind
        connection.host = "pc.local"
        let target = try XCTUnwrap(SessionTarget(.local(connection)))
        let manager = SessionManager(context: context(connection))
        let id = manager.open(target)
        defer { manager.close(id) }
        // the test says what the keyboard covers, not one of this device
        manager.terminal(id)?.keyboardShown = false

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        let host = Host(rootView: SessionView(session: try XCTUnwrap(manager.session(id)), manager: manager, onLibrary: {}))
        window.rootViewController = host
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        for insets in insets {
            let what = "\(name), \(Int(size.height - insets.top - insets.bottom)) points free, \(unfolded ? "unfolded" : "folded")"
            host.layouts = 0
            manager.terminal(id)?.controlsShown = unfolded
            manager.model(id)?.controlsShown = unfolded
            window.layoutIfNeeded()
            // whatever this device adds itself is taken off again
            let own = host.view.safeAreaInsets, added = host.additionalSafeAreaInsets
            host.additionalSafeAreaInsets = UIEdgeInsets(top: insets.top - own.top + added.top, left: insets.left - own.left + added.left,
                                                         bottom: insets.bottom - own.bottom + added.bottom, right: insets.right - own.right + added.right)
            // laid out no more for a moment: at rest (the bar unfolds with an animation of 0.3 s)
            let end = CACurrentMediaTime() + 5
            repeat { try await Task.sleep(nanoseconds: 20_000_000) } while !host.endless && CACurrentMediaTime() < end && CACurrentMediaTime() - host.last < 0.1
            guard !host.endless, CACurrentMediaTime() < end else { return XCTFail("\(what): it never comes to rest") }
            XCTAssertEqual(host.view.safeAreaInsets, insets, "\(what): the test's safe area")
            // beside the bar, and nowhere else (a busy Mac is quiet for a moment before SwiftUI has even begun: the right place has the same five seconds)
            let screen = try XCTUnwrap(self.screen(in: host.view), "\(what): the session")
            var frame = screen.convert(screen.bounds, to: host.view)
            while !host.endless, CACurrentMediaTime() < end, abs(frame.minY - insets.top) > 0.5 || (insets.left > 0 && frame.minX < insets.left - 0.5) {
                try await Task.sleep(nanoseconds: 20_000_000)
                frame = screen.convert(screen.bounds, to: host.view)
            }
            XCTAssertEqual(frame.minY, insets.top, accuracy: 0.5, "\(what): below the island")
            // (upright the bar is as wide as this device needs it, which may be wider than the phone of the test)
            if insets.left > 0 { XCTAssertGreaterThanOrEqual(frame.minX, insets.left - 0.5, "\(what): beside the island") }
        }
    }

    /// The view of the terminal or the desktop.
    private func screen(in view: UIView) -> UIView? {
        if view is TerminalContainer || view is SessionInputView { return view }
        for child in view.subviews {
            if let found = screen(in: child) { return found }
        }
        return nil
    }

    private func context(_ connection: RemoteConnection) -> SessionContext {
        var context = SessionContext(
            connection: { _ in connection },
            matgate: { _ in nil },
            vault: Vault(secrets: MemorySecrets([:])),
            knownHosts: KnownHosts(folder: FileManager.default.temporaryDirectory.appendingPathComponent("SessionPageTests-" + UUID().uuidString)),
            defaults: UserDefaults(suiteName: "SessionPageTests")!,
            clock: SystemSessionClock(),
            makeBackend: { DemoBackend(size: $0.size) },
            copyToDevice: { _, _ in },
            isDemo: { _ in true },
            savePointerMode: { _, _ in },
            signedOut: { _ in },
            screenSize: { CGSize(width: 430, height: 932) },
            networkIsExpensive: { false })
        context.makeTerminal = { _ in Shell() }
        return context
    }
}
