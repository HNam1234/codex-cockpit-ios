import XCTest
@testable import CodexCockpit

@MainActor
final class CockpitStoreTests: XCTestCase {
    func testRefreshAllRequestsEveryVisibleAccountAndReplacesQuotaSnapshots() async {
        let initialAccounts = [
            account(id: "1", displayName: "Old One", remaining: 10),
            account(id: "2", displayName: "Old Two", remaining: 20)
        ]
        let api = CockpitAPIStub(accounts: initialAccounts)
        let store = CockpitStore(api: api)
        await store.load()

        await store.refreshAll()

        let requestedAccountIDs = await api.requestedAccountIDs()
        XCTAssertEqual(Set(requestedAccountIDs), Set(["1", "2"]))
        XCTAssertEqual(store.accounts.compactMap(\.displayName), ["Fresh 1", "Fresh 2"])
        XCTAssertEqual(store.accounts.flatMap(\.windows).map(\.remainingPercent), [91, 92])
        XCTAssertNil(store.errorMessage)
    }

    func testRefreshAllSynchronizesNewAccountsAndTiboSignalFromStatus() async {
        let initial = [account(id: "1", displayName: "One", remaining: 10)]
        let updated = [
            account(id: "1", displayName: "Server Old 1", remaining: 10, checkedAt: 100),
            account(id: "2", displayName: "Added Two", remaining: 80, checkedAt: 150)
        ]
        let tibo = TiboResetStatus(
            status: "yes",
            kind: "confirmed",
            message: "Reset live",
            latestAt: nil,
            pendingAt: nil,
            fetchedAt: 250,
            source: "OpenTheRank",
            xSource: "@thsottiaux",
            latestPost: nil,
            hintPost: nil,
            probabilityToday: 95,
            probabilityBasis: "history+x",
            stale: false
        )
        let api = CockpitAPIStub(accounts: initial, nextStatusAccounts: updated, nextTibo: tibo)
        let store = CockpitStore(api: api)
        await store.load()

        await store.refreshAll()

        XCTAssertEqual(store.accounts.map(\.id), ["1", "2"])
        XCTAssertEqual(store.account(id: "1")?.displayName, "Fresh 1")
        XCTAssertEqual(store.account(id: "2")?.displayName, "Added Two")
        XCTAssertEqual(store.tiboReset?.status, "yes")
    }

    func testRefreshAllReportsAuthenticationFailureClearly() async {
        let api = CockpitAPIStub(
            accounts: [account(id: "1", displayName: "One", remaining: 10)],
            refreshError: CockpitAPIError.unauthorized("Token không hợp lệ.")
        )
        let store = CockpitStore(api: api)
        await store.load()

        await store.refreshAll()

        XCTAssertEqual(store.errorMessage, "Token không hợp lệ.")
    }

    func testStatusCacheHydratesAndClearsOnDisconnect() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CockpitStoreTests.\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let cacheURL = tempDir.appendingPathComponent("status-cache.json")
        let cacheStore = StatusCacheStore(fileURL: cacheURL)
        let api = CockpitAPIStub(accounts: [account(id: "1", displayName: "Cached One", remaining: 75)])

        let writerStore = CockpitStore(api: api, cacheStore: cacheStore)
        await writerStore.load()

        let readerStore = CockpitStore(api: api, cacheStore: cacheStore)
        readerStore.hydrateFromCacheIfNeeded()

        XCTAssertTrue(readerStore.isUsingCachedData)
        XCTAssertEqual(readerStore.account(id: "1")?.displayName, "Cached One")

        readerStore.disconnect()
        XCTAssertTrue(readerStore.accounts.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cacheURL.path))
    }

    func testBeginReauthorizationMarksExpiredSessionAndStopsPolling() async {
        let expiredSession = LoginSession(
            sessionID: "sess-1",
            accountID: "1",
            status: "pending",
            verificationURL: "https://auth.openai.com/codex/device",
            userCode: "ABCD-EFGH",
            expiresAt: Int(Date().timeIntervalSince1970) - 10,
            error: nil,
            account: nil
        )
        let api = CockpitAPIStub(
            accounts: [account(id: "1", displayName: "One", remaining: 10)],
            loginSession: expiredSession
        )
        let store = CockpitStore(api: api)
        await store.load()

        await store.beginReauthorization(accountID: "1")
        for _ in 0..<20 {
            if store.loginSessions["1"]?.status == "expired" { break }
            try? await Task.sleep(for: .milliseconds(25))
        }

        XCTAssertEqual(store.loginSessions["1"]?.status, "expired")
    }

    func testConsumeResetCreditReusesIdempotencyKeyAfterFailureAndPersistsCache() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CockpitStoreResetTests.\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let cacheURL = tempDir.appendingPathComponent("status-cache.json")
        let cacheStore = StatusCacheStore(fileURL: cacheURL)

        let api = CockpitAPIStub(
            accounts: [account(id: "1", displayName: "One", remaining: 10, resetCredits: 2)],
            failFirstResetCredit: true
        )
        let store = CockpitStore(api: api, cacheStore: cacheStore)
        await store.load()

        let firstOutcome = await store.consumeResetCredit(accountID: "1")
        XCTAssertNil(firstOutcome)
        XCTAssertNotNil(store.errorMessage)

        let secondOutcome = await store.consumeResetCredit(accountID: "1")
        XCTAssertEqual(secondOutcome, "reset")
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(store.account(id: "1")?.resetCredits, 1)

        let keys = await api.recordedResetKeys()
        XCTAssertEqual(keys.count, 2)
        XCTAssertEqual(keys[0], keys[1])

        let reloaded = CockpitStore(api: api, cacheStore: cacheStore)
        reloaded.hydrateFromCacheIfNeeded()
        XCTAssertEqual(reloaded.account(id: "1")?.resetCredits, 1)
    }

    func testResetOutcomeFormatterHandlesCamelAndSnakeCase() {
        XCTAssertEqual(ResetOutcomeFormatter.message(for: "reset"), "Đã reset usage thành công.")
        XCTAssertEqual(ResetOutcomeFormatter.message(for: "nothingToReset"), "Hiện không có usage cần reset.")
        XCTAssertEqual(ResetOutcomeFormatter.message(for: "nothing_to_reset"), "Hiện không có usage cần reset.")
        XCTAssertEqual(ResetOutcomeFormatter.message(for: "noCredit"), "Tài khoản không còn reset credit.")
        XCTAssertEqual(ResetOutcomeFormatter.message(for: "no_credit"), "Tài khoản không còn reset credit.")
        XCTAssertEqual(ResetOutcomeFormatter.message(for: "alreadyRedeemed"), "Yêu cầu này đã được xử lý trước đó.")
        XCTAssertEqual(ResetOutcomeFormatter.message(for: "already_redeemed"), "Yêu cầu này đã được xử lý trước đó.")
    }

    private func account(
        id: String,
        displayName: String,
        remaining: Double,
        resetCredits: Int = 0,
        checkedAt: Int = 100
    ) -> AccountSnapshot {
        AccountSnapshot(
            id: id,
            name: "Codex \(id)",
            displayName: displayName,
            email: "user\(id)@example.com",
            plan: "plus",
            ok: true,
            error: nil,
            windows: [QuotaWindow(
                label: "5 giờ",
                remainingPercent: remaining,
                usedPercent: 100 - remaining,
                resetsAt: 2_000_000_000,
                windowMinutes: 300
            )],
            resetCredits: resetCredits,
            checkedAt: checkedAt
        )
    }
}

private actor CockpitAPIStub: CockpitAPIClient {
    private let initialAccounts: [AccountSnapshot]
    private let nextStatusAccounts: [AccountSnapshot]?
    private let nextTibo: TiboResetStatus?
    private let refreshError: Error?
    private let loginSession: LoginSession?
    private let failFirstResetCredit: Bool
    private var requestedIDs: [String] = []
    private var resetKeys: [String] = []
    private var statusCalls = 0

    init(
        accounts: [AccountSnapshot],
        nextStatusAccounts: [AccountSnapshot]? = nil,
        nextTibo: TiboResetStatus? = nil,
        refreshError: Error? = nil,
        loginSession: LoginSession? = nil,
        failFirstResetCredit: Bool = false
    ) {
        self.initialAccounts = accounts
        self.nextStatusAccounts = nextStatusAccounts
        self.nextTibo = nextTibo
        self.refreshError = refreshError
        self.loginSession = loginSession
        self.failFirstResetCredit = failFirstResetCredit
    }

    func requestedAccountIDs() -> [String] { requestedIDs }
    func recordedResetKeys() -> [String] { resetKeys }

    func status() async throws -> NativeStatusResponse {
        statusCalls += 1
        let accounts = statusCalls > 1 ? (nextStatusAccounts ?? initialAccounts) : initialAccounts
        let tibo = statusCalls > 1 ? nextTibo : nil
        return NativeStatusResponse(
            generatedAt: 100,
            updatedAt: 100,
            pollSeconds: 900,
            capabilities: AppCapabilities(
                reauthorize: true,
                refreshUsage: true,
                resetCredit: false,
                dynamicProfiles: true
            ),
            tiboReset: tibo,
            accounts: accounts
        )
    }

    func refresh(accountID: String) async throws -> AccountSnapshot {
        requestedIDs.append(accountID)
        if let refreshError {
            throw refreshError
        }
        let remaining = 90 + Double(Int(accountID) ?? 0)
        return AccountSnapshot(
            id: accountID,
            name: "Codex \(accountID)",
            displayName: "Fresh \(accountID)",
            email: "user\(accountID)@example.com",
            plan: "plus",
            ok: true,
            error: nil,
            windows: [QuotaWindow(
                label: "5 giờ",
                remainingPercent: remaining,
                usedPercent: 100 - remaining,
                resetsAt: 2_000_000_000,
                windowMinutes: 300
            )],
            resetCredits: 0,
            checkedAt: 200
        )
    }

    func startAuthorization(accountID: String) async throws -> LoginSession {
        guard let loginSession else { throw StubError.unused }
        return loginSession
    }

    func authorizationStatus(sessionID: String) async throws -> LoginSession {
        guard let loginSession else { throw StubError.unused }
        return loginSession
    }

    func consumeResetCredit(accountID: String, idempotencyKey: String) async throws -> ResetCreditResult {
        resetKeys.append(idempotencyKey)
        if failFirstResetCredit && resetKeys.count == 1 {
            throw URLError(.timedOut)
        }
        let updated = AccountSnapshot(
            id: accountID,
            name: "Codex \(accountID)",
            displayName: "One",
            email: "user\(accountID)@example.com",
            plan: "plus",
            ok: true,
            error: nil,
            windows: [QuotaWindow(
                label: "5 giờ",
                remainingPercent: 100,
                usedPercent: 0,
                resetsAt: 2_000_000_000,
                windowMinutes: 300
            )],
            resetCredits: 1,
            checkedAt: 300
        )
        return ResetCreditResult(outcome: "reset", account: updated)
    }

    private enum StubError: Error { case unused }
}
