import AVFoundation
import MediaPlayer
import UIKit

extension PlayerManager {
    func configureAudioSession() {
        if Self.applyAudioMixPreference(mixesWithOthers, activateIfNeeded: true) {
            sessionConfigured = true
        } else {
            sessionConfigured = false
        }
    }

    @discardableResult
    static func applyAudioMixPreference(_ mixesWithOthers: Bool, activateIfNeeded: Bool? = nil) -> Bool {
        let shouldActivate = activateIfNeeded ?? (PlayerManager.active.map { $0.isPlaying || $0.wantsToPlay } ?? false)
        do {
            let session = AVAudioSession.sharedInstance()
            // 「与其他音频同时播放」开关：开启时 mixWithOthers，打开其他音频软件也能继续播放；关闭则自动暂停。
            // 空闲态修改设置时仅更新 category，不调用 setActive(true) 以免误杀后台其他 App 正在播放的音频。
            if mixesWithOthers {
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            } else {
                try session.setCategory(.playback, mode: .default)
            }
            if shouldActivate {
                try session.setActive(true)
                PlayerManager.active?.sessionConfigured = true
            } else {
                PlayerManager.active?.sessionConfigured = false
            }
            return true
        } catch {
            PlayerManager.active?.sessionConfigured = false
            BeansLogger.shared.log("音频会话配置失败：\(error.localizedDescription)", level: .error)
            return false
        }
    }

    /// 延后初始化系统音频服务，降低自签安装后首次启动时的兼容性风险。
    /// 播放真正开始前由 setupPlayer 兜底调用，因此不会影响播放器功能。
    func prepareForSystemPlayback() {
        guard !systemPlaybackPrepared else { return }
        systemPlaybackPrepared = true
        observeInterruptions()
        observeRouteChanges()
        observeMediaServicesReset()
        setupRemoteCommands()
    }

    func observeMediaServicesReset() {
        guard !mediaServicesResetObserverInstalled else { return }
        mediaServicesResetObserverInstalled = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleMediaServicesReset(_:)),
            name: AVAudioSession.mediaServicesWereResetNotification,
            object: nil
        )
    }

    @objc private func handleMediaServicesReset(_ notification: Notification) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.handleMediaServicesReset(notification)
            }
            return
        }
        BeansLogger.shared.log("系统媒体服务已重置，重新初始化音频会话与播放器", level: .info)
        sessionConfigured = false
        let shouldResume = isPlaying || wantsToPlay
        let resumeTime = progress
        cancelPendingPlaybackWorkItems()
        removeCurrentObservers()
        if let previousPlayer = player {
            previousPlayer.pause()
            previousPlayer.replaceCurrentItem(with: nil)
        }
        player = nil
        setActivePlaybackURL(nil)
        configureAudioSession()
        if shouldResume && currentSong != nil {
            loadCurrent(resumeAt: resumeTime)
        } else {
            wantsToPlay = false
            isPlaying = false
            isBuffering = false
            updateNowPlaying()
        }
    }

    func observeRouteChanges() {
        guard !routeObserverInstalled else { return }
        routeObserverInstalled = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRouteChange(_:)),
            name: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance()
        )
    }

    /// 输出设备变化处理：拔出耳机/断开蓝牙时遵循系统规范暂停播放（绝不自动外放）；新设备接入后按需恢复会话。
    @objc private func handleRouteChange(_ notification: Notification) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.handleRouteChange(notification)
            }
            return
        }
        let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
        let reason = rawReason.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
        if reason == .oldDeviceUnavailable {
            wantsToPlay = false
            wasPlayingBeforeInterruption = false
            cancelPendingPlaybackWorkItems()
            teardownFailedPlayerIfNeeded()
            syncLiveProgressFromPlayer()
            player?.pause()
            isBuffering = false
            isPlaying = false
            savePersistedProgressOnly()
            updateNowPlaying()
            return
        }
        let actionableReasons: Set<AVAudioSession.RouteChangeReason> = [
            .newDeviceAvailable,
            .override,
            .wakeFromSleep,
            .noSuitableRouteForCategory
        ]
        let needsReconfigure = reason.map(actionableReasons.contains) == true
            || AVAudioSession.sharedInstance().category != .playback
        guard needsReconfigure else { return }
        sessionConfigured = false
        guard isPlaying || wantsToPlay else { return }
        configureAudioSession()
    }

    // MARK: - 来电/中断处理

    func observeInterruptions() {
        guard !interruptionObserverInstalled else { return }
        interruptionObserverInstalled = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance()
        )
    }

    @objc private func handleInterruption(_ notification: Notification) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.handleInterruption(notification)
            }
            return
        }
        guard let info = notification.userInfo,
              let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
        switch type {
        case .began:
            // 无论当时是否播放或是否开启混音，收到系统 .began 都代表会话已被系统挂起（如来电/闹钟/其他独占音频），
            // 必须立即置 sessionConfigured = false 并同步暂停状态，防止切回后跳过 setActive(true) 导致无声。
            sessionConfigured = false
            wasPlayingBeforeInterruption = (isPlaying || wantsToPlay)
            wantsToPlay = false
            cancelPendingPlaybackWorkItems()
            teardownFailedPlayerIfNeeded()
            syncLiveProgressFromPlayer()
            player?.pause()
            isBuffering = false
            isPlaying = false
            savePersistedProgressOnly()
            updateNowPlaying()
        case .ended:
            let rawOptions = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
            let shouldResume = wasPlayingBeforeInterruption && options.contains(.shouldResume)
            wasPlayingBeforeInterruption = false
            sessionConfigured = false
            if shouldResume {
                clearExpiredSleepTimerIfIdle()
                if let player,
                   let item = player.currentItem,
                   item.status != .failed,
                   !loadFailed {
                    wantsToPlay = true
                    configureAudioSession()
                    syncLiveProgressFromPlayer()
                    player.playImmediately(atRate: Float(rate))
                    isPlaying = true
                } else if currentSong != nil {
                    loadCurrent(resumeAt: progress)
                    return
                }
            } else {
                wantsToPlay = false
                isBuffering = false
                isPlaying = false
            }
            updateNowPlaying()
        @unknown default:
            break
        }
    }

    // MARK: - 系统正在播放

    func updateNowPlaying() {
        guard let song = currentSong else {
            inFlightArtworkKey = nil
            activeNowPlayingArtwork = nil
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        let activelyPlaying = isPlaying && player?.timeControlStatus == .playing
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.name,
            MPMediaItemPropertyArtist: song.artists,
            MPMediaItemPropertyAlbumTitle: song.album,
            MPMediaItemPropertyPlaybackDuration: max(duration, song.duration),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: progress,
            MPNowPlayingInfoPropertyPlaybackRate: activelyPlaying ? rate : 0.0,
        ]
        if let artworkURL = song.coverURL {
            let artworkKey = song.identityKey + "|" + artworkURL.absoluteString
            if let active = activeNowPlayingArtwork, active.key == artworkKey {
                info[MPMediaItemPropertyArtwork] = active.artwork
            } else if let cached = Self.nowPlayingArtworkCache.object(forKey: artworkURL as NSURL) {
                let artwork = MPMediaItemArtwork(boundsSize: cached.size) { _ in cached }
                activeNowPlayingArtwork = (key: artworkKey, artwork: artwork)
                info[MPMediaItemPropertyArtwork] = artwork
            } else if inFlightArtworkKey != artworkKey {
                inFlightArtworkKey = artworkKey
                let expectedSongKey = song.identityKey
                let attemptedArtworkKey = artworkKey
                Task { [weak self] in
                    guard let (data, _) = try? await URLSession.shared.data(from: artworkURL),
                          let image = UIImage(data: data) else {
                        await MainActor.run { [weak self] in
                            if self?.inFlightArtworkKey == attemptedArtworkKey {
                                self?.inFlightArtworkKey = nil
                            }
                        }
                        return
                    }
                    let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
                    Self.nowPlayingArtworkCache.setObject(image, forKey: artworkURL as NSURL, cost: cost)
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        if self.inFlightArtworkKey == attemptedArtworkKey {
                            self.inFlightArtworkKey = nil
                        }
                        guard self.currentSong?.identityKey == expectedSongKey,
                              self.currentSong?.coverURL == artworkURL else { return }
                        let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                        self.activeNowPlayingArtwork = (key: attemptedArtworkKey, artwork: artwork)
                        self.syncLiveProgressFromPlayer()
                        var updated = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                        updated[MPMediaItemPropertyArtwork] = artwork
                        updated[MPNowPlayingInfoPropertyElapsedPlaybackTime] = self.progress
                        updated[MPNowPlayingInfoPropertyPlaybackRate] = (self.isPlaying && self.player?.timeControlStatus == .playing) ? self.rate : 0.0
                        MPNowPlayingInfoCenter.default().nowPlayingInfo = updated
                    }
                }
            }
        } else {
            inFlightArtworkKey = nil
            activeNowPlayingArtwork = nil
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func setupRemoteCommands() {
        guard !remoteCommandsInstalled else { return }
        remoteCommandsInstalled = true
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = true
        let playToken = center.playCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            self.performOnMain { [weak self] in
                guard let self else { return }
                guard self.ensurePlaybackAllowed() else { return }
                self.clearExpiredSleepTimerIfIdle()
                if let player = self.player,
                   let item = player.currentItem,
                   item.status != .failed,
                   !self.loadFailed {
                    self.wantsToPlay = true
                    self.configureAudioSession()
                    self.syncLiveProgressFromPlayer()
                    player.playImmediately(atRate: Float(self.rate))
                    self.isPlaying = true
                    self.updateNowPlaying()
                } else if self.currentSong != nil, !self.isBuffering {
                    self.consecutiveFailureCount = 0
                    self.loadCurrent(resumeAt: self.progress)
                }
            }
            return .success
        }
        let pauseToken = center.pauseCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            self.performOnMain { [weak self] in
                guard let self else { return }
                self.wantsToPlay = false
                self.wasPlayingBeforeInterruption = false
                self.cancelPendingPlaybackWorkItems()
                self.teardownFailedPlayerIfNeeded()
                self.syncLiveProgressFromPlayer()
                self.player?.pause()
                self.isBuffering = false
                self.isPlaying = false
                self.savePersistedProgressOnly()
                self.updateNowPlaying()
            }
            return .success
        }
        let nextToken = center.nextTrackCommand.addTarget { [weak self] _ in
            self?.performOnMain { [weak self] in self?.next() }
            return .success
        }
        let prevToken = center.previousTrackCommand.addTarget { [weak self] _ in
            self?.performOnMain { [weak self] in self?.previous() }
            return .success
        }
        let toggleToken = center.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.performOnMain { [weak self] in self?.togglePlayPause() }
            return .success
        }
        let seekToken = center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.performOnMain { [weak self] in self?.seek(to: event.positionTime) }
            return .success
        }
        remoteCommandTokens = [
            (center.playCommand, playToken),
            (center.pauseCommand, pauseToken),
            (center.nextTrackCommand, nextToken),
            (center.previousTrackCommand, prevToken),
            (center.togglePlayPauseCommand, toggleToken),
            (center.changePlaybackPositionCommand, seekToken),
        ]
    }

    func removeRemoteCommands() {
        guard remoteCommandsInstalled else { return }
        for entry in remoteCommandTokens {
            entry.command.removeTarget(entry.target)
        }
        remoteCommandTokens.removeAll()
        remoteCommandsInstalled = false
    }
}
