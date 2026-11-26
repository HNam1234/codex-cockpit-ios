import Combine
import Foundation
import WebKit

@MainActor
final class WebIdentityScanner: ObservableObject {
    private var lastScanByProfile: [String: Date] = [:]
    private let rescanCooldown: TimeInterval

    init(rescanCooldown: TimeInterval = 300) {
        self.rescanCooldown = rescanCooldown
    }

    func invalidateProfile(_ profileID: String) {
        lastScanByProfile.removeValue(forKey: profileID)
    }

    func resetCooldown() {
        lastScanByProfile.removeAll()
    }

    func scan(
        profiles: [WebProfile],
        force: Bool = false,
        onIdentity: (String, WebAccountIdentity) -> Void
    ) async {
        let now = Date()
        let candidates = profiles.filter { profile in
            if force { return true }
            guard let lastScan = lastScanByProfile[profile.id] else { return true }
            return now.timeIntervalSince(lastScan) >= rescanCooldown
        }
        guard !candidates.isEmpty else { return }

        let maxConcurrent = 2
        await withTaskGroup(of: (String, WebAccountIdentity?).self) { group in
            var nextIndex = 0

            while nextIndex < min(maxConcurrent, candidates.count) {
                let profile = candidates[nextIndex]
                nextIndex += 1
                group.addTask { @MainActor in
                    (profile.id, await self.detectIdentity(in: profile))
                }
            }

            while let (profileID, identity) = await group.next() {
                if !Task.isCancelled {
                    lastScanByProfile[profileID] = Date()
                }
                if let identity {
                    onIdentity(profileID, identity)
                }

                if nextIndex < candidates.count && !Task.isCancelled {
                    let profile = candidates[nextIndex]
                    nextIndex += 1
                    group.addTask { @MainActor in
                        (profile.id, await self.detectIdentity(in: profile))
                    }
                }
            }
        }
    }

    private func detectIdentity(in profile: WebProfile) async -> WebAccountIdentity? {
        guard !Task.isCancelled else { return nil }
        let dataStore = ProfileDataStore.store(for: profile.dataStoreIdentifier)
        guard await hasSessionDomainData(in: dataStore), !Task.isCancelled else {
            return nil
        }

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = WKWebView(frame: .zero, configuration: configuration)
        let waiter = NavigationWaiter()
        webView.navigationDelegate = waiter
        defer {
            webView.stopLoading()
            webView.navigationDelegate = nil
        }

        let timeoutTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(12))
            waiter.finish(success: false)
        }
        defer { timeoutTask.cancel() }

        webView.load(URLRequest(
            url: AppURLs.chatGPTSession,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 12
        ))

        let loaded = await waiter.wait()
        guard loaded,
              !Task.isCancelled,
              webView.url?.host?.lowercased() == AppURLs.chatGPT.host else {
            return nil
        }

        return await WebIdentityBridge.identityFromSessionDocument(in: webView)
    }

    private func hasSessionDomainData(in dataStore: WKWebsiteDataStore) async -> Bool {
        await withCheckedContinuation { continuation in
            dataStore.fetchDataRecords(ofTypes: [WKWebsiteDataTypeCookies]) { records in
                let hasMatch = records.contains { record in
                    let domain = record.displayName.lowercased()
                    return domain.contains("chatgpt.com") || domain.contains("openai.com")
                }
                continuation.resume(returning: hasMatch)
            }
        }
    }
}

@MainActor
private final class NavigationWaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Bool, Never>?
    private var finished = false

    func wait() async -> Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if finished {
                    continuation.resume(returning: false)
                } else {
                    self.continuation = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finish(success: false)
            }
        }
    }

    func finish(success: Bool) {
        guard !finished else { return }
        finished = true
        continuation?.resume(returning: success)
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finish(success: true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(success: false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(success: false)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(success: false)
    }
}
