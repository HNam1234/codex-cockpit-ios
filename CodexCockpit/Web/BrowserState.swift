import Foundation
import WebKit

@MainActor
final class BrowserState: ObservableObject {
    @Published var title = ""
    @Published var currentURL: URL?
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var isLoading = false
    @Published var progress = 0.0
    @Published var errorMessage: String?
    @Published var autofillStatus: AutofillStatus = .idle

    weak var webView: WKWebView?
    var pendingRequest: URLRequest?
    private var autofillStatusResetTask: Task<Void, Never>?
    var pendingDeviceCode: String? {
        didSet {
            guard pendingDeviceCode != nil else { return }
            setAutofillStatus(.waiting)
            fillPendingDeviceCodeIfPossible()
        }
    }

    func open(_ url: URL) {
        errorMessage = nil
        let request = URLRequest(url: url, cachePolicy: .reloadRevalidatingCacheData)
        if let webView {
            webView.load(request)
        } else {
            pendingRequest = request
        }
    }

    func open(_ request: URLRequest) {
        errorMessage = nil
        if let webView {
            webView.load(request)
        } else {
            pendingRequest = request
        }
    }

    func openDeviceLogin(code: String? = nil) {
        let normalized = code.map(DeviceCode.normalize) ?? ""
        pendingDeviceCode = normalized.isEmpty ? nil : normalized
        if DeviceCodeAutofill.supports(webView?.url) { return }
        open(AppURLs.deviceLogin)
    }

    func fillPendingDeviceCodeIfPossible() {
        guard let code = pendingDeviceCode,
              let webView,
              webView.isLoading == false,
              DeviceCodeAutofill.supports(webView.url) else { return }

        setAutofillStatus(.waiting)
        DeviceCodeAutofill.fill(code: code, in: webView) { [weak self] started in
            guard let self, !started, self.pendingDeviceCode != nil else { return }
            self.setAutofillStatus(.notFound)
        }
    }

    func handleAutofillMessage(type: String) {
        switch type {
        case "codeFilled":
            setAutofillStatus(.filled, resetAfterNanoseconds: 4_000_000_000)
            pendingDeviceCode = nil
        case "codeNotFound":
            setAutofillStatus(.notFound)
        default:
            break
        }
    }

    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }
    func reload() {
        errorMessage = nil
        webView?.reload()
    }
    func stopLoading() { webView?.stopLoading() }
    func clearError() { errorMessage = nil }

    func detectIdentity() async -> WebAccountIdentity? {
        guard let webView else { return nil }
        return await WebIdentityBridge.detectChatGPTSession(in: webView)
    }

    func attach(_ webView: WKWebView, initialRequest: URLRequest? = nil) {
        self.webView = webView
        if let pendingRequest {
            open(pendingRequest)
            self.pendingRequest = nil
        } else if webView.url == nil, let initialRequest {
            open(initialRequest)
        }
        update(from: webView)
        fillPendingDeviceCodeIfPossible()
    }

    func update(from webView: WKWebView) {
        let newTitle = webView.title ?? ""
        if title != newTitle { title = newTitle }

        let newURL = webView.url
        if currentURL != newURL { currentURL = newURL }

        if !DeviceCodeAutofill.supports(newURL), autofillStatus != .idle {
            setAutofillStatus(.idle)
        }
        if canGoBack != webView.canGoBack { canGoBack = webView.canGoBack }
        if canGoForward != webView.canGoForward { canGoForward = webView.canGoForward }
        if isLoading != webView.isLoading { isLoading = webView.isLoading }

        let newProgress = webView.estimatedProgress
        if abs(progress - newProgress) >= 0.01 || newProgress >= 1.0 || newProgress <= 0.0 {
            if progress != newProgress { progress = newProgress }
        }
    }

    private func setAutofillStatus(
        _ status: AutofillStatus,
        resetAfterNanoseconds delay: UInt64? = nil
    ) {
        autofillStatusResetTask?.cancel()
        autofillStatusResetTask = nil
        if autofillStatus != status {
            autofillStatus = status
        }

        guard let delay else { return }
        autofillStatusResetTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            self?.autofillStatus = .idle
        }
    }
}
