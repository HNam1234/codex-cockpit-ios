import SwiftUI
import UIKit

struct AccountDetailView: View {
    let accountID: String
    @EnvironmentObject private var store: CockpitStore
    @EnvironmentObject private var mappings: ProfileMappingStore
    @EnvironmentObject private var router: AppRouter
    @State private var showingMapping = false
    @State private var confirmingReset = false
    @State private var resetMessage: String?

    private static let expiryFormat = Date.FormatStyle(date: .numeric, time: .shortened)

    var body: some View {
        ZStack {
            CockpitBackdrop()
            if let account = store.account(id: accountID) {
                TimelineView(.periodic(from: .now, by: 60)) { timeline in
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 22) {
                            accountHero(account, now: timeline.date)
                            quotaCard(account, now: timeline.date)
                            webKitCard
                            actionGrid(account)
                            if let session = store.loginSessions[accountID] {
                                AuthorizationStatusCard(session: session) {
                                    router.openBrowser(
                                        accountID: accountID,
                                        launch: BrowserLaunch(mode: .device, code: session.userCode, verificationURL: session.verificationURL)
                                    )
                                }
                            }
                        }
                        .padding(.horizontal, 16).padding(.bottom, 28)
                    }
                }
            } else {
                ContentUnavailableView("Không tìm thấy tài khoản", systemImage: "person.crop.circle.badge.questionmark")
            }
        }
        .navigationTitle("Chi tiết")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .sheet(isPresented: $showingMapping) { MappingPicker(accountID: accountID) }
        .confirmationDialog(
            "Dùng 1 trong \(store.account(id: accountID)?.resetCredits ?? 0) reset credit cho \(store.account(id: accountID).map { mappings.displayIdentity(for: $0) } ?? "tài khoản này")?",
            isPresented: $confirmingReset,
            titleVisibility: .visible
        ) {
            Button("Xác nhận reset", role: .destructive) {
                Task {
                    if let outcome = await store.consumeResetCredit(accountID: accountID) {
                        resetMessage = ResetOutcomeFormatter.message(for: outcome)
                    }
                }
            }
        }
        .alert("Reset usage", isPresented: Binding(get: { resetMessage != nil }, set: { if !$0 { resetMessage = nil } })) {
            Button("OK") { resetMessage = nil }
        } message: { Text(resetMessage ?? "") }
    }

    private func accountHero(_ account: AccountSnapshot, now: Date) -> some View {
        VStack(spacing: 13) {
            ProfileArtwork(seed: account.id, symbol: "command", size: 118)
            VStack(spacing: 6) {
                Text(mappings.displayIdentity(for: account)).font(.title2.weight(.bold)).lineLimit(1)
                Text([account.name, account.plan?.uppercased()].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                if let subscriptionState = account.subscriptionState(now: now),
                   let detail = account.subscriptionRemainingDetail(now: now) {
                    subscriptionPill(state: subscriptionState, detail: detail)
                }
            }
            if let error = account.error, !account.ok {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity).padding(.top, 10)
    }

    private func subscriptionPill(state: SubscriptionState, detail: String) -> some View {
        let color: Color
        let expiryDate: Date
        switch state {
        case .expired(let date):
            color = .red
            expiryDate = date
        case .active(let days, _, let date):
            color = days < 3 ? .orange : .green
            expiryDate = date
        }
        return Label(
            "\(detail) · Hết hạn \(expiryDate.formatted(Self.expiryFormat))",
            systemImage: "calendar.badge.clock"
        )
        .font(.caption.weight(.semibold))
        .foregroundStyle(color)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(color.opacity(0.14), in: Capsule())
    }

    private func quotaCard(_ account: AccountSnapshot, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            SectionHeading(title: "Quota", caption: "Còn lại")
            ForEach(account.windows) { window in QuotaProgressRow(window: window, now: now) }
        }
        .padding(18).glassCard()
    }

    private var webKitCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeading(title: "WebKit", caption: "Session riêng")
            HStack(spacing: 12) {
                ProfileArtwork(seed: mappings.profile(for: accountID).id, symbol: "safari.fill", size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(mappings.profile(for: accountID).name).font(.headline)
                    Text("Cookie được giữ khi đổi mapping").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Đổi") { showingMapping = true }.font(.subheadline.weight(.bold))
            }
            Button { router.openBrowser(accountID: accountID) } label: {
                Label("Mở Web", systemImage: "safari.fill")
            }
            .buttonStyle(CapsuleActionStyle(tint: CockpitTheme.accent))
        }
        .padding(18).glassCard()
    }

    private func actionGrid(_ account: AccountSnapshot) -> some View {
        let isBusy = store.busyAccounts.contains(accountID)
        let isResetting = store.resettingAccounts.contains(accountID)
        let serverAllowsReset = store.capabilities?.resetCredit == true
        let canReset = account.resetCredits > 0 && serverAllowsReset && !isBusy

        return VStack(alignment: .leading, spacing: 13) {
            SectionHeading(title: "Điều khiển")
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                actionTile("Cập nhật", icon: "arrow.clockwise", tint: .blue) {
                    Task { await store.refresh(accountID: accountID) }
                }
                actionTile("Ủy quyền lại", icon: "key.horizontal.fill", tint: CockpitTheme.violet) {
                    Task {
                        await store.beginReauthorization(accountID: accountID)
                        if let session = store.loginSessions[accountID], let code = session.userCode {
                            router.openBrowser(
                                accountID: accountID,
                                launch: BrowserLaunch(mode: .device, code: code, verificationURL: session.verificationURL)
                            )
                        }
                    }
                }
            }

            Button {
                confirmingReset = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.counterclockwise.circle.fill")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(canReset ? CockpitTheme.accent : .secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(account.resetCredits > 0 ? "Dùng Reset Credit · \(account.resetCredits)" : "Reset credit · 0")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)
                        Text(resetSubtitle(account: account, serverAllowsReset: serverAllowsReset))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if isResetting {
                        ProgressView().controlSize(.small)
                    } else if canReset {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(15)
                .glassCard(cornerRadius: 20, elevated: false)
                .opacity(canReset || isResetting ? 1 : 0.65)
            }
            .buttonStyle(.plain)
            .disabled(!canReset)
        }
    }

    private func resetSubtitle(account: AccountSnapshot, serverAllowsReset: Bool) -> String {
        if !serverAllowsReset {
            return "VPS chưa bật tính năng reset credit"
        }
        if account.resetCredits > 0 {
            return "Khôi phục ngay hạn mức quota đang dùng"
        }
        return "Tài khoản hiện không có reset credit khả dụng"
    }

    private func actionTile(_ title: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        let isBusy = store.busyAccounts.contains(accountID)
        return Button(action: action) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Image(systemName: icon).font(.title2.weight(.semibold)).foregroundStyle(tint)
                    Spacer()
                    if isBusy { ProgressView().controlSize(.small) }
                }
                Text(title).font(.subheadline.weight(.bold)).foregroundStyle(.primary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
            .padding(15).glassCard(cornerRadius: 20, elevated: false)
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
    }
}

private struct AuthorizationStatusCard: View {
    let session: LoginSession
    let open: () -> Void

    private var statusLabel: String {
        switch session.status {
        case "succeeded": return "Hoàn tất"
        case "expired": return "Hết hạn"
        case "failed": return "Thất bại"
        default: return session.status
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading(title: "Ủy quyền", caption: statusLabel)
            LabeledContent("Trạng thái", value: statusLabel)
            if let code = session.userCode, session.status != "expired" {
                HStack {
                    Text(code).font(.title3.monospaced().weight(.bold)).textSelection(.enabled)
                    Spacer()
                    Button { UIPasteboard.general.string = code } label: { Image(systemName: "doc.on.doc") }
                }
                Button("Mở trang xác nhận trong WebKit này", action: open)
            }
            if let error = session.error { Text(error).foregroundStyle(.red) }
        }
        .padding(18).glassCard()
    }
}

private struct MappingPicker: View {
    let accountID: String
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var mappings: ProfileMappingStore
    @EnvironmentObject private var store: CockpitStore

    var body: some View {
        NavigationStack {
            List(mappings.profiles) { profile in
                let ownerID = mappings.mappedAccountID(for: profile.id)
                let owner = ownerID.flatMap { store.account(id: $0) }
                Button {
                    mappings.assign(accountID: accountID, to: profile.id)
                    dismiss()
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(profile.name).foregroundStyle(.primary)
                            Text(owner.map { mappings.displayIdentity(for: $0) } ?? "Trống")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if mappings.profile(for: accountID).id == profile.id {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.blue)
                        }
                    }
                }
            }
            .navigationTitle("Chọn WebKit")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Đóng") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) { Button { mappings.addProfile() } label: { Image(systemName: "plus") } }
            }
        }
    }
}

struct AccountBrowserView: View {
    let accountID: String?
    let launch: BrowserLaunch
    let profileBinding: BrowserProfileBinding
    @EnvironmentObject private var store: CockpitStore
    @EnvironmentObject private var mappings: ProfileMappingStore
    @EnvironmentObject private var identityScanner: WebIdentityScanner
    @ObservedObject private var browser: BrowserState
    @State private var showingCodeEntry = false
    @State private var showingClear = false
    @State private var isClearingSession = false
    @State private var clearErrorMessage: String?
    @State private var identityStatusMessage: String?
    @State private var webViewGeneration = UUID()

    @MainActor
    init(
        accountID: String?,
        launch: BrowserLaunch,
        profileBinding: BrowserProfileBinding
    ) {
        self.accountID = accountID
        self.launch = launch
        self.profileBinding = profileBinding
        _browser = ObservedObject(
            wrappedValue: WebViewPool.shared.browserState(
                for: WebProfile(id: profileBinding.profileID)
            )
        )
    }

    var body: some View {
        let profile = profileBinding.profile(in: mappings)
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                if isClearingSession {
                    ProgressView("Đang xóa session…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProfileWebView(
                        profile: profile,
                        initialRequest: URLRequest(url: initialURL),
                        state: browser,
                        onIdentityDetected: { identity in
                            mappings.record(identity: identity, for: profile.id, accounts: store.accounts)
                        }
                    )
                    .id(webViewGeneration)
                }
                if browser.isLoading { ProgressView(value: browser.progress).progressViewStyle(.linear) }
                if let error = browser.errorMessage {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(error).font(.caption).lineLimit(2)
                        Spacer(minLength: 4)
                        Button("Thử lại") { browser.reload() }.font(.caption.weight(.bold))
                        Button { browser.clearError() } label: { Image(systemName: "xmark") }.font(.caption)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.regularMaterial)
                }
            }
            autofillStatusChip
            Divider()
            HStack {
                Button { browser.goBack() } label: { Image(systemName: "chevron.backward") }.disabled(!browser.canGoBack)
                Spacer()
                Button { browser.goForward() } label: { Image(systemName: "chevron.forward") }.disabled(!browser.canGoForward)
                Spacer()
                Text(browser.currentURL?.host ?? profile.name).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button {
                    if browser.isLoading { browser.stopLoading() } else { browser.reload() }
                } label: {
                    Image(systemName: browser.isLoading ? "xmark" : "arrow.clockwise")
                }
                Spacer()
                Button { presentCodeEntry(for: profile) } label: { Image(systemName: "key.horizontal") }
            }
            .padding(.horizontal, 20).padding(.vertical, 11).background(.bar)
        }
        .navigationTitle(profile.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("ChatGPT") { browser.open(AppURLs.chatGPT) }
                    Button("Đồng bộ tài khoản") {
                        Task {
                            if let identity = await browser.detectIdentity() {
                                mappings.record(identity: identity, for: profile.id, accounts: store.accounts)
                                identityStatusMessage = "Đã đồng bộ: \(identity.label)"
                            } else {
                                identityStatusMessage = "Chưa tìm thấy phiên ChatGPT đang đăng nhập trên trang này."
                            }
                        }
                    }
                    if let url = browser.currentURL {
                        Button("Sao chép URL") { UIPasteboard.general.string = url.absoluteString }
                    }
                    Button("Nhập device code") { presentCodeEntry(for: profile) }
                    Button("Xóa session", role: .destructive) { showingClear = true }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .onAppear {
            WebViewPool.shared.setVisible(true, profileID: profile.id)
            if launch.mode == .device {
                let normalized = launch.code.map(DeviceCode.normalize)
                browser.openDeviceLogin(code: normalized)
                if let normalized, !normalized.isEmpty {
                    UIPasteboard.general.string = normalized
                }
            }
        }
        .onDisappear {
            WebViewPool.shared.setVisible(false, profileID: profile.id)
        }
        .sheet(isPresented: $showingCodeEntry) {
            DeviceCodeSheet { code in
                if !code.isEmpty { UIPasteboard.general.string = code }
                browser.openDeviceLogin(code: code)
                showingCodeEntry = false
            }
            .presentationDetents([.medium])
        }
        .confirmationDialog("Xóa cookie và session của \(profile.name)?", isPresented: $showingClear) {
            Button("Xóa profile", role: .destructive) {
                Task {
                    isClearingSession = true
                    WebViewPool.shared.evict(profileID: profile.id)
                    do {
                        try await ProfileDataStore.clear(identifier: profile.dataStoreIdentifier)
                        mappings.clearIdentity(for: profile.id)
                        identityScanner.invalidateProfile(profile.id)
                        webViewGeneration = UUID()
                    } catch {
                        clearErrorMessage = error.localizedDescription
                    }
                    isClearingSession = false
                }
            }
        }
        .alert("Không thể xóa session", isPresented: Binding(get: { clearErrorMessage != nil }, set: { if !$0 { clearErrorMessage = nil } })) {
            Button("OK") { clearErrorMessage = nil }
        } message: { Text(clearErrorMessage ?? "") }
        .alert("Đồng bộ WebKit", isPresented: Binding(get: { identityStatusMessage != nil }, set: { if !$0 { identityStatusMessage = nil } })) {
            Button("OK") { identityStatusMessage = nil }
        } message: { Text(identityStatusMessage ?? "") }
    }

    private var initialURL: URL {
        if let value = launch.verificationURL, let url = URL(string: value) { return url }
        return launch.mode == .device ? AppURLs.deviceLogin : AppURLs.chatGPT
    }

    private func presentCodeEntry(for profile: WebProfile) {
        WebViewPool.shared.prewarm(profile: profile)
        showingCodeEntry = true
    }

    @ViewBuilder
    private var autofillStatusChip: some View {
        switch browser.autofillStatus {
        case .filled:
            Label("Đã điền code ✓", systemImage: "checkmark.circle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.green)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .frame(maxWidth: .infinity)
                .background(.bar)
        case .notFound:
            Label("Không tìm thấy ô — đã copy code, hãy dán", systemImage: "doc.on.clipboard")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .frame(maxWidth: .infinity)
                .background(.bar)
        case .idle, .waiting:
            EmptyView()
        }
    }
}

private struct DeviceCodeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    let onOpen: (String) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("Device login code") {
                    TextField("ABCD-EFGH", text: $code)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                        .font(.system(.title3, design: .monospaced, weight: .semibold))
                        .onChange(of: code) { _, newValue in
                            let normalized = DeviceCode.normalize(newValue)
                            if normalized != newValue { code = normalized }
                        }
                    Text("Mã chỉ được copy cục bộ và điền vào auth.openai.com trong WebKit đang mở.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Ủy quyền thiết bị")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Mở OpenAI") {
                        onOpen(DeviceCode.normalize(code))
                    }
                }
            }
        }
    }
}
