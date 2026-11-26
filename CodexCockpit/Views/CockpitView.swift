import SwiftUI

struct CockpitView: View {
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var store: CockpitStore
    @EnvironmentObject private var mappings: ProfileMappingStore
    @EnvironmentObject private var credentials: CockpitCredentialModel
    @State private var resetConfirmAccount: AccountSnapshot?
    @State private var resetMessage: String?

    var body: some View {
        Group {
            if ProcessInfo.processInfo.environment["UITEST_MODE"] == "static" {
                Text("Cockpit ready").accessibilityIdentifier("cockpit-ready")
            } else {
                ZStack {
                    CockpitBackdrop()
                    ScrollView(showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 13) {
                            heroHeader
                            if let signal = store.tiboReset { TiboResetBanner(signal: signal) }
                            accountShelf
                        }
                        .padding(.horizontal, 13).padding(.bottom, 18)
                    }
                    .scrollBounceBehavior(.always)
                    .refreshable {
                        if credentials.isConfigured { await store.refreshAll() }
                    }
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await store.refreshAll() } } label: {
                    ZStack {
                        Circle().fill(.thinMaterial).frame(width: 34, height: 34)
                        if store.isLoading { ProgressView().controlSize(.small) }
                        else { Image(systemName: "arrow.clockwise").font(.subheadline.weight(.bold)) }
                    }
                }
                .disabled(store.isLoading || !credentials.isConfigured)
            }
        }
        .alert("Không thể cập nhật", isPresented: errorBinding) {
            Button("Thử lại") {
                store.errorMessage = nil
                Task { await store.refreshAll() }
            }
            Button("OK", role: .cancel) { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "Lỗi không xác định") }
        .confirmationDialog(
            "Dùng một reset credit cho \(resetConfirmAccount.map { mappings.displayIdentity(for: $0) } ?? "tài khoản này")?",
            isPresented: Binding(get: { resetConfirmAccount != nil }, set: { if !$0 { resetConfirmAccount = nil } }),
            titleVisibility: .visible
        ) {
            if let target = resetConfirmAccount {
                Button("Xác nhận reset (còn \(target.resetCredits))", role: .destructive) {
                    resetConfirmAccount = nil
                    Task {
                        if let outcome = await store.consumeResetCredit(accountID: target.id) {
                            resetMessage = ResetOutcomeFormatter.message(for: outcome)
                        }
                    }
                }
            }
        }
        .alert("Reset usage", isPresented: Binding(get: { resetMessage != nil }, set: { if !$0 { resetMessage = nil } })) {
            Button("OK") { resetMessage = nil }
        } message: { Text(resetMessage ?? "") }
    }

    private var heroHeader: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("CODEX COCKPIT")
                .font(.caption2.weight(.bold)).tracking(1.5).foregroundStyle(CockpitTheme.accent)
            Text("Quota của bạn").font(.system(size: 29, weight: .bold, design: .rounded))
            HStack(spacing: 3) {
                Text("\(store.accounts.count) tài khoản · \(store.isUsingCachedData ? "bộ nhớ đệm" : "realtime")")
                if store.updatedAt > 0 {
                    Text("· cập nhật")
                    Text(Date(timeIntervalSince1970: TimeInterval(store.updatedAt)), style: .relative)
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.top, 3)
    }

    @ViewBuilder
    private var accountShelf: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeading(title: "Tài khoản", caption: store.accounts.isEmpty ? nil : "HIỂN THỊ TẤT CẢ")
            if !credentials.isConfigured {
                ContentUnavailableView {
                    Label("Chưa kết nối VPS", systemImage: "key.horizontal")
                } description: {
                    Text("Nhập token trong Cài đặt để tải quota. IPA public không chứa credential riêng.")
                } actions: {
                    Button("Mở Cài đặt") { router.selectedTab = .settings }
                }
                .frame(maxWidth: .infinity).glassCard()
            } else if store.accounts.isEmpty && store.isLoading {
                ProgressView("Đang tải quota…").frame(maxWidth: .infinity).padding(.vertical, 60)
            } else if store.accounts.isEmpty {
                ContentUnavailableView {
                    Label("Chưa có tài khoản", systemImage: "person.crop.circle.badge.questionmark")
                } description: {
                    if let error = store.errorMessage {
                        Text(error)
                    }
                } actions: {
                    Button("Thử lại") { Task { await store.load() } }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity).glassCard()
            } else {
                TimelineView(.periodic(from: .now, by: 60)) { timeline in
                    LazyVStack(spacing: 8) {
                        ForEach(store.accounts) { account in
                            Button { router.showAccount(account.id) } label: {
                                AccountOverviewCard(
                                    account: account,
                                    displayIdentity: mappings.displayIdentity(for: account),
                                    now: timeline.date
                                )
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button {
                                    Task { await store.refresh(accountID: account.id) }
                                } label: {
                                    Label("Cập nhật quota", systemImage: "arrow.clockwise")
                                }
                                Button {
                                    router.openBrowser(accountID: account.id)
                                } label: {
                                    Label("Mở Web", systemImage: "safari.fill")
                                }
                                if account.resetCredits > 0, store.capabilities?.resetCredit == true {
                                    Button(role: .destructive) {
                                        resetConfirmAccount = account
                                    } label: {
                                        Label("Dùng reset credit (\(account.resetCredits))", systemImage: "arrow.counterclockwise.circle.fill")
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { store.errorMessage != nil && !store.accounts.isEmpty }, set: { if !$0 { store.errorMessage = nil } })
    }
}

struct TiboResetBanner: View {
    let signal: TiboResetStatus

    private var colors: [Color] {
        switch signal.status {
        case "yes": [.green, .teal]
        case "likely": [.orange, .pink]
        case "no": [CockpitTheme.violet, .blue]
        default: [.gray, CockpitTheme.violet]
        }
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle().fill(.white.opacity(0.15)).frame(width: 120).blur(radius: 4).offset(x: 145, y: -35)
            HStack(spacing: 13) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 7) {
                        Label(signal.presentationStatus, systemImage: signal.presentationIcon)
                            .font(.system(size: 9, weight: .heavy)).tracking(0.7)
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(.white.opacity(0.17), in: Capsule())
                        Spacer(minLength: 0)
                        Text(Date(timeIntervalSince1970: TimeInterval(signal.fetchedAt)), style: .relative)
                            .font(.system(size: 9, weight: .semibold)).opacity(0.75)
                    }
                    if let post = signal.hintPost ?? signal.latestPost {
                        Text("“\(post.text)”").font(.subheadline.weight(.bold)).lineLimit(2)
                    } else {
                        Text(signal.message).font(.subheadline.weight(.bold)).lineLimit(2)
                    }
                    HStack(spacing: 4) {
                        if let url = signal.presentationURL {
                            Link(destination: url) {
                                Label(signal.presentationSource, systemImage: "arrow.up.right")
                            }
                        } else {
                            Label(signal.presentationSource, systemImage: "antenna.radiowaves.left.and.right")
                        }
                        Text("· \(signal.presentationBasis)")
                    }
                    .font(.system(size: 9, weight: .semibold)).opacity(0.8).lineLimit(1)
                }
                Spacer(minLength: 2)
                VStack(spacing: 3) {
                    ZStack {
                        Circle().stroke(.white.opacity(0.22), lineWidth: 6)
                        Circle()
                            .trim(from: 0, to: CGFloat(signal.probabilityToday ?? 0) / 100)
                            .stroke(.white, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text("\(signal.probabilityToday ?? 0)%")
                            .font(.headline.monospacedDigit().weight(.heavy))
                    }
                    .frame(width: 56, height: 56)
                    Text("RESET HÔM NAY").font(.system(size: 8, weight: .heavy)).tracking(0.4)
                }
            }
            .foregroundStyle(.white).padding(13)
        }
        .frame(minHeight: 124)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: colors[0].opacity(0.22), radius: 14, y: 7)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("TIBO \(signal.presentationStatus): \(signal.hintPost?.text ?? signal.latestPost?.text ?? signal.message). Xác suất reset hôm nay \(signal.probabilityToday ?? 0) phần trăm")
    }
}

struct AccountOverviewCard: View {
    let account: AccountSnapshot
    let displayIdentity: String
    var now: Date = Date()

    var body: some View {
        let subscriptionState = account.subscriptionState(now: now)
        let subscriptionBadge = account.subscriptionRemainingBadge(now: now)

        HStack(spacing: 9) {
            ProfileArtwork(seed: account.id, symbol: account.ok ? "command" : "exclamationmark", size: 42)
            VStack(alignment: .leading, spacing: 3) {
                Text(displayIdentity).font(.subheadline.weight(.bold)).lineLimit(1)
                Text([account.name, account.plan?.uppercased()].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption2.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                if subscriptionBadge != nil || account.resetCredits > 0 {
                    HStack(spacing: 6) {
                        if let subscriptionBadge, let subscriptionState {
                            HStack(spacing: 3) {
                                Image(systemName: "calendar")
                                Text(subscriptionBadge)
                            }
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(subscriptionColor(subscriptionState))
                            .lineLimit(1)
                        }
                        if account.resetCredits > 0 {
                            HStack(spacing: 2) {
                                Image(systemName: "arrow.counterclockwise.circle.fill")
                                Text("\(account.resetCredits)")
                            }
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(CockpitTheme.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(CockpitTheme.accent.opacity(0.14), in: Capsule())
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
            if account.ok {
                VStack(spacing: 6) {
                    ForEach(account.windows.prefix(2)) { window in MiniQuotaRow(window: window) }
                }
                .frame(width: 122)
            } else {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 11).padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 63)
        .glassCard(cornerRadius: 18, elevated: false)
    }

    private func subscriptionColor(_ state: SubscriptionState) -> Color {
        switch state {
        case .expired:
            return .red
        case .active(let days, _, _):
            return days < 3 ? .orange : .secondary
        }
    }
}

private struct MiniQuotaRow: View {
    let window: QuotaWindow

    private var color: Color {
        switch window.remainingPercent { case 50...: .green; case 20..<50: .orange; default: CockpitTheme.accent }
    }

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 3) {
                Text(window.label).font(.system(size: 9, weight: .bold)).lineLimit(1)
                Spacer()
                Text("\(Int(window.remainingPercent.rounded()))%")
                    .font(.system(size: 9, weight: .heavy, design: .monospaced)).foregroundStyle(color)
            }
            QuotaProgressBar(
                progress: window.remainingPercent / 100,
                trackColor: .secondary.opacity(0.12),
                fillStyle: color,
                height: 4
            )
        }
    }
}

struct QuotaProgressRow: View {
    let window: QuotaWindow
    var compact = false
    var now: Date = Date()

    private static let resetFormat = Date.FormatStyle(date: .abbreviated, time: .shortened)

    private var color: Color {
        switch window.remainingPercent { case 50...: .green; case 20..<50: .orange; default: CockpitTheme.accent }
    }

    private var resetDescription: String {
        let dateText = Date(timeIntervalSince1970: TimeInterval(window.resetsAt)).formatted(Self.resetFormat)
        if let remaining = window.remainingDurationText(now: now) {
            return "Reset \(dateText) (\(remaining))"
        }
        return "Reset \(dateText)"
    }

    var body: some View {
        VStack(spacing: compact ? 7 : 9) {
            HStack {
                Text(window.label).font(compact ? .caption.weight(.bold) : .subheadline.weight(.bold))
                Spacer()
                Text("\(Int(window.remainingPercent.rounded()))%")
                    .font((compact ? Font.caption : Font.subheadline).monospacedDigit().weight(.heavy))
                    .foregroundStyle(color)
            }
            QuotaProgressBar(
                progress: window.remainingPercent / 100,
                trackColor: .secondary.opacity(0.14),
                fillStyle: LinearGradient(colors: [color, color.opacity(0.62)], startPoint: .leading, endPoint: .trailing),
                height: compact ? 7 : 10
            )
            if !compact {
                HStack {
                    Text("Đã dùng \(Int(window.usedPercent.rounded()))%")
                    Spacer()
                    Text(resetDescription).lineLimit(1).minimumScaleFactor(0.85)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct QuotaProgressBar<Fill: ShapeStyle>: View {
    let progress: Double
    let trackColor: Color
    let fillStyle: Fill
    let height: CGFloat

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(trackColor)
            ProgressFillShape(progress: progress)
                .fill(fillStyle)
        }
        .frame(height: height)
        .clipShape(Capsule())
    }
}

private struct ProgressFillShape: Shape {
    let progress: Double

    func path(in rect: CGRect) -> Path {
        let clamped = max(0, min(1, progress))
        let width = rect.width * clamped
        guard width > 0 else { return Path() }
        return Rectangle().path(in: CGRect(x: rect.minX, y: rect.minY, width: width, height: rect.height))
    }
}
