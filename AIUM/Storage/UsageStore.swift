import Foundation
import WidgetKit

/// Persists and retrieves UsageSnapshots so that both the app and widgets
/// can share the latest cached data without performing network calls.
///
/// Uses an App Group container JSON file so the widget extension can read
/// the same data as the main app.
///
@MainActor
final class UsageStore: ObservableObject {
    // MARK: - Singleton

    static let shared = UsageStore()

    // MARK: - Configuration

    /// The App Group identifier shared between the app and the widget extension.
    /// This must match both entitlement files:
    /// - AIUM/AIUM.entitlements
    /// - AIUMWidget/AIUMWidget.entitlements
    nonisolated static let appGroupIdentifier = "group.com.studiofreesia.aium"

    private nonisolated static let snapshotsFilename = "usage_snapshots.json"

    /// Whether the configured App Group container is available at runtime.
    ///
    /// When this is false the app falls back to its own Documents directory,
    /// which is intentionally not visible to the widget extension.
    nonisolated static var isSharedContainerAvailable: Bool {
        sharedContainerURL() != nil
    }

    // MARK: - Published state

    @Published private(set) var snapshots: [UsageSnapshot] = []

    // MARK: - Private

    private let storeURL: URL?
    private let reloadWidgetTimelines: () -> Void

    private init() {
        if let sharedStoreURL = Self.sharedStoreURL() {
            storeURL = sharedStoreURL
        } else {
            // Fall back to app's Documents directory (widget won't see this).
            storeURL = Self.documentsStoreURL()
        }
        reloadWidgetTimelines = { WidgetCenter.shared.reloadAllTimelines() }
        load()
    }

    /// Creates an isolated store for unit tests without touching the App Group
    /// container or spending the widget reload budget.
    init(testingStoreURL: URL) {
        storeURL = testingStoreURL
        reloadWidgetTimelines = {}
        load()
    }

    // MARK: - Public API

    /// Saves or replaces the snapshot for the given provider+plan combination.
    func upsert(_ snapshot: UsageSnapshot) {
        if let idx = snapshots.firstIndex(where: { $0.id == snapshot.id }) {
            snapshots[idx] = snapshot
        } else {
            snapshots.append(snapshot)
        }
        persist()
    }

    /// Returns the latest snapshot for a provider, if any.
    func snapshot(for provider: Provider) -> UsageSnapshot? {
        snapshots.first { $0.provider == provider }
    }

    /// Returns all snapshots for a provider.
    func snapshots(for provider: Provider) -> [UsageSnapshot] {
        snapshots.filter { $0.provider == provider }
    }

    /// Returns all snapshots for one account.
    func snapshots(for account: AccountKey) -> [UsageSnapshot] {
        snapshots.filter { $0.accountKey == account }
    }

    /// Returns the accounts of a provider that have cached usage.
    func accounts(for provider: Provider) -> [AccountKey] {
        snapshots.accounts(for: provider)
    }

    /// Replaces all cached snapshots for one account, keeping its position. A
    /// snapshot that reports a failure keeps the cached usage for the same window.
    func replace(account: AccountKey, with newSnapshots: [UsageSnapshot]) {
        let cached = snapshots(for: account)
        let merged = newSnapshots.map { snapshot in
            let snapshot = snapshot.assigned(to: account)
            guard let message = snapshot.errorMessage,
                  let previous = cached.first(where: { $0.id == snapshot.id }) else { return snapshot }
            return previous.failed(with: message)
        }
        let index = snapshots.firstIndex { $0.accountKey == account } ?? snapshots.endIndex
        snapshots.removeAll { $0.accountKey == account }
        snapshots.insert(contentsOf: merged, at: index)
        persist()
    }

    /// Records a failed refresh on the account's cached usage.
    func recordFailure(account: AccountKey, message: String) {
        let cached = snapshots(for: account)
        replace(
            account: account,
            with: cached.isEmpty
                ? [.error(provider: account.provider, message: message)]
                : cached.map { $0.failed(with: message) }
        )
    }

    /// Sorts cached usage by the given account order. Widgets show the first
    /// account of a provider unless one is selected.
    func arrange(accounts: [AccountKey]) {
        let positions = Dictionary(uniqueKeysWithValues: accounts.enumerated().map { ($1, $0) })
        let indices = snapshots.indices.filter { positions[snapshots[$0].accountKey] != nil }
        let sorted = indices.sorted { lhs, rhs in
            let left = positions[snapshots[lhs].accountKey] ?? 0
            let right = positions[snapshots[rhs].accountKey] ?? 0
            return (left, lhs) < (right, rhs)
        }
        guard sorted != indices else { return }
        var arranged = snapshots
        for (target, source) in zip(indices, sorted) { arranged[target] = snapshots[source] }
        snapshots = arranged
        persist()
    }

    /// Clears cached snapshots for one account (e.g. on logout).
    func clear(account: AccountKey) {
        snapshots.removeAll { $0.accountKey == account }
        persist()
    }

    /// Clears cached snapshots for a provider.
    func clear(provider: Provider) {
        snapshots.removeAll { $0.provider == provider }
        persist()
    }

    // MARK: - Persistence

    private func load() {
        guard let url = storeURL,
              let data = try? Data(contentsOf: url)
        else { return }
        if let loaded = Self.decodeSnapshots(from: data) {
            snapshots = loaded
        }
    }

    /// Decodes snapshots, skipping entries that no longer decode (for example
    /// snapshots of the discontinued Codex Luna Reserve limit) so one stale
    /// entry does not discard the whole cache.
    nonisolated static func decodeSnapshots(from data: Data) -> [UsageSnapshot]? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([LossySnapshot].self, from: data))?.compactMap(\.snapshot)
    }

    private struct LossySnapshot: Decodable {
        let snapshot: UsageSnapshot?

        init(from decoder: Decoder) throws {
            snapshot = try? UsageSnapshot(from: decoder)
        }
    }

    private func persist() {
        guard let url = storeURL else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(snapshots) {
            do {
                try data.write(to: url, options: .atomicWrite)
                reloadWidgetTimelines()
            } catch {
                // Persist failures are intentionally ignored for now so usage
                // refreshes do not break the dashboard UI.
            }
        }
    }
}

// MARK: - Widget read-only access

extension UsageStore {
    nonisolated static func sharedContainerURL() -> URL? {
        FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupIdentifier
        )
    }

    private nonisolated static func sharedStoreURL() -> URL? {
        sharedContainerURL()?.appendingPathComponent(snapshotsFilename)
    }

    private nonisolated static func documentsStoreURL() -> URL? {
        FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent(snapshotsFilename)
    }

    /// Loads snapshots directly from the shared container without needing a
    /// live `UsageStore` instance. Intended for use by the widget extension's
    /// timeline provider.
    /// This method is nonisolated so it can be called from any context, including
    /// WidgetKit's TimelineProvider callbacks.
    nonisolated static func loadSnapshotsFromSharedContainer() -> [UsageSnapshot] {
        guard let url = sharedStoreURL() else { return [] }
        guard let data = try? Data(contentsOf: url) else { return [] }

        return decodeSnapshots(from: data) ?? []
    }
}
