import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

final class PlayerManager: NSObject, ObservableObject {
    static weak private(set) var active: PlayerManager?

    @Published var queue: [Song] = [] {
        didSet { syncHighlightState() }
    }
    @Published var currentIndex = 0 {
        didSet { syncHighlightState() }
    }
    @Published var isPlaying = false {
        didSet { syncHighlightState() }
    }
    var isBuffering = false {
        didSet { clock.update(isBuffering: isBuffering) }
    }
    @Published var loadFailed = false
    /// 切歌代次：防止旧歌的 URL 解析任务覆盖新歌（快速切歌时）
    var loadGeneration = 0
    var loadTask: Task<Void, Never>?
    private let seekGenerationLock = NSLock()
    private var _seekGeneration: UInt64 = 0
    /// 播放意图标记：用于拦截暂停/打断/断开耳机后才返回的异步加载与重试回调。
    var wantsToPlay = false
    let clock = PlaybackClock()
    let highlightState = PlaybackHighlightState()
    let sleepTimerState = SleepTimerState()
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
    @Published var history: [Song] = []
    @Published var playCounts: [String: Int] = [:]

    var player: AVPlayer?
    var timeObserver: Any?
    var progressObserverCount = 0
    /// 播放进度观察专用后台队列：避免周期性主线程工作打断列表滚动。
    static let timeObserverQueue = DispatchQueue(label: "com.beans.player.timeObserver", qos: .utility)
    var endObserver: NSObjectProtocol?
    var failureObserver: NSObjectProtocol?
    var itemStatusObserver: NSKeyValueObservation?
    var timeControlStatusObserver: NSKeyValueObservation?
    var equalizerSettingsObserver: NSObjectProtocol?
    var appLifecycleObservers: [NSObjectProtocol] = []
    var isAppInBackground = false
    var playbackConfirmed = false
    var sessionConfigured = false
    var systemPlaybackPrepared = false
    var routeObserverInstalled = false
    var interruptionObserverInstalled = false
    var mediaServicesResetObserverInstalled = false
    var remoteCommandsInstalled = false
    var remoteCommandTokens: [(command: MPRemoteCommand, target: Any)] = []
    var playOrder: [Int] = []
    var orderPosition = 0
    var sleepTimer: Timer?
    var lastCountedSongID: String?
    var wasPlayingBeforeInterruption = false
    var inFlightArtworkKey: String?
    var activeNowPlayingArtwork: (key: String, artwork: MPMediaItemArtwork)?
    /// 记录 QQ 官方 vkey 已经尝试过的 BR，官方地址实际打不开时继续换档位。
    var attemptedQQOfficialBRsBySong: [String: Set<String>] = [:]
    var activeQQOfficialBR: String?
    /// 记录当前歌曲在当前音质下已尝试过的 QQ CDN 域名，避免单节点 -1004 直接降级音质。
    var attemptedQQCDNHostsForCurrentAttempt: Set<String> = []
    /// KVO 与 AVPlayerItemFailedToPlayToEndTime 可能同时报告同一次失败。
    var playbackRecoveryInFlightSongKey: String?
    /// 同一首歌的多个 AVFoundation 失败回调只允许弹一次提示并自动切歌一次。
    var finalizedFailureSongKey: String?
    /// 播放失败后延迟自动切歌，避免失败回调刚到就立刻跳过歌曲。
    var failureAutoSkipWorkItem: DispatchWorkItem?
    var playbackConfirmationWorkItem: DispatchWorkItem?
    var playbackStallWorkItem: DispatchWorkItem?
    var retryCDNWorkItem: DispatchWorkItem?
    var retryOfficialTask: Task<Void, Never>?
    static let nowPlayingArtworkCache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 24
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    let historyKey = "beans.history"
    let countsKey = "beans.playcounts"
    let playbackStateKey = "beans.player.playbackState.v1"
    let playbackStateIDKey = "beans.player.stateID.v1"
    let playbackProgressKey = "beans.player.progress.v1"
    let playbackDurationKey = "beans.player.duration.v1"
    let playbackIndexKey = "beans.player.currentIndex.v1"
    let audioMixKey = "beans.audio.mixothers.v1"
    let playModeKey = "beans.player.playMode"
    let autoSkipOnFailureKey = "beans.playback.autoSkipOnFailure"
    let autoResumeLastPlaybackKey = "beans.playback.autoResumeLast"
    let defaults = UserDefaults.standard
    let persistenceQueue = DispatchQueue(label: "com.beans.player.persistence", qos: .utility)
    var currentPersistedStateID: String?
    var didAttemptAutoResume = false

    struct PersistedPlaybackState: Codable {
        let stateID: String?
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
        Self.active = self
        if let raw = defaults.string(forKey: playModeKey),
           let saved = PlayMode(rawValue: raw) {
            playMode = saved
        }
        loadHistory()
        loadPlayCounts()
        restorePersistedPlaybackState()
        syncHighlightState()
        equalizerSettingsObserver = NotificationCenter.default.addObserver(
            forName: BeansEqualizer.enabledDidChange,
            object: BeansEqualizer.shared,
            queue: .main
        ) { [weak self] _ in
            self?.applyEqualizerToCurrentItem()
        }
        let persistLifecycleNames: [Notification.Name] = [
            UIApplication.willResignActiveNotification,
            UIApplication.willTerminateNotification
        ]
        var observers: [NSObjectProtocol] = persistLifecycleNames.map { name in
            NotificationCenter.default.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.syncLiveProgressFromPlayer()
                self.savePersistedProgressOnly()
            }
        }
        observers.append(
            NotificationCenter.default.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.isAppInBackground = true
                self.syncLiveProgressFromPlayer()
                self.savePersistedProgressOnly()
                self.detachTimeObserver()
            }
        )
        observers.append(
            NotificationCenter.default.addObserver(
                forName: UIApplication.willEnterForegroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.isAppInBackground = false
                self.syncLiveProgressFromPlayer()
                self.attachTimeObserverIfNeeded()
            }
        )
        appLifecycleObservers = observers
    }

    deinit {
        cancelPendingPlaybackWorkItems()
        removeCurrentObservers()
        removeRemoteCommands()
        stopSleepTimer()
        if let equalizerSettingsObserver {
            NotificationCenter.default.removeObserver(equalizerSettingsObserver)
        }
        for observer in appLifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        NotificationCenter.default.removeObserver(self)
    }

    func currentSeekGeneration() -> UInt64 {
        seekGenerationLock.lock()
        defer { seekGenerationLock.unlock() }
        return _seekGeneration
    }

    @discardableResult
    func advanceSeekGeneration() -> UInt64 {
        seekGenerationLock.lock()
        defer { seekGenerationLock.unlock() }
        _seekGeneration &+= 1
        return _seekGeneration
    }

    func cancelPendingPlaybackWorkItems() {
        loadTask?.cancel()
        loadTask = nil
        failureAutoSkipWorkItem?.cancel()
        failureAutoSkipWorkItem = nil
        playbackStallWorkItem?.cancel()
        playbackStallWorkItem = nil
        playbackConfirmationWorkItem?.cancel()
        playbackConfirmationWorkItem = nil
        retryCDNWorkItem?.cancel()
        retryCDNWorkItem = nil
        retryOfficialTask?.cancel()
        retryOfficialTask = nil
        playbackRecoveryInFlightSongKey = nil
    }

    func syncHighlightState() {
        highlightState.update(currentSongKey: currentSong?.identityKey, isPlaying: isPlaying)
    }

    /// 仅在全屏播放页打开时开启高频进度观察，避免列表页滑动期间每 0.2s 唤醒主线程。
    func beginProgressObservation() {
        progressObserverCount += 1
        guard progressObserverCount == 1 else { return }
        syncLiveProgressFromPlayer()
        attachTimeObserverIfNeeded()
    }

    func endProgressObservation() {
        progressObserverCount = max(0, progressObserverCount - 1)
        guard progressObserverCount == 0 else { return }
        syncLiveProgressFromPlayer()
        detachTimeObserver()
    }

    func syncLiveProgressFromPlayer() {
        guard let player else { return }
        let seconds = player.currentTime().seconds
        if seconds.isFinite, seconds >= 0 {
            progress = seconds
        }
        if let itemDuration = player.currentItem?.duration, itemDuration.isNumeric {
            let dur = itemDuration.seconds
            if dur.isFinite, dur > 0 {
                duration = dur
            }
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

    // MARK: - 睡眠定时

    func startSleepTimer(minutes: Int) {
        guard minutes > 0 else { return }
        stopSleepTimer()
        let endsAt = Date().addingTimeInterval(TimeInterval(minutes * 60))
        sleepTimerState.update(endsAt: endsAt, remaining: minutes * 60, selectedMinutes: minutes)
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, let end = self.sleepTimerState.endsAt else { return }
            let remain = max(0, Int(ceil(end.timeIntervalSinceNow)))
            self.sleepTimerState.tick(remaining: remain)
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
        sleepTimerState.update(endsAt: nil, remaining: 0, selectedMinutes: nil)
    }

    var sleepTimerFormatted: String? {
        sleepTimerState.formatted
    }

    func pausePlayback() {
        wantsToPlay = false
        wasPlayingBeforeInterruption = false
        cancelPendingPlaybackWorkItems()
        syncLiveProgressFromPlayer()
        player?.pause()
        isBuffering = false
        isPlaying = false
        savePersistedPlaybackState()
        updateNowPlaying()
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
