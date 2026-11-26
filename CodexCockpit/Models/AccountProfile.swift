import CryptoKit
import Foundation
import SwiftUI

struct WebProfile: Identifiable, Hashable, Codable, Sendable {
    let id: String

    var name: String { "WebKit \(id)" }
    var dataStoreIdentifier: UUID { Self.persistentIdentifier(for: id) }

    var tint: Color {
        let palette: [Color] = [.blue, .cyan, .green, .orange, .purple, .pink, .indigo, .mint]
        let total = id.utf8.reduce(UInt64(0)) { ($0 &* 31) &+ UInt64($1) }
        return palette[Int(total % UInt64(palette.count))]
    }

    static func persistentIdentifier(for id: String) -> UUID {
        // These five identifiers shipped in 1.0.x. Never change them: they own the existing cookies.
        if let number = Int(id), (1...5).contains(number) {
            return UUID(uuidString: String(format: "C0D3C%03d-0000-4000-8000-%012d", number, number))!
        }
        let digest = SHA256.hash(data: Data("CodexCockpit.Profile.\(id)".utf8))
        let hex = digest.prefix(16).map { String(format: "%02X", $0) }.joined()
        let value = "\(hex.prefix(8))-\(hex.dropFirst(8).prefix(4))-4\(hex.dropFirst(13).prefix(3))-8\(hex.dropFirst(17).prefix(3))-\(hex.dropFirst(20).prefix(12))"
        return UUID(uuidString: value)!
    }
}

struct BrowserProfileBinding: Hashable {
    let profileID: String

    @MainActor
    init(accountID: String, mappings: ProfileMappingStore) {
        profileID = mappings.profile(for: accountID).id
    }

    init(profileID: String) {
        self.profileID = profileID
    }

    @MainActor
    func profile(in mappings: ProfileMappingStore) -> WebProfile {
        mappings.profile(id: profileID)
    }
}

enum SubscriptionDurationFormatter {
    static func shortText(seconds: Int) -> String {
        guard seconds > 0 else { return "0 phút" }
        let totalMinutes = seconds / 60
        let totalHours = seconds / 3_600
        let days = totalHours / 24
        let hours = totalHours % 24
        let minutes = totalMinutes % 60
        if days > 0 {
            return hours > 0 ? "\(days)n \(hours)g" : "\(days) ngày"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours)g \(minutes)p" : "\(hours) giờ"
        }
        return minutes > 0 ? "\(minutes) phút" : "<1 phút"
    }

    static func detailedText(seconds: Int) -> String {
        guard seconds > 0 else { return "0 phút" }
        let totalMinutes = seconds / 60
        let totalHours = seconds / 3_600
        let days = totalHours / 24
        let hours = totalHours % 24
        let minutes = totalMinutes % 60
        if days > 0 {
            return hours > 0 ? "\(days) ngày \(hours) giờ" : "\(days) ngày"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours) giờ \(minutes) phút" : "\(hours) giờ"
        }
        return minutes > 0 ? "\(minutes) phút" : "<1 phút"
    }
}

enum SubscriptionState: Equatable {
    case active(days: Int, secondsRemaining: Int, expiresAt: Date)
    case expired(expiresAt: Date)
}

struct QuotaWindow: Codable, Hashable, Identifiable, Sendable {
    let label: String
    let remainingPercent: Double
    let usedPercent: Double
    let resetsAt: Int
    let windowMinutes: Int

    var id: String { "\(label)-\(windowMinutes)-\(resetsAt)" }

    func remainingDurationText(now: Date = Date()) -> String? {
        guard resetsAt > 0 else { return nil }
        let remaining = Int(Date(timeIntervalSince1970: TimeInterval(resetsAt)).timeIntervalSince(now))
        guard remaining > 0 else { return "đang cập nhật" }
        return "còn \(SubscriptionDurationFormatter.shortText(seconds: remaining))"
    }

    enum CodingKeys: String, CodingKey {
        case label
        case remainingPercent = "remaining_percent"
        case usedPercent = "used_percent"
        case resetsAt = "resets_at"
        case windowMinutes = "window_minutes"
    }
}

struct TiboResetStatus: Codable, Hashable, Sendable {
    struct Post: Codable, Hashable, Sendable {
        let text: String
        let id: String
        let createdAt: String
        let url: String

        enum CodingKeys: String, CodingKey {
            case text, id, url
            case createdAt = "created_at"
        }
    }

    let status: String
    let kind: String?
    let message: String
    let latestAt: String?
    let pendingAt: String?
    let fetchedAt: Int
    let source: String
    let xSource: String?
    let latestPost: Post?
    let hintPost: Post?
    let probabilityToday: Int?
    let probabilityBasis: String?
    let stale: Bool

    enum CodingKeys: String, CodingKey {
        case status, kind, message, source, stale
        case xSource = "x_source"
        case latestPost = "latest_post"
        case hintPost = "hint_post"
        case probabilityToday = "probability_today"
        case probabilityBasis = "probability_basis"
        case latestAt = "latest_at"
        case pendingAt = "pending_at"
        case fetchedAt = "fetched_at"
    }
}

struct AccountSnapshot: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let displayName: String?
    let email: String?
    let plan: String?
    let subscriptionExpiresAt: Int?
    let ok: Bool
    let error: String?
    let windows: [QuotaWindow]
    let resetCredits: Int
    let checkedAt: Int

    init(
        id: String,
        name: String,
        displayName: String? = nil,
        email: String? = nil,
        plan: String? = nil,
        subscriptionExpiresAt: Int? = nil,
        ok: Bool,
        error: String? = nil,
        windows: [QuotaWindow],
        resetCredits: Int,
        checkedAt: Int
    ) {
        self.id = id
        self.name = name
        self.displayName = displayName
        self.email = email
        self.plan = plan
        self.subscriptionExpiresAt = subscriptionExpiresAt
        self.ok = ok
        self.error = error
        self.windows = windows
        self.resetCredits = resetCredits
        self.checkedAt = checkedAt
    }

    var identity: String { displayName ?? email ?? name }

    func subscriptionState(now: Date = Date()) -> SubscriptionState? {
        guard let subscriptionExpiresAt, subscriptionExpiresAt > 0 else { return nil }
        let expiryDate = Date(timeIntervalSince1970: TimeInterval(subscriptionExpiresAt))
        let remaining = Int(expiryDate.timeIntervalSince(now))
        guard remaining > 0 else { return .expired(expiresAt: expiryDate) }
        return .active(days: remaining / 86_400, secondsRemaining: remaining, expiresAt: expiryDate)
    }

    func subscriptionRemainingBadge(now: Date = Date()) -> String? {
        guard let state = subscriptionState(now: now) else { return nil }
        switch state {
        case .expired:
            return "Hết hạn"
        case .active(_, let secondsRemaining, _):
            return "Còn \(SubscriptionDurationFormatter.shortText(seconds: secondsRemaining))"
        }
    }

    func subscriptionRemainingDetail(now: Date = Date()) -> String? {
        guard let state = subscriptionState(now: now) else { return nil }
        switch state {
        case .expired:
            return "Đã hết hạn"
        case .active(_, let secondsRemaining, _):
            return "Còn \(SubscriptionDurationFormatter.detailedText(seconds: secondsRemaining))"
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, name, email, plan, ok, error, windows
        case displayName = "display_name"
        case subscriptionExpiresAt = "subscription_expires_at"
        case resetCredits = "reset_credits"
        case checkedAt = "checked_at"
    }
}

struct AppCapabilities: Codable, Hashable, Sendable {
    let reauthorize: Bool
    let refreshUsage: Bool
    let resetCredit: Bool
    let dynamicProfiles: Bool

    enum CodingKeys: String, CodingKey {
        case reauthorize
        case refreshUsage = "refresh_usage"
        case resetCredit = "reset_credit"
        case dynamicProfiles = "dynamic_profiles"
    }
}

struct NativeStatusResponse: Codable, Sendable {
    let generatedAt: Int
    let updatedAt: Int
    let pollSeconds: Int
    let capabilities: AppCapabilities
    let tiboReset: TiboResetStatus?
    let accounts: [AccountSnapshot]

    enum CodingKeys: String, CodingKey {
        case accounts, capabilities
        case tiboReset = "tibo_reset"
        case generatedAt = "generated_at"
        case updatedAt = "updated_at"
        case pollSeconds = "poll_seconds"
    }
}

struct LoginSession: Decodable, Hashable {
    let sessionID: String
    let accountID: String
    let status: String
    let verificationURL: String?
    let userCode: String?
    let expiresAt: Int
    let error: String?
    let account: AccountSnapshot?

    enum CodingKeys: String, CodingKey {
        case status, error, account
        case sessionID = "session_id"
        case accountID = "account_id"
        case verificationURL = "verification_url"
        case userCode = "user_code"
        case expiresAt = "expires_at"
    }
}

enum BrowserMode: String, Hashable {
    case web
    case device
}

struct BrowserLaunch: Hashable {
    let mode: BrowserMode
    let code: String?
    let verificationURL: String?

    static let web = BrowserLaunch(mode: .web, code: nil, verificationURL: nil)
}

enum AppRoute: Hashable {
    case accountDetail(String)
    case browser(String, BrowserLaunch)
    case profileBrowser(String, BrowserLaunch)
}

enum AppTab: Hashable {
    case cockpit
    case profiles
    case settings
}

@MainActor
final class AppRouter: ObservableObject {
    @Published var selectedTab: AppTab = .cockpit
    @Published var cockpitPath = NavigationPath()
    @Published var profilePath = NavigationPath()

    func showAccount(_ accountID: String) {
        append(AppRoute.accountDetail(accountID))
    }

    func openBrowser(accountID: String, launch: BrowserLaunch = .web) {
        append(AppRoute.browser(accountID, launch))
    }

    func openProfileBrowser(profileID: String, launch: BrowserLaunch = .web) {
        append(AppRoute.profileBrowser(profileID, launch))
    }

    private func append(_ route: AppRoute) {
        switch selectedTab {
        case .cockpit, .settings:
            cockpitPath.append(route)
        case .profiles:
            profilePath.append(route)
        }
    }
}

@MainActor
final class ProfileMappingStore: ObservableObject {
    @Published private(set) var mappings: [String: String]
    @Published private(set) var profiles: [WebProfile]
    @Published private(set) var webIdentities: [String: WebAccountIdentity]

    private var reverseMappings: [String: String] = [:]
    private var profilesByID: [String: WebProfile] = [:]

    private let mappingKey = "CodexCockpit.profileMappings.v1"
    private let countKey = "CodexCockpit.profileCount.v1"
    private let identityKey = "CodexCockpit.webIdentities.v1"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        mappings = defaults.dictionary(forKey: mappingKey) as? [String: String] ?? [:]
        if let data = defaults.data(forKey: identityKey),
           let decoded = try? JSONDecoder().decode([String: WebAccountIdentity].self, from: data) {
            webIdentities = decoded
        } else {
            webIdentities = [:]
        }
        let count = max(5, defaults.integer(forKey: countKey))
        profiles = (1...count).map { WebProfile(id: String($0)) }
        rebuildIndexes()
    }

    func synchronize(accounts: [AccountSnapshot]) {
        var changed = false
        let targetCount = max(5, accounts.count)
        if profiles.count < targetCount {
            var nextID = (profiles.compactMap { Int($0.id) }.max() ?? 0) + 1
            var expanded = profiles
            expanded.reserveCapacity(targetCount)
            while expanded.count < targetCount {
                expanded.append(WebProfile(id: String(nextID)))
                nextID += 1
            }
            profiles = expanded
            changed = true
        }

        var used = Set(mappings.values)
        for account in accounts where mappings[account.id] == nil {
            let preferred = profiles.first(where: { $0.id == account.id && !used.contains($0.id) })
            let available = preferred ?? profiles.first(where: { !used.contains($0.id) })
            if let available {
                mappings[account.id] = available.id
                used.insert(available.id)
                changed = true
            }
        }

        let uniqueEmailToAccount = Self.uniqueEmailIndex(for: accounts)
        for (profileID, identity) in webIdentities {
            if let email = identity.normalizedEmail,
               let accountID = uniqueEmailToAccount[email],
               assignMapping(accountID: accountID, to: profileID) {
                changed = true
            }
        }

        if changed {
            rebuildIndexes()
            save()
        }
    }

    func profile(for accountID: String) -> WebProfile {
        let profileID = mappings[accountID] ?? accountID
        return profile(id: profileID)
    }

    func profile(id profileID: String) -> WebProfile {
        profilesByID[profileID] ?? WebProfile(id: profileID)
    }

    func mappedAccountID(for profileID: String) -> String? {
        reverseMappings[profileID]
    }

    func assign(accountID: String, to profileID: String) {
        guard assignMapping(accountID: accountID, to: profileID) else { return }
        rebuildIndexes()
        save()
    }

    func record(identity: WebAccountIdentity, for profileID: String, accounts: [AccountSnapshot]) {
        let identityChanged = webIdentities[profileID] != identity
        if identityChanged {
            webIdentities[profileID] = identity
        }

        var mappingChanged = false
        if let accountID = uniqueAccountID(matching: identity, accounts: accounts) {
            mappingChanged = assignMapping(accountID: accountID, to: profileID)
        }

        if mappingChanged {
            rebuildIndexes()
        }
        if identityChanged || mappingChanged {
            save()
        }
    }

    func displayIdentity(for account: AccountSnapshot) -> String {
        let profileID = mappings[account.id] ?? account.id
        if let identity = webIdentities[profileID] {
            return identity.label
        }
        return Self.nonEmpty(account.displayName)
            ?? Self.nonEmpty(account.email)
            ?? account.name
    }

    func webIdentity(for profileID: String) -> WebAccountIdentity? {
        webIdentities[profileID]
    }

    func clearIdentity(for profileID: String) {
        guard webIdentities.removeValue(forKey: profileID) != nil else { return }
        save()
    }

    @discardableResult
    private func assignMapping(accountID: String, to profileID: String) -> Bool {
        let oldProfile = mappings[accountID]
        let conflictingAccount = mappings.first(where: { $0.key != accountID && $0.value == profileID })?.key
        if oldProfile == profileID && conflictingAccount == nil {
            return false
        }
        if let other = conflictingAccount {
            if let oldProfile { mappings[other] = oldProfile } else { mappings.removeValue(forKey: other) }
        }
        mappings[accountID] = profileID
        return true
    }

    private func rebuildIndexes() {
        var reverse: [String: String] = [:]
        reverse.reserveCapacity(mappings.count)
        for (accountID, profileID) in mappings {
            reverse[profileID] = accountID
        }
        reverseMappings = reverse

        var byID: [String: WebProfile] = [:]
        byID.reserveCapacity(profiles.count)
        for profile in profiles {
            byID[profile.id] = profile
        }
        profilesByID = byID
    }

    private func uniqueAccountID(
        matching identity: WebAccountIdentity,
        accounts: [AccountSnapshot]
    ) -> String? {
        guard let email = identity.normalizedEmail else { return nil }
        let matches = accounts.filter { $0.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == email }
        return matches.count == 1 ? matches[0].id : nil
    }

    private static func uniqueEmailIndex(for accounts: [AccountSnapshot]) -> [String: String] {
        var grouped: [String: [String]] = [:]
        for account in accounts {
            guard let email = account.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !email.isEmpty else { continue }
            grouped[email, default: []].append(account.id)
        }
        var unique: [String: String] = [:]
        for (email, ids) in grouped where ids.count == 1 {
            unique[email] = ids[0]
        }
        return unique
    }

    func addProfile(save shouldSave: Bool = true) {
        let next = (profiles.compactMap { Int($0.id) }.max() ?? 0) + 1
        let profile = WebProfile(id: String(next))
        profiles.append(profile)
        profilesByID[profile.id] = profile
        if shouldSave { save() }
    }

    private func save() {
        defaults.set(mappings, forKey: mappingKey)
        defaults.set(profiles.count, forKey: countKey)
        if let data = try? JSONEncoder().encode(webIdentities) {
            defaults.set(data, forKey: identityKey)
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

enum AppURLs {
    static let base = URL(string: "https://mach-dns.tail2e377d.ts.net/codex/")!
    static let chatGPT = URL(string: "https://chatgpt.com/")!
    static let chatGPTSession = URL(string: "https://chatgpt.com/api/auth/session")!
    static let deviceLogin = URL(string: "https://auth.openai.com/codex/device")!

    static func endpoint(_ path: String) -> URL {
        URL(string: path, relativeTo: base)!.absoluteURL
    }
}
