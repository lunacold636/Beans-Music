import AVFoundation
import MediaPlayer
import UIKit

extension PlayerManager {
    func configureAudioSession() {
        if Self.applyAudioMixPreference(mixesWithOthers) {
            sessionConfigured = true
        } else {
            sessionConfigured = false
        }
    }

    @discardableResult
    static func applyAudioMixPreference(_ mixesWithOthers: Bool) -> Bool {
        do {
            let session = AVAudioSession.sharedInstance()
            // 「与其他音频同时播放」开关：开启时 mixWithOthers，打开其他音频软件也能继续播放；关闭则自动暂停
            if mixesWithOthers {
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            } else {
                try session.setCategory(.playback, mode: .default)
            }
            try session.setActive(true)
            return true
        } catch {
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
        setupRemoteCommands()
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
            syncLiveProgressFromPlayer()
            player?.pause()
            isBuffering = false
            isPlaying = false
            savePersistedProgressOnly()
            updateNowPlaying()
            return
        }
        sessionConfigured = false
        guard isPlaying else { return }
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
            if isPlaying {
                wasPlayingBeforeInterruption = true
            }
            // 开启「与其他音频同时播放」时，不被其他 App 音频中断，保持继续播放
            guard !mixesWithOthers else { return }
            syncLiveProgressFromPlayer()
            player?.pause()
            isBuffering = false
            isPlaying = false
            savePersistedProgressOnly()
            updateNowPlaying()
        case .ended:
            let rawOptions = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
            let shouldResume = wasPlayingBeforeInterruption && (options.contains(.shouldResume) || mixesWithOthers)
            wasPlayingBeforeInterruption = false
            sessionConfigured = false
            if shouldResume {
                if let player, !loadFailed {
                    configureAudioSession()
                    syncLiveProgressFromPlayer()
                    player.playImmediately(atRate: Float(rate))
                    isPlaying = true
                } else if currentSong != nil {
                    loadCurrent(resumeAt: progress)
                    return
                }
            } else if mixesWithOthers && isPlaying {
                configureAudioSession()
                syncLiveProgressFromPlayer()
            } else if !mixesWithOthers {
                isPlaying = false
            }
            updateNowPlaying()
        @unknown default:
            break
        }
    }

    // MARK: - 系统正在播放

    func updateNowPlaying() {
        guard let song = currentSong else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.name,
            MPMediaItemPropertyArtist: song.artists,
            MPMediaItemPropertyAlbumTitle: song.album,
            MPMediaItemPropertyPlaybackDuration: max(duration, song.duration),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: progress,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? rate : 0.0,
        ]
        if let artworkURL = song.coverURL {
            let artworkKey = song.identityKey + "|" + artworkURL.absoluteString
            if let cached = Self.nowPlayingArtworkCache.object(forKey: artworkURL as NSURL) {
                info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: cached.size) { _ in cached }
            } else if lastNowPlayingArtworkKey != artworkKey {
                lastNowPlayingArtworkKey = artworkKey
                let expectedSongKey = song.identityKey
                let attemptedArtworkKey = artworkKey
                Task { [weak self] in
                    guard let (data, _) = try? await URLSession.shared.data(from: artworkURL),
                          let image = UIImage(data: data) else {
                        await MainActor.run { [weak self] in
                            if self?.lastNowPlayingArtworkKey == attemptedArtworkKey {
                                self?.lastNowPlayingArtworkKey = nil
                            }
                        }
                        return
                    }
                    let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
                    Self.nowPlayingArtworkCache.setObject(image, forKey: artworkURL as NSURL, cost: cost)
                    await MainActor.run { [weak self] in
                        guard let self, self.currentSong?.identityKey == expectedSongKey else { return }
                        var updated = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                        updated[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                        MPNowPlayingInfoCenter.default().nowPlayingInfo = updated
                    }
                }
            }
        } else {
            lastNowPlayingArtworkKey = nil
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
        center.playCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            self.performOnMain { [weak self] in
                guard let self else { return }
                guard self.ensurePlaybackAllowed() else { return }
                if let player = self.player, !self.loadFailed {
                    if !self.sessionConfigured {
                        self.configureAudioSession()
                    }
                    self.syncLiveProgressFromPlayer()
                    player.playImmediately(atRate: Float(self.rate))
                    self.isPlaying = true
                    self.updateNowPlaying()
                } else if self.currentSong != nil, !self.isBuffering {
                    self.loadCurrent(resumeAt: self.progress)
                }
            }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            self.performOnMain { [weak self] in
                guard let self else { return }
                self.syncLiveProgressFromPlayer()
                self.player?.pause()
                self.isBuffering = false
                self.isPlaying = false
                self.savePersistedProgressOnly()
                self.updateNowPlaying()
            }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            self?.performOnMain { [weak self] in self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            self?.performOnMain { [weak self] in self?.previous() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.performOnMain { [weak self] in self?.togglePlayPause() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.performOnMain { [weak self] in self?.seek(to: event.positionTime) }
            return .success
        }
    }
}
