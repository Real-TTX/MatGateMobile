import MatKit
import SwiftUI
import UIKit

/// The colours of the pages, as Matgate's own page has them: white cards on a grey with some green in it. Everything else is the look of iOS.
enum PageLook {
    /// Matgate's `--bg` in its light and its dark appearance.
    static let ground = Color(light: 0xE2E9E9, dark: 0x101616)
    static let card = Color(.secondarySystemGroupedBackground)
    /// The corners of a card: as the system rounds those of a `List`.
    static let radius: CGFloat = 26
    static let star = Color(light: 0xF0A30A, dark: 0xF5B93A)
    /// "Connected": the dot behind a name.
    static let live = Color(light: 0x12A06A, dark: 0x3FCB92)
}

extension View {
    /// A list or form as a page: the ground of the app behind it, and as wide as the page – its cards start where the large title and the search do, on an
    /// iPad too.
    func gatePage() -> some View {
        scrollContentBackground(.hidden)
            .background(PageLook.ground.ignoresSafeArea())
    }

    /// The field of a page, always there below its large title.
    func pageSearch(text: Binding<String>, isPresented: Binding<Bool>? = nil, prompt: LocalizedStringKey) -> some View {
        modifier(PageSearch(text: text, isPresented: isPresented, prompt: prompt))
    }

    /// The field of a level or of a database's tables: always there below the title on a phone – iOS hides it until the page is drawn down –, in the bar on a wide
    /// screen.
    func listSearch(text: Binding<String>, prompt: LocalizedStringKey) -> some View {
        modifier(ListSearch(text: text, prompt: prompt))
    }

    /// A page's own title: large below the bar on a phone, on a wide screen as large but IN the bar, beside its buttons – the line of its own took 52 points
    /// of an iPad that is only 820 high held across (owner, 25.12.2026: "iPad … fehlt viel Platz in der Höhe").
    func pageTitle() -> some View {
        modifier(PageTitle()).pageBar()
    }

    /// The bar of a form, a sheet or a page with a small title on the ground of the page. Since iOS 26 its buttons are glass that floats over the rows: scrolled, the
    /// field of a form lay right under "Abbrechen" and "Speichern" (user 26.12.2026: "buttons … übereinander").
    func solidBar() -> some View {
        toolbarBackground(PageLook.ground, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
    }

    /// A question whose answers stand below what is asked: as high as a page on an iPad. In the form sheet of iOS the answers were below its edge, and nothing
    /// said so (28.12.2026: "Nur diesmal" of a certificate, every button of a changed one). Before iOS 18 it is drawn up.
    @ViewBuilder
    func questionSheet() -> some View {
        if #available(iOS 18, *) { presentationSizing(.page) } else { self }
    }

    /// The same for a page with a large title (`PageBar`).
    func pageBar() -> some View {
        modifier(PageBar())
    }

    /// A page of the settings: a tab on the phone with a large title, a sheet on an iPad with a small one – there its button lay over the switches.
    func settingsPage() -> some View {
        modifier(SettingsPage()).pageBar()
    }

    /// The heading of a group in line with the edge of its card.
    func headingInsets() -> some View {
        listRowInsets(EdgeInsets(top: 10, leading: 4, bottom: 8, trailing: 4))
    }
}

private struct PageTitle: ViewModifier {
    @WideLayout private var wide

    func body(content: Content) -> some View {
        content.toolbarTitleDisplayMode(wide ? .inlineLarge : .large)
    }
}

/// The title of a sheet between two buttons: smaller before it is cut off – a small iPhone showed "Neue Verbin…" between "Abbrechen" and "Anlegen".
/// `.navigationTitle` stays beside it, for the way back and for VoiceOver.
struct FittingTitle: ToolbarContent {
    let title: Text

    var body: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            ViewThatFits(in: .horizontal) {
                title.font(.headline).lineLimit(1)
                title.font(.footnote.weight(.semibold)).lineLimit(1)
                title.font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.6)
            }
            .dynamicTypeSize(...DynamicTypeSize.large) // as iOS does with a small title
            .accessibilityAddTraits(.isHeader)
        }
    }
}

/// The title of a page and below it, small, who one is talking to: as high as the bar with any size of letters, the title smaller before it is cut off – in the
/// middle: a table's name differs at its end. VoiceOver reads it as one heading.
struct TwoLineTitle<Below: View>: View {
    let title: String
    @ViewBuilder let below: Below

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                Text(verbatim: title).font(.subheadline.weight(.semibold))
                Text(verbatim: title).font(.footnote.weight(.semibold))
                Text(verbatim: title).font(.footnote.weight(.semibold)).minimumScaleFactor(0.8)
            }
            HStack(spacing: 3) { below }
                .font(.caption2)
        }
        .lineLimit(1)
        .truncationMode(.middle)
        .dynamicTypeSize(...DynamicTypeSize.large) // as iOS does with a small title
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct SettingsPage: ViewModifier {
    @Environment(\.isSheet) private var isSheet

    func body(content: Content) -> some View {
        content.navigationBarTitleDisplayMode(isSheet ? .inline : .automatic)
    }
}

/// On the phone a ground that is always there would cover the large title: iOS's own edge there, a hard one – what scrolls ends at the bar (and at the field below
/// it). On a wide screen the title is in the bar, so the bar has its ground; and so has a sheet, whose title is small: it has a button in the bar.
private struct PageBar: ViewModifier {
    @WideLayout private var wide
    @Environment(\.isSheet) private var isSheet

    // one view for all: another one would begin the page anew when the window changes
    func body(content: Content) -> some View {
        let hasGround = wide || isSheet
        if #available(iOS 26.0, *) {
            content
                .scrollEdgeEffectStyle(hasGround ? .automatic : .hard, for: .top)
                .toolbarBackground(hasGround ? PageLook.ground : .clear, for: .navigationBar)
                .toolbarBackground(hasGround ? .visible : .automatic, for: .navigationBar)
        } else {
            content
        }
    }
}

private struct ListSearch: ViewModifier {
    let text: Binding<String>
    let prompt: LocalizedStringKey
    @WideLayout private var wide

    func body(content: Content) -> some View {
        content
            .searchable(text: text, placement: wide ? .automatic : .navigationBarDrawer(displayMode: .always), prompt: Text(prompt))
            .background(LargeTitle().frame(width: 0, height: 0))
    }
}

private struct PageSearch: ViewModifier {
    let text: Binding<String>
    let isPresented: Binding<Bool>?
    let prompt: LocalizedStringKey

    func body(content: Content) -> some View {
        let always = SearchFieldPlacement.navigationBarDrawer(displayMode: .always)
        Group {
            if let isPresented {
                content.searchable(text: text, isPresented: isPresented, placement: always, prompt: Text(prompt))
            } else {
                content.searchable(text: text, placement: always, prompt: Text(prompt))
            }
        }
        .background(LargeTitle().frame(width: 0, height: 0))
    }
}

/// A field that is always there starts the page with its title small (iOS 27.2, 24.12.2026): the bar is told to take the height it needs, once.
private struct LargeTitle: UIViewControllerRepresentable {
    final class Page: UIViewController {
        private var done = false

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            grow()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            grow()
            done = true
        }

        private func grow() {
            if !done { navigationController?.navigationBar.sizeToFit() }
        }
    }

    func makeUIViewController(context: Context) -> Page { Page() }
    func updateUIViewController(_ page: Page, context: Context) {}
}

/// Opens the page with all connections (the tab "Verbindungen"; the sidebar of an iPad).
private struct ShowConnectionsKey: EnvironmentKey {
    static let defaultValue: (@MainActor () -> Void)? = nil
}

extension EnvironmentValues {
    var showConnections: (@MainActor () -> Void)? {
        get { self[ShowConnectionsKey.self] }
        set { self[ShowConnectionsKey.self] = newValue }
    }
}

/// Pages that are a tab on the phone and a sheet on an iPad (the settings).
private struct IsSheetKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var isSheet: Bool {
        get { self[IsSheetKey.self] }
        set { self[IsSheetKey.self] = newValue }
    }
}

/// "Liste | Kacheln" at the right of a heading.
struct ListOrTiles: View {
    @Binding var tiles: Bool

    var body: some View {
        Picker(selection: $tiles.animation()) {
            Image(systemName: "list.bullet").accessibilityLabel(Text("Show as a list")).tag(false)
            Image(systemName: "square.grid.2x2").accessibilityLabel(Text("Show as tiles")).tag(true)
        } label: {
            EmptyView()
        }
        .pickerStyle(.segmented)
        .fixedSize()
        .accessibilityIdentifier("viewSwitch")
    }
}

/// The dot behind the name of a connection that is open.
struct LiveDot: View {
    var body: some View {
        Circle()
            .fill(PageLook.live)
            .frame(width: 8, height: 8)
            .accessibilityLabel(Text("Open"))
    }
}

extension Date {
    /// "Today, 10:14", "Yesterday", "Monday", "12 Dec" – as Matgate's page says when something was used.
    var whenUsed: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(self) { return String(localized: "Today") + ", " + clock }
        if calendar.isDateInYesterday(self) { return String(localized: "Yesterday") }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: self), to: calendar.startOfDay(for: Date())).day ?? 0
        return days < 7 ? formatted(.dateTime.weekday(.wide)) : formatted(.dateTime.day().month(.abbreviated))
    }

    /// "10:14", an older day as `whenUsed`.
    var whenOpened: String { Calendar.current.isDateInToday(self) ? clock : whenUsed }

    private var clock: String { formatted(date: .omitted, time: .shortened) }
}
