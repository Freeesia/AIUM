import Foundation

struct UsageRefreshResult {
    let previousSnapshots: [UsageSnapshot]
    let currentSnapshots: [UsageSnapshot]
    let errorMessage: String?
    let automaticIntervalMinutes: Int

    var isSuccess: Bool {
        errorMessage == nil
    }
}

@MainActor
final class UsageRefreshService {
    private let usageStore: UsageStore
    private let resolver: any UsageProviderResolving

    init(
        usageStore: UsageStore? = nil,
        resolver: (any UsageProviderResolving)? = nil
    ) {
        self.usageStore = usageStore ?? .shared
        self.resolver = resolver ?? AppUsageProviderResolver()
    }

    func refreshUsage() async -> UsageRefreshResult {
        let previousSnapshots = usageStore.snapshots
        var errors: [String] = []
        for provider in Provider.allCases {
            errors += await refreshProvider(provider)
        }

        let currentSnapshots = usageStore.snapshots
        let automaticIntervalMinutes = UsageRefreshSchedule.automaticIntervalMinutes(
            previous: previousSnapshots,
            current: currentSnapshots
        )
        UsageRefreshSchedule.storeAutomaticIntervalMinutes(automaticIntervalMinutes)

        return UsageRefreshResult(
            previousSnapshots: previousSnapshots,
            currentSnapshots: currentSnapshots,
            errorMessage: errors.isEmpty ? nil : errors.joined(separator: "\n"),
            automaticIntervalMinutes: automaticIntervalMinutes
        )
    }

    /// Refreshes every account of a provider and returns the error messages.
    private func refreshProvider(_ provider: Provider) async -> [String] {
        let cached = usageStore.accounts(for: provider)
        let signedIn: [AccountKey]
        do {
            signedIn = try await resolver.accounts(for: provider)
        } catch {
            let message = error.localizedDescription
            cached.forEach { usageStore.recordFailure(account: $0, message: message) }
            return cached.isEmpty ? [] : [message]
        }

        // Accounts that lost their credentials keep reporting that on their
        // cached usage until the user signs in again or removes them.
        let accounts = signedIn + cached.filter { !signedIn.contains($0) }
        var failures: [(account: AccountKey, message: String)] = []
        for account in accounts {
            if let message = await refresh(account) {
                failures.append((account, message))
            }
        }
        usageStore.arrange(accounts: accounts)

        guard accounts.count > 1 else { return failures.map(\.message) }
        let names = usageStore.snapshots.accountNames(for: provider)
        return failures.map { failure in
            let name = names[failure.account].map { " (\($0))" } ?? ""
            return "\(provider.displayName)\(name): \(failure.message)"
        }
    }

    private func refresh(_ account: AccountKey) async -> String? {
        do {
            let snapshots = try await resolver.usageProvider(for: account).fetchUsage()
            // The user may have signed out while the request was running.
            guard await isSignedIn(account) else { return nil }
            usageStore.replace(account: account, with: snapshots)
            return nil
        } catch {
            let message = error.localizedDescription
            let isSignedIn = await isSignedIn(account)
            if isSignedIn || !usageStore.snapshots(for: account).isEmpty {
                usageStore.recordFailure(account: account, message: message)
            }
            return message
        }
    }

    private func isSignedIn(_ account: AccountKey) async -> Bool {
        guard let accounts = try? await resolver.accounts(for: account.provider) else { return true }
        return accounts.contains(account)
    }
}
