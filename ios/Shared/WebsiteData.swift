import Foundation
import WebKit

/// What the web view keeps of each website of this device – cookies, stored data, the cache –: a store per connection, under its id, so that a sign-in stays and
/// no website sees another one's (as MatGate Desktop's folder per connection). It goes with the connection.
@MainActor
final class WebsiteData {
    /// The ids whose store is still to be deleted: the system does not delete one that is in use, and the app may end before.
    private var left: Set<UUID>
    private let defaults: UserDefaults?
    private let delete: @MainActor (UUID) async throws -> Void
    private var worker: Task<Void, Never>?
    private static let key = "websites.toDelete"

    init(defaults: UserDefaults?, delete: @escaping @MainActor (UUID) async throws -> Void = WebsiteData.deleteStore) {
        self.defaults = defaults
        self.delete = delete
        left = Set((defaults?.stringArray(forKey: Self.key) ?? []).compactMap(UUID.init))
    }

    var toDelete: Set<UUID> { left }

    func store(for connection: UUID) -> WKWebsiteDataStore {
        WKWebsiteDataStore(forIdentifier: connection)
    }

    /// The connection is gone, or is no website any more.
    func remove(_ connection: UUID) {
        left.insert(connection)
        keep()
        finish()
    }

    /// Deletes what is still to be deleted: now, and while a web view just closed holds it, a little later.
    func finish() {
        guard !left.isEmpty, worker == nil else { return }
        worker = Task { [weak self] in
            for pause in [0, 1, 2, 4, 8, 15, 30, 60] {
                if pause > 0 { try? await Task.sleep(nanoseconds: UInt64(pause) * 1_000_000_000) }
                guard let self else { return }
                for id in self.left {
                    do {
                        try await self.delete(id)
                        self.left.remove(id)
                        self.keep()
                    } catch {}
                }
                if self.left.isEmpty { break }
            }
            self?.worker = nil
        }
    }

    private struct StillThere: Error {}

    /// (The system may say it is done and write the store of a web view just closed once more.)
    static func deleteStore(_ connection: UUID) async throws {
        // WebKit has to be started first: without it the next line ends the app (SIGSEGV, iOS 27.2)
        _ = WKWebsiteDataStore.nonPersistent()
        try await WKWebsiteDataStore.remove(forIdentifier: connection)
        try await Task.sleep(nanoseconds: 2_000_000_000)
        if await WKWebsiteDataStore.allDataStoreIdentifiers.contains(connection) { throw StillThere() }
    }

    /// Everything the website left on this device.
    static func clear(_ store: WKWebsiteDataStore) async {
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }

    private func keep() {
        defaults?.set(left.map(\.uuidString), forKey: Self.key)
    }
}
