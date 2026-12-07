import Foundation

/// 本地音频磁盘缓存（LRU）：
/// - 命中缓存时直接返回本地 `file://` 给 AVPlayer 秒播，不走网络与 vkey 接口；
/// - 未命中时在线流式起播的同时在后台静默下载完整音频并原子落盘；
/// - 支持按容量上限自动淘汰最久未播放的歌曲，并在设置页查看占用与一键清空。
@MainActor
final class AudioCacheManager: ObservableObject {
    static let shared = AudioCacheManager()

    static let maxSizeMBKey = "beans.audioCache.maxSizeMB"

    /// 可选缓存上限（MB）：0 表示关闭音频缓存
    static let limitOptionsMB: [Int] = [0, 512, 1024, 2048, 5120]

    @Published private(set) var usedBytes: Int64 = 0
    @Published private(set) var cachedCount: Int = 0

    private let fileManager = FileManager.default
    private let cacheDirectory: URL
    private let allowedExtensions = ["flac", "mp3", "m4a", "aac", "ogg", "wav"]
    private var activeTask: Task<Void, Never>?
    private var activeCacheKey: String?

    private init() {
        let base = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        cacheDirectory = base.appendingPathComponent("AudioCache", isDirectory: true)
        try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        refreshStats()
    }

    var maxSizeMB: Int {
        get {
            if UserDefaults.standard.object(forKey: Self.maxSizeMBKey) == nil {
                return 1024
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

    var isEnabled: Bool {
        maxSizeMB > 0
    }

    var formattedUsedSize: String {
        ByteCountFormatter.string(fromByteCount: usedBytes, countStyle: .file)
    }

    static func formatLimitLabel(_ mb: Int) -> String {
        switch mb {
        case 0: return "关闭"
        case 512: return "500 MB"
        case 1024: return "1 GB"
        case 2048: return "2 GB"
        case 5120: return "5 GB"
        default: return "\(mb) MB"
        }
    }

    /// 查找歌曲本地缓存；命中时刷新访问时间（LRU 保活）。
    func cachedFileURL(for song: Song) -> URL? {
        guard isEnabled else { return nil }
        let key = cacheKey(for: song)
        for ext in allowedExtensions {
            let candidate = cacheDirectory.appendingPathComponent("\(key).\(ext)")
            if fileManager.fileExists(atPath: candidate.path),
               let attrs = try? fileManager.attributesOfItem(atPath: candidate.path),
               let size = attrs[.size] as? NSNumber,
               size.int64Value > 32 * 1024 {
                try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: candidate.path)
                return candidate
            }
        }
        return nil
    }

    func cancelBackgroundCache() {
        activeTask?.cancel()
        activeTask = nil
        activeCacheKey = nil
    }

    /// 后台静默缓存当前正在流式播放的音频；切歌时自动取消上一个未完成任务。
    func cacheInBackground(song: Song, remoteURL: URL, headers: [String: String]) {
        guard isEnabled else { return }
        guard !remoteURL.isFileURL else { return }
        let key = cacheKey(for: song)
        if cachedFileURL(for: song) != nil { return }
        if activeCacheKey == key, activeTask != nil { return }

        cancelBackgroundCache()
        activeCacheKey = key

        let targetDir = cacheDirectory
        let songName = song.name
        activeTask = Task.detached(priority: .utility) { [weak self] in
            var request = URLRequest(url: remoteURL)
            request.timeoutInterval = 45
            for (k, v) in headers {
                request.setValue(v, forHTTPHeaderField: k)
            }

            do {
                let (tempURL, response) = try await URLSession.shared.download(for: request)
                defer { try? FileManager.default.removeItem(at: tempURL) }
                guard !Task.isCancelled else { return }

                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    return
                }
                let attrs = try? FileManager.default.attributesOfItem(atPath: tempURL.path)
                let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                guard size > 32 * 1024 else { return }

                // 校验文件头不是 HTML/JSON 报错页
                if let handle = try? FileHandle(forReadingFrom: tempURL) {
                    let head = (try? handle.read(upToCount: 64)) ?? Data()
                    try? handle.close()
                    if let prefix = String(data: head, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                       prefix.hasPrefix("{") || prefix.hasPrefix("<html") || prefix.hasPrefix("<!doctype") {
                        return
                    }
                }

                let ext = Self.inferExtension(url: remoteURL, response: response)
                try? FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
                let finalURL = targetDir.appendingPathComponent("\(key).\(ext)")
                if FileManager.default.fileExists(atPath: finalURL.path) {
                    try? FileManager.default.removeItem(at: finalURL)
                }
                try FileManager.default.moveItem(at: tempURL, to: finalURL)
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: finalURL.path)

                await MainActor.run {
                    guard let self else { return }
                    if self.activeCacheKey == key {
                        self.activeTask = nil
                        self.activeCacheKey = nil
                    }
                    self.enforceLimit()
                    BeansLogger.shared.log("音频缓存完成：\(songName) (\(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)))", level: .debug)
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    if self.activeCacheKey == key {
                        self.activeTask = nil
                        self.activeCacheKey = nil
                    }
                }
            }
        }
    }

    func clearAll() {
        cancelBackgroundCache()
        if let files = try? fileManager.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) {
            for url in files {
                try? fileManager.removeItem(at: url)
            }
        }
        usedBytes = 0
        cachedCount = 0
    }

    func refreshStats() {
        let entries = cachedEntries()
        usedBytes = entries.reduce(0) { $0 + $1.size }
        cachedCount = entries.count
    }

    func enforceLimit() {
        let limitMB = maxSizeMB
        guard limitMB > 0 else {
            refreshStats()
            return
        }
        let maxBytes = Int64(limitMB) * 1024 * 1024
        var entries = cachedEntries().sorted { $0.modified < $1.modified }
        var total = entries.reduce(Int64(0)) { $0 + $1.size }

        while total > maxBytes, !entries.isEmpty {
            let oldest = entries.removeFirst()
            try? fileManager.removeItem(at: oldest.url)
            total -= oldest.size
        }
        usedBytes = max(0, total)
        cachedCount = entries.count
    }

    private struct CacheEntry {
        let url: URL
        let size: Int64
        let modified: Date
    }

    private func cachedEntries() -> [CacheEntry] {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: cacheDirectory,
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

    private func cacheKey(for song: Song) -> String {
        let raw = (song.qqMid?.isEmpty == false ? song.qqMid! : "\(song.id)")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        let sanitized = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        return "qq_\(String(sanitized))"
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
