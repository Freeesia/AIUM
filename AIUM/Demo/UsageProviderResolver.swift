import Foundation

// MARK: - Protocol

/// Resolves the accounts of a provider and their `UsageProvider` at runtime.
/// When demo mode is enabled, returns `DemoUsageProvider` instead of the
/// real network-backed providers.
@MainActor
protocol UsageProviderResolving {
    /// The signed-in accounts, in display order.
    func accounts(for provider: Provider) async throws -> [AccountKey]
    func usageProvider(for account: AccountKey) -> any UsageProvider
}

// MARK: - App Resolver

/// Production resolver that checks `DemoModeStore` on every resolution.
final class AppUsageProviderResolver: UsageProviderResolving {
    private let demoModeStore: DemoModeStore
    private let registry: AccountRegistry

    init(
        demoModeStore: DemoModeStore = DemoModeStore(),
        registry: AccountRegistry? = nil
    ) {
        self.demoModeStore = demoModeStore
        self.registry = registry ?? .shared
    }

    func accounts(for provider: Provider) async throws -> [AccountKey] {
        demoModeStore.isEnabled
            ? [AccountKey(provider: provider)]
            : try registry.signedInAccounts(for: provider)
    }

    func usageProvider(for account: AccountKey) -> any UsageProvider {
        demoModeStore.isEnabled
            ? DemoUsageProvider(provider: account.provider)
            : registry.usageProvider(for: account)
    }
}
