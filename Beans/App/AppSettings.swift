import Foundation

/// 全 App 强类型配置键中心：收口所有真实生效的 UserDefaults 键名，避免散落魔法字符串。
enum AppSettings {
    enum Key {
        static let audioQuality = "beans.audioQuality"
        static let downloadAudioQuality = "beans.downloadAudioQuality"
        static let autoResumeLast = "beans.playback.autoResumeLast"
        static let autoSkipOnFailure = "beans.playback.autoSkipOnFailure"
        static let mixesWithOthers = "beans.audio.mixothers.v1"
        static let hapticsEnabled = "beans.haptics.enabled"
        static let showSongVIPBadge = "beans.showSongVIPBadge"
        static let tabLabelsVisible = "beans.tabLabelsVisible"
        static let lyricTranslation = "beans.lyricTranslation"
        static let lyricOffset = "beans.lyricOffset"
        static let accent = "beans.accent"
        static let customAccent = "beans.accent.custom"
        static let librarySectionOrder = "beans.library.sectionOrder"
    }
}
