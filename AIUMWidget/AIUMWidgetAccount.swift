import AppIntents

/// An account that can be selected in a widget's configuration.
struct AIUMWidgetAccount: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Account"
    static var defaultQuery = AIUMWidgetAccountQuery()

    /// `AccountKey.id`
    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }

    static func all(for option: AIUMWidgetProviderOption?) -> [AIUMWidgetAccount] {
        let snapshots = UsageStore.loadSnapshotsFromSharedContainer()
        let providers = option.map { [$0.provider] } ?? Provider.allCases
        return providers.flatMap { provider in
            let names = snapshots.accountNames(for: provider)
            return snapshots.accounts(for: provider).map {
                AIUMWidgetAccount(id: $0.id, name: names[$0] ?? provider.displayName)
            }
        }
    }
}

struct AIUMWidgetAccountQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [AIUMWidgetAccount] {
        let accounts = AIUMWidgetAccount.all(for: nil)
        return identifiers.map { id in
            // Keep the selection of a signed-out account. Dropping it would
            // silently show another account's usage instead.
            accounts.first { $0.id == id }
                ?? AIUMWidgetAccount(id: id, name: String(localized: "Not signed in"))
        }
    }

    func suggestedEntities() async throws -> [AIUMWidgetAccount] {
        AIUMWidgetAccount.all(for: nil)
    }
}

// Each account parameter lists only the accounts of the provider chosen next to
// it. The dependency names a concrete intent, so every parameter needs a type.

struct AIUMWidgetAccountOptions: DynamicOptionsProvider {
    @IntentParameterDependency<AIUMWidgetConfigurationIntent>(\.$provider)
    private var intent

    func results() async throws -> [AIUMWidgetAccount] {
        AIUMWidgetAccount.all(for: intent?.provider)
    }
}

struct AIUMWidgetLeadingAccountOptions: DynamicOptionsProvider {
    @IntentParameterDependency<AIUMMediumWidgetConfigurationIntent>(\.$leadingProvider)
    private var intent

    func results() async throws -> [AIUMWidgetAccount] {
        AIUMWidgetAccount.all(for: intent?.leadingProvider)
    }
}

struct AIUMWidgetTrailingAccountOptions: DynamicOptionsProvider {
    @IntentParameterDependency<AIUMMediumWidgetConfigurationIntent>(\.$trailingProvider)
    private var intent

    func results() async throws -> [AIUMWidgetAccount] {
        AIUMWidgetAccount.all(for: intent?.trailingProvider)
    }
}
