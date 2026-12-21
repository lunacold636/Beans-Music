import SwiftUI
import UIKit

@main
struct BeansApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var player = PlayerManager()
    @StateObject private var theme = ThemeStore.shared
    @StateObject private var favorites = FavoritesStore.shared

    init() {
        _ = CrashReporter.shared
        UserDefaults.standard.removeObject(forKey: "beans.pauseHomeRendering")
        UserDefaults.standard.removeObject(forKey: "beans.homeHeaderHideSort")
        UserDefaults.standard.register(defaults: [
            "beans.tabLabelsVisible": true,
            "beans.showSongVIPBadge": true,
            AccentTheme.key: BeansAccent.emerald.rawValue,
            "beans.accent.custom": "#32D76D",
            "beans.haptics.enabled": true,
            "beans.playback.autoResumeLast": false,
            "beans.playback.autoSkipOnFailure": true,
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
                    .environmentObject(theme)
                    .environmentObject(favorites)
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
