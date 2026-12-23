import Foundation

struct SettingsAccount: Identifiable, Equatable {
    let key: AccountKey
    let name: String
    /// False when the session expired and the user has to sign in again.
    let isActive: Bool

    var id: AccountKey { key }
}

@MainActor
final class SettingsViewModel: ObservableObject {
    // MARK: - Published state

    @Published var isDemoMode = false
    @Published private(set) var accounts: [Provider: [SettingsAccount]] = [:]
    @Published var isAuthenticatingGitHub = false
    @Published var isAuthenticatingCodex = false
    @Published var isAuthenticatingClaudeCode = false
    @Published var isGitHubClientIdConfigured = GitHubOAuthConfig.clientId != nil
    @Published var isCodexClientIdConfigured = CodexOAuthConfig.clientId != nil
    @Published var isClaudeCodeClientIdConfigured = ClaudeCodeOAuthConfig.clientId != nil
    @Published var authError: String?
    /// Name of the account that a sign-in returned although it was already added.
    @Published var alreadyAddedAccountName: String?

    // GitHub device flow state
    @Published var githubUserCode: String?
    @Published var githubVerificationURL: String?

    // Codex device flow state
    @Published var codexUserCode: String?
    @Published var codexVerificationURL: String?

    // MARK: - Settings (UserDefaults)

    @Published var refreshSetting: UsageRefreshSetting {
        didSet { UserDefaults.standard.set(refreshSetting.rawValue, forKey: UsageRefreshSetting.storageKey) }
    }

    // MARK: - Dependencies

    private let registry: AccountRegistry
    private let demoModeStore: DemoModeStore

    // MARK: - Init

    init(
        registry: AccountRegistry? = nil,
        demoModeStore: DemoModeStore = DemoModeStore()
    ) {
        self.registry = registry ?? .shared
        self.demoModeStore = demoModeStore

        let interval = UserDefaults.standard.object(forKey: UsageRefreshSetting.storageKey) as? Int
        self.refreshSetting = UsageRefreshSetting(storedValue: interval)
        reloadAccounts()
    }

    // MARK: - Demo Mode

    func checkDemoMode() {
        isDemoMode = demoModeStore.isEnabled
    }

    // MARK: - Accounts

    func checkAuthStatus() {
        checkDemoMode()
        isGitHubClientIdConfigured = GitHubOAuthConfig.clientId != nil
        isCodexClientIdConfigured = CodexOAuthConfig.clientId != nil
        isClaudeCodeClientIdConfigured = ClaudeCodeOAuthConfig.clientId != nil
        reloadAccounts()
        guard !isDemoMode else { return }
        Task {
            await registry.refreshProfiles()
            reloadAccounts()
        }
    }

    func accounts(for provider: Provider) -> [SettingsAccount] {
        accounts[provider] ?? []
    }

    func hasActiveAccount(for provider: Provider) -> Bool {
        accounts(for: provider).contains(where: \.isActive)
    }

    func signOut(_ account: AccountKey) {
        Task {
            await registry.remove(account)
            reloadAccounts()
        }
    }

    private func reloadAccounts() {
        for provider in Provider.allCases {
            let names = registry.accountNames(for: provider)
            accounts[provider] = registry.knownAccounts(for: provider).map {
                SettingsAccount(key: $0, name: names[$0] ?? "", isActive: registry.hasUsableCredentials($0))
            }
        }
    }

    private func finishSignIn(_ result: AccountRegistry.SignInResult) {
        reloadAccounts()
        if result.wasAlreadyAdded {
            alreadyAddedAccountName = accounts(for: result.account.provider)
                .first { $0.key == result.account }?.name
        }
    }

    // MARK: - GitHub limits

    func limitText(_ kind: GitHubUsageLimits.Kind, for account: AccountKey) -> String {
        let value = GitHubUsageLimits(slot: account.slot).value(kind)
        return value > 0 ? String(Int(value)) : ""
    }

    func setLimitText(_ text: String, kind: GitHubUsageLimits.Kind, for account: AccountKey) {
        objectWillChange.send()
        GitHubUsageLimits(slot: account.slot).set(Double(text) ?? 0, for: kind)
    }

    // MARK: - GitHub

    // Each sign-in keeps its credentials in memory until it has finished. Only
    // then is it known whether they belong to a new or an existing account.

    func startGitHubLogin() {
        guard !isAuthenticatingGitHub else { return }
        guard GitHubOAuthConfig.clientId != nil else {
            isGitHubClientIdConfigured = false
            authError = GitHubAuthError.clientIdNotConfigured.localizedDescription
            return
        }

        isAuthenticatingGitHub = true
        authError = nil
        githubUserCode = nil
        githubVerificationURL = nil

        Task {
            do {
                let store = StoredGitHubTokenStore(storage: .inMemory())
                let auth = GitHubAuthProvider(tokenStore: store)
                let response = try await auth.startDeviceFlow()
                githubUserCode = response.userCode
                githubVerificationURL = response.verificationUri

                _ = try await auth.pollForToken(
                    deviceCode: response.deviceCode,
                    interval: response.interval
                )
                guard let bundle = try store.load() else { throw GitHubAuthError.sessionExpired }
                finishSignIn(try await registry.addGitHubAccount(bundle))
            } catch {
                authError = error.localizedDescription
            }
            githubUserCode = nil
            githubVerificationURL = nil
            isAuthenticatingGitHub = false
        }
    }

    // MARK: - Codex

    func startCodexLogin() {
        guard !isAuthenticatingCodex else { return }
        guard CodexOAuthConfig.clientId != nil else {
            isCodexClientIdConfigured = false
            authError = CodexAuthError.clientIdNotConfigured.localizedDescription
            return
        }

        isAuthenticatingCodex = true
        authError = nil
        codexUserCode = nil
        codexVerificationURL = nil

        Task {
            do {
                let auth = CodexAuthProvider(persistence: .stored(AccountKey(provider: .codex), in: .inMemory()))
                let response = try await auth.startDeviceFlow()
                codexUserCode = response.userCode
                codexVerificationURL = response.verificationUri

                let bundle = try await auth.pollForToken(
                    deviceCode: response.deviceCode,
                    userCode: response.userCode,
                    interval: response.interval
                )
                finishSignIn(try registry.addCodexAccount(bundle))
            } catch {
                authError = error.localizedDescription
            }
            codexUserCode = nil
            codexVerificationURL = nil
            isAuthenticatingCodex = false
        }
    }

    // MARK: - Claude Code

    func startClaudeCodeLogin() {
        guard !isAuthenticatingClaudeCode else { return }
        guard ClaudeCodeOAuthConfig.clientId != nil else {
            isClaudeCodeClientIdConfigured = false
            authError = ClaudeCodeAuthError.clientIdNotConfigured.localizedDescription
            return
        }

        isAuthenticatingClaudeCode = true
        authError = nil

        Task {
            do {
                let auth = ClaudeCodeAuthProvider(
                    persistence: .stored(AccountKey(provider: .claudeCode), in: .inMemory())
                )
                let bundle = try await auth.signIn(using: ClaudeCodeWebAuthorizationSession(
                    usesPrivateBrowsing: hasActiveAccount(for: .claudeCode)
                ))
                finishSignIn(try registry.addClaudeCodeAccount(bundle))
            } catch ClaudeCodeAuthError.cancelled {
                // Closing the sign-in sheet is not an error.
            } catch {
                authError = error.localizedDescription
            }
            isAuthenticatingClaudeCode = false
        }
    }
}
