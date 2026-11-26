import SwiftUI

struct AccountsView: View {
    @EnvironmentObject private var store: CockpitStore
    @EnvironmentObject private var mappings: ProfileMappingStore
    @EnvironmentObject private var identityScanner: WebIdentityScanner
    @EnvironmentObject private var router: AppRouter
    @State private var isScanningIdentities = false

    var body: some View {
        ZStack {
            CockpitBackdrop()
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 13) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("YOUR LIBRARY").font(.caption.weight(.bold)).tracking(1.5).foregroundStyle(CockpitTheme.accent)
                        Text("WebKit Profiles").font(.system(size: 32, weight: .bold, design: .rounded))
                        Text("Mỗi profile là một phiên ChatGPT độc lập. Đổi mapping không xóa cookie.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 8)

                    ForEach(mappings.profiles) { profile in
                        let accountID = mappings.mappedAccountID(for: profile.id)
                        let account = accountID.flatMap { store.account(id: $0) }
                        let webIdentity = mappings.webIdentity(for: profile.id)
                        Button {
                            if let account {
                                router.showAccount(account.id)
                            } else {
                                router.openProfileBrowser(profileID: profile.id)
                            }
                        } label: {
                            HStack(spacing: 14) {
                                ProfileArtwork(seed: profile.id, symbol: "safari.fill", size: 58)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(profile.name).font(.headline).foregroundStyle(.primary)
                                    Text(subtitle(account: account, webIdentity: webIdentity))
                                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: account == nil ? "safari" : "chevron.right")
                                    .foregroundStyle(account == nil ? CockpitTheme.accent : .secondary)
                            }
                            .padding(14).glassCard(cornerRadius: 22, elevated: false)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 28)
            }
        }
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Task {
                        guard !isScanningIdentities else { return }
                        isScanningIdentities = true
                        defer { isScanningIdentities = false }
                        await identityScanner.scan(profiles: mappings.profiles, force: true) { profileID, identity in
                            mappings.record(identity: identity, for: profileID, accounts: store.accounts)
                        }
                    }
                } label: {
                    ZStack {
                        Circle().fill(.thinMaterial).frame(width: 36, height: 36)
                        if isScanningIdentities {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "person.crop.circle.badge.checkmark")
                                .font(.subheadline.weight(.bold))
                        }
                    }
                }
                .disabled(isScanningIdentities)

                Button { mappings.addProfile() } label: {
                    ZStack {
                        Circle().fill(.thinMaterial).frame(width: 36, height: 36)
                        Image(systemName: "plus").font(.subheadline.weight(.bold))
                    }
                }
            }
        }
    }

    private func subtitle(account: AccountSnapshot?, webIdentity: WebAccountIdentity?) -> String {
        if let account {
            return mappings.displayIdentity(for: account)
        }
        if let webIdentity {
            return "\(webIdentity.label) · Chưa gán tài khoản"
        }
        return "Chưa gán tài khoản · Chạm để mở Web"
    }
}
