import SwiftUI
import XCTest
@testable import AIUM

@MainActor
final class CodexUsageResetTests: XCTestCase {
    func testPreparingConfirmationDoesNotSendRequest() async throws {
        let fixture = try Fixture()
        var requests = 0
        ResetURLProtocol.handler = { request in
            requests += 1
            return Self.response(request, body: "{}")
        }

        let confirmation = try await fixture.confirmation()

        XCTAssertEqual(confirmation.accountId, "account-a")
        XCTAssertEqual(confirmation.accountDisplayName, "Codex User")
        XCTAssertEqual(confirmation.remainingCount, 2)
        XCTAssertEqual(requests, 0)
        XCTAssertNil(fixture.model.codexResetOutcome)

        attachPreview(
            CodexResetCreditsCard(remainingCount: 2, isDisabled: false, onReset: {})
                .padding()
                .preferredColorScheme(.dark)
                .environment(\.locale, Locale(identifier: "ja")),
            name: "Codex reset card", height: 220
        )
        attachPreview(
            CodexUsageResetSheet(confirmation: confirmation, viewModel: fixture.model)
                .environment(\.locale, Locale(identifier: "ja")),
            name: "Codex reset confirmation", height: 500
        )
    }

    func testLoadingResetCreditDetailsUsesAuthenticatedGetAndSortsAvailableCredits() async throws {
        let fixture = try Fixture()
        var requests: [URLRequest] = []
        ResetURLProtocol.handler = { request in
            requests.append(request)
            return Self.response(request, body: Self.resetCreditDetails)
        }
        let confirmation = try await fixture.confirmation()

        await fixture.model.loadCodexResetCreditDetails(for: confirmation)

        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/backend-api/wham/rate-limit-reset-credits")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
        XCTAssertEqual(request.value(forHTTPHeaderField: "ChatGPT-Account-Id"), "account-a")
        XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertNil(request.httpBody)
        let details = try XCTUnwrap(fixture.model.codexResetCreditDetails)
        XCTAssertEqual(details.availableCount, 3)
        XCTAssertEqual(details.credits.map(\.id), ["sooner", "later", "no-expiry"])
        XCTAssertEqual(details.credits[0].displayTitle, "Bonus reset")
        XCTAssertEqual(try XCTUnwrap(details.credits[0].expiresAt).timeIntervalSince1970, 1_793_514_600.123456, accuracy: 0.001)
        XCTAssertEqual(details.credits[1].expiresAt, ISO8601DateFormatter().date(from: "2026-12-01T06:30:00Z"))
        XCTAssertNil(details.credits[2].expiresAt)
        XCTAssertEqual(details.credits[2].displayTitle, String(localized: "Usage reset"))
        XCTAssertFalse(fixture.model.isLoadingCodexResetCreditDetails)
        XCTAssertNil(fixture.model.codexResetCreditDetailsError)
        XCTAssertNil(fixture.model.codexResetOutcome)
        XCTAssertEqual(fixture.model.codexResetCredits(for: AccountKey(provider: .codex)), 2)

        attachPreview(
            CodexUsageResetSheet(confirmation: confirmation, viewModel: fixture.model)
                .environment(\.locale, Locale(identifier: "ja")),
            name: "Codex reset expiration dates", height: 844
        )
    }

    func testLoadingResetCreditDetailsCanRetryWithoutConsumingReset() async throws {
        let fixture = try Fixture()
        var requests: [URLRequest] = []
        ResetURLProtocol.handler = { request in
            requests.append(request)
            return requests.count == 1
                ? Self.response(request, status: 503, body: #"{"message":"success"}"#)
                : Self.response(request, body: Self.resetCreditDetails)
        }
        let confirmation = try await fixture.confirmation()

        await fixture.model.loadCodexResetCreditDetails(for: confirmation)

        XCTAssertNil(fixture.model.codexResetCreditDetails)
        XCTAssertNotNil(fixture.model.codexResetCreditDetailsError)
        XCTAssertFalse(fixture.model.isLoadingCodexResetCreditDetails)

        await fixture.model.loadCodexResetCreditDetails(for: confirmation)

        XCTAssertNotNil(fixture.model.codexResetCreditDetails)
        XCTAssertNil(fixture.model.codexResetCreditDetailsError)
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "GET"])
        XCTAssertNil(fixture.model.codexResetOutcome)
    }

    func testInvalidResetCreditDatesAreReportedAsUnavailable() async throws {
        let fixture = try Fixture()
        ResetURLProtocol.handler = { request in
            Self.response(request, body: #"{"available_count":1,"credits":[{"id":"invalid","status":"available","expires_at":"invalid-date"}]}"#)
        }
        let confirmation = try await fixture.confirmation()

        await fixture.model.loadCodexResetCreditDetails(for: confirmation)

        XCTAssertNil(fixture.model.codexResetCreditDetails)
        XCTAssertNotNil(fixture.model.codexResetCreditDetailsError)
        XCTAssertNil(fixture.model.codexResetOutcome)
    }

    func testReopeningConfirmationKeepsCacheButAccountChangePreventsReuse() async throws {
        let fixture = try Fixture()
        var requests = 0
        ResetURLProtocol.handler = { request in
            requests += 1
            return Self.response(request, body: Self.resetCreditDetails)
        }
        let firstConfirmation = try await fixture.confirmation()
        await fixture.model.loadCodexResetCreditDetails(for: firstConfirmation)
        XCTAssertNotNil(fixture.model.codexResetCreditDetails)
        let confirmation = try await fixture.confirmation()
        XCTAssertNotNil(fixture.model.codexResetCreditDetails)
        await fixture.auth.updateAccount(accountId: "account-b", email: "other@example.com")

        await fixture.model.loadCodexResetCreditDetails(for: confirmation)

        XCTAssertEqual(requests, 1)
        XCTAssertNil(fixture.model.codexResetCreditDetails)
        XCTAssertNotNil(fixture.model.codexResetCreditDetailsError)
        XCTAssertNil(fixture.model.codexResetOutcome)
    }

    func testResetCreditDetailsAreReusedUntilOneMinuteHasPassed() async throws {
        let fixture = try Fixture()
        var requests = 0
        ResetURLProtocol.handler = { request in
            requests += 1
            return Self.response(request, body: Self.resetCreditDetails)
        }
        let firstConfirmation = try await fixture.confirmation()
        await fixture.model.loadCodexResetCreditDetails(for: firstConfirmation)

        fixture.clock.now.addTimeInterval(59)
        let confirmation = try await fixture.confirmation()
        XCTAssertNotNil(fixture.model.codexResetCreditDetails)
        await fixture.model.loadCodexResetCreditDetails(for: confirmation)
        XCTAssertEqual(requests, 1)

        fixture.clock.now.addTimeInterval(1)
        let staleConfirmation = try await fixture.confirmation()
        XCTAssertEqual(requests, 1)
        await fixture.model.loadCodexResetCreditDetails(for: staleConfirmation)
        XCTAssertEqual(requests, 2)
        XCTAssertNil(fixture.model.codexResetCreditDetailsError)
    }

    func testFailedCacheRefreshKeepsPreviousDetailsAndDoesNotExtendFreshness() async throws {
        let fixture = try Fixture()
        var requests = 0
        ResetURLProtocol.handler = { request in
            requests += 1
            return requests == 2
                ? Self.response(request, status: 503, body: "{}")
                : Self.response(request, body: Self.resetCreditDetails)
        }
        let firstConfirmation = try await fixture.confirmation()
        await fixture.model.loadCodexResetCreditDetails(for: firstConfirmation)

        fixture.clock.now.addTimeInterval(60)
        let confirmation = try await fixture.confirmation()
        await fixture.model.loadCodexResetCreditDetails(for: confirmation)
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(fixture.model.codexResetCreditDetails?.credits.map(\.id), ["sooner", "later", "no-expiry"])
        XCTAssertNotNil(fixture.model.codexResetCreditDetailsError)
        XCTAssertFalse(fixture.model.isLoadingCodexResetCreditDetails)

        fixture.clock.now.addTimeInterval(1)
        await fixture.model.loadCodexResetCreditDetails(for: confirmation)
        XCTAssertEqual(requests, 3)
        XCTAssertNil(fixture.model.codexResetCreditDetailsError)

        fixture.clock.now.addTimeInterval(59)
        let reopened = try await fixture.confirmation()
        await fixture.model.loadCodexResetCreditDetails(for: reopened)
        XCTAssertEqual(requests, 3)
    }

    func testCreditExpirationInvalidatesCacheBeforeOneMinute() async throws {
        let fixture = try Fixture()
        fixture.clock.now = Date(timeIntervalSince1970: 1_793_514_570.123456)
        var requests = 0
        ResetURLProtocol.handler = { request in
            requests += 1
            return Self.response(request, body: Self.resetCreditDetails)
        }
        let firstConfirmation = try await fixture.confirmation()
        await fixture.model.loadCodexResetCreditDetails(for: firstConfirmation)

        fixture.clock.now.addTimeInterval(31)
        let confirmation = try await fixture.confirmation()
        await fixture.model.loadCodexResetCreditDetails(for: confirmation)

        XCTAssertEqual(requests, 2)
    }

    func testChangingAccountClearsDetailsBeforeFetchingNewAccount() async throws {
        let fixture = try Fixture()
        var accounts: [String?] = []
        ResetURLProtocol.handler = { request in
            accounts.append(request.value(forHTTPHeaderField: "ChatGPT-Account-Id"))
            return Self.response(request, body: Self.resetCreditDetails)
        }
        let firstConfirmation = try await fixture.confirmation()
        await fixture.model.loadCodexResetCreditDetails(for: firstConfirmation)
        await fixture.auth.updateAccount(accountId: "account-b", email: "other@example.com")
        fixture.model.snapshots = [UsageSnapshot(
            provider: .codex, accountId: "account-b", used: 80, limit: 100,
            source: "test", resetCredits: 2
        )]

        let confirmation = try await fixture.confirmation()
        XCTAssertNil(fixture.model.codexResetCreditDetails)
        await fixture.model.loadCodexResetCreditDetails(for: confirmation)

        XCTAssertEqual(accounts, ["account-a", "account-b"])
        XCTAssertNotNil(fixture.model.codexResetCreditDetails)
    }

    func testSignOutClearsCacheEvenWhenSigningBackIntoSameAccount() async throws {
        let fixture = try Fixture()
        var requests = 0
        ResetURLProtocol.handler = { request in
            requests += 1
            return Self.response(request, body: Self.resetCreditDetails)
        }
        let firstConfirmation = try await fixture.confirmation()
        await fixture.model.loadCodexResetCreditDetails(for: firstConfirmation)
        let bundle = await fixture.auth.tokenBundle
        await fixture.auth.logout()
        try fixture.setSignedIn(false)

        fixture.model.reloadAccounts()
        XCTAssertNil(fixture.model.codexResetCreditDetails)
        await fixture.auth.setTokenBundle(bundle)
        try fixture.setSignedIn(true)
        let confirmation = try await fixture.confirmation()
        await fixture.model.loadCodexResetCreditDetails(for: confirmation)

        XCTAssertEqual(requests, 2)
    }

    func testResetAttemptsInvalidateDetailsIncludingWhenTheResponseIsLost() async throws {
        for outcome in ["reset", "already_redeemed", "no_credit", "nothing_to_reset", nil] as [String?] {
            let fixture = try Fixture()
            var detailRequests = 0
            ResetURLProtocol.handler = { request in
                if request.httpMethod == "POST" {
                    guard let outcome else { throw URLError(.networkConnectionLost) }
                    return Self.response(request, body: "{\"code\":\"\(outcome)\"}")
                }
                if request.url?.path == "/backend-api/wham/usage" {
                    return Self.response(request, body: Self.usage(remaining: 1))
                }
                detailRequests += 1
                return Self.response(request, body: Self.resetCreditDetails)
            }
            let firstConfirmation = try await fixture.confirmation()
            await fixture.model.loadCodexResetCreditDetails(for: firstConfirmation)

            await fixture.model.resetCodexUsage(firstConfirmation)

            XCTAssertNil(fixture.model.codexResetCreditDetails)
            let confirmation = try await fixture.confirmation()
            await fixture.model.loadCodexResetCreditDetails(for: confirmation)
            XCTAssertEqual(detailRequests, 2, "Outcome: \(outcome ?? "lost response")")
        }
    }

    func testConfirmedResetUsesAuthenticatedPostAndRefreshesCache() async throws {
        let fixture = try Fixture()
        var requests: [URLRequest] = []
        ResetURLProtocol.handler = { request in
            requests.append(request)
            return Self.response(request, body: request.httpMethod == "POST"
                ? #"{"code":"reset"}"# : Self.usage(remaining: 1))
        }
        let confirmation = try await fixture.confirmation()

        await fixture.model.resetCodexUsage(confirmation)

        XCTAssertEqual(requests.map(\.httpMethod), ["POST", "GET"])
        let post = try XCTUnwrap(requests.first)
        XCTAssertEqual(post.url?.path, "/backend-api/wham/rate-limit-reset-credits/consume")
        XCTAssertEqual(post.value(forHTTPHeaderField: "Authorization"), "Bearer access")
        XCTAssertEqual(post.value(forHTTPHeaderField: "ChatGPT-Account-Id"), "account-a")
        XCTAssertEqual(post.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try Self.requestBody(post)
        XCTAssertTrue(body["credit_id"] is NSNull)
        XCTAssertNotNil((body["redeem_request_id"] as? String).flatMap(UUID.init(uuidString:)))
        XCTAssertEqual(fixture.model.codexResetOutcome, .reset)
        XCTAssertEqual(fixture.model.codexResetCredits(for: AccountKey(provider: .codex)), 1)
        XCTAssertEqual(fixture.store.snapshots(for: .codex).first?.used, 0)
        XCTAssertEqual(fixture.store.snapshots(for: .codex).first?.resetCredits, 1)
        XCTAssertFalse(fixture.model.isResettingCodexUsage)
    }

    func testRetryAfterLostResponseReusesRequestIDEvenWithNewModel() async throws {
        let fixture = try Fixture()
        var requestIDs: [String] = []
        ResetURLProtocol.handler = { request in
            if request.httpMethod == "POST" {
                requestIDs.append(try XCTUnwrap(Self.requestBody(request)["redeem_request_id"] as? String))
                if requestIDs.count == 1 { throw URLError(.networkConnectionLost) }
                return Self.response(request, body: #"{"code":"already_redeemed"}"#)
            }
            return Self.response(request, body: Self.usage(remaining: 1))
        }
        let confirmation = try await fixture.confirmation()
        await fixture.model.resetCodexUsage(confirmation)
        XCTAssertNotNil(fixture.model.codexResetError)
        XCTAssertNil(fixture.model.codexResetOutcome)

        let reopenedModel = fixture.makeModel()
        let retryValue = await reopenedModel.prepareCodexUsageReset(for: AccountKey(provider: .codex))
        let retry = try XCTUnwrap(retryValue)
        await reopenedModel.resetCodexUsage(retry)

        XCTAssertEqual(requestIDs.count, 2)
        XCTAssertEqual(requestIDs.first, requestIDs.last)
        XCTAssertEqual(reopenedModel.codexResetOutcome, .alreadyRedeemed)
        XCTAssertEqual(reopenedModel.codexResetCredits(for: AccountKey(provider: .codex)), 1)
        XCTAssertNil(reopenedModel.codexResetError)
    }

    func testOverlappingAndRepeatedConfirmationsSendOnlyOnePost() async throws {
        let fixture = try Fixture()
        var posts = 0
        ResetURLProtocol.handler = { request in
            if request.httpMethod == "POST" { posts += 1 }
            return Self.response(request, body: request.httpMethod == "POST"
                ? #"{"code":"reset"}"# : Self.usage(remaining: 1))
        }
        let confirmation = try await fixture.confirmation()
        async let first: Void = fixture.model.resetCodexUsage(confirmation)
        async let second: Void = fixture.model.resetCodexUsage(confirmation)
        _ = await (first, second)
        await fixture.model.resetCodexUsage(confirmation)

        XCTAssertEqual(posts, 1)
        XCTAssertEqual(fixture.model.codexResetOutcome, .reset)
    }

    func testRefreshFailureAfterSuccessDoesNotRetryCompletedReset() async throws {
        let fixture = try Fixture()
        var posts = 0
        ResetURLProtocol.handler = { request in
            if request.httpMethod == "POST" {
                posts += 1
                return Self.response(request, body: #"{"code":"reset"}"#)
            }
            return Self.response(request, status: 503, body: "{}")
        }
        let confirmation = try await fixture.confirmation()
        await fixture.model.resetCodexUsage(confirmation)
        await fixture.model.resetCodexUsage(confirmation)

        XCTAssertEqual(posts, 1)
        XCTAssertEqual(fixture.model.codexResetOutcome, .reset)
        XCTAssertNil(fixture.model.codexResetError)
        XCTAssertNotNil(fixture.model.lastError)
        XCTAssertNil(fixture.model.codexResetCredits(for: AccountKey(provider: .codex)))
        XCTAssertTrue(fixture.store.snapshots(for: .codex).isEmpty)
    }

    func testAccountChangeAfterConfirmationDoesNotSendPost() async throws {
        let fixture = try Fixture()
        var posts = 0
        ResetURLProtocol.handler = { request in
            posts += 1
            return Self.response(request, body: #"{"code":"reset"}"#)
        }
        let confirmation = try await fixture.confirmation()
        await fixture.auth.updateAccount(accountId: "account-b", email: "other@example.com")

        await fixture.model.resetCodexUsage(confirmation)

        XCTAssertEqual(posts, 0)
        XCTAssertNotNil(fixture.model.codexResetError)
        XCTAssertNil(fixture.model.codexResetOutcome)
    }

    func testDemoModeCannotPrepareOrSubmitRealReset() async throws {
        let fixture = try Fixture()
        let confirmation = try await fixture.confirmation()
        fixture.defaults.set(true, forKey: DemoModeStore.enabledKey)
        var requests = 0
        ResetURLProtocol.handler = { request in
            requests += 1
            return Self.response(request, body: #"{"code":"reset"}"#)
        }

        let demoConfirmation = await fixture.model.prepareCodexUsageReset(for: AccountKey(provider: .codex))
        await fixture.model.loadCodexResetCreditDetails(for: confirmation)
        await fixture.model.resetCodexUsage(confirmation)

        XCTAssertNil(demoConfirmation)
        XCTAssertEqual(requests, 0)
    }

    func testNoCreditAndNothingToResetRemainDistinctFromSuccess() async throws {
        for (code, expected) in [("no_credit", CodexUsageResetOutcome.noCredit), ("nothing_to_reset", .nothingToReset)] {
            let fixture = try Fixture()
            ResetURLProtocol.handler = { request in
                Self.response(request, body: request.httpMethod == "POST"
                    ? "{\"code\":\"\(code)\"}" : Self.usage(remaining: 0))
            }
            let confirmation = try await fixture.confirmation()
            await fixture.model.resetCodexUsage(confirmation)

            XCTAssertEqual(fixture.model.codexResetOutcome, expected)
            XCTAssertNil(fixture.model.codexResetCredits(for: AccountKey(provider: .codex)))
        }
    }

    func testUnknownAndHTTPErrorResponsesPreserveRequestIDForRetry() async throws {
        let fixture = try Fixture()
        var requestIDs: [String] = []
        ResetURLProtocol.handler = { request in
            requestIDs.append(try XCTUnwrap(Self.requestBody(request)["redeem_request_id"] as? String))
            if requestIDs.count == 1 {
                return Self.response(request, status: 500, body: "{}")
            }
            return Self.response(request, body: #"{"code":"new_unknown_outcome"}"#)
        }
        let confirmation = try await fixture.confirmation()
        await fixture.model.resetCodexUsage(confirmation)
        await fixture.model.resetCodexUsage(confirmation)

        XCTAssertEqual(requestIDs.count, 2)
        XCTAssertEqual(requestIDs.first, requestIDs.last)
        XCTAssertNil(fixture.model.codexResetOutcome)
        XCTAssertNotNil(fixture.model.codexResetError)
    }

    func testResetCardHidesForUnavailableOrInvalidCounts() throws {
        let fixture = try Fixture()
        for count in [nil, 0, -1, 0.5, .infinity, .nan] as [Double?] {
            fixture.model.snapshots = [UsageSnapshot(
                provider: .codex, used: 80, limit: 100, source: "test", resetCredits: count
            )]
            XCTAssertNil(fixture.model.codexResetCredits(for: AccountKey(provider: .codex)))
        }
        fixture.model.snapshots = fixture.store.snapshots(for: .codex)
        XCTAssertEqual(fixture.model.codexResetCredits(for: AccountKey(provider: .codex)), 2)
    }

    private nonisolated static func response(_ request: URLRequest, status: Int = 200, body: String) -> (HTTPURLResponse, Data) {
        (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
    }

    private nonisolated static func usage(remaining: Int) -> String {
        """
        {"rate_limit":{"primary_window":{"used_percent":0,"limit_window_seconds":18000}},
         "rate_limit_reset_credits":{"available_count":\(remaining)}}
        """
    }

    private nonisolated static var resetCreditDetails: String {
        """
        {"available_count":3,"credits":[
          {"id":"later","status":"available","expires_at":"2026-12-01T06:30:00Z"},
          {"id":"redeemed","status":"redeemed","expires_at":"2026-10-31T06:30:00Z"},
          {"id":"no-expiry","title":"  ","status":"available","expires_at":null},
          {"id":"sooner","title":" Bonus reset ","status":"available","expires_at":"2026-11-01T06:30:00.123456+00:00"},
          {"id":"expired","status":"expired","expires_at":"2026-10-01T06:30:00Z"}
        ]}
        """
    }

    private nonisolated static func requestBody(_ request: URLRequest) throws -> [String: Any] {
        let data: Data
        if let body = request.httpBody {
            data = body
        } else {
            let stream = try XCTUnwrap(request.httpBodyStream)
            stream.open()
            defer { stream.close() }
            var body = Data()
            var bytes = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&bytes, maxLength: bytes.count)
                guard count > 0 else { break }
                body.append(contentsOf: bytes.prefix(count))
            }
            data = body
        }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func attachPreview<Content: View>(_ content: Content, name: String, height: CGFloat) {
        let controller = UIHostingController(rootView: content)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: height))
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        controller.view.frame = window.bounds
        controller.view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            controller.view.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

@MainActor
private final class Fixture {
    let suiteName = "codex-reset-test.\(UUID().uuidString)"
    let storeURL = FileManager.default.temporaryDirectory.appendingPathComponent("codex-reset-\(UUID().uuidString).json")
    let defaults: UserDefaults
    let store: UsageStore
    let auth = ResetAuthProvider()
    let clock = ResetTestClock()
    let provider: PrivateCodexUsageProvider
    let storage = CredentialStorage.inMemory()
    lazy var model = makeModel()

    init() throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        store = UsageStore(testingStoreURL: storeURL)
        store.upsert(UsageSnapshot(
            provider: .codex, accountId: "account-a", displayName: "person@example.com",
            used: 80, limit: 100, source: "test", resetCredits: 2
        ))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ResetURLProtocol.self]
        provider = PrivateCodexUsageProvider(
            authProvider: auth,
            backendBaseURL: URL(string: "https://example.test/backend-api")!,
            session: URLSession(configuration: configuration)
        )
        try setSignedIn(true)
    }

    /// The registry only needs the item to exist; `auth` holds the session.
    func setSignedIn(_ isSignedIn: Bool) throws {
        let name = AccountKey(provider: .codex).credentialItemName
        if isSignedIn {
            try storage.saveItem("{}", name)
        } else {
            try storage.deleteItem(name)
        }
    }

    func makeModel() -> DashboardViewModel {
        let clock = clock
        let provider = provider
        return DashboardViewModel(
            usageStore: store,
            demoModeStore: DemoModeStore(defaults: defaults),
            registry: AccountRegistry(
                storage: storage,
                usageStore: store,
                makeCodexUsageProvider: { _ in provider }
            ),
            resetRequestStore: CodexResetRequestStore(defaults: defaults),
            now: { clock.now }
        )
    }

    func confirmation() async throws -> CodexUsageResetConfirmation {
        let value = await model.prepareCodexUsageReset(for: AccountKey(provider: .codex))
        return try XCTUnwrap(value)
    }

    deinit {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: storeURL)
        ResetURLProtocol.handler = nil
    }
}

@MainActor
private final class ResetTestClock {
    var now = Date(timeIntervalSince1970: 1_793_200_000)
}

private actor ResetAuthProvider: CodexAuthProviding {
    var tokenBundle: CodexTokenBundle? = CodexTokenBundle(
        idToken: "id", accessToken: "access", refreshToken: "refresh",
        expiresAt: Date().addingTimeInterval(3600), accountId: "account-a", email: "person@example.com",
        profile: CodexAccountProfile(displayName: "Codex User")
    )
    var isAuthenticated: Bool { tokenBundle != nil }
    func validAccessToken() async throws -> String { "access" }
    func refreshAccountProfile(accessToken: String) async -> CodexAccountProfile? { tokenBundle?.profile }
    func updateAccount(accountId: String?, email: String?) {
        tokenBundle?.accountId = accountId
        tokenBundle?.email = email
    }
    func setTokenBundle(_ bundle: CodexTokenBundle?) { tokenBundle = bundle }
    func startDeviceFlow() async throws -> CodexDeviceCodeResponse { throw CodexAuthError.notAuthenticated }
    func pollForToken(deviceCode: String, userCode: String, interval: Int) async throws -> CodexTokenBundle {
        throw CodexAuthError.notAuthenticated
    }
    func logout() { tokenBundle = nil }
}

private final class ResetURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let handler = try XCTUnwrap(Self.handler)
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}
