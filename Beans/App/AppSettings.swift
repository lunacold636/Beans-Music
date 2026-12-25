import Foundation

/// 全 App 强类型配置键中心：收口所有真实生效的 UserDefaults 键名，避免散落魔法字符串。
enum AppSettings {
    enum Key {
        static let audioQuality = "beans.audioQuality"
        static let downloadAudioQuality = "beans.downloadAudioQuality"
        static let audioCacheMaxSizeMB = "beans.audioCache.maxSizeMB"
        static let audioCacheWifiOnly = "beans.audioCache.wifiOnly"
        static let autoResumeLast = "beans.playback.autoResumeLast"
        static let autoSkipOnFailure = "beans.playback.autoSkipOnFailure"
        static let mixesWithOthers = "beans.audio.mixothers.v1"
        static let playMode = "beans.player.playMode"
        static let lastLyricsPage = "beans.player.lastLyricsPage"
        static let playbackHistory = "beans.history"
        static let playCounts = "beans.playcounts"
        static let hapticsEnabled = "beans.haptics.enabled"
        static let showSongVIPBadge = "beans.showSongVIPBadge"
        static let tabLabelsVisible = "beans.tabLabelsVisible"
        static let lyricTranslation = "beans.lyricTranslation"
        static let lyricOffset = "beans.lyricOffset"
        static let librarySectionOrder = "beans.library.sectionOrder"
        static let qqFavorites = "beans.fav.qq.v1"
        static let localFavorites = "beans.fav.local.v1"
        static let searchHistory = "beans.search.history.v1"
        static let syncedPlaylistOrder = "beans.syncedPlaylistOrder.v1"
        static let detailSongsCache = "beans.detailSongsCache.v1"
        static let syncedPlaylistCachePlaylists = "beans.syncedPlaylistCache.playlists.v1"
        static let syncedPlaylistCacheSongs = "beans.syncedPlaylistCache.songs.v1"
        static let phoneAuthCooldownUntil = "beans.phoneAuthCooldownUntil"
        static let equalizerEnabled = "beans.equalizer.enabled"
        static let equalizerBandGains = "beans.equalizer.bandGains"
        static let equalizerPreset = "beans.equalizer.preset"
        static let equalizerCustomPresetName = "beans.equalizer.customPresetName"
        static let equalizerCustomPresets = "beans.equalizer.customPresets"
        static let equalizerPreampGain = "beans.equalizer.preampGain"
        static let obsoleteCleanupDone = "beans.migration.obsoleteKeysCleaned.v1"
    }
}
