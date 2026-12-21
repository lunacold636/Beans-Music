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
        guard !queue.isEmpty, queue.indices.contains(currentIndex),
              let stateID = currentPersistedStateID else { return }
        defaults.set(stateID, forKey: playbackStateIDKey)
        defaults.set(progress, forKey: playbackProgressKey)
        defaults.set(duration, forKey: playbackDurationKey)
        defaults.set(currentIndex, forKey: playbackIndexKey)
    }

    func savePersistedPlaybackState() {
        let key = playbackStateKey
        guard !queue.isEmpty, queue.indices.contains(currentIndex) else {
            currentPersistedStateID = nil
            defaults.removeObject(forKey: playbackStateIDKey)
            defaults.removeObject(forKey: playbackProgressKey)
            defaults.removeObject(forKey: playbackDurationKey)
            defaults.removeObject(forKey: playbackIndexKey)
            persistenceQueue.async {
                UserDefaults.standard.removeObject(forKey: key)
            }
            return
        }
        let stateID = UUID().uuidString
        currentPersistedStateID = stateID
        let state = PersistedPlaybackState(
            stateID: stateID,
            queue: queue,
            currentIndex: currentIndex,
            progress: progress,
            duration: duration,
            savedAt: Date()
        )
        defaults.set(stateID, forKey: playbackStateIDKey)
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
        currentPersistedStateID = saved.stateID
        let storedStateID = defaults.string(forKey: playbackStateIDKey)
        let scalarsMatch = (saved.stateID != nil && storedStateID == saved.stateID)
        let storedIndex = (scalarsMatch && defaults.object(forKey: playbackIndexKey) != nil)
            ? defaults.integer(forKey: playbackIndexKey)
            : saved.currentIndex
        currentIndex = min(max(storedIndex, 0), saved.queue.count - 1)
        let rawDuration = (scalarsMatch && defaults.object(forKey: playbackDurationKey) != nil)
            ? defaults.double(forKey: playbackDurationKey)
            : saved.duration
        let rawProgress = (scalarsMatch && defaults.object(forKey: playbackProgressKey) != nil)
            ? defaults.double(forKey: playbackProgressKey)
            : saved.progress
        let storedDuration = rawDuration.isFinite ? rawDuration : 0
        let storedProgress = rawProgress.isFinite ? rawProgress : 0
        duration = max(storedDuration, currentSong?.duration ?? 0)
        progress = max(0, min(storedProgress, max(duration, currentSong?.duration ?? 0)))
        isPlaying = false
        isBuffering = false
        loadFailed = false
        buildPlayOrder()
    }

    /// 听歌排行：按播放次数排序的前几首。
    /// 注：`playCounts` 仅以 `identityKey` 持久化播放次数而不存储曲目元数据，
    /// 优先从播放历史解析，若已滑出历史上限则回退到当前队列；两者均不存在的键因缺少元数据无法展示。
    var topPlayed: [(song: Song, count: Int)] {
        var result: [(song: Song, count: Int)] = []
        for (key, count) in playCounts {
            if let song = history.first(where: { $0.identityKey == key })
                ?? queue.first(where: { $0.identityKey == key }) {
                result.append((song, count))
            }
        }
        return result.sorted { $0.count > $1.count }.prefix(8).map { $0 }
    }
}
