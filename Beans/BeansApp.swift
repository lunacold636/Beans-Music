import SwiftUI
import UIKit

@main
struct BeansApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var player = PlayerManager()
    @StateObject private var theme = ThemeStore.shared
    @StateObject private var favorites = FavoritesStore.shared
    @AppStorage("beans.disclaimerAccepted") private var disclaimerAccepted = false
    @AppStorage("beans.language") private var languageRaw = AppLanguage.chinese.rawValue

    init() {
        _ = CrashReporter.shared
        UserDefaults.standard.set(false, forKey: "beans.pauseHomeRendering")
        HighRefreshKeeper.registerDefaults()
        HighRefreshKeeper.shared.configureFromDefaults()
        UserDefaults.standard.register(defaults: [
            "beans.themeMode": BeansThemeMode.system.rawValue,
            "beans.language": AppLanguage.chinese.rawValue,
            "beans.tabLabelsVisible": true,
            "beans.showSongVIPBadge": true,
            "beans.uiStyle": BeansUIStyle.nativeClean.rawValue,
            AccentTheme.key: BeansAccent.emerald.rawValue,
            "beans.accent.custom": "#32D76D",
            "beans.background.syncAll": true,
            "beans.coverPlayerStyle": BeansCoverPlayerStyle.appleMusic.rawValue,
            "beans.appleMusic.showVolume": false,
            "beans.homeHideUsername": true,
            "beans.homeHeaderHideSort": true,
            "beans.homeHeaderHideRefresh": true,
            "beans.homeWallpaperBlur": 0.0,
            "beans.haptics.enabled": true,
            "beans.playback.autoResumeLast": false,
            "beans.playback.autoSkipOnFailure": true,
            AudioCacheManager.maxSizeMBKey: 1024
        ])
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                RootView()
                    .environmentObject(player)
                    .environmentObject(theme)
                    .environmentObject(favorites)
                if !disclaimerAccepted {
                    OnboardingView { disclaimerAccepted = true }
                }
            }
            .environment(\.locale, Locale(identifier: languageRaw))
            .task {
                await Task.yield()
                player.restorePersistedPlayMode()
                player.resumePersistedPlaybackIfEnabled()
                FontManager.reinstallIfNeeded()
                theme.restoreWallpapersIfNeeded()
            }
            .onChange(of: scenePhase) { phase in
                guard phase == .active else { return }
            }
        }
    }
}
