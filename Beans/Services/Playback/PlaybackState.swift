import Foundation
import SwiftUI

enum PlayMode: String, CaseIterable, Identifiable {
    case sequential
    case repeatOne
    case shuffle

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .sequential: return "repeat"
        case .repeatOne: return "repeat.1"
        case .shuffle: return "shuffle"
        }
    }

    var title: String {
        switch self {
        case .sequential: return "顺序播放"
        case .repeatOne: return "单曲循环"
        case .shuffle: return "随机播放"
        }
    }
}

final class PlaybackClock: ObservableObject {
    @Published private(set) var progress: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var isBuffering: Bool = false

    func update(progress: Double? = nil, duration: Double? = nil, isBuffering: Bool? = nil) {
        let apply = {
            if let progress, progress.isFinite, abs(progress - self.progress) > 0.01 {
                self.progress = progress
            }
            if let duration, duration.isFinite, abs(duration - self.duration) > 0.01 {
                self.duration = duration
            }
            if let isBuffering, self.isBuffering != isBuffering {
                self.isBuffering = isBuffering
            }
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }
}

/// 列表行高亮状态隔离模型：仅发布当前曲目标识与播放态，
/// 避免进度、缓冲、历史记录或队列变化触发全屏 SongCell 重绘。
final class PlaybackHighlightState: ObservableObject {
    @Published private(set) var currentSongKey: String?
    @Published private(set) var isPlaying: Bool = false

    func update(currentSongKey: String?, isPlaying: Bool) {
        if self.currentSongKey != currentSongKey {
            self.currentSongKey = currentSongKey
        }
        if self.isPlaying != isPlaying {
            self.isPlaying = isPlaying
        }
    }
}

final class SleepTimerState: ObservableObject {
    @Published private(set) var endsAt: Date?
    @Published private(set) var remaining: Int = 0
    @Published private(set) var selectedMinutes: Int?

    var formatted: String? {
        guard remaining > 0 else { return nil }
        return String(format: "%d:%02d", remaining / 60, remaining % 60)
    }

    func update(endsAt: Date?, remaining: Int, selectedMinutes: Int?) {
        self.endsAt = endsAt
        self.remaining = remaining
        self.selectedMinutes = selectedMinutes
    }

    func tick(remaining: Int) {
        if self.remaining != remaining {
            self.remaining = remaining
        }
    }
}
