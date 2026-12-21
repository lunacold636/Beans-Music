import Foundation

extension PlayerManager {
    // MARK: - 播放历史与统计

    func pushHistory(_ song: Song) {
        history.removeAll { $0.identityKey == song.identityKey }
        history.insert(song, at: 0)
        if history.count > 50 {
            history = Array(history.prefix(50))
        }
        let snapshot = history
        let key = historyKey
        persistenceQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    func loadHistory() {
        guard let data = defaults.data(forKey: historyKey),
              let saved = try? JSONDecoder().decode([Song].self, from: data) else { return }
        history = saved
    }

    func bumpPlayCount(_ song: Song) {
        playCounts[song.identityKey, default: 0] += 1
        let snapshot = playCounts
        let key = countsKey
        persistenceQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    func loadPlayCounts() {
        guard let data = defaults.data(forKey: countsKey),
              let saved = try? JSONDecoder().decode([String: Int].self, from: data) else { return }
        playCounts = saved
    }

    /// 播放期间仅轻量保存进度标量，避免每 2 秒在主线程序列化整个播放队列。
    func savePersistedProgressOnly() {
        guard !queue.isEmpty, queue.indices.contains(currentIndex) else { return }
        defaults.set(progress, forKey: playbackProgressKey)
        defaults.set(duration, forKey: playbackDurationKey)
        defaults.set(currentIndex, forKey: playbackIndexKey)
    }

    func savePersistedPlaybackState() {
        let key = playbackStateKey
        guard !queue.isEmpty, queue.indices.contains(currentIndex) else {
            defaults.removeObject(forKey: playbackProgressKey)
            defaults.removeObject(forKey: playbackDurationKey)
            defaults.removeObject(forKey: playbackIndexKey)
            persistenceQueue.async {
                UserDefaults.standard.removeObject(forKey: key)
            }
            return
        }
        let state = PersistedPlaybackState(
            queue: queue,
            currentIndex: currentIndex,
            progress: progress,
            duration: duration,
            savedAt: Date()
        )
        defaults.set(progress, forKey: playbackProgressKey)
        defaults.set(duration, forKey: playbackDurationKey)
        defaults.set(currentIndex, forKey: playbackIndexKey)
        persistenceQueue.async {
            if let data = try? JSONEncoder().encode(state) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    func restorePersistedPlaybackState() {
        guard let data = defaults.data(forKey: playbackStateKey),
              let saved = try? JSONDecoder().decode(PersistedPlaybackState.self, from: data),
              !saved.queue.isEmpty else { return }
        queue = saved.queue
        let storedIndex = defaults.object(forKey: playbackIndexKey) != nil
            ? defaults.integer(forKey: playbackIndexKey)
            : saved.currentIndex
        currentIndex = min(max(storedIndex, 0), saved.queue.count - 1)
        let storedDuration = defaults.object(forKey: playbackDurationKey) != nil
            ? defaults.double(forKey: playbackDurationKey)
            : saved.duration
        let storedProgress = defaults.object(forKey: playbackProgressKey) != nil
            ? defaults.double(forKey: playbackProgressKey)
            : saved.progress
        duration = max(storedDuration, currentSong?.duration ?? 0)
        progress = max(0, min(storedProgress, max(duration, currentSong?.duration ?? 0)))
        isPlaying = false
        isBuffering = false
        loadFailed = false
        buildPlayOrder()
    }

    /// 听歌排行：按播放次数排序的前几首
    var topPlayed: [(song: Song, count: Int)] {
        var result: [(song: Song, count: Int)] = []
        for (key, count) in playCounts {
            if let song = history.first(where: { $0.identityKey == key }) {
                result.append((song, count))
            }
        }
        return result.sorted { $0.count > $1.count }.prefix(8).map { $0 }
    }
}
