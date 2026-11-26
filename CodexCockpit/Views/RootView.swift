import SwiftUI

struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var router = AppRouter()
    @StateObject private var store = CockpitStore.makeLive()
    @StateObject private var mappings = ProfileMappingStore()
    @StateObject private var tiboNotifications = TiboNotificationManager()
    @StateObject private var identityScanner = WebIdentityScanner()
    @StateObject private var credentials = CockpitCredentialModel()

    var body: some View {
        TabView(selection: $router.selectedTab) {
            NavigationStack(path: $router.cockpitPath) {
                CockpitView()
                    .navigationDestination(for: AppRoute.self) { route in
                        destination(route)
                    }
            }
            .tabItem { Label("Tổng quan", systemImage: "gauge.with.dots.needle.67percent") }
            .tag(AppTab.cockpit)

            NavigationStack(path: $router.profilePath) {
                AccountsView()
                    .navigationDestination(for: AppRoute.self) { route in
                        destination(route)
                    }
            }
            .tabItem { Label("WebKit", systemImage: "square.stack.3d.up.fill") }
            .tag(AppTab.profiles)

            NavigationStack { SettingsView() }
                .tabItem { Label("Cài đặt", systemImage: "gearshape.fill") }
                .tag(AppTab.settings)
        }
        .tint(CockpitTheme.accent)
        .environmentObject(router)
        .environmentObject(store)
        .environmentObject(mappings)
        .environmentObject(tiboNotifications)
        .environmentObject(identityScanner)
        .environmentObject(credentials)
        .task(id: "\(scenePhase)-\(credentials.revision)") {
            guard ProcessInfo.processInfo.environment["UITEST_MODE"] == nil else { return }
            guard scenePhase == .active else {
                store.pauseReauthorizationPolling()
                return
            }

            await tiboNotifications.refreshAuthorizationStatus()
            store.resumePendingAuthorizations()

            guard credentials.isConfigured else {
                identityScanner.resetCooldown()
                return
            }

            store.hydrateFromCacheIfNeeded()
            mappings.synchronize(accounts: store.accounts)
            prewarmDeviceProfile()

            await withTaskGroup(of: Void.self) { group in
                group.addTask { @MainActor in
                    await store.load()
                    mappings.synchronize(accounts: store.accounts)
                    prewarmDeviceProfile()
                    while !Task.isCancelled {
                        let sleepSeconds = store.errorMessage == nil ? store.pollSeconds : min(store.pollSeconds, 60)
                        do {
                            try await Task.sleep(for: .seconds(sleepSeconds))
                        } catch {
                            return
                        }
                        await store.load()
                    }
                }
                group.addTask { @MainActor in
                    await identityScanner.scan(profiles: mappings.profiles) { profileID, identity in
                        mappings.record(identity: identity, for: profileID, accounts: store.accounts)
                    }
                }
            }
        }
        .onChange(of: store.accounts) { _, _ in
            mappings.synchronize(accounts: store.accounts)
            prewarmDeviceProfile()
        }
        .onChange(of: store.tiboReset) { _, signal in
            tiboNotifications.process(signal)
        }
    }

    @ViewBuilder
    private func destination(_ route: AppRoute) -> some View {
        switch route {
        case .accountDetail(let accountID):
            AccountDetailView(accountID: accountID)
        case .browser(let accountID, let launch):
            AccountBrowserView(
                accountID: accountID,
                launch: launch,
                profileBinding: BrowserProfileBinding(accountID: accountID, mappings: mappings)
            )
        case .profileBrowser(let profileID, let launch):
            AccountBrowserView(
                accountID: mappings.mappedAccountID(for: profileID),
                launch: launch,
                profileBinding: BrowserProfileBinding(profileID: profileID)
            )
        }
    }

    @MainActor
    private func prewarmDeviceProfile() {
        guard !store.accounts.isEmpty else { return }

        let defaults = UserDefaults.standard
        let lastProfileKey = "CodexCockpit.lastDeviceProfile.v1"
        let profile: WebProfile
        if let profileID = defaults.string(forKey: lastProfileKey),
           mappings.profiles.contains(where: { $0.id == profileID }) {
            profile = mappings.profile(id: profileID)
        } else if let account = (
            store.accounts.first(where: { !$0.ok || $0.error != nil }) ?? store.accounts.first
        ) {
            profile = mappings.profile(for: account.id)
        } else {
            return
        }
        WebViewPool.shared.prewarm(profile: profile)
    }
}
