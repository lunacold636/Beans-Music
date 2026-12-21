import SwiftUI
import UIKit

@main
struct BeansApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var player = PlayerManager()

    init() {
        _ = CrashReporter.shared
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: AppSettings.Key.obsoleteCleanupDone) {
            defaults.removeObject(forKey: "beans.pauseHomeRendering")
            defaults.removeObject(forKey: "beans.homeHeaderHideSort")
            defaults.set(true, forKey: AppSettings.Key.obsoleteCleanupDone)
        }
        defaults.register(defaults: [
            AppSettings.Key.tabLabelsVisible: true,
            AppSettings.Key.showSongVIPBadge: true,
            AccentTheme.key: BeansAccent.emerald.rawValue,
            AppSettings.Key.customAccent: "#32D76D",
            AppSettings.Key.hapticsEnabled: true,
            AppSettings.Key.autoResumeLast: false,
            AppSettings.Key.autoSkipOnFailure: true,
            AudioCacheManager.maxSizeMBKey: 5120,
            AudioCacheManager.wifiOnlyKey: true
        ])
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                RootView()
                    .environmentObject(player)
                    .environmentObject(player.highlightState)
                    .environmentObject(ThemeStore.shared)
                    .environmentObject(FavoritesStore.shared)
            }
            .environment(\.locale, Locale(identifier: "zh-Hans"))
            .task {
                await Task.yield()
                player.restorePersistedPlayMode()
                player.resumePersistedPlaybackIfEnabled()
                await QQMusicAuth.shared.refreshTokenIfNeeded()
            }
            .onChange(of: scenePhase) { phase in
                guard phase == .active else { return }
                Task { await QQMusicAuth.shared.refreshTokenIfNeeded() }
            }
        }
    }
}
