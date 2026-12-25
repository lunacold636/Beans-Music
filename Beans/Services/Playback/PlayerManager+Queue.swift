import AVFoundation
import Foundation

extension PlayerManager {
    // MARK: - 播放控制

    func play(songs: [Song], startAt index: Int = 0) {
        guard !songs.isEmpty else { return }
        guard ensurePlaybackAllowed() else { return }
        consecutiveFailureCount = 0
        let clamped = min(max(index, 0), songs.count - 1)
        queue = songs
        currentIndex = clamped
        buildPlayOrder()
        jumpToOrderPosition(clamped)
    }

    func playSong(_ song: Song, in context: [Song]) {
        play(songs: context, startAt: context.firstIndex(where: { $0.matches(song) }) ?? 0)
    }

    /// 插队播放：把歌曲放到当前歌曲之后，不打断当前播放（若已在队列中则移动而非重复插入，避免队列重复 ID）
    func playNext(_ song: Song) {
        guard !queue.isEmpty else {
            play(songs: [song], startAt: 0)
            return
        }
        if let existingIdx = queue.firstIndex(where: { $0.matches(song) }) {
            if existingIdx == currentIndex {
                Task { @MainActor in
                    ToastCenter.shared.show("当前正在播放该歌曲")
                }
                return
            }
            let moved = queue.remove(at: existingIdx)
            if existingIdx < currentIndex {
                currentIndex -= 1
            }
            if playMode == .shuffle {
                if let pos = playOrder.firstIndex(of: existingIdx) {
                    playOrder.remove(at: pos)
                    if pos < orderPosition {
                        orderPosition -= 1
                    }
                }
                playOrder = playOrder.map { $0 > existingIdx ? $0 - 1 : $0 }
            }
            let insertAt = min(currentIndex + 1, queue.count)
            queue.insert(moved, at: insertAt)
            if playMode == .shuffle {
                playOrder = playOrder.map { $0 >= insertAt ? $0 + 1 : $0 }
                let nextOrderPosition = min(orderPosition + 1, playOrder.count)
                playOrder.insert(insertAt, at: nextOrderPosition)
            } else {
                buildPlayOrder()
            }
        } else {
            let insertAt = min(currentIndex + 1, queue.count)
            queue.insert(song, at: insertAt)
            switch playMode {
            case .shuffle:
                playOrder = playOrder.map { $0 >= insertAt ? $0 + 1 : $0 }
                let nextOrderPosition = min(orderPosition + 1, playOrder.count)
                playOrder.insert(insertAt, at: nextOrderPosition)
            default:
                buildPlayOrder()
            }
        }
        syncLiveProgressFromPlayer()
        savePersistedPlaybackState()
        Task { @MainActor in
            ToastCenter.shared.show("已加入下一首播放")
        }
    }

    /// 批量插队播放：将多首歌曲按传入顺序依次插入当前歌曲之后（保留选中顺序，去重且不打断当前播放）。
    func playNext(_ songs: [Song]) {
        var seen = Set<String>()
        let uniqueSongs = songs.filter { seen.insert($0.identityKey).inserted }
        guard !uniqueSongs.isEmpty else { return }
        if uniqueSongs.count == 1, let single = uniqueSongs.first {
            playNext(single)
            return
        }
        guard !queue.isEmpty else {
            play(songs: uniqueSongs, startAt: 0)
            return
        }

        let activeSong = currentSong
        let toInsert = uniqueSongs.filter { candidate in
            guard let activeSong else { return true }
            return !activeSong.matches(candidate)
        }
        guard !toInsert.isEmpty else {
            Task { @MainActor in
                ToastCenter.shared.show("当前正在播放该歌曲")
            }
            return
        }

        // 先移除队列中已存在的同曲目（跳过正在播放的 currentIndex），再按顺序紧接 currentIndex 后插入
        for song in toInsert {
            if let existingIdx = queue.firstIndex(where: { $0.matches(song) }), existingIdx != currentIndex {
                queue.remove(at: existingIdx)
                if existingIdx < currentIndex {
                    currentIndex -= 1
                }
                if playMode == .shuffle {
                    if let pos = playOrder.firstIndex(of: existingIdx) {
                        playOrder.remove(at: pos)
                        if pos < orderPosition {
                            orderPosition -= 1
                        }
                    }
                    playOrder = playOrder.map { $0 > existingIdx ? $0 - 1 : $0 }
                }
            }
        }

        let insertStart = min(currentIndex + 1, queue.count)
        let count = toInsert.count
        queue.insert(contentsOf: toInsert, at: insertStart)
        if playMode == .shuffle {
            playOrder = playOrder.map { $0 >= insertStart ? $0 + count : $0 }
            let nextOrderPosition = min(orderPosition + 1, playOrder.count)
            let insertedIndices = Array(insertStart..<(insertStart + count))
            playOrder.insert(contentsOf: insertedIndices, at: nextOrderPosition)
        } else {
            buildPlayOrder()
        }

        syncLiveProgressFromPlayer()
        savePersistedPlaybackState()
        Task { @MainActor in
            ToastCenter.shared.show("已将 \(count) 首歌曲加入下一首播放")
        }
    }

    /// 可选地恢复上次退出时的歌曲并立即播放，只在每次应用启动时执行一次。
    func resumePersistedPlaybackIfEnabled() {
        guard !didAttemptAutoResume else { return }
        didAttemptAutoResume = true
        guard defaults.object(forKey: autoResumeLastPlaybackKey) as? Bool ?? false,
              currentSong != nil else { return }
        loadCurrent(resumeAt: progress)
    }

    func togglePlayPause() {
        guard ensurePlaybackAllowed() else { return }
        if failureAutoSkipWorkItem != nil && !isPlaying {
            // 处于失败 10s 自动切歌倒计时期间点击播放键：重置熔断计数并立即重试当前歌曲
            cancelPendingPlaybackWorkItems()
            consecutiveFailureCount = 0
            if currentSong != nil {
                loadCurrent(resumeAt: progress)
            }
            return
        }
        guard let player,
              let item = player.currentItem,
              item.status != .failed,
              !loadFailed else {
            guard currentSong != nil, !isBuffering else { return }
            consecutiveFailureCount = 0
            loadCurrent(resumeAt: progress)
            return
        }
        if isPlaying || player.timeControlStatus != .paused || wantsToPlay {
            wantsToPlay = false
            wasPlayingBeforeInterruption = false
            cancelPendingPlaybackWorkItems()
            syncLiveProgressFromPlayer()
            player.pause()
            isBuffering = false
            isPlaying = false
        } else {
            clearExpiredSleepTimerIfIdle()
            wantsToPlay = true
            configureAudioSession()
            player.playImmediately(atRate: Float(rate))
            isPlaying = true
        }
        savePersistedPlaybackState()
        updateNowPlaying()
    }

    func next(manual: Bool = true) {
        guard ensurePlaybackAllowed() else { return }
        guard !queue.isEmpty else { return }
        if manual {
            consecutiveFailureCount = 0
        }
        if playMode == .repeatOne && manual {
            restartCurrent()
            return
        }
        advance()
        loadCurrent()
    }

    func previous() {
        guard ensurePlaybackAllowed() else { return }
        guard !queue.isEmpty else { return }
        consecutiveFailureCount = 0
        // 直接切换到上一首（不再做“播放超过 3 秒先重头播放”的判断）
        if playMode == .shuffle {
            if playOrder.isEmpty { buildPlayOrder() }
            guard !playOrder.isEmpty else { return }
            orderPosition = (orderPosition - 1 + playOrder.count) % playOrder.count
            currentIndex = playOrder[orderPosition]
        } else {
            currentIndex = (currentIndex - 1 + queue.count) % queue.count
            orderPosition = currentIndex
        }
        loadCurrent()
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite else { return }
        let effectiveDuration = max(duration, currentSong?.duration ?? 0)
        let clamped = max(0, min(seconds, effectiveDuration))
        let seekGen = advanceSeekGeneration()
        pendingSeekTarget = clamped
        progress = clamped
        guard let player, let item = player.currentItem, item.status == .readyToPlay else {
            updateNowPlaying()
            savePersistedPlaybackState()
            return
        }
        // 用 seek 完成回调同步真实进度：避免暂停或缓冲状态下拖动进度后，歌词定位与锁屏时间被旧 currentTime 冲回
        player.seek(
            to: CMTime(seconds: clamped, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self, weak player] finished in
            guard let self, let player, finished else { return }
            self.performOnMain { [weak self, weak player] in
                guard let self,
                      let player,
                      self.player === player,
                      self.currentSeekGeneration() == seekGen else { return }
                self.pendingSeekTarget = nil
                let actual = player.currentTime().seconds
                if actual.isFinite, abs(actual - self.progress) > 0.25 {
                    self.progress = actual
                }
                self.updateNowPlaying()
                self.savePersistedProgressOnly()
            }
        }
        updateNowPlaying()
        savePersistedPlaybackState()
    }

    func seekBy(_ delta: Double) {
        let base: Double
        if let pending = pendingSeekTarget {
            base = pending
        } else {
            syncLiveProgressFromPlayer()
            base = progress
        }
        seek(to: base + delta)
    }

    func togglePlayMode() {
        switch playMode {
        case .sequential: playMode = .repeatOne
        case .repeatOne: playMode = .shuffle
        case .shuffle: playMode = .sequential
        }
        buildPlayOrder()
    }

    func setRate(_ newRate: Double) {
        syncLiveProgressFromPlayer()
        rate = newRate
        if isPlaying {
            player?.playImmediately(atRate: Float(newRate))
        }
        updateNowPlaying()
    }

    func playQueueIndex(_ index: Int) {
        guard ensurePlaybackAllowed() else { return }
        guard queue.indices.contains(index) else { return }
        consecutiveFailureCount = 0
        jumpToOrderPosition(index)
    }

    func removeFromQueue(at index: Int) {
        guard queue.indices.contains(index), queue.count > 1 else { return }
        let removedCurrent = (index == currentIndex)
        let shouldAutoPlay = isPlaying || wantsToPlay
        queue.remove(at: index)
        if playMode == .shuffle {
            if let pos = playOrder.firstIndex(of: index) {
                playOrder.remove(at: pos)
                if pos < orderPosition {
                    orderPosition = max(0, orderPosition - 1)
                }
            }
            playOrder = playOrder.map { $0 > index ? $0 - 1 : $0 }
            if removedCurrent {
                if playOrder.isEmpty {
                    currentIndex = min(currentIndex, queue.count - 1)
                    buildPlayOrder()
                } else {
                    orderPosition = orderPosition % playOrder.count
                    currentIndex = playOrder[orderPosition]
                }
            } else {
                if index < currentIndex {
                    currentIndex -= 1
                }
                if let currentPos = playOrder.firstIndex(of: currentIndex) {
                    orderPosition = currentPos
                } else {
                    buildPlayOrder()
                }
            }
        } else {
            if index < currentIndex {
                currentIndex -= 1
            } else if removedCurrent {
                currentIndex = min(currentIndex, queue.count - 1)
            }
            buildPlayOrder()
        }
        if removedCurrent {
            if shouldAutoPlay {
                loadCurrent()
            } else {
                cancelPendingPlaybackWorkItems()
                teardownCurrentPlayer()
                pendingSeekTarget = nil
                progress = 0
                duration = currentSong?.duration ?? 0
                loadFailed = false
                isBuffering = false
                isPlaying = false
                updateNowPlaying()
            }
        } else {
            syncLiveProgressFromPlayer()
        }
        savePersistedPlaybackState()
    }

    func retryCurrent() {
        guard ensurePlaybackAllowed() else { return }
        consecutiveFailureCount = 0
        loadFailed = false
        loadCurrent()
    }

    /// 删除单条播放历史（含持久化）
    func removeHistory(at offsets: IndexSet) {
        for index in offsets.sorted(by: >) {
            guard history.indices.contains(index) else { continue }
            history.remove(at: index)
        }
        let snapshot = history
        let key = historyKey
        persistenceQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    /// 清空播放历史（含持久化）
    func clearHistory() {
        history.removeAll()
        let key = historyKey
        persistenceQueue.async {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    /// 清空队列，仅保留当前歌曲
    func clearQueue() {
        guard !queue.isEmpty else { return }
        if let current = currentSong {
            queue = [current]
            currentIndex = 0
        } else {
            queue = []
            currentIndex = 0
        }
        buildPlayOrder()
        syncLiveProgressFromPlayer()
        savePersistedPlaybackState()
    }

    // MARK: - 播放顺序

    func buildPlayOrder() {
        switch playMode {
        case .shuffle:
            if queue.indices.contains(currentIndex) {
                var others = Array(queue.indices).filter { $0 != currentIndex }
                others.shuffle()
                playOrder = [currentIndex] + others
                orderPosition = 0
            } else {
                var indices = Array(queue.indices)
                indices.shuffle()
                playOrder = indices
                orderPosition = 0
            }
        default:
            playOrder = Array(queue.indices)
            orderPosition = currentIndex
        }
    }

    func advance() {
        guard !queue.isEmpty else { return }
        switch playMode {
        case .shuffle:
            if playOrder.isEmpty { buildPlayOrder() }
            guard !playOrder.isEmpty else { return }
            orderPosition = (orderPosition + 1) % playOrder.count
            currentIndex = playOrder[orderPosition]
        default:
            currentIndex = (currentIndex + 1) % queue.count
            orderPosition = currentIndex
        }
    }

    func jumpToOrderPosition(_ index: Int) {
        guard queue.indices.contains(index) else { return }
        currentIndex = index
        if playMode == .shuffle {
            if let pos = playOrder.firstIndex(of: index) {
                orderPosition = pos
            } else {
                buildPlayOrder()
            }
        } else {
            orderPosition = index
        }
        loadCurrent()
    }
}
