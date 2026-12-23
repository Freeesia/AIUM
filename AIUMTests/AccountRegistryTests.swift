import XCTest
@testable import AIUM

@MainActor
final class AccountRegistryTests: XCTestCase {
    private let storage = CredentialStorage.inMemory()
    private let suiteName = "account-registry-\(UUID().uuidString)"
    private let storeURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("account-registry-\(UUID().uuidString).json")
    private var defaults: UserDefaults { UserDefaults(suiteName: suiteName)! }
    private lazy var store = UsageStore(testingStoreURL: storeURL)
    private lazy var registry = AccountRegistry(
        storage: storage, usageStore: store, githubAPI: UserByTokenAPI(), defaults: defaults
    )

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: storeURL)
    }

    func testAccountFromOlderVersionStaysSignedInNextToNewAccounts() async throws {
        // Written by a version without the `account` property.
        try storage.saveItem(#"{"accessToken":"old"}"#, "github_app_user_token")

        let added = try await registry.addGitHubAccount(github("2"))

        let legacy = AccountKey(provider: .githubCopilot)
        XCTAssertEqual(try registry.signedInAccounts(for: .githubCopilot), [legacy, added.account])
        XCTAssertTrue(registry.hasUsableCredentials(legacy))
        XCTAssertFalse(added.wasAlreadyAdded)
        XCTAssertEqual(registry.accountNames(for: .githubCopilot)[added.account], "user-2")
        XCTAssertTrue(try registry.signedInAccounts(for: .codex).isEmpty)
    }

    func testSigningInToAccountFromOlderVersionReusesIt() async throws {
        try storage.saveItem(#"{"accessToken":"old"}"#, "github_app_user_token")
        let legacy = AccountKey(provider: .githubCopilot)
        store.replace(account: legacy, with: [usage(.githubCopilot, accountId: "1")])

        let result = try await registry.addGitHubAccount(github("1"))

        XCTAssertEqual(result, .init(account: legacy, wasAlreadyAdded: true))
        XCTAssertEqual(try registry.signedInAccounts(for: .githubCopilot), [legacy])
        XCTAssertEqual(try StoredGitHubTokenStore(storage: storage).load()?.accessToken, "1")
    }

    func testExpiredAccountIsReusedWithoutReportingItAsAlreadyAdded() async throws {
        let first = try await registry.addGitHubAccount(github("1")).account
        store.replace(account: first, with: [usage(.githubCopilot, accountId: "1")])
        // An expired GitHub session deletes its credentials.
        try storage.deleteItem(first.credentialItemName)
        store.recordFailure(account: first, message: "expired")
        XCTAssertEqual(registry.knownAccounts(for: .githubCopilot), [first])
        XCTAssertFalse(registry.hasUsableCredentials(first))

        let result = try await registry.addGitHubAccount(github("1"))

        XCTAssertEqual(result, .init(account: first, wasAlreadyAdded: false))
    }

    func testMembersOfOneWorkspaceAreSeparateCodexAccounts() throws {
        let first = try registry.addCodexAccount(codex(email: "a@example.com")).account
        let second = try registry.addCodexAccount(codex(email: "b@example.com")).account
        let again = try registry.addCodexAccount(codex(email: "A@example.com")).account

        XCTAssertNotEqual(first, second)
        XCTAssertEqual(first, again)
        XCTAssertEqual(try registry.signedInAccounts(for: .codex), [first, second])
        XCTAssertFalse(first.slot.contains("@"))
    }

    func testOrganizationsOfOneClaudeAccountAreSeparateAccounts() throws {
        let first = try registry.addClaudeCodeAccount(claude(organization: "org-1")).account
        let second = try registry.addClaudeCodeAccount(claude(organization: "org-2")).account

        XCTAssertEqual(try registry.signedInAccounts(for: .claudeCode), [first, second])
        let names = registry.accountNames(for: .claudeCode)
        XCTAssertEqual([names[first], names[second]], ["Alex", "Alex (2)"])
    }

    func testRemovingOneAccountKeepsTheOthersAndSigningBackInRestoresItsSlot() async throws {
        let first = try registry.addCodexAccount(codex(email: "a@example.com")).account
        let second = try registry.addCodexAccount(codex(email: "b@example.com")).account
        store.replace(account: first, with: [usage(.codex, accountId: "workspace")])
        store.replace(account: second, with: [usage(.codex, accountId: "workspace")])

        await registry.remove(first)

        XCTAssertEqual(registry.knownAccounts(for: .codex), [second])
        XCTAssertEqual(store.accounts(for: .codex), [second])
        XCTAssertEqual(try registry.addCodexAccount(codex(email: "a@example.com")).account, first)
    }

    func testLimitsAreStoredPerAccountAndInheritedOnlyByTheFirst() async throws {
        defaults.set(300.0, forKey: "github_ai_credit_monthly_limit")

        let first = try await registry.addGitHubAccount(github("1")).account
        let second = try await registry.addGitHubAccount(github("2")).account

        XCTAssertEqual(GitHubUsageLimits(slot: first.slot, defaults: defaults).value(.aiCredits), 300)
        XCTAssertEqual(GitHubUsageLimits(slot: second.slot, defaults: defaults).value(.aiCredits), 0)
    }

    func testArrangeRestoresAccountOrder() {
        let first = AccountKey(provider: .codex)
        let second = AccountKey(provider: .codex, slot: "second")
        store.replace(account: second, with: [usage(.codex, accountId: "b")])
        store.replace(account: AccountKey(provider: .claudeCode), with: [usage(.claudeCode, accountId: "c")])
        store.replace(account: first, with: [usage(.codex, accountId: "a")])

        store.arrange(accounts: [first, second])

        XCTAssertEqual(store.snapshots.map(\.accountId), ["a", "c", "b"])
        XCTAssertEqual(UsageStore(testingStoreURL: storeURL).accounts(for: .codex), [first, second])
    }

    func testUnnamedAccountsAreNumberedByPosition() {
        let keys = ["a", "b"].map { AccountKey(provider: .codex, slot: $0) }

        let names = AccountNames.resolve([(keys[0], "Alex"), (keys[1], " ")])

        XCTAssertEqual(names[keys[0]], "Alex")
        XCTAssertTrue(names[keys[1]]?.contains("2") == true)
        XCTAssertEqual(AccountKey(id: keys[0].id), keys[0])
    }

    func testKeychainListsAccountsOfOneService() throws {
        let service = "com.studiofreesia.aium.tests.\(UUID().uuidString)"
        let keychain = CredentialStorage.keychain(service: service)
        defer { ["one", "two"].forEach { try? keychain.deleteItem($0) } }
        XCTAssertEqual(try keychain.itemNames(), [])

        try keychain.saveItem("1", "one")
        try keychain.saveItem("2", "two")

        XCTAssertEqual(try keychain.itemNames(), ["one", "two"])
    }

    // MARK: - Helpers

    /// The fake API uses the access token as the user ID.
    private func github(_ id: String) -> GitHubTokenBundle {
        GitHubTokenBundle(
            accessToken: id, accessTokenExpiresAt: nil, refreshToken: nil, refreshTokenExpiresAt: nil
        )
    }

    private func codex(email: String) -> CodexTokenBundle {
        CodexTokenBundle(
            idToken: "", accessToken: "token", refreshToken: nil,
            expiresAt: .distantFuture, accountId: "workspace", email: email
        )
    }

    private func claude(organization: String) -> ClaudeCodeTokenBundle {
        ClaudeCodeTokenBundle(
            accessToken: "token", refreshToken: nil, expiresAt: .distantFuture,
            accountId: "account", organizationId: organization,
            profile: ClaudeCodeAccountProfile(displayName: "Alex", fullName: nil)
        )
    }

    private func usage(_ provider: Provider, accountId: String) -> UsageSnapshot {
        UsageSnapshot(provider: provider, accountId: accountId, used: 1, limit: 10, source: "test")
    }
}

private actor UserByTokenAPI: GitHubAPIProviding {
    func fetchUser(token: String) async throws -> GitHubUser {
        GitHubUser(login: "user-\(token)", id: Int(token) ?? 0, name: nil, avatarUrl: nil)
    }

    func fetchAICreditUsage(username: String, token: String) async throws -> GitHubAICreditUsageResponse {
        throw URLError(.unsupportedURL)
    }

    func fetchPremiumRequestUsage(username: String, token: String) async throws -> GitHubPremiumRequestUsageResponse {
        throw URLError(.unsupportedURL)
    }
}
