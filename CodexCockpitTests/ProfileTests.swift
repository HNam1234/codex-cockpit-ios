import XCTest
@testable import CodexCockpit

final class ProfileTests: XCTestCase {
    func testOriginalFiveProfilesKeepTheirPersistentStores() {
        XCTAssertEqual(WebProfile.persistentIdentifier(for: "1"), UUID(uuidString: "C0D3C001-0000-4000-8000-000000000001"))
        XCTAssertEqual(WebProfile.persistentIdentifier(for: "5"), UUID(uuidString: "C0D3C005-0000-4000-8000-000000000005"))
    }

    func testAdditionalProfilesGetStableUniqueStores() {
        let first = WebProfile.persistentIdentifier(for: "account-27")
        XCTAssertEqual(first, WebProfile.persistentIdentifier(for: "account-27"))
        XCTAssertNotEqual(first, WebProfile.persistentIdentifier(for: "account-28"))
    }

    func testNativeAPIUsesPrivateEndpoints() {
        XCTAssertEqual(AppURLs.endpoint("app-status").host, "mach-dns.tail2e377d.ts.net")
        XCTAssertEqual(AppURLs.endpoint("app-status").path, "/codex/app-status")
        XCTAssertEqual(AppURLs.endpoint("app-auth/start").path, "/codex/app-auth/start")
        XCTAssertEqual(AppURLs.endpoint("app-reset-credit").path, "/codex/app-reset-credit")
    }

    func testDeviceLoginIsOfficialOpenAIHost() {
        XCTAssertEqual(AppURLs.deviceLogin.host, "auth.openai.com")
        XCTAssertEqual(AppURLs.deviceLogin.path, "/codex/device")
    }

    func testStatusPollingIntervalIsClampedToSafeActiveRange() {
        XCTAssertEqual(CockpitStore.clampedPollSeconds(0), 60)
        XCTAssertEqual(CockpitStore.clampedPollSeconds(30), 60)
        XCTAssertEqual(CockpitStore.clampedPollSeconds(900), 900)
        XCTAssertEqual(CockpitStore.clampedPollSeconds(7_200), 3_600)
    }

    func testTiboPresentationExposesStateFreshnessAndSource() {
        let post = TiboResetStatus.Post(
            text: "A reset hint",
            id: "post-1",
            createdAt: "2026-11-14T06:00:00Z",
            url: "https://x.com/thsottiaux/status/post-1"
        )
        let signal = TiboResetStatus(
            status: "likely",
            kind: "hint",
            message: "Likely today",
            latestAt: nil,
            pendingAt: nil,
            fetchedAt: 100,
            source: "OpenTheRank",
            xSource: "@thsottiaux",
            latestPost: nil,
            hintPost: post,
            probabilityToday: 80,
            probabilityBasis: "history+x",
            stale: false
        )

        XCTAssertEqual(signal.presentationStatus, "CÓ KHẢ NĂNG")
        XCTAssertEqual(signal.presentationIcon, "sparkles")
        XCTAssertEqual(signal.presentationURL, URL(string: post.url))
        XCTAssertEqual(signal.presentationSource, "@thsottiaux")
    }

    func testAccountSnapshotDecodesSubscriptionExpiryAndFormatsCountdown() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let fiveDaysFourHours = Int(now.timeIntervalSince1970) + (5 * 86_400) + (4 * 3_600) + 120
        let json = """
        {
          "id": "1",
          "name": "Codex 1",
          "plan": "plus",
          "subscription_expires_at": \(fiveDaysFourHours),
          "ok": true,
          "windows": [],
          "reset_credits": 2,
          "checked_at": 1700000000
        }
        """

        let snapshot = try JSONDecoder().decode(AccountSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(snapshot.subscriptionExpiresAt, fiveDaysFourHours)
        XCTAssertEqual(snapshot.subscriptionRemainingBadge(now: now), "Còn 5n 4g")
        XCTAssertEqual(snapshot.subscriptionRemainingDetail(now: now), "Còn 5 ngày 4 giờ")
        XCTAssertEqual(snapshot.resetCredits, 2)

        let afterExpiry = Date(timeIntervalSince1970: TimeInterval(fiveDaysFourHours + 60))
        XCTAssertEqual(snapshot.subscriptionRemainingBadge(now: afterExpiry), "Hết hạn")
        XCTAssertEqual(snapshot.subscriptionRemainingDetail(now: afterExpiry), "Đã hết hạn")
    }

    func testQuotaWindowFormatsRemainingDuration() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let futureWindow = QuotaWindow(
            label: "5 giờ",
            remainingPercent: 80,
            usedPercent: 20,
            resetsAt: 1_700_000_000 + (2 * 3_600) + (15 * 60),
            windowMinutes: 300
        )
        let pastWindow = QuotaWindow(
            label: "5 giờ",
            remainingPercent: 80,
            usedPercent: 20,
            resetsAt: 1_699_999_000,
            windowMinutes: 300
        )

        XCTAssertEqual(futureWindow.remainingDurationText(now: now), "còn 2g 15p")
        XCTAssertEqual(pastWindow.remainingDurationText(now: now), "đang cập nhật")
    }
}
