import Foundation
import Network

/// 重定向 Cookie 剥离代理：遇到 CDN 跨站 302 跳转到非可信 HTTPS 域名时剥离 Cookie，防止凭证泄漏。
final class QQRedirectCookieGuardDelegate: NSObject, URLSessionTaskDelegate {
    static let shared = QQRedirectCookieGuardDelegate()

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        var sanitized = request
        if let url = request.url, !QQMusicAPI.isTrustedQQAudioURL(url) {
            sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
        }
        completionHandler(sanitized)
    }
}

/// 音频下载/缓存文件通用有效性校验（过滤 HTML/JSON/XML 错误页、截断文件与非音频文件头）。
enum AudioFileValidator {
    static func isUsableAudioFile(at url: URL, response: URLResponse, minBytes: Int64 = 1024) -> Bool {
        if let mimeType = response.mimeType?.lowercased(),
           mimeType.contains("text/") || mimeType.contains("json") || mimeType.contains("html") || mimeType.contains("xml") {
            return false
        }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileSize = attributes[.size] as? NSNumber,
              fileSize.int64Value > minBytes else {
            return false
        }
        if response.expectedContentLength > 0, fileSize.int64Value < response.expectedContentLength {
            return false
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let prefix = (try? handle.read(upToCount: 64)) ?? Data()
        guard !prefix.isEmpty else { return false }
        // 使用有损 UTF-8 解码，避免 64 字节截断中文多字节字符导致 nil 绕过文本校验
        let text = String(decoding: prefix, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if text.hasPrefix("{")
            || text.hasPrefix("[")
            || text.hasPrefix("<html")
            || text.hasPrefix("<!doctype")
            || text.hasPrefix("<?xml")
            || text.hasPrefix("<error") {
            return false
        }
        return hasRecognizedAudioSignature(in: prefix)
    }

    private static func hasRecognizedAudioSignature(in prefix: Data) -> Bool {
        let bytes = [UInt8](prefix)
        guard bytes.count >= 4 else { return false }
        // fLaC
        if bytes[0] == 0x66 && bytes[1] == 0x4C && bytes[2] == 0x61 && bytes[3] == 0x43 {
            return true
        }
        // ID3 (MP3)
        if bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33 {
            return true
        }
        // MPEG / ADTS frame sync (11 set bits)
        if bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0 {
            return true
        }
        // MP4 / M4A ftyp box at offset 4
        if bytes.count >= 8 && bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70 {
            return true
        }
        // OggS
        if bytes[0] == 0x4F && bytes[1] == 0x67 && bytes[2] == 0x67 && bytes[3] == 0x53 {
            return true
        }
        // RIFF (WAV)
        if bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 {
            return true
        }
        return false
    }
}

private final class AudioCacheGenerationCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64 = 0

    func current() -> UInt64 {
        lock.withLock { value }
    }

    func increment() {
        lock.withLock { value &+= 1 }
    }
}

private final class AudioCacheCancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    func cancel() {
        lock.withLock { cancelled = true }
    }
}

/// 本地音频磁盘缓存（LRU + 音质隔离 + 仅 Wi-Fi 可选 + 后台扫盘）：
/// - 缓存文件名包含 QQ 音质档位（如 `F000` / `M800` / `M500`），调高音质不会误命中旧低音质 MP3；
/// - 命中缓存时直接返回本地 `file://` 给 AVPlayer 秒播，不走网络与 vkey 接口；
/// - 未命中时在线流式起播的同时在后台静默下载完整音频并原子落盘；
/// - 磁盘遍历与容量淘汰全部在后台队列执行，不阻塞主线程。
@MainActor
final class AudioCacheManager: ObservableObject {
    static let shared = AudioCacheManager()

    static let maxSizeMBKey = AppSettings.Key.audioCacheMaxSizeMB
    static let wifiOnlyKey = AppSettings.Key.audioCacheWifiOnly

    /// 可选缓存上限（MB）：0 表示关闭音频缓存（关闭 / 1 GB / 5 GB / 30 GB）
    static let limitOptionsMB: [Int] = [0, 1024, 5120, 30720]

    @Published private(set) var usedBytes: Int64 = 0
    @Published private(set) var cachedCount: Int = 0

    private let cacheDirectory: URL
    private nonisolated static let allowedExtensions = ["flac", "mp3", "m4a", "aac", "ogg", "wav"]
    private nonisolated static let cacheSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 45
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        return URLSession(configuration: config, delegate: QQRedirectCookieGuardDelegate.shared, delegateQueue: nil)
    }()
    private var activeTask: Task<Void, Never>?
    private var activeTaskID: UUID?
    private var activeCacheKey: String?
    private var protectedPlaybackURL: URL?
    private nonisolated let clearCounter = AudioCacheGenerationCounter()
    private let pathMonitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.beans.audiocache.network", qos: .utility)
    private let ioQueue = DispatchQueue(label: "com.beans.audiocache.io", qos: .utility)
    private var hasResolvedNetworkPath = false
    private var isOnWiFi = false

    private init() {
        let fm = FileManager.default
        let base = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        cacheDirectory = base.appendingPathComponent("AudioCache", isDirectory: true)
        try? fm.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        Self.excludeFromBackup(cacheDirectory)

        pathMonitor.pathUpdateHandler = { [weak self] path in
            let wifi = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            Task { @MainActor [weak self] in
                self?.hasResolvedNetworkPath = true
                self?.isOnWiFi = wifi
            }
        }
        pathMonitor.start(queue: monitorQueue)
        refreshStats()
    }

    var maxSizeMB: Int {
        get {
            if UserDefaults.standard.object(forKey: Self.maxSizeMBKey) == nil {
                return 5120
            }
            return UserDefaults.standard.integer(forKey: Self.maxSizeMBKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.maxSizeMBKey)
            if newValue == 0 {
                cancelBackgroundCache()
            } else {
                enforceLimit()
            }
            objectWillChange.send()
        }
    }

    /// 仅在 Wi-Fi 下自动后台缓存（避免蜂窝网络双倍消耗流量），默认开启。
    var wifiOnly: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.wifiOnlyKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: Self.wifiOnlyKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.wifiOnlyKey)
            if newValue && hasResolvedNetworkPath && !isOnWiFi {
                cancelBackgroundCache()
            }
            objectWillChange.send()
        }
    }

    var isEnabled: Bool {
        maxSizeMB > 0
    }

    var formattedUsedSize: String {
        ByteCountFormatter.string(fromByteCount: usedBytes, countStyle: .file)
    }

    static func formatLimitLabel(_ mb: Int) -> String {
        switch mb {
        case 0: return "关闭"
        case 1024: return "1 GB"
        case 5120: return "5 GB"
        case 30720: return "30 GB"
        default: return mb >= 1024 ? "\(mb / 1024) GB" : "\(mb) MB"
        }
    }

    /// 按当前目标音质查找歌曲本地缓存（仅命中同等或更高音质的缓存）；命中时刷新访问时间（LRU 保活）。
    func cachedFileURL(for song: Song, quality: BeansAudioQuality = .current) -> URL? {
        guard isEnabled else { return nil }
        let acceptableBRs = Self.acceptableBRs(for: quality)
        for br in acceptableBRs {
            if let hit = findCachedFile(key: Self.cacheKey(for: song, br: br)) {
                return hit
            }
        }
        return nil
    }

    /// 按精确 QQ 音质档位查找缓存（供下载复用，确保不会把低音质 MP3 冒充无损导出）。
    func cachedFileURL(for song: Song, exactBR br: String) -> URL? {
        guard isEnabled else { return nil }
        return findCachedFile(key: Self.cacheKey(for: song, br: br))
    }

    private func findCachedFile(key: String, touch: Bool = true) -> URL? {
        let fm = FileManager.default
        for ext in Self.allowedExtensions {
            let candidate = cacheDirectory.appendingPathComponent("\(key).\(ext)")
            if fm.fileExists(atPath: candidate.path),
               let attrs = try? fm.attributesOfItem(atPath: candidate.path),
               let size = attrs[.size] as? NSNumber,
               size.int64Value > 32 * 1024 {
                if touch {
                    let touchedPath = candidate.path
                    ioQueue.async {
                        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: touchedPath)
                    }
                }
                return candidate
            }
        }
        return nil
    }

    /// 标记当前正在播放的本地音频 URL，避免缓存 LRU 淘汰正在播放的文件。
    func setActivePlaybackURL(_ url: URL?) {
        protectedPlaybackURL = url?.standardizedFileURL
    }

    /// 仅当 url 位于音频缓存目录内时删除，避免误删 `Documents/Downloads/` 永久离线文件。
    func invalidateIfCached(_ url: URL) {
        let standardized = url.standardizedFileURL.path
        let cachePrefix = cacheDirectory.standardizedFileURL.path + "/"
        guard standardized.hasPrefix(cachePrefix) else { return }
        ioQueue.async { [weak self] in
            try? FileManager.default.removeItem(at: url)
            Task { @MainActor [weak self] in
                self?.refreshStats()
            }
        }
    }

    func cancelBackgroundCache() {
        activeTask?.cancel()
        activeTask = nil
        activeTaskID = nil
        activeCacheKey = nil
    }

    private nonisolated func currentClearGeneration() -> UInt64 {
        clearCounter.current()
    }

    /// 后台静默缓存当前正在流式播放的音频；切歌时自动取消上一个未完成任务。
    func cacheInBackground(song: Song, remoteURL: URL, headers: [String: String], br: String? = nil) {
        guard isEnabled else { return }
        guard !remoteURL.isFileURL else { return }
        if wifiOnly && (!hasResolvedNetworkPath || !isOnWiFi) { return }

        let resolvedBR = Self.normalizedBR(br, fallbackURL: remoteURL)
        let key = Self.cacheKey(for: song, br: resolvedBR)
        if findCachedFile(key: key, touch: false) != nil { return }
        if activeCacheKey == key, activeTask != nil { return }

        cancelBackgroundCache()
        let taskID = UUID()
        activeTaskID = taskID
        activeCacheKey = key
        let expectedClearGen = currentClearGeneration()

        let targetDir = cacheDirectory
        let songName = song.name
        let ioQueue = self.ioQueue
        let manager = self
        let cancellationFlag = AudioCacheCancellationFlag()
        activeTask = Task.detached(priority: .utility) {
            defer {
                Task { @MainActor in
                    let manager = AudioCacheManager.shared
                    if manager.activeTaskID == taskID {
                        manager.activeTask = nil
                        manager.activeTaskID = nil
                        manager.activeCacheKey = nil
                    }
                }
            }
            await withTaskCancellationHandler {
                var request = URLRequest(url: remoteURL)
                request.timeoutInterval = 45
                for (k, v) in headers {
                    if k.caseInsensitiveCompare("Cookie") == .orderedSame && !QQMusicAPI.isTrustedQQAudioURL(remoteURL) {
                        continue
                    }
                    request.setValue(v, forHTTPHeaderField: k)
                }

                do {
                    let (tempURL, response) = try await Self.cacheSession.download(for: request)
                    defer { try? FileManager.default.removeItem(at: tempURL) }
                    guard !Task.isCancelled,
                          !cancellationFlag.isCancelled,
                          manager.currentClearGeneration() == expectedClearGen else { return }

                    if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                        return
                    }
                    guard AudioFileValidator.isUsableAudioFile(at: tempURL, response: response, minBytes: 32 * 1024) else {
                        return
                    }
                    let attrs = try? FileManager.default.attributesOfItem(atPath: tempURL.path)
                    let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

                    let ext = Self.inferExtension(url: remoteURL, response: response)
                    // 通过 ioQueue 串行原子落盘，并在队列内再次校验取消状态与 clearGeneration 避免写入脏文件
                    let persisted: Bool = await withCheckedContinuation { continuation in
                        ioQueue.async {
                            guard !cancellationFlag.isCancelled,
                                  manager.currentClearGeneration() == expectedClearGen else {
                                continuation.resume(returning: false)
                                return
                            }
                            let fm = FileManager.default
                            try? fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
                            Self.excludeFromBackup(targetDir)
                            let finalURL = targetDir.appendingPathComponent("\(key).\(ext)")
                            let stagingURL = targetDir.appendingPathComponent(".\(key).\(UUID().uuidString).tmp")
                            defer { try? fm.removeItem(at: stagingURL) }
                            do {
                                try fm.moveItem(at: tempURL, to: stagingURL)
                                if fm.fileExists(atPath: finalURL.path) {
                                    _ = try fm.replaceItemAt(finalURL, withItemAt: stagingURL)
                                } else {
                                    try fm.moveItem(at: stagingURL, to: finalURL)
                                }
                                try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: finalURL.path)
                                // 清理同 key 不同扩展名的历史残留文件
                                for otherExt in Self.allowedExtensions where otherExt != ext {
                                    let stale = targetDir.appendingPathComponent("\(key).\(otherExt)")
                                    if fm.fileExists(atPath: stale.path) {
                                        try? fm.removeItem(at: stale)
                                    }
                                }
                                continuation.resume(returning: true)
                            } catch {
                                continuation.resume(returning: false)
                            }
                        }
                    }
                    guard persisted else { return }

                    await MainActor.run {
                        let manager = AudioCacheManager.shared
                        manager.enforceLimit()
                        BeansLogger.shared.log(
                            "音频缓存完成：\(songName) [\(resolvedBR)] (\(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)))",
                            level: .debug
                        )
                    }
                } catch {
                    // defer 已保证清理 activeTask / activeCacheKey
                }
            } onCancel: {
                cancellationFlag.cancel()
            }
        }
    }

    func clearAll() {
        clearCounter.increment()
        cancelBackgroundCache()
        let dir = cacheDirectory
        usedBytes = 0
        cachedCount = 0
        ioQueue.async {
            let fm = FileManager.default
            if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for url in files {
                    try? fm.removeItem(at: url)
                }
            }
            Task { @MainActor in
                AudioCacheManager.shared.usedBytes = 0
                AudioCacheManager.shared.cachedCount = 0
            }
        }
    }

    func refreshStats() {
        let dir = cacheDirectory
        let expectedClearGen = currentClearGeneration()
        ioQueue.async { [weak self] in
            let entries = Self.scanEntries(in: dir)
            let total = entries.reduce(Int64(0)) { $0 + $1.size }
            let count = entries.count
            Task { @MainActor [weak self] in
                guard let self, self.currentClearGeneration() == expectedClearGen else { return }
                self.usedBytes = total
                self.cachedCount = count
            }
        }
    }

    func enforceLimit() {
        let limitMB = maxSizeMB
        guard limitMB > 0 else {
            refreshStats()
            return
        }
        let dir = cacheDirectory
        let maxBytes = Int64(limitMB) * 1024 * 1024
        let activePath = protectedPlaybackURL?.path
        let expectedClearGen = currentClearGeneration()
        ioQueue.async { [weak self] in
            guard let self, self.currentClearGeneration() == expectedClearGen else { return }
            let fm = FileManager.default
            let entries = Self.scanEntries(in: dir).sorted { $0.modified < $1.modified }
            var total = entries.reduce(Int64(0)) { $0 + $1.size }
            var kept: [CacheEntry] = []

            for entry in entries {
                guard self.currentClearGeneration() == expectedClearGen else { return }
                if total > maxBytes, entry.url.standardizedFileURL.path != activePath {
                    do {
                        try fm.removeItem(at: entry.url)
                        total -= entry.size
                        continue
                    } catch {
                        // 删除失败则保留统计计数，避免账目漂移
                    }
                }
                kept.append(entry)
            }
            let finalBytes = max(0, total)
            let finalCount = kept.count
            Task { @MainActor [weak self] in
                guard let self, self.currentClearGeneration() == expectedClearGen else { return }
                self.usedBytes = finalBytes
                self.cachedCount = finalCount
            }
        }
    }

    private struct CacheEntry: Sendable {
        let url: URL
        let size: Int64
        let modified: Date
    }

    private nonisolated static func scanEntries(in dir: URL) -> [CacheEntry] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var list: [CacheEntry] = []
        for url in urls {
            guard allowedExtensions.contains(url.pathExtension.lowercased()) else { continue }
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(vals?.fileSize ?? 0)
            let modified = vals?.contentModificationDate ?? .distantPast
            list.append(CacheEntry(url: url, size: size, modified: modified))
        }
        return list
    }

    private static func acceptableBRs(for quality: BeansAudioQuality) -> [String] {
        switch quality.qqBR {
        case "F000": return ["F000"]
        case "M800": return ["F000", "M800"]
        case "M500": return ["F000", "M800", "M500"]
        default: return ["F000", "M800", "M500", "C400"]
        }
    }

    private static func normalizedBR(_ br: String?, fallbackURL: URL) -> String {
        if let br, !br.isEmpty {
            return br.uppercased()
        }
        let name = fallbackURL.lastPathComponent.uppercased()
        for prefix in ["F000", "M800", "M500", "C400"] where name.hasPrefix(prefix) {
            return prefix
        }
        if fallbackURL.pathExtension.lowercased() == "flac" { return "F000" }
        return "M800"
    }

    private static func cacheKey(for song: Song, br: String) -> String {
        let raw: String
        if let mid = song.qqMid, !mid.isEmpty {
            raw = mid
        } else {
            raw = "\(song.id)"
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        let sanitized = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        return "qq_\(String(sanitized))_\(br.uppercased())"
    }

    private nonisolated static func excludeFromBackup(_ url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }

    private nonisolated static func inferExtension(url: URL, response: URLResponse) -> String {
        let pathExt = url.pathExtension.lowercased()
        if ["flac", "mp3", "m4a", "aac", "ogg", "wav"].contains(pathExt) {
            return pathExt
        }
        let mime = (response.mimeType ?? "").lowercased()
        if mime.contains("flac") { return "flac" }
        if mime.contains("mp4") || mime.contains("m4a") || mime.contains("aac") { return "m4a" }
        if mime.contains("ogg") { return "ogg" }
        return "mp3"
    }
}
