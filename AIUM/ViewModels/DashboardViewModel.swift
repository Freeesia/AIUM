import Foundation

struct DashboardAccount: Identifiable, Equatable {
    let key: AccountKey
    let name: String

    var id: AccountKey { key }
}

@MainActor
final class DashboardViewModel: ObservableObject {
    private static let codexResetCreditDetailsCacheDuration: TimeInterval = 60

    // MARK: - Published state

    @Published var snapshots: [UsageSnapshot] = []
    @Published private(set) var accounts: [Provider: [DashboardAccount]] = [:]
    @Published private(set) var isResettingCodexUsage = false
    @Published private(set) var codexResetError: String?
    @Published private(set) var codexResetOutcome: CodexUsageResetOutcome?
    @Published private(set) var codexResetCreditDetails: CodexResetCreditDetails?
    @Published private(set) var isLoadingCodexResetCreditDetails = false
    @Published private(set) var codexResetCreditDetailsError: String?
    @Published var isRefreshing = false
    @Published var lastError: String?
    @Published var activeRefreshIntervalMinutes = UsageRefreshSchedule.defaultAutomaticIntervalMinutes
    @Published var nextRefreshAt: Date?
    @Published var isDemoMode = false

    // MARK: - Dependencies

    private let usageStore: UsageStore
    private let refreshService: UsageRefreshService
    private let demoModeStore: DemoModeStore
    private let registry: AccountRegistry
    private let resetRequestStore: CodexResetRequestStore
    private let now: () -> Date
    private var codexResetCreditDetailsAccount: (key: AccountKey, accountId: String)?
    private var codexResetCreditDetailsFetchedAt: Date?
    private var codexResetCreditDetailsRequestID: UUID?
    private var periodicRefreshTask: Task<Void, Never>?
    private var periodicRefreshGeneration = 0
    private var automaticRefreshIntervalMinutes = UsageRefreshSchedule.storedAutomaticIntervalMinutes()

    // MARK: - Init

    init(
        usageStore: UsageStore? = nil,
        demoModeStore: DemoModeStore = DemoModeStore(),
        registry: AccountRegistry? = nil,
        resetRequestStore: CodexResetRequestStore? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        let resolvedUsageStore = usageStore ?? .shared
        self.usageStore = resolvedUsageStore
        self.demoModeStore = demoModeStore
        let resolvedRegistry = registry ?? .shared
        self.registry = resolvedRegistry
        self.resetRequestStore = resetRequestStore ?? CodexResetRequestStore()
        self.now = now
        self.refreshService = UsageRefreshService(
            usageStore: resolvedUsageStore,
            resolver: AppUsageProviderResolver(
                demoModeStore: demoModeStore,
                registry: resolvedRegistry
            )
        )
        loadFromStore()
    }

    deinit {
        periodicRefreshTask?.cancel()
    }

    // MARK: - Public

    func snapshots(for account: AccountKey) -> [UsageSnapshot] {
        snapshots.filter { $0.accountKey == account }
    }

    func codexResetCredits(for account: AccountKey) -> Int? {
        guard let snapshot = UsageSnapshot.displaySnapshot(from: snapshots(for: account), for: .codex),
              snapshot.errorMessage == nil,
              let value = snapshot.resetCredits,
              let count = Int(exactly: value), count > 0 else { return nil }
        return count
    }

    func prepareCodexUsageReset(for account: AccountKey) async -> CodexUsageResetConfirmation? {
        guard !isDemoMode, !demoModeStore.isEnabled,
              !isRefreshing, !isResettingCodexUsage,
              let remainingCount = codexResetCredits(for: account) else { return nil }
        let identity = await registry.codexUsageProvider(for: account).accountIdentity
        guard !isRefreshing, !isResettingCodexUsage else { return nil }
        guard let accountId = identity.accountId,
              snapshots(for: account).contains(where: { $0.accountId == accountId }) else {
            invalidateCodexResetCreditDetails()
            lastError = String(localized: "Refresh Codex usage before resetting it.")
            return nil
        }
        codexResetError = nil
        codexResetOutcome = nil
        if !ownsCodexResetCreditDetails(account, accountId: accountId) {
            invalidateCodexResetCreditDetails()
        }
        codexResetCreditDetailsError = nil
        codexResetCreditDetailsRequestID = nil
        isLoadingCodexResetCreditDetails = false
        return CodexUsageResetConfirmation(
            account: account,
            accountId: accountId,
            accountDisplayName: identity.profileName,
            remainingCount: remainingCount
        )
    }

    func loadCodexResetCreditDetails(for confirmation: CodexUsageResetConfirmation) async {
        guard !isDemoMode, !demoModeStore.isEnabled,
              !isLoadingCodexResetCreditDetails, !isResettingCodexUsage,
              codexResetOutcome == nil else { return }
        let requestID = UUID()
        codexResetCreditDetailsRequestID = requestID
        isLoadingCodexResetCreditDetails = true
        codexResetCreditDetailsError = nil
        defer {
            if codexResetCreditDetailsRequestID == requestID {
                isLoadingCodexResetCreditDetails = false
            }
        }

        let codexProvider = registry.codexUsageProvider(for: confirmation.account)
        let identity = await codexProvider.accountIdentity
        guard !Task.isCancelled, codexResetCreditDetailsRequestID == requestID else { return }
        guard identity.accountId == confirmation.accountId else {
            invalidateCodexResetCreditDetails()
            codexResetCreditDetailsError = CodexUsageResetError.accountChanged.localizedDescription
            return
        }
        if hasFreshCodexResetCreditDetails(for: confirmation) { return }

        do {
            let details = try await codexProvider.fetchResetCreditDetails(accountId: confirmation.accountId)
            try Task.checkCancellation()
            guard codexResetCreditDetailsRequestID == requestID else { return }
            codexResetCreditDetails = details
            codexResetCreditDetailsAccount = (confirmation.account, confirmation.accountId)
            codexResetCreditDetailsFetchedAt = now()
        } catch {
            guard !Task.isCancelled, codexResetCreditDetailsRequestID == requestID else { return }
            if let error = error as? CodexUsageResetError {
                invalidateCodexResetCreditDetails()
                codexResetCreditDetailsError = error.localizedDescription
            } else {
                codexResetCreditDetailsError = String(localized: "Could not load reset expiration dates. Try again.")
            }
        }
    }

    func resetCodexUsage(_ confirmation: CodexUsageResetConfirmation) async {
        guard !isResettingCodexUsage, !isRefreshing, codexResetOutcome == nil,
              !isDemoMode, !demoModeStore.isEnabled else { return }
        isResettingCodexUsage = true
        codexResetError = nil
        lastError = nil
        invalidateCodexResetCreditDetails()
        defer { isResettingCodexUsage = false }

        let account = confirmation.account
        let codexProvider = registry.codexUsageProvider(for: account)
        let requestID = resetRequestStore.requestID(for: confirmation)
        do {
            let outcome = try await codexProvider.resetUsage(
                requestID: requestID,
                accountId: confirmation.accountId
            )
            resetRequestStore.clear(for: confirmation)
            codexResetOutcome = outcome

            // The old limits and credit count no longer describe the account.
            // A refresh failure must not turn a completed reset into a retry.
            usageStore.clear(account: account)
            loadFromStore()
            do {
                let snapshots = try await codexProvider.fetchUsage()
                usageStore.replace(account: account, with: snapshots)
                usageStore.arrange(accounts: registry.knownAccounts(for: .codex))
                loadFromStore()
            } catch {
                lastError = String(localized: "Could not refresh usage. Close this sheet and refresh the dashboard.")
            }
        } catch let error as CodexUsageResetError {
            codexResetError = error.localizedDescription
        } catch {
            codexResetError = String(localized: "Could not confirm the reset. Retry to check the same request without using an additional reset.")
        }
    }

    func refresh() {
        Task {
            await refreshNow(shouldReschedulePeriodicRefresh: true)
        }
    }

    func refreshIfNeeded() {
        guard !isRefreshing else { return }
        let hasUnfetchedAccount = accounts.values.joined().contains { snapshots(for: $0.key).isEmpty }
        guard snapshots.isEmpty || hasUnfetchedAccount || snapshots.contains(where: \.isStale) else { return }
        Task {
            await refreshNow(shouldReschedulePeriodicRefresh: true)
        }
    }

    func startPeriodicRefresh() {
        periodicRefreshGeneration += 1
        let generation = periodicRefreshGeneration
        periodicRefreshTask?.cancel()
        periodicRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let intervalMinutes = self?.prepareNextScheduledRefresh(generation: generation) else { return }

                do {
                    try await Task.sleep(nanoseconds: Self.nanoseconds(minutes: intervalMinutes))
                } catch {
                    break
                }

                guard !Task.isCancelled else { break }
                await self?.refreshNow(shouldReschedulePeriodicRefresh: false)
            }

            self?.clearNextScheduledRefresh(generation: generation)
        }
    }

    func restartPeriodicRefresh() {
        startPeriodicRefresh()
    }

    func stopPeriodicRefresh() {
        periodicRefreshGeneration += 1
        periodicRefreshTask?.cancel()
        periodicRefreshTask = nil
        nextRefreshAt = nil
    }

    /// Reloads which accounts are shown, for example after signing in or out.
    func reloadAccounts() {
        for provider in Provider.allCases {
            if isDemoMode {
                let names = usageStore.snapshots.accountNames(for: provider)
                accounts[provider] = usageStore.accounts(for: provider)
                    .map { DashboardAccount(key: $0, name: names[$0] ?? "") }
            } else {
                let names = registry.accountNames(for: provider)
                accounts[provider] = registry.knownAccounts(for: provider)
                    .map { DashboardAccount(key: $0, name: names[$0] ?? "") }
            }
        }
        if let owner = codexResetCreditDetailsAccount?.key,
           (try? registry.signedInAccounts(for: .codex))?.contains(owner) != true {
            invalidateCodexResetCreditDetails()
        }
    }

    /// Reads the current demo mode flag and applies any state changes needed.
    func reloadDemoMode() {
        let wasEnabled = isDemoMode
        let isEnabled = demoModeStore.isEnabled
        isDemoMode = isEnabled
        if wasEnabled != isEnabled { invalidateCodexResetCreditDetails() }

        if !wasEnabled && isEnabled {
            // Demo mode turned ON: populate store with demo snapshots
            let now = Date()
            for provider in Provider.allCases {
                usageStore.clear(provider: provider)
                usageStore.replace(
                    account: AccountKey(provider: provider),
                    with: DemoUsageDataFactory.snapshots(for: provider, now: now)
                )
            }
            loadFromStore()
        } else if wasEnabled && !isEnabled {
            // Demo mode turned OFF: clear the demo cache
            Provider.allCases.forEach(usageStore.clear(provider:))
            loadFromStore()
        }
    }

    // MARK: - Private

    private func ownsCodexResetCreditDetails(_ account: AccountKey, accountId: String) -> Bool {
        guard let owner = codexResetCreditDetailsAccount else { return false }
        return owner.key == account && owner.accountId == accountId
    }

    private func hasFreshCodexResetCreditDetails(for confirmation: CodexUsageResetConfirmation) -> Bool {
        guard ownsCodexResetCreditDetails(confirmation.account, accountId: confirmation.accountId),
              let details = codexResetCreditDetails,
              let fetchedAt = codexResetCreditDetailsFetchedAt else { return false }
        let currentDate = now()
        let age = currentDate.timeIntervalSince(fetchedAt)
        return age >= 0 && age < Self.codexResetCreditDetailsCacheDuration
            && details.credits.allSatisfy { credit in
                credit.expiresAt.map { $0 > currentDate } ?? true
            }
    }

    private func invalidateCodexResetCreditDetails() {
        codexResetCreditDetails = nil
        codexResetCreditDetailsAccount = nil
        codexResetCreditDetailsFetchedAt = nil
        codexResetCreditDetailsRequestID = nil
        codexResetCreditDetailsError = nil
        isLoadingCodexResetCreditDetails = false
    }

    private func loadFromStore() {
        snapshots = usageStore.snapshots
        reloadAccounts()
    }

    private func refreshNow(shouldReschedulePeriodicRefresh: Bool) async {
        guard !isRefreshing, !isResettingCodexUsage else { return }
        isRefreshing = true
        lastError = nil

        let result = await refreshService.refreshUsage()
        loadFromStore()
        automaticRefreshIntervalMinutes = result.automaticIntervalMinutes
        lastError = result.errorMessage
        isRefreshing = false

        if shouldReschedulePeriodicRefresh,
           currentRefreshSetting.isAutomatic,
           periodicRefreshTask != nil {
            restartPeriodicRefresh()
        }
    }

    private func prepareNextScheduledRefresh(generation: Int) -> Int? {
        guard generation == periodicRefreshGeneration else { return nil }
        let intervalMinutes = UsageRefreshSchedule.intervalMinutes(
            for: currentRefreshSetting,
            automaticIntervalMinutes: automaticRefreshIntervalMinutes
        )
        activeRefreshIntervalMinutes = intervalMinutes
        nextRefreshAt = Date().addingTimeInterval(TimeInterval(intervalMinutes * 60))
        return intervalMinutes
    }

    private func clearNextScheduledRefresh(generation: Int) {
        guard generation == periodicRefreshGeneration else { return }
        nextRefreshAt = nil
    }

    private var currentRefreshSetting: UsageRefreshSetting {
        UsageRefreshSchedule.refreshSetting()
    }

    private static func nanoseconds(minutes: Int) -> UInt64 {
        UInt64(minutes) * 60 * 1_000_000_000
    }
}
