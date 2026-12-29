import AppIntents
import SwiftUI
import WidgetKit

/// The widgets of MatGate: the connections one needs often, and a single one chosen in the widget. They read what the app wrote (`ConnectionBoard`) and ask no server.
@main
struct MatGateWidgets: WidgetBundle {
    var body: some Widget {
        ConnectionsWidget()
        ConnectionWidget()
    }
}

struct BoardEntry: TimelineEntry {
    let date: Date
    let board: ConnectionBoard
}

/// The app has the timeline made anew whenever its connections changed.
struct BoardProvider: TimelineProvider {
    func placeholder(in context: Context) -> BoardEntry { BoardEntry(date: Date(), board: .sample) }

    func getSnapshot(in context: Context, completion: @escaping (BoardEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : BoardEntry(date: Date(), board: .read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<BoardEntry>) -> Void) {
        completion(Timeline(entries: [BoardEntry(date: Date(), board: .read())], policy: .never))
    }
}

struct ConnectionsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "info.schmoldt.matgate.connections", provider: BoardProvider()) { entry in
            ConnectionsWidgetView(board: entry.board)
                .containerBackground(Color(.systemBackground), for: .widget)
        }
        .configurationDisplayName("Connections")
        .description("Your favorites and the connections you used last.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

/// A connection to choose in the widget.
struct ConnectionChoice: AppEntity {
    let item: ConnectionBoard.Item

    var id: String { item.id }

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Connection")
    static var defaultQuery = ConnectionQuery()

    var displayRepresentation: DisplayRepresentation {
        guard let server = item.server else { return DisplayRepresentation(title: "\(item.name)") }
        return DisplayRepresentation(title: "\(item.name)", subtitle: "\(server)")
    }
}

struct ConnectionQuery: EntityStringQuery {
    private var all: [ConnectionChoice] { ConnectionBoard.read().items.map(ConnectionChoice.init) }

    func entities(for identifiers: [String]) async throws -> [ConnectionChoice] { all.filter { identifiers.contains($0.id) } }
    func entities(matching string: String) async throws -> [ConnectionChoice] { all.filter { $0.item.name.localizedStandardContains(string) } }
    func suggestedEntities() async throws -> [ConnectionChoice] { all }
}

struct ConnectionConfiguration: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Connection"
    static var description = IntentDescription("Opens one connection with a tap.")

    @Parameter(title: "Connection")
    var connection: ConnectionChoice?
}

struct ItemEntry: TimelineEntry {
    let date: Date
    let item: ConnectionBoard.Item?
}

struct ItemProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> ItemEntry { ItemEntry(date: Date(), item: ConnectionBoard.sample.items.first) }

    func snapshot(for configuration: ConnectionConfiguration, in context: Context) async -> ItemEntry {
        context.isPreview ? placeholder(in: context) : entry(configuration)
    }

    func timeline(for configuration: ConnectionConfiguration, in context: Context) async -> Timeline<ItemEntry> {
        Timeline(entries: [entry(configuration)], policy: .never)
    }

    /// The connection chosen, by its name of today; until one is chosen the first one.
    private func entry(_ configuration: ConnectionConfiguration) -> ItemEntry {
        let board = ConnectionBoard.read()
        guard let chosen = configuration.connection else { return ItemEntry(date: Date(), item: board.items.first) }
        return ItemEntry(date: Date(), item: board.items.first { $0.id == chosen.id })
    }
}

struct ConnectionWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "info.schmoldt.matgate.connection", intent: ConnectionConfiguration.self, provider: ItemProvider()) { entry in
            ConnectionWidgetView(item: entry.item)
                .containerBackground(Color(.systemBackground), for: .widget)
        }
        .configurationDisplayName("Connection")
        .description("Opens one connection with a tap.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular])
    }
}
