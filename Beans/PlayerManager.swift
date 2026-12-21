import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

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

    func update(progress: Double? = nil, duration: Double? = nil) {
        let apply = {
            if let progress, abs(progress - self.progress) > 0.01 {
                self.progress = progress
            }
            if let duration, abs(duration - self.duration) > 0.01 {
                self.duration = duration
            }
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }
}

final class PlayerManager: NSObject, ObservableObject {
    @Published var queue: [Song] = []
    @Published var currentIndex = 0
    @Published var isPlaying = false
    @Published var isBuffering = false
    @Published var loadFailed = false
    /// 切歌代次：防止旧歌的 URL 解析任务覆盖新歌（快速切歌时）
    private var loadGeneration = 0
    let clock = PlaybackClock()
    var progress: Double = 0 {
        didSet { clock.update(progress: progress) }
    }
    var duration: Double = 0 {
        didSet { clock.update(duration: duration) }
    }
    @Published var playMode: PlayMode = .sequential {
        didSet {
            guard oldValue != playMode else { return }
            defaults.set(playMode.rawValue, forKey: playModeKey)
        }
    }
    @Published var rate: Double = 1.0
    @Published var sleepTimerEndsAt: Date?
    @Published var sleepTimerRemaining: Int = 0
    @Published var history: [Song] = []
    @Published var playCounts: [String: Int] = [:]

    private var player: AVPlayer?
    private var timeObserver: Any?
    /// 播放进度观察专用后台队列：避免周期性主线程工作打断列表滚动。
    private static let timeObserverQueue = DispatchQueue(label: "com.beans.player.timeObserver", qos: .utility)
    private var endObserver: NSObjectProtocol?
    private var failureObserver: NSObjectProtocol?
    private var itemStatusObserver: NSKeyValueObservation?
    private var timeControlStatusObserver: NSKeyValueObservation?
    private var equalizerSettingsObserver: NSObjectProtocol?
    private var playbackConfirmed = false
    private var sessionConfigured = false
    private var systemPlaybackPrepared = false
    private var routeObserverInstalled = false
    private var interruptionObserverInstalled = false
    private var remoteCommandsInstalled = false
    private var playOrder: [Int] = []
    private var orderPosition = 0
    private var sleepTimer: Timer?
    private var lastCountedSongID: String?
    private var wasPlayingBeforeInterruption = false
    private var lastPublishedProgress: Double = -1
    private var lastPersistedProgress: Double = -1
    private var lastNowPlayingArtworkKey: String?
    /// 记录 QQ 官方 vkey 已经尝试过的 BR，官方地址实际打不开时继续换档位。
    private var attemptedQQOfficialBRsBySong: [String: Set<String>] = [:]
    private var activeQQOfficialBR: String?
    /// 记录当前歌曲在当前音质下已尝试过的 QQ CDN 域名，避免单节点 -1004 直接降级音质。
    private var attemptedQQCDNHostsForCurrentAttempt: Set<String> = []
    /// KVO 与 AVPlayerItemFailedToPlayToEndTime 可能同时报告同一次失败。
    private var playbackRecoveryInFlightSongKey: String?
    /// 同一首歌的多个 AVFoundation 失败回调只允许弹一次提示并自动切歌一次。
    private var finalizedFailureSongKey: String?
    /// 播放失败后延迟自动切歌，避免失败回调刚到就立刻跳过歌曲。
    private var failureAutoSkipWorkItem: DispatchWorkItem?
    private var playbackConfirmationWorkItem: DispatchWorkItem?
    private var playbackStallWorkItem: DispatchWorkItem?
    private static let nowPlayingArtworkCache = NSCache<NSURL, UIImage>()

    private let historyKey = "beans.history"
    private let countsKey = "beans.playcounts"
    private let playbackStateKey = "beans.player.playbackState.v1"
    private let playbackProgressKey = "beans.player.progress.v1"
    private let playbackDurationKey = "beans.player.duration.v1"
    private let playbackIndexKey = "beans.player.currentIndex.v1"
    private let audioMixKey = "beans.audio.mixothers.v1"
    private let playModeKey = "beans.player.playMode"
    private let autoSkipOnFailureKey = "beans.playback.autoSkipOnFailure"
    private let autoResumeLastPlaybackKey = "beans.playback.autoResumeLast"
    private let defaults = UserDefaults.standard
    private let persistenceQueue = DispatchQueue(label: "com.beans.player.persistence", qos: .utility)
    private var didAttemptAutoResume = false

    private struct PersistedPlaybackState: Codable {
        let queue: [Song]
        let currentIndex: Int
        let progress: Double
        let duration: Double
        let savedAt: Date
    }

    var currentSong: Song? {
        queue.indices.contains(currentIndex) ? queue[currentIndex] : nil
    }

    override init() {
        super.init()
        if let raw = defaults.string(forKey: playModeKey),
           let saved = PlayMode(rawValue: raw) {
            playMode = saved
        }
        loadHistory()
        loadPlayCounts()
        restorePersistedPlaybackState()
        equalizerSettingsObserver = NotificationCenter.default.addObserver(
            forName: BeansEqualizer.enabledDidChange,
            object: BeansEqualizer.shared,
            queue: .main
        ) { [weak self] _ in
            self?.applyEqualizerToCurrentItem()
        }
    }

    deinit {
        if let equalizerSettingsObserver {
            NotificationCenter.default.removeObserver(equalizerSettingsObserver)
        }
    }

    /// 在首帧之后恢复轻量播放偏好，避免安装后启动阶段触碰系统媒体服务。
    func restorePersistedPlayMode() {
        guard let raw = defaults.string(forKey: playModeKey),
              let saved = PlayMode(rawValue: raw) else { return }
        guard playMode != saved else { return }
        playMode = saved
        if !queue.isEmpty {
            buildPlayOrder()
        }
    }

    // MARK: - 播放控制

    func play(songs: [Song], startAt index: Int = 0) {
        guard !songs.isEmpty else { return }
        guard ensurePlaybackAllowed() else { return }
        queue = songs
        buildPlayOrder()
        jumpToOrderPosition(min(max(index, 0), songs.count - 1))
    }

    func playSong(_ song: Song, in context: [Song]) {
        play(songs: context, startAt: context.firstIndex(of: song) ?? 0)
    }

    /// 插队播放：把歌曲放到当前歌曲之后，不打断当前播放
    func playNext(_ song: Song) {
        guard !queue.isEmpty else {
            play(songs: [song], startAt: 0)
            return
        }
        let insertAt = currentIndex + 1
        queue.insert(song, at: min(insertAt, queue.count))
        switch playMode {
        case .shuffle:
            playOrder = playOrder.map { $0 >= insertAt ? $0 + 1 : $0 }
            let nextOrderPosition = min(orderPosition + 1, playOrder.count)
            playOrder.insert(min(insertAt, queue.count - 1), at: nextOrderPosition)
        default:
            buildPlayOrder()
        }
        savePersistedPlaybackState()
        Task { @MainActor in
            ToastCenter.shared.show("已加入下一首播放")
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
        guard let player else {
            guard currentSong != nil else { return }
            loadCurrent(resumeAt: progress)
            return
        }
        if player.timeControlStatus == .playing {
            player.pause()
            isPlaying = false
        } else {
            player.playImmediately(atRate: Float(rate))
            isPlaying = true
        }
        savePersistedPlaybackState()
        updateNowPlaying()
    }

    func next(manual: Bool = true) {
        guard ensurePlaybackAllowed() else { return }
        guard !queue.isEmpty else { return }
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
        // 直接切换到上一首（不再做“播放超过 3 秒先重头播放”的判断）
        if playMode == .shuffle {
            orderPosition = (orderPosition - 1 + playOrder.count) % playOrder.count
            currentIndex = playOrder[orderPosition]
        } else {
            currentIndex = (currentIndex - 1 + queue.count) % queue.count
        }
        loadCurrent()
    }

    func seek(to seconds: Double) {
        let clamped = max(0, min(seconds, max(duration, 0)))
        progress = clamped
        // 用 seek 完成回调同步真实进度：避免暂停状态下拖动进度后，歌词定位与实际播放位置不一致
        player?.seek(
            to: CMTime(seconds: clamped, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self] finished in
            guard let self, finished else { return }
            self.performOnMain { [weak self] in
                guard let self else { return }
                let actual = self.player?.currentTime().seconds ?? clamped
                if abs(actual - self.progress) > 0.25 {
                    self.progress = actual
                }
            }
        }
        updateNowPlaying()
        savePersistedPlaybackState()
    }

    func seekBy(_ delta: Double) {
        seek(to: progress + delta)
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
        rate = newRate
        if isPlaying {
            player?.playImmediately(atRate: Float(newRate))
        }
        updateNowPlaying()
    }

    func playQueueIndex(_ index: Int) {
        guard ensurePlaybackAllowed() else { return }
        guard queue.indices.contains(index) else { return }
        jumpToOrderPosition(index)
    }

    func removeFromQueue(at index: Int) {
        guard queue.indices.contains(index), queue.count > 1 else { return }
        queue.remove(at: index)
        if index < currentIndex {
            currentIndex -= 1
        } else if index == currentIndex {
            currentIndex = min(currentIndex, queue.count - 1)
            loadCurrent()
        }
        buildPlayOrder()
        savePersistedPlaybackState()
    }

    func retryCurrent() {
        guard ensurePlaybackAllowed() else { return }
        loadFailed = false
        loadCurrent()
    }

    /// 删除单条播放历史（含持久化）
    func removeHistory(at offsets: IndexSet) {
        for index in offsets.sorted(by: >) {
            guard history.indices.contains(index) else { continue }
            history.remove(at: index)
        }
        if let data = try? JSONEncoder().encode(history) {
            defaults.set(data, forKey: historyKey)
        }
    }

    /// 清空播放历史（含持久化）
    func clearHistory() {
        history.removeAll()
        defaults.removeObject(forKey: historyKey)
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
        savePersistedPlaybackState()
    }

    // MARK: - 睡眠定时

    func startSleepTimer(minutes: Int) {
        stopSleepTimer()
        sleepTimerEndsAt = Date().addingTimeInterval(TimeInterval(minutes * 60))
        sleepTimerRemaining = minutes * 60
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, let end = self.sleepTimerEndsAt else { return }
            let remain = Int(end.timeIntervalSinceNow)
            self.sleepTimerRemaining = max(0, remain)
            if remain <= 0 {
                self.stopSleepTimer()
                self.pausePlayback()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        sleepTimer = timer
    }

    func stopSleepTimer() {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepTimerEndsAt = nil
        sleepTimerRemaining = 0
    }

    var sleepTimerFormatted: String? {
        guard sleepTimerRemaining > 0 else { return nil }
        return String(format: "%d:%02d", sleepTimerRemaining / 60, sleepTimerRemaining % 60)
    }

    private func pausePlayback() {
        player?.pause()
        isPlaying = false
        updateNowPlaying()
    }

    // MARK: - 播放顺序

    private func buildPlayOrder() {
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

    private func advance() {
        switch playMode {
        case .shuffle:
            guard !playOrder.isEmpty else { return }
            orderPosition = (orderPosition + 1) % playOrder.count
            currentIndex = playOrder[orderPosition]
        default:
            currentIndex = (currentIndex + 1) % queue.count
            orderPosition = currentIndex
        }
    }

    private func jumpToOrderPosition(_ index: Int) {
        currentIndex = index
        if playMode == .shuffle {
            orderPosition = 0
            if let pos = playOrder.firstIndex(of: index) {
                orderPosition = pos
            }
        } else {
            orderPosition = index
        }
        loadCurrent()
    }

    // MARK: - 播放

    private func restartCurrent() {
        guard ensurePlaybackAllowed() else { return }
        seek(to: 0)
        player?.playImmediately(atRate: Float(rate))
        isPlaying = true
        updateNowPlaying()
    }

    private func loadCurrent(resumeAt: Double? = nil) {
        guard ensurePlaybackAllowed() else { return }
        guard let song = currentSong else { return }
        loadGeneration += 1
        let generation = loadGeneration
        attemptedQQOfficialBRsBySong.removeValue(forKey: song.identityKey)
        activeQQOfficialBR = nil
        attemptedQQCDNHostsForCurrentAttempt.removeAll()
        playbackRecoveryInFlightSongKey = nil
        finalizedFailureSongKey = nil
        failureAutoSkipWorkItem?.cancel()
        failureAutoSkipWorkItem = nil
        playbackStallWorkItem?.cancel()
        playbackStallWorkItem = nil
        let initialProgress = max(0, min(resumeAt ?? 0, max(song.duration, 0)))
        player?.pause()
        duration = song.duration
        progress = initialProgress
        isPlaying = false
        isBuffering = true
        loadFailed = false
        pushHistory(song)
        savePersistedPlaybackState()
        Task {
            let (quality, downloadedURL, cachedURL): (BeansAudioQuality, URL?, URL?) = await MainActor.run {
                AudioCacheManager.shared.cancelBackgroundCache()
                let currentQuality = BeansAudioQuality.current
                let downloaded = DownloadedSongsStore.shared.fileURL(for: song)
                let cached = downloaded == nil
                    ? AudioCacheManager.shared.cachedFileURL(for: song, quality: currentQuality)
                    : nil
                return (currentQuality, downloaded, cached)
            }
            // 1) 最高优先级：命中已持久化下载的本地歌曲（Documents/Downloads），断网 100% 离线秒播
            if let downloadedURL {
                BeansLogger.shared.log("▶ 命中本地已下载歌曲：\(song.name) - \(song.artists)", level: .info)
                await MainActor.run {
                    guard generation == self.loadGeneration else { return }
                    self.setupPlayer(url: downloadedURL, resumeAt: initialProgress)
                }
                return
            }
            // 2) 其次命中同音质或更高音质的播放缓存（Caches）：0 API 请求、0 流量秒播
            if let cachedURL {
                BeansLogger.shared.log("▶ 命中本地音频缓存：\(song.name) - \(song.artists)", level: .info)
                await MainActor.run {
                    guard generation == self.loadGeneration else { return }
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
            guard let urlString, let url = URL(string: urlString) else {
                await MainActor.run {
                    guard generation == self.loadGeneration else { return }
                    self.isBuffering = false
                    self.loadFailed = true
                    let failureMessage = beansLocalized(
                        "播放失败，当前歌曲无法获取 QQ 音乐播放地址（请确认登录状态或绿钻权限）",
                        "Playback failed. Unable to get QQ Music stream URL."
                    )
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
                guard generation == self.loadGeneration else { return }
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
    private func retryQQAlternateCDNIfNeeded(failedURL: URL) -> Bool {
        guard !failedURL.isFileURL,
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
        let resume = progress
        let currentBR = activeQQOfficialBR
        BeansLogger.shared.log(
            "QQ CDN 节点不可用，保留当前音质切换备用节点重试：歌曲=\(song.name)｜BR=\(currentBR ?? "?")｜节点=\(altURL.host ?? "?")",
            level: .debug
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self,
                  generation == self.loadGeneration,
                  self.currentSong?.identityKey == song.identityKey else {
                if self?.playbackRecoveryInFlightSongKey == song.identityKey {
                    self?.playbackRecoveryInFlightSongKey = nil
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
        return true
    }

    @discardableResult
    private func retryQQOfficialIfNeeded() -> Bool {
        guard let song = currentSong,
              let qqMid = song.qqMid,
              !qqMid.isEmpty else { return false }
        if playbackRecoveryInFlightSongKey == song.identityKey {
            return true
        }

        let officialBRs = ["F000", "M800", "M500", "C400"]
        let attempted = attemptedQQOfficialBRsBySong[song.identityKey] ?? []
        guard let nextBR = officialBRs.first(where: { !attempted.contains($0) }) else {
            return false
        }
        attemptedQQOfficialBRsBySong[song.identityKey, default: []].insert(nextBR)
        attemptedQQCDNHostsForCurrentAttempt.removeAll()
        playbackRecoveryInFlightSongKey = song.identityKey
        let generation = loadGeneration
        let resume = progress
        BeansLogger.shared.log(
            "QQ 官方地址实际不可播放，继续切换官方音质：歌曲=\(song.name)｜BR=\(nextBR)",
            level: .debug
        )
        Task {
            let urlString = try? await QQMusicAPI.shared.songURL(
                songmid: qqMid,
                mediaMid: song.qqMediaMid,
                br: nextBR
            )
            await MainActor.run {
                guard generation == self.loadGeneration,
                      self.currentSong?.identityKey == song.identityKey else {
                    if self.playbackRecoveryInFlightSongKey == song.identityKey {
                        self.playbackRecoveryInFlightSongKey = nil
                    }
                    return
                }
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

    private func setupPlayer(
        url: URL,
        resumeAt: Double = 0,
        qqOfficialBR: String? = nil,
        attemptedQQOfficialBRs: [String] = []
    ) {
        guard ensurePlaybackAllowed(), let loadedSong = currentSong else { return }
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

        let item: AVPlayerItem
        var playbackHeaders: [String: String] = [:]
        if url.isFileURL {
            item = AVPlayerItem(url: url)
        } else if isQQAudioHost(url.host) {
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
        player.rate = Float(rate)
        self.player = player
        configureEqualizer(for: item)
        playbackConfirmed = false
        itemStatusObserver = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard let self else { return }
            self.performOnMain { [weak self] in
                guard let self,
                      self.player === player,
                      self.currentSong?.identityKey == loadedSong.identityKey,
                      item.status == .failed else { return }
                self.logPlaybackFailure(
                    reason: "AVPlayerItem.status.failed",
                    item: item,
                    url: url,
                    playbackHeaders: capturedHeaders
                )
                if url.isFileURL {
                    try? FileManager.default.removeItem(at: url)
                    Task { @MainActor in AudioCacheManager.shared.refreshStats() }
                }
                if self.retryQQAlternateCDNIfNeeded(failedURL: url) { return }
                if self.retryQQOfficialIfNeeded() { return }
                self.finishUnrecoverablePlaybackFailure(song: loadedSong, reason: "AVPlayerItem 加载失败")
            }
        }
        timeControlStatusObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            guard let self else { return }
            self.performOnMain { [weak self] in
                guard let self, self.player === player else { return }
                if player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
                    self.isBuffering = true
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
                guard player.timeControlStatus == .playing, !self.playbackConfirmed else { return }
                self.playbackConfirmationWorkItem?.cancel()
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
                    if let song = self.currentSong {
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
                                    headers: capturedHeaders,
                                    br: resolvedBR
                                )
                            }
                        }
                    }
                }
                self.playbackConfirmationWorkItem = confirmation
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: confirmation)
            }
        }
        if resumeAt > 0.5 {
            let seekTime = CMTime(seconds: resumeAt, preferredTimescale: 600)
            player.seek(to: seekTime, toleranceBefore: .zero, toleranceAfter: .zero)
            progress = resumeAt
        }
        player.playImmediately(atRate: Float(rate))
        isPlaying = true
        isBuffering = false
        loadFailed = false
        if let song = currentSong, lastCountedSongID != song.identityKey {
            bumpPlayCount(song)
            lastCountedSongID = song.identityKey
        }
        // 播放进度观察移到后台队列：避免每 0.2s 在主线程读取 AVPlayer 属性/写状态，
        // 从而不再周期性打断列表滚动与惯性减速（播放时才出现的“棘轮”卡顿根因）。
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.2, preferredTimescale: 600), queue: Self.timeObserverQueue) { [weak self] time in
            guard let self, let player = self.player else { return }
            if time.seconds.isFinite {
                if abs(time.seconds - self.lastPublishedProgress) >= 0.18 {
                    self.lastPublishedProgress = time.seconds
                    self.progress = time.seconds
                    if abs(time.seconds - self.lastPersistedProgress) >= 2.0 {
                        self.lastPersistedProgress = time.seconds
                        // 读取 queue/currentIndex 需要在主线程，低频（0.5Hz）回调即可。
                        DispatchQueue.main.async { [weak self] in
                            self?.savePersistedProgressOnly()
                        }
                    }
                }
            }
            if let itemDuration = player.currentItem?.duration, itemDuration.isNumeric {
                let seconds = itemDuration.seconds
                if seconds.isFinite, abs(seconds - self.duration) > 0.25 {
                    self.duration = seconds
                }
            }
            let waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            if waiting != self.isBuffering {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.isBuffering != waiting {
                        self.isBuffering = waiting
                    }
                }
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            guard let self else { return }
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
                try? FileManager.default.removeItem(at: url)
                Task { @MainActor in AudioCacheManager.shared.refreshStats() }
            }
            if self.retryQQAlternateCDNIfNeeded(failedURL: url) { return }
            if self.retryQQOfficialIfNeeded() { return }
            self.finishUnrecoverablePlaybackFailure(song: loadedSong, reason: "播放中断失败")
        }
        updateNowPlaying()
    }

    /// AVFoundation KVO callbacks are not guaranteed to arrive on the main
    /// thread. Serialize callbacks that touch ObservableObject state before
    /// reading or mutating the player model.
    private func performOnMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    private func finishUnrecoverablePlaybackFailure(
        song: Song?,
        reason: String,
        message: String? = nil
    ) {
        loadFailed = true
        isBuffering = false
        isPlaying = false
        guard let failedSong = song,
              currentSong?.identityKey == failedSong.identityKey,
              finalizedFailureSongKey != failedSong.identityKey else {
            return
        }
        finalizedFailureSongKey = failedSong.identityKey
        let shouldAutoSkip = defaults.object(forKey: autoSkipOnFailureKey) as? Bool ?? true
        let failureMessage: String
        if shouldAutoSkip && queue.count > 1 {
            failureMessage = beansLocalized(
                "播放失败，10秒后自动切换到下一首",
                "Playback failed. The next song will start in 10 seconds."
            )
        } else {
            failureMessage = message ?? beansLocalized(
                "播放失败，请稍后重试或切换其他歌曲",
                "Playback failed. Please try again later or switch songs."
            )
        }
        Task { @MainActor in
            ToastCenter.shared.show(failureMessage, duration: 3)
        }
        guard shouldAutoSkip, queue.count > 1 else { return }
        BeansLogger.shared.log("播放失败自动下一首：\(failedSong.name)｜原因=\(reason)", level: .info)
        let failedSongKey = failedSong.identityKey
        let failedGeneration = loadGeneration
        let workItem = DispatchWorkItem { [weak self] in
            guard let self,
                  self.loadGeneration == failedGeneration,
                  self.currentSong?.identityKey == failedSongKey,
                  self.finalizedFailureSongKey == failedSongKey else {
                return
            }
            self.failureAutoSkipWorkItem = nil
            self.next(manual: false)
        }
        failureAutoSkipWorkItem?.cancel()
        failureAutoSkipWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: workItem)
    }

    private func ensurePlaybackAllowed() -> Bool {
        return true
    }

    private func isQQAudioHost(_ host: String?) -> Bool {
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

    private func playbackURLSummary(_ url: URL) -> String {
        let host = url.host ?? "?"
        let path = url.path.isEmpty ? "/" : url.path
        let shortPath = path.count > 72 ? String(path.prefix(72)) + "..." : path
        return "\(host)\(shortPath)"
    }

    private func playerItemStatusDescription(_ status: AVPlayerItem.Status) -> String {
        switch status {
        case .unknown: return "unknown"
        case .readyToPlay: return "readyToPlay"
        case .failed: return "failed"
        @unknown default: return "unknown(\(status.rawValue))"
        }
    }

    private func sanitizedLogURI(_ rawURI: String?) -> String {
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

    private func logPlaybackFailure(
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

    private func removeCurrentObservers() {
        if let timeObserver {
            player?.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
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
        lastPublishedProgress = -1
    }

    /// 均衡器通过 AVAudioMix 的音频处理 tap 工作，不改动 URL、队列或播放器状态。
    /// 曲目切换和开关均复用这里的挂载流程，避免让网络请求跑到主线程。
    private func applyEqualizerToCurrentItem() {
        guard let item = player?.currentItem else { return }
        configureEqualizer(for: item)
    }

    private func configureEqualizer(for item: AVPlayerItem) {
        guard BeansEqualizer.shared.isEnabled else {
            item.audioMix = nil
            return
        }

        let asset = item.asset
        asset.loadValuesAsynchronously(forKeys: ["tracks"]) { [weak self, weak item, weak asset] in
            guard let self, let item, let asset else { return }
            var error: NSError?
            guard asset.statusOfValue(forKey: "tracks", error: &error) == .loaded,
                  let track = asset.tracks(withMediaType: .audio).first,
                  let mix = BeansEqualizer.shared.makeAudioMix(for: track) else {
                return
            }
            self.performOnMain { [weak self, weak item] in
                guard let self,
                      let item,
                      self.player?.currentItem === item,
                      BeansEqualizer.shared.isEnabled else { return }
                item.audioMix = mix
            }
        }
    }

    private func configureAudioSession() {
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
    private func prepareForSystemPlayback() {
        guard !systemPlaybackPrepared else { return }
        systemPlaybackPrepared = true
        observeInterruptions()
        observeRouteChanges()
        setupRemoteCommands()
    }

    private func observeRouteChanges() {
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
            player?.pause()
            isPlaying = false
            updateNowPlaying()
            return
        }
        sessionConfigured = false
        guard isPlaying else { return }
        configureAudioSession()
    }

    // MARK: - 来电/中断处理

    private func observeInterruptions() {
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
            wasPlayingBeforeInterruption = isPlaying
            // 开启「与其他音频同时播放」时，不被其他 App 音频中断，保持继续播放
            guard !mixesWithOthers else { return }
            player?.pause()
            isPlaying = false
        case .ended:
            // 中断结束后系统可能停用了音频会话，重新激活避免无声
            sessionConfigured = false
            configureAudioSession()
            let rawOptions = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
            let shouldResume = wasPlayingBeforeInterruption && (options.contains(.shouldResume) || mixesWithOthers)
            wasPlayingBeforeInterruption = false
            if shouldResume {
                player?.playImmediately(atRate: Float(rate))
                isPlaying = true
            } else if !mixesWithOthers {
                isPlaying = false
            }
            updateNowPlaying()
        @unknown default:
            break
        }
    }

    // MARK: - 播放历史与统计

    private func pushHistory(_ song: Song) {
        history.removeAll { $0.identityKey == song.identityKey }
        history.insert(song, at: 0)
        if history.count > 50 {
            history = Array(history.prefix(50))
        }
        if let data = try? JSONEncoder().encode(history) {
            defaults.set(data, forKey: historyKey)
        }
    }

    private func loadHistory() {
        guard let data = defaults.data(forKey: historyKey),
              let saved = try? JSONDecoder().decode([Song].self, from: data) else { return }
        history = saved
    }

    private func bumpPlayCount(_ song: Song) {
        playCounts[song.identityKey, default: 0] += 1
        if let data = try? JSONEncoder().encode(playCounts) {
            defaults.set(data, forKey: countsKey)
        }
    }

    private func loadPlayCounts() {
        guard let data = defaults.data(forKey: countsKey),
              let saved = try? JSONDecoder().decode([String: Int].self, from: data) else { return }
        playCounts = saved
    }

    /// 播放期间仅轻量保存进度标量，避免每 2 秒在主线程序列化整个播放队列。
    private func savePersistedProgressOnly() {
        guard !queue.isEmpty, queue.indices.contains(currentIndex) else { return }
        defaults.set(progress, forKey: playbackProgressKey)
        defaults.set(duration, forKey: playbackDurationKey)
        defaults.set(currentIndex, forKey: playbackIndexKey)
    }

    private func savePersistedPlaybackState() {
        guard !queue.isEmpty, queue.indices.contains(currentIndex) else {
            defaults.removeObject(forKey: playbackStateKey)
            defaults.removeObject(forKey: playbackProgressKey)
            defaults.removeObject(forKey: playbackDurationKey)
            defaults.removeObject(forKey: playbackIndexKey)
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
        let key = playbackStateKey
        persistenceQueue.async {
            if let data = try? JSONEncoder().encode(state) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    private func restorePersistedPlaybackState() {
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

    // MARK: - 系统正在播放

    private func updateNowPlaying() {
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
                Task { [weak self] in
                    guard let (data, _) = try? await URLSession.shared.data(from: artworkURL),
                          let image = UIImage(data: data) else { return }
                    Self.nowPlayingArtworkCache.setObject(image, forKey: artworkURL as NSURL)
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

    private func setupRemoteCommands() {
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
                self.player?.playImmediately(atRate: Float(self.rate))
                self.isPlaying = true
                self.updateNowPlaying()
            }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            self.performOnMain { [weak self] in
                guard let self else { return }
                self.player?.pause()
                self.isPlaying = false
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

    // MARK: - 与其他音频同时播放

    /// 与其他 App 音频混合播放。默认关闭，让系统把 Beans 作为主播放 App 显示到锁屏/灵动岛。
    var mixesWithOthers: Bool {
        get { defaults.object(forKey: audioMixKey) as? Bool ?? false }
        set {
            defaults.set(newValue, forKey: audioMixKey)
            sessionConfigured = false
            configureAudioSession()
        }
    }

}
