import Security
import XCTest
@testable import AIUM

@MainActor
final class UsageRefreshServiceTests: XCTestCase {
    func testKeychainTokensUseBackgroundAccessibleDeviceOnlyProtection() {
        XCTAssertTrue(
            CFEqual(
                KeychainHelper.tokenAccessibility,
                kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            )
        )
    }

    func testKeychainSaveUsesBackgroundAccessibleProtection() throws {
        let service = "com.studiofreesia.aium.tests.\(UUID().uuidString)"
        let account = "save-accessibility"
        defer { try? KeychainHelper.delete(service: service, account: account) }

        try KeychainHelper.save("token", service: service, account: account)

        XCTAssertTrue(try keychainAccessibility(service: service, account: account))
    }

    func testCachedProviderReportsCredentialLoadFailure() async throws {
        let storeURL = temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: storeURL) }

        let store = UsageStore(testingStoreURL: storeURL)
        store.upsert(snapshot(provider: .githubCopilot))
        let githubProvider = StubUsageProvider(
            provider: .githubCopilot,
            isAuthenticated: false,
            error: StubRefreshError.credentialsUnavailable
        )
        let service = UsageRefreshService(
            usageStore: store,
            resolver: StubUsageProviderResolver(
                githubProvider: githubProvider,
                codexProvider: StubUsageProvider(provider: .codex, isAuthenticated: false)
            )
        )

        let result = await service.refreshUsage()

        XCTAssertFalse(result.isSuccess)
        XCTAssertTrue(result.errorMessage?.contains("credentials unavailable") == true)
        let github = store.snapshots(for: .githubCopilot)
        XCTAssertEqual(github.count, 1)
        XCTAssertEqual(github.first?.used, 1)
        XCTAssertEqual(github.first?.errorMessage, "credentials unavailable")
    }

    func testSignedOutProviderWithoutCacheIsSkipped() async {
        let storeURL = temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: storeURL) }

        let store = UsageStore(testingStoreURL: storeURL)
        let githubProvider = StubUsageProvider(
            provider: .githubCopilot,
            isAuthenticated: false,
            error: StubRefreshError.credentialsUnavailable
        )
        let service = UsageRefreshService(
            usageStore: store,
            resolver: StubUsageProviderResolver(
                githubProvider: githubProvider,
                codexProvider: StubUsageProvider(provider: .codex, isAuthenticated: false)
            )
        )

        let result = await service.refreshUsage()
        let fetchCount = await githubProvider.fetchCount

        XCTAssertTrue(result.isSuccess)
        XCTAssertEqual(fetchCount, 0)
    }

    func testClaudeCodeRefreshReplacesOnlyClaudeCodeSnapshots() async {
        let storeURL = temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: storeURL) }

        let store = UsageStore(testingStoreURL: storeURL)
        store.upsert(snapshot(provider: .githubCopilot))
        store.upsert(snapshot(provider: .codex))
        store.upsert(UsageSnapshot.error(provider: .claudeCode, message: "old failure"))
        let claudeCodeSnapshots = [300, 10_080].map { minutes in
            UsageSnapshot(
                provider: .claudeCode,
                accountId: "claude-account",
                windowKind: .custom,
                used: 40,
                limit: 100,
                unit: "percent",
                source: PrivateClaudeCodeUsageProvider.source,
                windowDurationMins: minutes
            )
        }
        let service = UsageRefreshService(
            usageStore: store,
            resolver: StubUsageProviderResolver(
                githubProvider: StubUsageProvider(
                    provider: .githubCopilot,
                    isAuthenticated: true,
                    snapshots: [snapshot(provider: .githubCopilot)]
                ),
                codexProvider: StubUsageProvider(
                    provider: .codex,
                    isAuthenticated: true,
                    snapshots: [snapshot(provider: .codex)]
                ),
                claudeCodeProvider: StubUsageProvider(
                    provider: .claudeCode,
                    isAuthenticated: true,
                    snapshots: claudeCodeSnapshots
                )
            )
        )

        _ = await service.refreshUsage()

        let stored = store.snapshots(for: .claudeCode)
        XCTAssertEqual(stored.count, 2)
        XCTAssertTrue(stored.allSatisfy { $0.errorMessage == nil })
        XCTAssertEqual(Set(stored.compactMap(\.windowDurationMins)), [300, 10_080])
        XCTAssertEqual(store.snapshots(for: .githubCopilot).count, 1)
        XCTAssertEqual(store.snapshots(for: .codex).count, 1)
    }

    func testClaudeCodeFailureIsRecordedOnCachedUsageWithoutTouchingOtherProviders() async {
        let storeURL = temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: storeURL) }

        let store = UsageStore(testingStoreURL: storeURL)
        store.upsert(snapshot(provider: .codex))
        store.upsert(snapshot(provider: .claudeCode))
        let service = UsageRefreshService(
            usageStore: store,
            resolver: StubUsageProviderResolver(
                githubProvider: StubUsageProvider(provider: .githubCopilot, isAuthenticated: false),
                codexProvider: StubUsageProvider(
                    provider: .codex,
                    isAuthenticated: true,
                    snapshots: [snapshot(provider: .codex)]
                ),
                claudeCodeProvider: StubUsageProvider(
                    provider: .claudeCode,
                    isAuthenticated: true,
                    error: StubRefreshError.credentialsUnavailable
                )
            )
        )

        let result = await service.refreshUsage()

        XCTAssertEqual(result.errorMessage, "credentials unavailable")
        let claudeCode = store.snapshots(for: .claudeCode)
        XCTAssertEqual(claudeCode.count, 1)
        XCTAssertEqual(claudeCode.first?.used, 1)
        XCTAssertEqual(claudeCode.first?.limit, 10)
        XCTAssertEqual(claudeCode.first?.errorMessage, "credentials unavailable")
        XCTAssertEqual(store.snapshots(for: .codex).count, 1)
        XCTAssertNil(store.snapshots(for: .codex).first?.errorMessage)
    }

    func testFailureWithoutCachedUsageStoresUnavailableSnapshot() async {
        let storeURL = temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: storeURL) }

        let store = UsageStore(testingStoreURL: storeURL)
        let service = UsageRefreshService(
            usageStore: store,
            resolver: StubUsageProviderResolver(
                githubProvider: StubUsageProvider(provider: .githubCopilot, isAuthenticated: false),
                codexProvider: StubUsageProvider(provider: .codex, isAuthenticated: false),
                claudeCodeProvider: StubUsageProvider(
                    provider: .claudeCode,
                    isAuthenticated: true,
                    error: StubRefreshError.credentialsUnavailable
                )
            )
        )

        _ = await service.refreshUsage()

        let claudeCode = store.snapshots(for: .claudeCode)
        XCTAssertEqual(claudeCode.count, 1)
        XCTAssertTrue(claudeCode.first?.isUnavailable == true)
        XCTAssertEqual(claudeCode.first?.errorMessage, "credentials unavailable")
    }

    func testSuccessfulRefreshClearsRecordedFailure() async {
        let storeURL = temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: storeURL) }

        let store = UsageStore(testingStoreURL: storeURL)
        store.upsert(snapshot(provider: .claudeCode).failed(with: "credentials unavailable"))
        let service = UsageRefreshService(
            usageStore: store,
            resolver: StubUsageProviderResolver(
                githubProvider: StubUsageProvider(provider: .githubCopilot, isAuthenticated: false),
                codexProvider: StubUsageProvider(provider: .codex, isAuthenticated: false),
                claudeCodeProvider: StubUsageProvider(
                    provider: .claudeCode,
                    isAuthenticated: true,
                    snapshots: [snapshot(provider: .claudeCode)]
                )
            )
        )

        _ = await service.refreshUsage()

        XCTAssertNil(store.snapshots(for: .claudeCode).first?.errorMessage)
    }

    // MARK: - Demo Mode Tests

    func testDemoModeUsesOnlyDemoProviders() async {
        let storeURL = temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: storeURL) }

        let store = UsageStore(testingStoreURL: storeURL)
        let realGithub = StubUsageProvider(
            provider: .githubCopilot,
            isAuthenticated: true,
            snapshots: [snapshot(provider: .githubCopilot)]
        )
        let realCodex = StubUsageProvider(
            provider: .codex,
            isAuthenticated: true,
            snapshots: [snapshot(provider: .codex)]
        )

        let suiteName = "test-demo-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: DemoModeStore.enabledKey)
        let demoStore = DemoModeStore(defaults: defaults)
        let resolver = AppUsageProviderResolver(
            demoModeStore: demoStore,
            githubProvider: realGithub,
            codexProvider: realCodex
        )

        let service = UsageRefreshService(usageStore: store, resolver: resolver)
        let _ = await service.refreshUsage()

        let githubFetchCount = await realGithub.fetchCount
        let codexFetchCount = await realCodex.fetchCount
        XCTAssertEqual(githubFetchCount, 0, "Real GitHub provider should not be called in demo mode")
        XCTAssertEqual(codexFetchCount, 0, "Real Codex provider should not be called in demo mode")
    }

    func testDemoModeStorePopulatedWithDemoSnapshots() async {
        let storeURL = temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: storeURL) }

        let store = UsageStore(testingStoreURL: storeURL)
        let suiteName = "test-demo-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: DemoModeStore.enabledKey)
        let demoStore = DemoModeStore(defaults: defaults)
        let resolver = AppUsageProviderResolver(
            demoModeStore: demoStore,
            githubProvider: StubUsageProvider(provider: .githubCopilot, isAuthenticated: false),
            codexProvider: StubUsageProvider(provider: .codex, isAuthenticated: false)
        )

        let service = UsageRefreshService(usageStore: store, resolver: resolver)
        let _ = await service.refreshUsage()

        let githubSnapshots = store.snapshots(for: .githubCopilot)
        let codexSnapshots = store.snapshots(for: .codex)
        XCTAssertTrue(githubSnapshots.allSatisfy { $0.source == "demo" })
        XCTAssertTrue(codexSnapshots.allSatisfy { $0.source == "demo" })
    }

    func testDemoModeOffUsesRealProviders() async {
        let storeURL = temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: storeURL) }

        let store = UsageStore(testingStoreURL: storeURL)
        let realGithub = StubUsageProvider(
            provider: .githubCopilot,
            isAuthenticated: true,
            snapshots: [snapshot(provider: .githubCopilot)]
        )
        let realCodex = StubUsageProvider(
            provider: .codex,
            isAuthenticated: true,
            snapshots: [snapshot(provider: .codex)]
        )

        let suiteName = "test-demo-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(false, forKey: DemoModeStore.enabledKey)
        let demoStore = DemoModeStore(defaults: defaults)
        let resolver = AppUsageProviderResolver(
            demoModeStore: demoStore,
            githubProvider: realGithub,
            codexProvider: realCodex
        )

        let service = UsageRefreshService(usageStore: store, resolver: resolver)
        let _ = await service.refreshUsage()

        let githubFetchCount = await realGithub.fetchCount
        let codexFetchCount = await realCodex.fetchCount
        XCTAssertEqual(githubFetchCount, 1, "Real GitHub provider should be called when demo mode is off")
        XCTAssertEqual(codexFetchCount, 1, "Real Codex provider should be called when demo mode is off")
    }

    // MARK: - Helpers

    private func temporaryStoreURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("AIUM-UsageRefreshServiceTests-\(UUID().uuidString).json")
    }

    private func keychainAccessibility(service: String, account: String) throws -> Bool {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnAttributes: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        XCTAssertEqual(status, errSecSuccess)
        let attributes = try XCTUnwrap(result as? [CFString: Any])
        let accessibility = try XCTUnwrap(attributes[kSecAttrAccessible] as? String)
        return accessibility == (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
    }

    private func snapshot(provider: Provider) -> UsageSnapshot {
        UsageSnapshot(
            provider: provider,
            accountId: "test-account",
            planKind: .aiCredits,
            windowKind: .monthly,
            used: 1,
            limit: 10,
            source: "test"
        )
    }
}

// MARK: - Stubs

private actor StubUsageProvider: UsageProvider {
    let provider: Provider
    let authenticated: Bool
    let snapshots: [UsageSnapshot]
    let error: Error?
    private(set) var fetchCount = 0

    init(
        provider: Provider,
        isAuthenticated: Bool,
        snapshots: [UsageSnapshot] = [],
        error: Error? = nil
    ) {
        self.provider = provider
        authenticated = isAuthenticated
        self.snapshots = snapshots
        self.error = error
    }

    var isAuthenticated: Bool {
        get async { authenticated }
    }

    func fetchUsage() async throws -> [UsageSnapshot] {
        fetchCount += 1
        if let error { throw error }
        return snapshots
    }
}

private final class StubUsageProviderResolver: UsageProviderResolving {
    private let githubProvider: any UsageProvider
    private let codexProvider: any UsageProvider
    private let claudeCodeProvider: any UsageProvider

    init(
        githubProvider: any UsageProvider,
        codexProvider: any UsageProvider,
        claudeCodeProvider: any UsageProvider = StubUsageProvider(provider: .claudeCode, isAuthenticated: false)
    ) {
        self.githubProvider = githubProvider
        self.codexProvider = codexProvider
        self.claudeCodeProvider = claudeCodeProvider
    }

    func provider(for provider: Provider) -> any UsageProvider {
        switch provider {
        case .githubCopilot: return githubProvider
        case .codex: return codexProvider
        case .claudeCode: return claudeCodeProvider
        }
    }
}

private enum StubRefreshError: LocalizedError {
    case credentialsUnavailable

    var errorDescription: String? {
        "credentials unavailable"
    }
}
