import Foundation

struct StatusCacheStore: Sendable {
    static let shared = StatusCacheStore()

    private let fileURL: URL?

    init(fileURL: URL? = StatusCacheStore.defaultURL()) {
        self.fileURL = fileURL
    }

    func load() -> NativeStatusResponse? {
        guard let fileURL,
              let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(NativeStatusResponse.self, from: data)
    }

    func save(_ response: NativeStatusResponse) {
        guard let fileURL else { return }
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(response) else { return }
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func clear() {
        guard let fileURL else { return }
        try? FileManager.default.removeItem(at: fileURL)
    }

    private static func defaultURL() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("CodexCockpit", isDirectory: true)
            .appendingPathComponent("status-cache.json")
    }
}

enum ResetOutcomeFormatter {
    static func message(for outcome: String) -> String {
        switch outcome {
        case "reset":
            return "Đã reset usage thành công."
        case "nothingToReset", "nothing_to_reset":
            return "Hiện không có usage cần reset."
        case "noCredit", "no_credit":
            return "Tài khoản không còn reset credit."
        case "alreadyRedeemed", "already_redeemed":
            return "Yêu cầu này đã được xử lý trước đó."
        default:
            return "VPS trả kết quả: \(outcome)"
        }
    }
}

@MainActor
final class CockpitStore: ObservableObject {
    @Published private(set) var accounts: [AccountSnapshot] = []
    @Published private(set) var capabilities: AppCapabilities?
    @Published private(set) var tiboReset: TiboResetStatus?
    @Published private(set) var updatedAt: Int = 0
    @Published private(set) var pollSeconds = 900
    @Published private(set) var isLoading = false
    @Published private(set) var isUsingCachedData = false
    @Published private(set) var busyAccounts: Set<String> = []
    @Published private(set) var resettingAccounts: Set<String> = []
    @Published private(set) var loginSessions: [String: LoginSession] = [:]
    @Published var errorMessage: String?

    private let api: any CockpitAPIClient
    private let cacheStore: StatusCacheStore?
    private var accountsByID: [String: AccountSnapshot] = [:]
    private var loginTasks: [String: Task<Void, Never>] = [:]
    private var pollingTokens: [String: UUID] = [:]
    private var pendingResetIdempotencyKeys: [String: String] = [:]

    init(
        api: any CockpitAPIClient = CockpitAPI.shared,
        cacheStore: StatusCacheStore? = nil
    ) {
        self.api = api
        self.cacheStore = cacheStore
    }

    static func makeLive() -> CockpitStore {
        CockpitStore(api: CockpitAPI.shared, cacheStore: .shared)
    }

    func account(id: String) -> AccountSnapshot? {
        accountsByID[id]
    }

    func hydrateFromCacheIfNeeded() {
        guard accounts.isEmpty,
              let cached = cacheStore?.load() else { return }
        apply(cached, fromCache: true)
    }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let response = try await api.status()
            apply(response, fromCache: false)
            errorMessage = nil
            cacheStore?.save(response)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            errorMessage = error.localizedDescription
        }
    }

    func disconnect() {
        loginTasks.values.forEach { $0.cancel() }
        loginTasks = [:]
        pollingTokens = [:]
        pendingResetIdempotencyKeys = [:]
        accounts = []
        accountsByID = [:]
        capabilities = nil
        tiboReset = nil
        updatedAt = 0
        loginSessions = [:]
        busyAccounts = []
        resettingAccounts = []
        isUsingCachedData = false
        errorMessage = nil
        cacheStore?.clear()
    }

    func refreshAll() async {
        guard !isLoading else { return }
        let accountIDs = accounts.map(\.id)
        guard !accountIDs.isEmpty else {
            await load()
            return
        }

        isLoading = true
        busyAccounts.formUnion(accountIDs)
        defer {
            busyAccounts.subtract(accountIDs)
            isLoading = false
        }

        let api = self.api
        let maxConcurrency = 4
        var refreshedByID: [String: AccountSnapshot] = [:]
        var errors: [Error] = []

        await withTaskGroup(of: (String, Result<AccountSnapshot, Error>).self) { group in
            var nextIndex = 0

            while nextIndex < min(maxConcurrency, accountIDs.count) {
                let accountID = accountIDs[nextIndex]
                nextIndex += 1
                group.addTask {
                    do {
                        return (accountID, .success(try await api.refresh(accountID: accountID)))
                    } catch {
                        return (accountID, .failure(error))
                    }
                }
            }

            while let (finishedID, result) = await group.next() {
                switch result {
                case .success(let snapshot):
                    refreshedByID[finishedID] = snapshot
                case .failure(let error):
                    if !(error is CancellationError) {
                        errors.append(error)
                    }
                }

                if nextIndex < accountIDs.count && !Task.isCancelled {
                    let accountID = accountIDs[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        do {
                            return (accountID, .success(try await api.refresh(accountID: accountID)))
                        } catch {
                            return (accountID, .failure(error))
                        }
                    }
                }
            }
        }

        guard !Task.isCancelled else { return }

        for snapshot in refreshedByID.values {
            replace(snapshot)
        }
        if !refreshedByID.isEmpty {
            isUsingCachedData = false
        }

        let hasAuthFailure = errors.contains { ($0 as? CockpitAPIError)?.isAuthenticationFailure == true }
        if !hasAuthFailure {
            if let statusResponse = try? await api.status() {
                let mergedAccounts = statusResponse.accounts.map { serverAccount -> AccountSnapshot in
                    if let fresh = refreshedByID[serverAccount.id], fresh.checkedAt >= serverAccount.checkedAt {
                        return fresh
                    }
                    return serverAccount
                }
                let merged = NativeStatusResponse(
                    generatedAt: statusResponse.generatedAt,
                    updatedAt: max(statusResponse.updatedAt, updatedAt),
                    pollSeconds: statusResponse.pollSeconds,
                    capabilities: statusResponse.capabilities,
                    tiboReset: statusResponse.tiboReset,
                    accounts: mergedAccounts
                )
                apply(merged, fromCache: false)
                cacheStore?.save(merged)
            } else if !refreshedByID.isEmpty {
                persistCache()
            }
        }

        if errors.isEmpty {
            errorMessage = nil
        } else if let authError = errors.first(where: { ($0 as? CockpitAPIError)?.isAuthenticationFailure == true }) {
            errorMessage = authError.localizedDescription
        } else if errors.count == accountIDs.count, let primaryError = errors.first {
            errorMessage = primaryError.localizedDescription
        } else {
            errorMessage = "Không thể cập nhật \(errors.count)/\(accountIDs.count) tài khoản. Dữ liệu cũ vẫn được giữ lại."
        }
    }

    func refresh(accountID: String) async {
        busyAccounts.insert(accountID)
        defer { busyAccounts.remove(accountID) }
        do {
            replace(try await api.refresh(accountID: accountID))
            isUsingCachedData = false
            errorMessage = nil
            persistCache()
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            errorMessage = error.localizedDescription
        }
    }

    func beginReauthorization(accountID: String) async {
        busyAccounts.insert(accountID)
        defer { busyAccounts.remove(accountID) }
        do {
            let session = try await api.startAuthorization(accountID: accountID)
            loginSessions[accountID] = session
            errorMessage = nil
            startPolling(accountID: accountID, sessionID: session.sessionID)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            errorMessage = error.localizedDescription
        }
    }

    func pauseReauthorizationPolling() {
        loginTasks.values.forEach { $0.cancel() }
        loginTasks = [:]
        pollingTokens = [:]
    }

    func resumePendingAuthorizations() {
        let now = Int(Date().timeIntervalSince1970)
        for (accountID, session) in loginSessions where session.status == "pending" {
            if session.expiresAt > 0 && now >= session.expiresAt {
                loginSessions[accountID] = Self.expiredSession(from: session)
            } else if loginTasks[accountID] == nil {
                startPolling(accountID: accountID, sessionID: session.sessionID)
            }
        }
    }

    func consumeResetCredit(accountID: String) async -> String? {
        guard !busyAccounts.contains(accountID) else { return nil }
        busyAccounts.insert(accountID)
        resettingAccounts.insert(accountID)
        defer {
            resettingAccounts.remove(accountID)
            busyAccounts.remove(accountID)
        }

        let idempotencyKey = pendingResetIdempotencyKeys[accountID] ?? UUID().uuidString
        pendingResetIdempotencyKeys[accountID] = idempotencyKey

        do {
            let result = try await api.consumeResetCredit(
                accountID: accountID,
                idempotencyKey: idempotencyKey
            )
            pendingResetIdempotencyKeys.removeValue(forKey: accountID)
            replace(result.account)
            isUsingCachedData = false
            errorMessage = nil
            persistCache()
            return result.outcome
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return nil }
            errorMessage = error.localizedDescription
            return nil
        }
    }

    private func persistCache() {
        guard let capabilities else { return }
        let snapshot = NativeStatusResponse(
            generatedAt: updatedAt,
            updatedAt: updatedAt,
            pollSeconds: pollSeconds,
            capabilities: capabilities,
            tiboReset: tiboReset,
            accounts: accounts
        )
        cacheStore?.save(snapshot)
    }

    private func startPolling(accountID: String, sessionID: String) {
        loginTasks[accountID]?.cancel()
        let token = UUID()
        pollingTokens[accountID] = token

        loginTasks[accountID] = Task { [weak self] in
            defer {
                if let self, self.pollingTokens[accountID] == token {
                    self.loginTasks.removeValue(forKey: accountID)
                    self.pollingTokens.removeValue(forKey: accountID)
                }
            }

            while !Task.isCancelled {
                if let current = self?.loginSessions[accountID],
                   current.expiresAt > 0,
                   Int(Date().timeIntervalSince1970) >= current.expiresAt {
                    self?.loginSessions[accountID] = Self.expiredSession(from: current)
                    return
                }

                do {
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    return
                }

                guard let self, !Task.isCancelled else { return }
                do {
                    let session = try await self.api.authorizationStatus(sessionID: sessionID)
                    if session.status == "pending",
                       session.expiresAt > 0,
                       Int(Date().timeIntervalSince1970) >= session.expiresAt {
                        self.loginSessions[accountID] = Self.expiredSession(from: session)
                        return
                    }
                    self.loginSessions[accountID] = session
                    if session.status == "succeeded" {
                        if let account = session.account { self.replace(account) }
                        return
                    }
                    if session.status == "failed" || session.status == "expired" { return }
                } catch {
                    guard !Task.isCancelled, !(error is CancellationError) else { return }
                    self.errorMessage = error.localizedDescription
                    return
                }
            }
        }
    }

    private func apply(_ response: NativeStatusResponse, fromCache: Bool) {
        accounts = response.accounts
        rebuildAccountsIndex()
        capabilities = response.capabilities
        tiboReset = response.tiboReset
        updatedAt = response.updatedAt
        pollSeconds = Self.clampedPollSeconds(response.pollSeconds)
        isUsingCachedData = fromCache
    }

    private func replace(_ account: AccountSnapshot) {
        if let index = accounts.firstIndex(where: { $0.id == account.id }) {
            accounts[index] = account
        } else {
            accounts.append(account)
        }
        accountsByID[account.id] = account
        updatedAt = max(updatedAt, account.checkedAt)
    }

    private func rebuildAccountsIndex() {
        var index: [String: AccountSnapshot] = [:]
        index.reserveCapacity(accounts.count)
        for account in accounts {
            index[account.id] = account
        }
        accountsByID = index
    }

    private static func expiredSession(from session: LoginSession) -> LoginSession {
        LoginSession(
            sessionID: session.sessionID,
            accountID: session.accountID,
            status: "expired",
            verificationURL: session.verificationURL,
            userCode: session.userCode,
            expiresAt: session.expiresAt,
            error: session.error ?? "Mã xác nhận đã hết hạn. Vui lòng tạo lại.",
            account: session.account
        )
    }

    nonisolated static func clampedPollSeconds(_ seconds: Int) -> Int {
        min(3_600, max(60, seconds))
    }
}
