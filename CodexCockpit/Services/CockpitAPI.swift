import Foundation

enum CockpitAPIError: LocalizedError, Equatable {
    case missingToken
    case invalidResponse
    case unauthorized(String)
    case server(String)

    var errorDescription: String? {
        switch self {
        case .missingToken: return "Chưa có token kết nối. Hãy nhập token trong Cài đặt."
        case .invalidResponse: return "Phản hồi từ VPS không hợp lệ."
        case .unauthorized(let message): return message
        case .server(let message): return message
        }
    }

    var isAuthenticationFailure: Bool {
        switch self {
        case .missingToken, .unauthorized:
            return true
        case .invalidResponse, .server:
            return false
        }
    }
}

struct ResetCreditResult: Sendable {
    let outcome: String
    let account: AccountSnapshot
}

protocol CockpitAPIClient: Sendable {
    func status() async throws -> NativeStatusResponse
    func refresh(accountID: String) async throws -> AccountSnapshot
    func startAuthorization(accountID: String) async throws -> LoginSession
    func authorizationStatus(sessionID: String) async throws -> LoginSession
    func consumeResetCredit(accountID: String, idempotencyKey: String) async throws -> ResetCreditResult
}

actor CockpitAPI: CockpitAPIClient {
    static let shared = CockpitAPI()

    private let credentials: CockpitCredentialStore
    private let session: URLSession
    private let decoder = JSONDecoder()
    private var cachedToken: String?

    init(
        credentials: CockpitCredentialStore = .shared,
        session: URLSession = CockpitAPI.makeSession()
    ) {
        self.credentials = credentials
        self.session = session
    }

    func invalidateCredentialCache() {
        cachedToken = nil
    }

    func status() async throws -> NativeStatusResponse {
        try await post("app-status", values: [:], retryOnTransientError: true, as: NativeStatusResponse.self)
    }

    func refresh(accountID: String) async throws -> AccountSnapshot {
        let envelope = try await post(
            "app-refresh",
            values: ["account_id": accountID],
            retryOnTransientError: true,
            as: AccountEnvelope.self
        )
        return envelope.account
    }

    func startAuthorization(accountID: String) async throws -> LoginSession {
        let envelope = try await post(
            "app-auth/start",
            values: ["account_id": accountID],
            retryOnTransientError: false,
            as: LoginEnvelope.self
        )
        return envelope.login
    }

    func authorizationStatus(sessionID: String) async throws -> LoginSession {
        let envelope = try await post(
            "app-auth/status",
            values: ["session_id": sessionID],
            retryOnTransientError: true,
            as: LoginEnvelope.self
        )
        return envelope.login
    }

    func consumeResetCredit(accountID: String, idempotencyKey: String) async throws -> ResetCreditResult {
        let envelope = try await post(
            "app-reset-credit",
            values: ["account_id": accountID, "idempotency_key": idempotencyKey],
            retryOnTransientError: true,
            as: ResetEnvelope.self
        )
        return ResetCreditResult(outcome: envelope.outcome, account: envelope.account)
    }

    private func post<T: Decodable>(
        _ path: String,
        values: [String: String],
        retryOnTransientError: Bool,
        as type: T.Type
    ) async throws -> T {
        let maxAttempts = retryOnTransientError ? 2 : 1
        var lastError: Error?

        for attempt in 1...maxAttempts {
            try Task.checkCancellation()
            do {
                return try await performPost(path, values: values, as: type)
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlError as URLError where urlError.code == .cancelled {
                throw CancellationError()
            } catch {
                lastError = error
                guard attempt < maxAttempts, Self.isTransientNetworkError(error) else {
                    throw error
                }
                try await Task.sleep(for: .milliseconds(350))
            }
        }

        throw lastError ?? CockpitAPIError.invalidResponse
    }

    private func performPost<T: Decodable>(
        _ path: String,
        values: [String: String],
        as type: T.Type
    ) async throws -> T {
        var request = URLRequest(url: AppURLs.endpoint(path))
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let token = try loadToken()
        var fields = values
        fields["k"] = token
        request.httpBody = fields
            .sorted(by: { $0.key < $1.key })
            .map { "\(Self.formEncode($0.key))=\(Self.formEncode($0.value))" }
            .joined(separator: "&")
            .data(using: .utf8)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw CockpitAPIError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let message = (try? decoder.decode(ErrorEnvelope.self, from: data).error)
                ?? "VPS trả lỗi HTTP \(http.statusCode)."
            if http.statusCode == 401 || http.statusCode == 403 {
                cachedToken = nil
                throw CockpitAPIError.unauthorized(message)
            }
            throw CockpitAPIError.server(message)
        }
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw CockpitAPIError.server("Không đọc được dữ liệu từ VPS: \(error.localizedDescription)")
        }
    }

    private func loadToken() throws -> String {
        if let cachedToken { return cachedToken }
        guard let token = try credentials.load() else { throw CockpitAPIError.missingToken }
        cachedToken = token
        return token
    }

    private static func isTransientNetworkError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .timedOut, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return true
        default:
            return false
        }
    }

    private static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 45
        config.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: config)
    }

    private static func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }
}

private struct ErrorEnvelope: Decodable { let error: String }
private struct AccountEnvelope: Decodable { let account: AccountSnapshot }
private struct LoginEnvelope: Decodable { let login: LoginSession }
private struct ResetEnvelope: Decodable {
    let outcome: String
    let account: AccountSnapshot
}
