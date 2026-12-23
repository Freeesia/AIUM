import Foundation

// MARK: - Provider

public enum Provider: String, Codable, CaseIterable, Sendable {
    case githubCopilot
    case codex
    case claudeCode

    public var displayName: String {
        switch self {
        case .githubCopilot: return "GitHub Copilot"
        case .codex: return "OpenAI Codex"
        case .claudeCode: return "Claude Code"
        }
    }

    var iconAssetName: String {
        switch self {
        case .githubCopilot: return "GitHubCopilot"
        case .codex: return "OpenAI"
        case .claudeCode: return "Claude"
        }
    }
}

// MARK: - WindowKind

public enum WindowKind: String, Codable, Sendable {
    case monthly
    case daily
    case hourly
    case custom
}

// MARK: - PlanKind

public enum PlanKind: String, Codable, Sendable {
    case aiCredits
    case premiumRequests
    case codexFree
    case codexPro
    case unknown
}

// MARK: - UsageSnapshot

/// Normalized snapshot of a provider's usage at a point in time.
public struct UsageSnapshot: Codable, Identifiable, Sendable {
    public let provider: Provider
    public let accountId: String?
    /// Slot of the local account this usage belongs to, see `AccountKey`.
    /// Nil in caches written before several accounts were supported.
    public let accountSlot: String?
    public let displayName: String?
    public let planKind: PlanKind
    public let windowKind: WindowKind
    /// Number of units consumed in the current window.
    public let used: Double
    /// Total allowed units in the current window (0 = unknown).
    public let limit: Double
    /// Reset date/time for the current window.
    public let resetAt: Date?
    /// Human-readable unit label (e.g. "requests", "tokens").
    public let unit: String
    /// String describing where the data came from.
    public let source: String
    /// When this snapshot was fetched.
    public let fetchedAt: Date
    /// Non-nil when the last refresh failed. The usage fields keep the values
    /// from the last successful refresh, if there was one.
    public let errorMessage: String?
    /// Duration of the rate-limit window in minutes (nil for monthly).
    public let windowDurationMins: Int?
    /// Number of Codex usage reset credits currently available, when provided
    /// by the Codex backend. This is shared across the Codex usage windows.
    public let resetCredits: Double?

    // MARK: Computed

    public var id: String {
        [
            // Two local accounts can report the same account ID, such as
            // members of one ChatGPT workspace.
            accountKey.isLegacy ? provider.rawValue : accountKey.id,
            accountId ?? "default",
            planKind.rawValue,
            windowKind.rawValue,
            windowDurationMins.map { "\($0)m" } ?? "window",
            source,
        ].joined(separator: "-")
    }

    public var usedPercent: Double {
        guard limit > 0 else { return 0 }
        return min((used / limit) * 100, 100)
    }

    public var remainingPercent: Double {
        max(0, 100 - usedPercent)
    }

    /// True when a refresh failed before any usage was fetched.
    public var isUnavailable: Bool {
        errorMessage != nil && used == 0 && limit == 0
    }

    /// Localizes the provider-supplied unit at presentation time so persisted
    /// snapshots follow the user's current app language.
    public var localizedUnit: String {
        switch unit.lowercased() {
        case "ai credits", "ai credit":
            return String(localized: "AI credits")
        case "premium requests", "premium request":
            return String(localized: "premium requests")
        case "requests", "request":
            return String(localized: "requests")
        case "percent":
            return String(localized: "percent")
        default:
            return unit
        }
    }

    // MARK: Init

    public init(
        provider: Provider,
        accountId: String? = nil,
        accountSlot: String? = nil,
        displayName: String? = nil,
        planKind: PlanKind = .unknown,
        windowKind: WindowKind = .monthly,
        used: Double,
        limit: Double,
        resetAt: Date? = nil,
        unit: String = "requests",
        source: String,
        fetchedAt: Date = Date(),
        errorMessage: String? = nil,
        windowDurationMins: Int? = nil,
        resetCredits: Double? = nil
    ) {
        self.provider = provider
        self.accountId = accountId
        self.accountSlot = accountSlot
        self.displayName = displayName
        self.planKind = planKind
        self.windowKind = windowKind
        self.used = used
        self.limit = limit
        self.resetAt = resetAt
        self.unit = unit
        self.source = source
        self.fetchedAt = fetchedAt
        self.errorMessage = errorMessage
        self.windowDurationMins = windowDurationMins
        self.resetCredits = resetCredits
    }
}

// MARK: - Helpers

extension UsageSnapshot {
    /// Returns the highest-usage snapshot for a provider.
    /// A failure without usage is returned only when nothing else has usage.
    static func displaySnapshot(
        from snapshots: [UsageSnapshot],
        for provider: Provider
    ) -> UsageSnapshot? {
        let providerSnapshots = snapshots.filter { $0.provider == provider }
        let availableSnapshots = providerSnapshots.filter { !$0.isUnavailable }
        let candidates = availableSnapshots.isEmpty ? providerSnapshots : availableSnapshots

        return candidates.max { lhs, rhs in
            lhs.usedPercent < rhs.usedPercent
        }
    }

    /// Returns a placeholder snapshot used before data is fetched.
    static func placeholder(provider: Provider) -> UsageSnapshot {
        UsageSnapshot(
            provider: provider,
            used: 0,
            limit: 0,
            source: "placeholder"
        )
    }

    /// Returns an error snapshot.
    static func error(
        provider: Provider,
        accountId: String? = nil,
        displayName: String? = nil,
        planKind: PlanKind = .unknown,
        windowKind: WindowKind = .monthly,
        unit: String = "requests",
        source: String = "error",
        message: String
    ) -> UsageSnapshot {
        UsageSnapshot(
            provider: provider,
            accountId: accountId,
            displayName: displayName,
            planKind: planKind,
            windowKind: windowKind,
            used: 0,
            limit: 0,
            unit: unit,
            source: source,
            errorMessage: message
        )
    }

    /// Returns this snapshot with a failed refresh recorded on it.
    func failed(with message: String) -> UsageSnapshot {
        copy(accountSlot: accountSlot, errorMessage: message)
    }

    /// Returns this snapshot tagged with the local account it was fetched for.
    func assigned(to account: AccountKey) -> UsageSnapshot {
        copy(accountSlot: account.slot, errorMessage: errorMessage)
    }

    private func copy(accountSlot: String?, errorMessage: String?) -> UsageSnapshot {
        UsageSnapshot(
            provider: provider,
            accountId: accountId,
            accountSlot: accountSlot,
            displayName: displayName,
            planKind: planKind,
            windowKind: windowKind,
            used: used,
            limit: limit,
            resetAt: resetAt,
            unit: unit,
            source: source,
            fetchedAt: fetchedAt,
            errorMessage: errorMessage,
            windowDurationMins: windowDurationMins,
            resetCredits: resetCredits
        )
    }

    var isStale: Bool {
        Date().timeIntervalSince(fetchedAt) > 3600
    }
}
