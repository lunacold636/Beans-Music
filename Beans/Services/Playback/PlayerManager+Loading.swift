import AVFoundation
import Foundation
import UIKit

extension PlayerManager {
    // MARK: - 播放

    func restartCurrent() {
        guard ensurePlaybackAllowed() else { return }
        clearExpiredSleepTimerIfIdle()
        guard let player,
              let item = player.currentItem,
              item.status != .failed,
              !loadFailed else {
            loadCurrent()
            return
        }
        wantsToPlay = true
        currentLoadCounted = false
        playbackConfirmed = false
        let expectedGeneration = loadGeneration
        let expectedSongKey = currentSong?.identityKey
        let seekGen = advanceSeekGeneration()
        pendingSeekTarget = 0
        progress = 0
        player.seek(
            to: .zero,
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self, weak player] finished in
            guard let self, let player, finished else { return }
            self.performOnMain { [weak self, weak player] in
                guard let self,
                      let player,
                      self.player === player,
                      self.loadGeneration == expectedGeneration,
                      self.currentSong?.identityKey == expectedSongKey,
                      self.currentSeekGeneration() == seekGen else { return }
                self.pendingSeekTarget = nil
                guard self.wantsToPlay else { return }
                self.configureAudioSession()
                self.progress = 0
                player.playImmediately(atRate: Float(self.rate))
                self.isPlaying = true
                self.armPlaybackConfirmationIfNeeded(player: player, url: nil, headers: [:])
                self.updateNowPlaying()
                self.savePersistedPlaybackState()
            }
        }
    }

    func loadCurrent(resumeAt: Double? = nil) {
        guard ensurePlaybackAllowed() else { return }
        guard let song = currentSong else { return }
        clearExpiredSleepTimerIfIdle()
        cancelPendingPlaybackWorkItems()
        loadGeneration += 1
        let generation = loadGeneration
        advanceSeekGeneration()
        wantsToPlay = true
        currentLoadCounted = false
        currentLoadPushedHistory = false
        attemptedQQOfficialBRsBySong.removeAll()
        activeQQOfficialBR = nil
        attemptedQQCDNHostsForCurrentAttempt.removeAll()
        finalizedFailureSongKey = nil
        teardownCurrentPlayer()
        let targetDuration = song.duration > 0 ? song.duration : (resumeAt != nil ? max(duration, 0) : 0)
        let requestedResume = max(resumeAt ?? 0, 0)
        let initialProgress = targetDuration > 0 ? min(requestedResume, targetDuration) : requestedResume
        pendingSeekTarget = initialProgress > 0.5 ? initialProgress : nil
        duration = targetDuration
        progress = initialProgress
        isPlaying = false
        isBuffering = true
        loadFailed = false
        updateNowPlaying()
        savePersistedPlaybackState()
        loadTask = Task {
            guard !Task.isCancelled else { return }
            await DownloadedSongsStore.shared.waitUntilLoaded()
            guard !Task.isCancelled else { return }
            let resolved: (BeansAudioQuality, URL?, URL?)? = await MainActor.run {
                guard !Task.isCancelled, generation == self.loadGeneration, self.wantsToPlay else {
                    return nil
                }
                AudioCacheManager.shared.cancelBackgroundCache()
                let currentQuality = BeansAudioQuality.current
                let downloadedRecord = DownloadedSongsStore.shared.match(song)
                let downloadedFile = downloadedRecord.flatMap { DownloadedSongsStore.shared.fileURL(for: $0) }
                let cachedHighQuality = AudioCacheManager.shared.cachedFileURL(for: song, quality: currentQuality)
                // 若本地已缓存更高音质（如无损 F000）且早先下载的是低音质（如 M500），优先播放更高音质的本地缓存文件；
                // 否则优先命中持久化离线下载文件（断网 100% 秒播）。
                if let downloadedRecord,
                   downloadedFile != nil,
                   let cachedHighQuality,
                   downloadedRecord.quality.qualityRank < currentQuality.qualityRank,
                   downloadedRecord.quality.qqBR != currentQuality.qqBR {
                    return (currentQuality, nil, cachedHighQuality)
                }
                let cached = downloadedFile == nil ? cachedHighQuality : nil
                return (currentQuality, downloadedFile, cached)
            }
            guard !Task.isCancelled, let (quality, downloadedURL, cachedURL) = resolved else { return }
            // 1) 最高优先级：命中已持久化下载的本地歌曲（Documents/Downloads），断网 100% 离线秒播
            if let downloadedURL {
                BeansLogger.shared.log("▶ 命中本地已下载歌曲：\(song.name) - \(song.artists)", level: .info)
                await MainActor.run {
                    guard !Task.isCancelled, generation == self.loadGeneration, self.wantsToPlay else { return }
                    self.setupPlayer(url: downloadedURL, resumeAt: initialProgress)
                }
                return
            }
            // 2) 其次命中同音质或更高音质的播放缓存（Caches）：0 API 请求、0 流量秒播
            if let cachedURL {
                BeansLogger.shared.log("▶ 命中本地音频缓存：\(song.name) - \(song.artists)", level: .info)
                await MainActor.run {
                    guard !Task.isCancelled, generation == self.loadGeneration, self.wantsToPlay else { return }
                    self.setupPlayer(url: cachedURL, resumeAt: initialProgress)
                }
                return
            }

            // 2) 未命中则走 QQ 音乐官方 vkey 接口流式起播
            BeansLogger.shared.log("▶ 开始播放：\(song.name) - \(song.artists)｜id=\(song.id) 音质=\(quality.rawValue)", level: .info)
            var urlString: String?
            var qqOfficialBR: String?
            var attemptedQQOfficialBRs: [String] = []
            if let mid = song.qqMid, !mid.isEmpty {
                let officialResult = try? await QQMusicAPI.shared.songURLResult(
                    songmid: mid,
                    mediaMid: song.qqMediaMid,
                    quality: quality
                )
                urlString = officialResult?.url
                qqOfficialBR = officialResult?.br
                attemptedQQOfficialBRs = officialResult?.attemptedBRs ?? []
            }
            guard !Task.isCancelled else { return }
            guard let urlString, let url = URL(string: urlString) else {
                await MainActor.run {
                    guard !Task.isCancelled, generation == self.loadGeneration, self.wantsToPlay else { return }
                    self.isBuffering = false
                    self.loadFailed = true
                    let failureMessage = "播放失败，当前歌曲无法获取 QQ 音乐播放地址（请确认登录状态或绿钻权限）"
                    BeansLogger.shared.log("播放失败：\(song.name) - \(failureMessage)｜音质=\(quality.rawValue)", level: .error)
                    self.finishUnrecoverablePlaybackFailure(
                        song: song,
                        reason: "解析播放地址失败",
                        message: failureMessage
                    )
                }
                return
            }
            let finalBR = qqOfficialBR
            let finalAttempted = attemptedQQOfficialBRs
            await MainActor.run {
                guard !Task.isCancelled, generation == self.loadGeneration, self.wantsToPlay else { return }
                self.setupPlayer(
                    url: url,
                    resumeAt: initialProgress,
                    qqOfficialBR: finalBR,
                    attemptedQQOfficialBRs: finalAttempted
                )
            }
        }
    }

    /// 同音质下切换 QQ 备用 CDN 节点重试（最多切 2 个备用节点），避免单节点瞬时 -1004 直接降级无损音质。
    @discardableResult
    func retryQQAlternateCDNIfNeeded(failedURL: URL) -> Bool {
        guard wantsToPlay,
              !failedURL.isFileURL,
              isQQAudioHost(failedURL.host),
              let song = currentSong else { return false }
        if playbackRecoveryInFlightSongKey == song.identityKey {
            return true
        }
        if let failedHost = failedURL.host?.lowercased() {
            attemptedQQCDNHostsForCurrentAttempt.insert(failedHost)
        }
        guard attemptedQQCDNHostsForCurrentAttempt.count < 3,
              let altURL = QQMusicAPI.alternateCDNURL(
                for: failedURL,
                excludingHosts: attemptedQQCDNHostsForCurrentAttempt
              ) else {
            return false
        }
        if let altHost = altURL.host?.lowercased() {
            attemptedQQCDNHostsForCurrentAttempt.insert(altHost)
        }
        playbackRecoveryInFlightSongKey = song.identityKey
        let generation = loadGeneration
        syncLiveProgressFromPlayer()
        let resume = progress
        let currentBR = activeQQOfficialBR
        teardownCurrentPlayer()
        BeansLogger.shared.log(
            "QQ CDN 节点不可用，保留当前音质切换备用节点重试：歌曲=\(song.name)｜BR=\(currentBR ?? "?")｜节点=\(altURL.host ?? "?")",
            level: .debug
        )
        retryCDNWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.retryCDNWorkItem = nil
            guard generation == self.loadGeneration,
                  self.currentSong?.identityKey == song.identityKey,
                  self.wantsToPlay else {
                if self.playbackRecoveryInFlightSongKey == song.identityKey {
                    self.playbackRecoveryInFlightSongKey = nil
                }
                return
            }
            self.playbackRecoveryInFlightSongKey = nil
            self.setupPlayer(
                url: altURL,
                resumeAt: resume,
                qqOfficialBR: currentBR
            )
        }
        retryCDNWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: workItem)
        return true
    }

    @discardableResult
    func retryQQOfficialIfNeeded() -> Bool {
        guard wantsToPlay,
              let song = currentSong,
              let qqMid = song.qqMid,
              !qqMid.isEmpty else { return false }
        if playbackRecoveryInFlightSongKey == song.identityKey {
            return true
        }

        let officialBRs: [String]
        switch BeansAudioQuality.current.qqBR {
        case "F000": officialBRs = ["F000", "M800", "M500", "C400"]
        case "M800": officialBRs = ["M800", "M500", "C400"]
        case "M500": officialBRs = ["M500", "C400"]
        default: officialBRs = ["C400"]
        }
        let attempted = attemptedQQOfficialBRsBySong[song.identityKey] ?? []
        guard let nextBR = officialBRs.first(where: { !attempted.contains($0) }) else {
            return false
        }
        attemptedQQOfficialBRsBySong[song.identityKey, default: []].insert(nextBR)
        attemptedQQCDNHostsForCurrentAttempt.removeAll()
        playbackRecoveryInFlightSongKey = song.identityKey
        let generation = loadGeneration
        syncLiveProgressFromPlayer()
        let resume = progress
        teardownCurrentPlayer()
        BeansLogger.shared.log(
            "QQ 官方地址实际不可播放，继续切换官方音质：歌曲=\(song.name)｜BR=\(nextBR)",
            level: .debug
        )
        retryOfficialTask?.cancel()
        retryOfficialTask = Task { [weak self] in
            let urlString = try? await QQMusicAPI.shared.songURL(
                songmid: qqMid,
                mediaMid: song.qqMediaMid,
                br: nextBR
            )
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                guard generation == self.loadGeneration,
                      self.currentSong?.identityKey == song.identityKey,
                      self.wantsToPlay else {
                    if self.playbackRecoveryInFlightSongKey == song.identityKey {
                        self.playbackRecoveryInFlightSongKey = nil
                    }
                    return
                }
                self.retryOfficialTask = nil
                self.playbackRecoveryInFlightSongKey = nil
                if let urlString, let url = URL(string: urlString) {
                    self.setupPlayer(
                        url: url,
                        resumeAt: resume,
                        qqOfficialBR: nextBR
                    )
                    return
                }
                if self.retryQQOfficialIfNeeded() { return }
                self.finishUnrecoverablePlaybackFailure(song: song, reason: "QQ 官方音质均不可播放")
            }
        }
        return true
    }

    func setupPlayer(
        url: URL,
        resumeAt: Double = 0,
        qqOfficialBR: String? = nil,
        attemptedQQOfficialBRs: [String] = []
    ) {
        guard ensurePlaybackAllowed(), wantsToPlay, let loadedSong = currentSong else { return }
        activeQQOfficialBR = qqOfficialBR
        if !url.isFileURL, let host = url.host?.lowercased() {
            attemptedQQCDNHostsForCurrentAttempt.insert(host)
        }
        if let songKey = currentSong?.identityKey, !attemptedQQOfficialBRs.isEmpty {
            attemptedQQOfficialBRsBySong[songKey, default: []].formUnion(attemptedQQOfficialBRs)
        }
        prepareForSystemPlayback()
        configureAudioSession()
        UIApplication.shared.beginReceivingRemoteControlEvents()
        removeCurrentObservers()
        if let previousPlayer = player {
            previousPlayer.pause()
            previousPlayer.replaceCurrentItem(with: nil)
        }

        let item: AVPlayerItem
        var playbackHeaders: [String: String] = [:]
        if url.isFileURL {
            item = AVPlayerItem(url: url)
        } else if QQMusicAPI.isTrustedQQAudioURL(url) {
            playbackHeaders = [
                "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:80.0) Gecko/20100101 Firefox/80.0",
                "Referer": "https://y.qq.com/",
            ]
            let cookie = QQMusicAuth.shared.cookieHeader
            if !cookie.isEmpty {
                playbackHeaders["Cookie"] = cookie
            }
            let asset = AVURLAsset(url: url, options: [
                "AVURLAssetHTTPHeaderFieldsKey": playbackHeaders
            ])
            item = AVPlayerItem(asset: asset)
        } else {
            item = AVPlayerItem(url: url)
        }
        let capturedHeaders = playbackHeaders
        BeansLogger.shared.log(
            "AVPlayer 准备播放：\(currentSong?.name ?? "?")｜来源=\(url.isFileURL ? "本地缓存" : playbackURLSummary(url))",
            level: .debug
        )
        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = false
        self.player = player
        self.pendingSeekTarget = resumeAt > 0.5 ? resumeAt : nil
        setActivePlaybackURL(url.isFileURL ? url : nil)
        configureEqualizer(for: item)
        playbackConfirmed = false
        itemStatusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            guard let self else { return }
            self.performOnMain { [weak self] in
                guard let self,
                      self.player === player,
                      self.currentSong?.identityKey == loadedSong.identityKey else { return }
                if item.status == .readyToPlay {
                    if !self.currentLoadPushedHistory {
                        self.currentLoadPushedHistory = true
                        self.pushHistory(loadedSong)
                    }
                    if item.audioMix == nil && BeansEqualizer.shared.isEnabled {
                        self.configureEqualizer(for: item)
                    }
                    let itemDuration = item.duration
                    if itemDuration.isNumeric {
                        let dur = itemDuration.seconds
                        if dur.isFinite, dur > 0, abs(dur - self.duration) > 0.25 {
                            self.duration = dur
                        }
                    }
                    if let target = self.pendingSeekTarget, target > 0.5 {
                        let seekGen = self.advanceSeekGeneration()
                        let seekTime = CMTime(seconds: target, preferredTimescale: 600)
                        self.progress = target
                        player.seek(to: seekTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak player] finished in
                            guard let self, let player, finished else { return }
                            self.performOnMain { [weak self, weak player] in
                                guard let self,
                                      let player,
                                      self.player === player,
                                      self.currentSeekGeneration() == seekGen else { return }
                                self.pendingSeekTarget = nil
                                self.syncLiveProgressFromPlayer()
                                self.updateNowPlaying()
                            }
                        }
                    } else {
                        self.pendingSeekTarget = nil
                        self.syncLiveProgressFromPlayer()
                        self.updateNowPlaying()
                    }
                    return
                }
                guard item.status == .failed else { return }
                self.logPlaybackFailure(
                    reason: "AVPlayerItem.status.failed",
                    item: item,
                    url: url,
                    playbackHeaders: capturedHeaders
                )
                if url.isFileURL {
                    Task { @MainActor in
                        AudioCacheManager.shared.invalidateIfCached(url)
                    }
                }
                if self.retryQQAlternateCDNIfNeeded(failedURL: url) { return }
                if self.retryQQOfficialIfNeeded() { return }
                self.finishUnrecoverablePlaybackFailure(song: loadedSong, reason: "AVPlayerItem 加载失败")
            }
        }
        timeControlStatusObserver = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            guard let self else { return }
            self.performOnMain { [weak self] in
                guard let self, self.player === player else { return }
                if player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
                    if !self.isBuffering {
                        self.isBuffering = true
                    }
                    self.updateNowPlaying()
                    self.playbackStallWorkItem?.cancel()
                    let stall = DispatchWorkItem { [weak self, weak player, weak item] in
                        guard let self,
                              let player,
                              let item,
                              self.player === player,
                              player.currentItem === item,
                              self.currentSong?.identityKey == loadedSong.identityKey,
                              player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
                              !self.playbackConfirmed else { return }
                        BeansLogger.shared.log(
                            "播放地址长时间未开始：歌曲=\(self.currentSong?.name ?? "?")｜URL=\(self.playbackURLSummary(url))",
                            level: .debug
                        )
                        if self.retryQQAlternateCDNIfNeeded(failedURL: url) { return }
                        if self.retryQQOfficialIfNeeded() { return }
                        self.finishUnrecoverablePlaybackFailure(
                            song: loadedSong,
                            reason: "播放地址长时间未响应"
                        )
                    }
                    self.playbackStallWorkItem = stall
                    DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: stall)
                    return
                }
                self.playbackStallWorkItem?.cancel()
                self.playbackStallWorkItem = nil
                if self.isBuffering {
                    self.isBuffering = false
                }
                self.updateNowPlaying()
                guard player.timeControlStatus == .playing, !self.playbackConfirmed else { return }
                self.armPlaybackConfirmationIfNeeded(player: player, url: url, headers: capturedHeaders)
            }
        }
        if resumeAt > 0.5 {
            progress = resumeAt
        }
        player.playImmediately(atRate: Float(rate))
        isPlaying = true
        isBuffering = (player.timeControlStatus == .waitingToPlayAtSpecifiedRate)
        loadFailed = false
        attachTimeObserverIfNeeded()
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            guard let self,
                  self.player?.currentItem === item,
                  self.currentSong?.identityKey == loadedSong.identityKey else { return }
            if self.playMode == .repeatOne {
                self.restartCurrent()
            } else {
                self.advance()
                self.loadCurrent()
            }
        }
        failureObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            guard let self,
                  self.player?.currentItem === item,
                  self.currentSong?.identityKey == loadedSong.identityKey else { return }
            self.logPlaybackFailure(
                reason: "AVPlayerItemFailedToPlayToEndTime",
                item: item,
                url: url,
                playbackHeaders: capturedHeaders
            )
            if url.isFileURL {
                Task { @MainActor in
                    AudioCacheManager.shared.invalidateIfCached(url)
                }
            }
            if self.retryQQAlternateCDNIfNeeded(failedURL: url) { return }
            if self.retryQQOfficialIfNeeded() { return }
            self.finishUnrecoverablePlaybackFailure(song: loadedSong, reason: "播放中断失败")
        }
        updateNowPlaying()
    }

    func armPlaybackConfirmationIfNeeded(
        player: AVPlayer,
        url: URL?,
        headers: [String: String]
    ) {
        guard let item = player.currentItem, !playbackConfirmed else { return }
        playbackConfirmationWorkItem?.cancel()
        let confirmation = DispatchWorkItem { [weak self, weak player, weak item] in
            guard let self,
                  let player,
                  let item,
                  self.player === player,
                  player.currentItem === item,
                  player.timeControlStatus == .playing,
                  item.status == .readyToPlay,
                  !self.playbackConfirmed else { return }
            self.playbackConfirmed = true
            self.consecutiveFailureCount = 0
            if let song = self.currentSong {
                if !self.currentLoadCounted {
                    self.currentLoadCounted = true
                    self.bumpPlayCount(song)
                }
                if let url {
                    BeansLogger.shared.log(
                        "▶ 播放成功确认：\(song.name)｜来源=\(url.isFileURL ? "本地缓存" : self.playbackURLSummary(url))",
                        level: .info
                    )
                    if !url.isFileURL {
                        let resolvedBR = self.activeQQOfficialBR
                        Task { @MainActor in
                            AudioCacheManager.shared.cacheInBackground(
                                song: song,
                                remoteURL: url,
                                headers: headers,
                                br: resolvedBR
                            )
                        }
                    }
                }
            }
        }
        playbackConfirmationWorkItem = confirmation
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: confirmation)
    }

    /// AVFoundation KVO callbacks are not guaranteed to arrive on the main
    /// thread. Serialize callbacks that touch ObservableObject state before
    /// reading or mutating the player model.
    func performOnMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    func setActivePlaybackURL(_ url: URL?) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                AudioCacheManager.shared.setActivePlaybackURL(url)
            }
        } else {
            Task { @MainActor in
                AudioCacheManager.shared.setActivePlaybackURL(url)
            }
        }
    }

    func attachTimeObserverIfNeeded() {
        guard !isAppInBackground, progressObserverCount > 0, timeObserver == nil, let player else { return }
        // 播放进度观察移到后台队列，仅在播放页可见且前台活跃时运行；
        // 切歌、退后台或列表浏览期间零定期唤醒、零 UserDefaults 写入。
        var localLastPublishedProgress: Double = -1
        var localLastDuration: Double = duration
        var localLastSeekGeneration = currentSeekGeneration()
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.2, preferredTimescale: 600),
            queue: Self.timeObserverQueue
        ) { [weak self, weak player] time in
            guard let self, let player else { return }
            let tickSeekGeneration = self.currentSeekGeneration()
            if tickSeekGeneration != localLastSeekGeneration {
                localLastSeekGeneration = tickSeekGeneration
                localLastPublishedProgress = -1
            }
            let seconds = time.seconds
            var publishedProgress: Double?
            if seconds.isFinite, abs(seconds - localLastPublishedProgress) >= 0.18 {
                localLastPublishedProgress = seconds
                publishedProgress = seconds
            }
            var publishedDuration: Double?
            if let itemDuration = player.currentItem?.duration, itemDuration.isNumeric {
                let dur = itemDuration.seconds
                if dur.isFinite, dur > 0, abs(dur - localLastDuration) > 0.25 {
                    localLastDuration = dur
                    publishedDuration = dur
                }
            }
            if publishedProgress != nil || publishedDuration != nil {
                let capturedProgress = publishedProgress
                let capturedDuration = publishedDuration
                DispatchQueue.main.async { [weak self, weak player] in
                    guard let self, let player, self.player === player else { return }
                    if let capturedProgress,
                       self.pendingSeekTarget == nil,
                       player.currentItem?.status == .readyToPlay,
                       self.currentSeekGeneration() == tickSeekGeneration {
                        self.progress = capturedProgress
                    }
                    if let capturedDuration {
                        self.duration = capturedDuration
                    }
                }
            }
        }
    }

    func detachTimeObserver() {
        if let timeObserver {
            player?.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
    }

    func finishUnrecoverablePlaybackFailure(
        song: Song?,
        reason: String,
        message: String? = nil
    ) {
        retryCDNWorkItem?.cancel()
        retryCDNWorkItem = nil
        retryOfficialTask?.cancel()
        retryOfficialTask = nil
        playbackRecoveryInFlightSongKey = nil
        teardownCurrentPlayer()
        pendingSeekTarget = nil
        loadFailed = true
        isBuffering = false
        isPlaying = false
        updateNowPlaying()
        guard let failedSong = song,
              currentSong?.identityKey == failedSong.identityKey,
              finalizedFailureSongKey != failedSong.identityKey else {
            return
        }
        finalizedFailureSongKey = failedSong.identityKey
        consecutiveFailureCount += 1
        let shouldAutoSkip = defaults.object(forKey: autoSkipOnFailureKey) as? Bool ?? true
        let maxAutoSkips = min(max(queue.count, 1), 3)
        let hitFailureCircuitBreaker = consecutiveFailureCount >= maxAutoSkips
        let canAutoSkip = shouldAutoSkip && queue.count > 1 && wantsToPlay && !hitFailureCircuitBreaker
        let failureMessage: String
        if canAutoSkip {
            failureMessage = "播放失败，10秒后自动切换到下一首"
        } else if shouldAutoSkip && queue.count > 1 && hitFailureCircuitBreaker {
            wantsToPlay = false
            consecutiveFailureCount = 0
            failureMessage = "连续多首歌曲无法播放，已停止自动切歌（请检查网络或登录状态）"
        } else {
            wantsToPlay = false
            failureMessage = message ?? "播放失败，请稍后重试或切换其他歌曲"
        }
        Task { @MainActor in
            ToastCenter.shared.show(failureMessage, duration: 3)
        }
        guard canAutoSkip else { return }
        BeansLogger.shared.log("播放失败自动下一首：\(failedSong.name)｜原因=\(reason)", level: .info)
        let failedSongKey = failedSong.identityKey
        let failedGeneration = loadGeneration
        let workItem = DispatchWorkItem { [weak self] in
            guard let self,
                  self.loadGeneration == failedGeneration,
                  self.currentSong?.identityKey == failedSongKey,
                  self.finalizedFailureSongKey == failedSongKey,
                  self.wantsToPlay else {
                return
            }
            self.failureAutoSkipWorkItem = nil
            self.next(manual: false)
        }
        failureAutoSkipWorkItem?.cancel()
        failureAutoSkipWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: workItem)
    }

    func ensurePlaybackAllowed() -> Bool {
        return true
    }

    func isQQAudioHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        let allowedDomains = [
            "qq.com",
            "ptqqmusic.com",
            "y.gtimg.cn",
        ]
        return allowedDomains.contains { domain in
            host == domain || host.hasSuffix(".\(domain)")
        }
    }

    func playbackURLSummary(_ url: URL) -> String {
        let host = url.host ?? "?"
        let path = url.path.isEmpty ? "/" : url.path
        let shortPath = path.count > 72 ? String(path.prefix(72)) + "..." : path
        return "\(host)\(shortPath)"
    }

    func playerItemStatusDescription(_ status: AVPlayerItem.Status) -> String {
        switch status {
        case .unknown: return "unknown"
        case .readyToPlay: return "readyToPlay"
        case .failed: return "failed"
        @unknown default: return "unknown(\(status.rawValue))"
        }
    }

    func sanitizedLogURI(_ rawURI: String?) -> String {
        guard let rawURI, !rawURI.isEmpty else { return "?" }
        if var components = URLComponents(string: rawURI) {
            components.query = nil
            components.fragment = nil
            if let host = components.host {
                let path = components.path.isEmpty ? "/" : components.path
                let shortPath = path.count > 72 ? String(path.prefix(72)) + "..." : path
                return "\(host)\(shortPath)"
            }
            return components.string.map { String($0.prefix(96)) } ?? String(rawURI.prefix(96))
        }
        return String(rawURI.prefix(96))
    }

    func logPlaybackFailure(
        reason: String,
        item: AVPlayerItem,
        url: URL,
        playbackHeaders: [String: String]
    ) {
        let error = item.error
        let nsError = error as NSError?
        let errorDescription = error?.localizedDescription ?? "未知错误"
        let errorCode = nsError.map { "\($0.domain):\($0.code)" } ?? "?"
        let eventDetails = item.errorLog()?.events.map { event in
            [
                "domain=\(event.errorDomain)",
                "code=\(event.errorStatusCode)",
                "uri=\(sanitizedLogURI(event.uri))",
                "comment=\(event.errorComment ?? "?")"
            ].joined(separator: " ")
        }.joined(separator: " | ") ?? ""
        let headerKeys = playbackHeaders.keys.sorted().joined(separator: ",")
        BeansLogger.shared.log(
            "播放地址加载失败：原因=\(reason)"
                + "｜错误=\(errorDescription)"
                + "｜URL=\(playbackURLSummary(url))"
                + "｜headers=\(playbackHeaders.isEmpty ? "未添加" : "已添加")"
                + "｜headerKeys=\(headerKeys.isEmpty ? "无" : headerKeys)"
                + "｜itemStatus=\(playerItemStatusDescription(item.status))"
                + "｜NSError=\(errorCode)"
                + "｜AVErrorLog=\(eventDetails.isEmpty ? "无" : eventDetails)",
            level: .error
        )
    }

    func removeCurrentObservers() {
        detachTimeObserver()
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = nil
        if let failureObserver {
            NotificationCenter.default.removeObserver(failureObserver)
        }
        failureObserver = nil
        itemStatusObserver = nil
        timeControlStatusObserver = nil
        playbackConfirmationWorkItem?.cancel()
        playbackConfirmationWorkItem = nil
        failureAutoSkipWorkItem?.cancel()
        failureAutoSkipWorkItem = nil
        playbackStallWorkItem?.cancel()
        playbackStallWorkItem = nil
        playbackConfirmed = false
    }

    /// 均衡器通过 AVAudioMix 的音频处理 tap 工作，不改动 URL、队列或播放器状态。
    /// 曲目切换和开关均复用这里的挂载流程，避免让网络请求跑到主线程。
    func applyEqualizerToCurrentItem() {
        guard let item = player?.currentItem else { return }
        configureEqualizer(for: item)
    }

    func configureEqualizer(for item: AVPlayerItem) {
        guard BeansEqualizer.shared.isEnabled else {
            // 正在播放中的当前曲目关闭均衡器时，保留已挂载的 Tap（内部实时无锁零开销直通），
            // 避免运行中卸载 item.audioMix 触发 CoreMedia 音频管线重建造成 ~100ms 断音卡顿。
            if player?.currentItem !== item || !isPlaying {
                item.audioMix = nil
            }
            return
        }
        guard item.audioMix == nil else { return }

        let generation = loadGeneration
        let asset = item.asset
        Task { @MainActor [weak self, weak item] in
            guard let tracks = try? await asset.loadTracks(withMediaType: .audio),
                  let track = tracks.first,
                  let self,
                  let item,
                  self.loadGeneration == generation,
                  self.player?.currentItem === item,
                  item.audioMix == nil,
                  BeansEqualizer.shared.isEnabled,
                  let mix = BeansEqualizer.shared.makeAudioMix(for: track) else {
                return
            }
            item.audioMix = mix
        }
    }
}
