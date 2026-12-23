import CryptoKit
import Foundation

/// The accounts signed in on this device and their usage providers.
///
/// The stored credentials are the only list of accounts, so an account exists
/// exactly as long as its credentials do. Share one registry per storage:
/// providers rotate refresh tokens, and each account must have a single auth
/// provider to serialize that.
@MainActor
final class AccountRegistry {
    static let shared = AccountRegistry()

    struct SignInResult: Equatable {
        let account: AccountKey
        /// The account was already signed in and working, so signing in only
        /// replaced its credentials.
        let wasAlreadyAdded: Bool
    }

    private let storage: CredentialStorage
    private let usageStore: UsageStore
    private let githubAPI: any GitHubAPIProviding
    private let defaults: UserDefaults
    private let makeCodexUsageProvider: (CodexAuthProvider) -> PrivateCodexUsageProvider

    private var githubAuth: [AccountKey: GitHubAuthProvider] = [:]
    private var codexAuth: [AccountKey: CodexAuthProvider] = [:]
    private var claudeCodeAuth: [AccountKey: ClaudeCodeAuthProvider] = [:]
    private var usageProviders: [AccountKey: any UsageProvider] = [:]

    init(
        storage: CredentialStorage = .keychain,
        usageStore: UsageStore? = nil,
        githubAPI: any GitHubAPIProviding = GitHubAPIClient(),
        defaults: UserDefaults = .standard,
        makeCodexUsageProvider: @escaping (CodexAuthProvider) -> PrivateCodexUsageProvider = {
            PrivateCodexUsageProvider(authProvider: $0)
        }
    ) {
        self.storage = storage
        self.usageStore = usageStore ?? .shared
        self.githubAPI = githubAPI
        self.defaults = defaults
        self.makeCodexUsageProvider = makeCodexUsageProvider
    }

    // MARK: - Accounts

    /// Accounts with stored credentials, oldest first.
    func signedInAccounts(for provider: Provider) throws -> [AccountKey] {
        try storage.itemNames().compactMap { AccountKey(provider: provider, credentialItemName: $0) }
    }

    /// Signed-in accounts, followed by accounts that lost their credentials
    /// (for example an expired GitHub session) but still have cached usage.
    func knownAccounts(for provider: Provider) -> [AccountKey] {
        let signedIn = (try? signedInAccounts(for: provider)) ?? []
        return signedIn + usageStore.accounts(for: provider).filter { !signedIn.contains($0) }
    }

    func accountNames(for provider: Provider) -> [AccountKey: String] {
        AccountNames.resolve(knownAccounts(for: provider).map { ($0, displayName(for: $0)) })
    }

    /// Whether the stored credentials can still be used or refreshed.
    func hasUsableCredentials(_ account: AccountKey) -> Bool {
        switch account.provider {
        case .githubCopilot: githubBundle(account)?.hasUsableCredentials() == true
        case .codex: codexBundle(account) != nil
        case .claudeCode: claudeCodeBundle(account) != nil
        }
    }

    /// Signs out of one account and removes its cached usage.
    func remove(_ account: AccountKey) async {
        switch account.provider {
        case .githubCopilot: await githubAuthProvider(for: account).logout()
        case .codex: await codexAuthProvider(for: account).logout()
        case .claudeCode: await claudeCodeAuthProvider(for: account).logout()
        }
        usageStore.clear(account: account)
    }

    /// Updates the cached profile names of Codex and Claude Code accounts.
    func refreshProfiles() async {
        for account in (try? signedInAccounts(for: .codex)) ?? [] {
            let auth = codexAuthProvider(for: account)
            guard let token = try? await auth.validAccessToken() else { continue }
            _ = await auth.refreshAccountProfile(accessToken: token)
        }
        for account in (try? signedInAccounts(for: .claudeCode)) ?? [] {
            let auth = claudeCodeAuthProvider(for: account)
            guard let token = try? await auth.validAccessToken() else { continue }
            _ = await auth.refreshAccountProfile(accessToken: token)
        }
    }

    // MARK: - Sign-in

    func addGitHubAccount(_ bundle: GitHubTokenBundle) async throws -> SignInResult {
        var bundle = bundle
        // The sign-in itself succeeded, so a failed lookup only costs the
        // account name and duplicate detection until the next refresh.
        if let user = try? await githubAPI.fetchUser(token: bundle.accessToken) {
            bundle.account = GitHubAccount(id: user.id, name: user.name ?? user.login)
        }
        let isFirstAccount = knownAccounts(for: .githubCopilot).isEmpty
        let result = try add(bundle, provider: .githubCopilot, identity: Self.identity(of: bundle))
        if isFirstAccount {
            // Signing out and back in must not lose the manual limits.
            GitHubUsageLimits(slot: result.account.slot, defaults: defaults).inheritLegacyLimits()
        }
        return result
    }

    func addCodexAccount(_ bundle: CodexTokenBundle) throws -> SignInResult {
        try add(bundle, provider: .codex, identity: Self.identity(of: bundle))
    }

    func addClaudeCodeAccount(_ bundle: ClaudeCodeTokenBundle) throws -> SignInResult {
        try add(bundle, provider: .claudeCode, identity: Self.identity(of: bundle))
    }

    private func add<Bundle: Encodable>(
        _ bundle: Bundle,
        provider: Provider,
        identity: String?
    ) throws -> SignInResult {
        let signedIn = try signedInAccounts(for: provider)
        let existing = identity.flatMap { identity in
            knownAccounts(for: provider).first { self.identity(of: $0) == identity }
        }
        let account = existing ?? AccountKey(provider: provider, slot: Self.slot(for: identity))
        let wasAlreadyAdded = signedIn.contains(account)
            && usageStore.snapshots(for: account).contains { $0.errorMessage == nil }
        try storage.save(bundle, name: account.credentialItemName)
        return SignInResult(account: account, wasAlreadyAdded: wasAlreadyAdded)
    }

    /// Derives the slot from the account so that signing out and back in keeps
    /// widget selections and settings. Hashed because it may be derived from
    /// an email address and is stored outside the Keychain.
    private static func slot(for identity: String?) -> String {
        guard let identity else { return UUID().uuidString }
        return SHA256.hash(data: Data(identity.utf8)).prefix(8)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    // MARK: - Identity

    private func identity(of account: AccountKey) -> String? {
        switch account.provider {
        case .githubCopilot:
            // Sessions from older versions and expired sessions have no
            // account in the Keychain, but their usage names it.
            return githubBundle(account).flatMap(Self.identity)
                ?? usageStore.snapshots(for: account).lazy.compactMap(\.accountId).first
        case .codex:
            return codexBundle(account).flatMap(Self.identity)
        case .claudeCode:
            return claudeCodeBundle(account).flatMap(Self.identity)
        }
    }

    private static func identity(of bundle: GitHubTokenBundle) -> String? {
        bundle.account.map { String($0.id) }
    }

    /// Members of one ChatGPT workspace share its account ID.
    private static func identity(of bundle: CodexTokenBundle) -> String? {
        joined(bundle.accountId, bundle.email?.lowercased())
    }

    /// One Claude account can belong to several organizations, each with its
    /// own limits.
    private static func identity(of bundle: ClaudeCodeTokenBundle) -> String? {
        joined(bundle.accountId ?? bundle.email?.lowercased(), bundle.organizationId)
    }

    private static func joined(_ first: String?, _ second: String?) -> String? {
        first == nil && second == nil ? nil : "\(first ?? "")|\(second ?? "")"
    }

    private func displayName(for account: AccountKey) -> String? {
        let cached = usageStore.snapshots.displayName(for: account)
        switch account.provider {
        case .githubCopilot: return cached ?? githubBundle(account)?.account?.name
        case .codex: return codexBundle(account)?.accountDisplayName ?? cached
        case .claudeCode: return claudeCodeBundle(account)?.accountDisplayName ?? cached
        }
    }

    private func githubBundle(_ account: AccountKey) -> GitHubTokenBundle? {
        try? storage.load(GitHubTokenBundle.self, name: account.credentialItemName)
    }

    private func codexBundle(_ account: AccountKey) -> CodexTokenBundle? {
        try? storage.load(CodexTokenBundle.self, name: account.credentialItemName)
    }

    private func claudeCodeBundle(_ account: AccountKey) -> ClaudeCodeTokenBundle? {
        try? storage.load(ClaudeCodeTokenBundle.self, name: account.credentialItemName)
    }

    // MARK: - Providers

    func usageProvider(for account: AccountKey) -> any UsageProvider {
        if account.provider == .codex { return codexUsageProvider(for: account) }
        if let provider = usageProviders[account] { return provider }
        let provider: any UsageProvider = account.provider == .githubCopilot
            ? GitHubUsageProvider(
                authProvider: githubAuthProvider(for: account),
                apiClient: githubAPI,
                limits: GitHubUsageLimits(slot: account.slot, defaults: defaults)
            )
            : PrivateClaudeCodeUsageProvider(authProvider: claudeCodeAuthProvider(for: account))
        usageProviders[account] = provider
        return provider
    }

    func codexUsageProvider(for account: AccountKey) -> PrivateCodexUsageProvider {
        if let provider = usageProviders[account] as? PrivateCodexUsageProvider { return provider }
        let provider = makeCodexUsageProvider(codexAuthProvider(for: account))
        usageProviders[account] = provider
        return provider
    }

    private func githubAuthProvider(for account: AccountKey) -> GitHubAuthProvider {
        if let auth = githubAuth[account] { return auth }
        let auth = GitHubAuthProvider(tokenStore: StoredGitHubTokenStore(account: account, storage: storage))
        githubAuth[account] = auth
        return auth
    }

    private func codexAuthProvider(for account: AccountKey) -> CodexAuthProvider {
        if let auth = codexAuth[account] { return auth }
        let auth = CodexAuthProvider(persistence: .stored(account, in: storage))
        codexAuth[account] = auth
        return auth
    }

    private func claudeCodeAuthProvider(for account: AccountKey) -> ClaudeCodeAuthProvider {
        if let auth = claudeCodeAuth[account] { return auth }
        let auth = ClaudeCodeAuthProvider(persistence: .stored(account, in: storage))
        claudeCodeAuth[account] = auth
        return auth
    }
}
