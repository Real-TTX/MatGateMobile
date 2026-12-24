import SwiftUI
import UIKit

/// Settings › Bildschirm "Erscheinungsbild": as the device, or always light or dark (this device, `Preferences.appearance`).
enum AppAppearance: String, CaseIterable {
    case system = "", light, dark

    var title: LocalizedStringKey {
        switch self {
        case .system: return "As the device"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var style: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }

    /// `MATGATE_APPEARANCE=dark|light` (DEBUG, the screenshots): whatever the simulator and the settings say.
    static var forced: AppAppearance? {
        #if DEBUG
        return ProcessInfo.processInfo.environment["MATGATE_APPEARANCE"].flatMap(AppAppearance.init)
        #else
        return nil
        #endif
    }
}

/// The appearance chosen, given to the WINDOW: everything in it follows – sheets, the session's full screen, menus, the keyboard. Not `preferredColorScheme`:
/// a page presented keeps the old one, and going back to "as the device" leaves the last one in place.
struct AppearanceModifier: ViewModifier {
    @AppStorage(Preferences.appearance) private var chosen = ""

    func body(content: Content) -> some View {
        content.background(WindowStyle(style: (AppAppearance.forced ?? AppAppearance(rawValue: chosen) ?? .system).style))
    }

    private struct WindowStyle: UIViewRepresentable {
        let style: UIUserInterfaceStyle

        func makeUIView(context: Context) -> Probe { Probe() }

        func updateUIView(_ view: Probe, context: Context) {
            view.style = style
            view.apply()
        }

        final class Probe: UIView {
            var style = UIUserInterfaceStyle.unspecified

            override func didMoveToWindow() {
                super.didMoveToWindow()
                apply()
            }

            func apply() {
                guard let window, window.overrideUserInterfaceStyle != style else { return }
                window.overrideUserInterfaceStyle = style
            }
        }
    }
}
