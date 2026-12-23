import WidgetKit
import SwiftUI
import AppIntents

// MARK: - Widget Configuration

enum AIUMWidgetProviderOption: String, AppEnum {
    case githubCopilot
    case codex
    case claudeCode

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Provider"

    static var caseDisplayRepresentations: [AIUMWidgetProviderOption: DisplayRepresentation] = [
        .githubCopilot: "GitHub Copilot",
        .codex: "OpenAI Codex",
        .claudeCode: "Claude Code",
    ]

    var provider: Provider {
        switch self {
        case .githubCopilot: .githubCopilot
        case .codex: .codex
        case .claudeCode: .claudeCode
        }
    }
}

struct AIUMWidgetConfigurationIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Usage Provider"
    static var description = IntentDescription("Choose the provider whose usage is shown.")

    @Parameter(title: "Provider", default: .githubCopilot)
    var provider: AIUMWidgetProviderOption

    @Parameter(title: "Account", optionsProvider: AIUMWidgetAccountOptions())
    var account: AIUMWidgetAccount?

    static var parameterSummary: some ParameterSummary {
        Summary("Provider: \(\.$provider)") {
            \.$account
        }
    }
}

struct AIUMMediumWidgetConfigurationIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Usage Providers"
    static var description = IntentDescription("Choose the two providers whose usage is shown side by side.")

    @Parameter(title: "Left Provider", default: .githubCopilot)
    var leadingProvider: AIUMWidgetProviderOption

    @Parameter(title: "Left Account", optionsProvider: AIUMWidgetLeadingAccountOptions())
    var leadingAccount: AIUMWidgetAccount?

    @Parameter(title: "Right Provider", default: .codex)
    var trailingProvider: AIUMWidgetProviderOption

    @Parameter(title: "Right Account", optionsProvider: AIUMWidgetTrailingAccountOptions())
    var trailingAccount: AIUMWidgetAccount?

    static var parameterSummary: some ParameterSummary {
        Summary("Left: \(\.$leadingProvider), Right: \(\.$trailingProvider)") {
            \.$leadingAccount
            \.$trailingAccount
        }
    }
}

// MARK: - Timeline Entry

struct AIUMWidgetEntry: TimelineEntry {
    let date: Date
    /// Cached usage of the one account shown by this entry.
    let snapshots: [UsageSnapshot]
    let provider: Provider
    /// Set when the provider has several accounts and the shown one has to be named.
    var accountName: String?

    var displaySnapshot: UsageSnapshot? {
        UsageSnapshot.displaySnapshot(from: snapshots, for: provider)
    }
}

extension AIUMWidgetEntry {
    /// Shows the selected account, or the provider's first account when none
    /// is selected or the selection belongs to another provider.
    init(date: Date, allSnapshots: [UsageSnapshot], provider: Provider, selection: AIUMWidgetAccount?) {
        let accounts = allSnapshots.accounts(for: provider)
        let selected = selection.flatMap { AccountKey(id: $0.id) }.flatMap { $0.provider == provider ? $0 : nil }
        let account = selected ?? accounts.first
        self.init(
            date: date,
            snapshots: allSnapshots.filter { $0.accountKey == account },
            provider: provider,
            accountName: accounts.count > 1
                ? account.flatMap { allSnapshots.accountNames(for: provider)[$0] }
                : nil
        )
    }
}

struct AIUMMediumWidgetEntry: TimelineEntry {
    let date: Date
    let leading: AIUMWidgetEntry
    let trailing: AIUMWidgetEntry
}

// MARK: - Timeline Providers

/// Shared by the small and Lock Screen widgets, which show one selected provider.
struct AIUMUsageWidgetProvider: AppIntentTimelineProvider {
    private static let refreshInterval: TimeInterval = 5 * 60

    func placeholder(in context: Context) -> AIUMWidgetEntry {
        Self.placeholderEntry
    }

    func snapshot(
        for configuration: AIUMWidgetConfigurationIntent,
        in context: Context
    ) async -> AIUMWidgetEntry {
        makeEntry(for: configuration)
    }

    func timeline(
        for configuration: AIUMWidgetConfigurationIntent,
        in context: Context
    ) async -> Timeline<AIUMWidgetEntry> {
        let entry = makeEntry(for: configuration)

        // Re-read cached snapshots every 5 minutes. WidgetKit may coalesce updates.
        let nextUpdate = entry.date.addingTimeInterval(Self.refreshInterval)
        return Timeline(entries: [entry], policy: .after(nextUpdate))
    }

    private func makeEntry(for configuration: AIUMWidgetConfigurationIntent) -> AIUMWidgetEntry {
        AIUMWidgetEntry(
            date: Date(),
            allSnapshots: UsageStore.loadSnapshotsFromSharedContainer(),
            provider: configuration.provider.provider,
            selection: configuration.account
        )
    }

    static let placeholderEntry = AIUMWidgetEntry(
        date: Date(),
        snapshots: [
            UsageSnapshot(
                provider: .githubCopilot,
                displayName: "octocat",
                planKind: .aiCredits,
                windowKind: .monthly,
                used: 600,
                limit: 1000,
                resetAt: Calendar.current.date(byAdding: .day, value: 12, to: Date()),
                unit: "AI credits",
                source: "placeholder"
            ),
            UsageSnapshot(
                provider: .codex,
                displayName: "user@example.com",
                planKind: .codexPro,
                windowKind: .custom,
                used: 72,
                limit: 100,
                resetAt: Calendar.current.date(byAdding: .hour, value: 2, to: Date()),
                unit: "percent",
                source: "placeholder",
                windowDurationMins: 5 * 60
            ),
            UsageSnapshot(
                provider: .codex,
                displayName: "user@example.com",
                planKind: .codexPro,
                windowKind: .custom,
                used: 42,
                limit: 100,
                resetAt: Calendar.current.date(byAdding: .day, value: 4, to: Date()),
                unit: "percent",
                source: "placeholder",
                windowDurationMins: 7 * 24 * 60
            ),
            UsageSnapshot(
                provider: .claudeCode,
                windowKind: .custom,
                used: 54,
                limit: 100,
                resetAt: Calendar.current.date(byAdding: .hour, value: 3, to: Date()),
                unit: "percent",
                source: "placeholder",
                windowDurationMins: 5 * 60
            ),
            UsageSnapshot(
                provider: .claudeCode,
                windowKind: .custom,
                used: 31,
                limit: 100,
                resetAt: Calendar.current.date(byAdding: .day, value: 5, to: Date()),
                unit: "percent",
                source: "placeholder",
                windowDurationMins: 7 * 24 * 60
            ),
        ],
        provider: .githubCopilot
    )
}

struct AIUMMediumWidgetProvider: AppIntentTimelineProvider {
    private static let refreshInterval: TimeInterval = 5 * 60

    func placeholder(in context: Context) -> AIUMMediumWidgetEntry {
        let placeholder = AIUMUsageWidgetProvider.placeholderEntry
        return AIUMMediumWidgetEntry(
            date: placeholder.date,
            leading: placeholder,
            trailing: AIUMWidgetEntry(date: placeholder.date, snapshots: placeholder.snapshots, provider: .codex)
        )
    }

    func snapshot(
        for configuration: AIUMMediumWidgetConfigurationIntent,
        in context: Context
    ) async -> AIUMMediumWidgetEntry {
        makeEntry(for: configuration)
    }

    func timeline(
        for configuration: AIUMMediumWidgetConfigurationIntent,
        in context: Context
    ) async -> Timeline<AIUMMediumWidgetEntry> {
        let entry = makeEntry(for: configuration)
        // Re-read cached snapshots every 5 minutes. WidgetKit may coalesce updates.
        let nextUpdate = entry.date.addingTimeInterval(Self.refreshInterval)
        return Timeline(entries: [entry], policy: .after(nextUpdate))
    }

    private func makeEntry(for configuration: AIUMMediumWidgetConfigurationIntent) -> AIUMMediumWidgetEntry {
        let now = Date()
        let snapshots = UsageStore.loadSnapshotsFromSharedContainer()
        return AIUMMediumWidgetEntry(
            date: now,
            leading: AIUMWidgetEntry(
                date: now,
                allSnapshots: snapshots,
                provider: configuration.leadingProvider.provider,
                selection: configuration.leadingAccount
            ),
            trailing: AIUMWidgetEntry(
                date: now,
                allSnapshots: snapshots,
                provider: configuration.trailingProvider.provider,
                selection: configuration.trailingAccount
            )
        )
    }
}

// MARK: - Small Widget (selected provider)

struct AIUMSmallWidget: Widget {
    static let kind = "AIUMSmallWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: Self.kind,
            intent: AIUMWidgetConfigurationIntent.self,
            provider: AIUMUsageWidgetProvider()
        ) { entry in
            AIUMSmallWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("AIUM — Usage")
        .description("Shows usage for your selected provider at a glance.")
        .supportedFamilies([.systemSmall])
        .contentMarginsDisabled()
    }
}

// MARK: - Lock Screen Widget (configurable provider)

struct AIUMLockScreenWidget: Widget {
    static let kind = "AIUMLockScreenUsageWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: Self.kind,
            intent: AIUMWidgetConfigurationIntent.self,
            provider: AIUMUsageWidgetProvider()
        ) { entry in
            AIUMConfigurableWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("AIUM — Lock Screen Usage")
        .description("Shows usage for your selected provider, with rings for Codex and Claude Code limits.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular])
        .promptsForUserConfiguration()
    }
}

// MARK: - Medium Widget (two selected providers)

struct AIUMMediumWidget: Widget {
    static let kind = "AIUMMediumWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: Self.kind,
            intent: AIUMMediumWidgetConfigurationIntent.self,
            provider: AIUMMediumWidgetProvider()
        ) { entry in
            AIUMMediumWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("AIUM — Usage Comparison")
        .description("Shows usage for two selected providers side by side.")
        .supportedFamilies([.systemMedium])
        .contentMarginsDisabled()
    }
}
