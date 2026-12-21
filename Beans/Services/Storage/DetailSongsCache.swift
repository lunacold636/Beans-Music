import Foundation

/// 持久化详情页歌曲缓存。
/// 详情页优先展示上次成功加载的内容，过期后在后台静默刷新，避免每次进入都先显示转圈。
final class DetailSongsCache {
    static let shared = DetailSongsCache()

    struct Entry: Codable {
        let songs: [Song]
        let savedAt: Date
    }

    private let defaults = UserDefaults.standard
    private let storageKey = "beans.detailSongsCache.v1"
    private let cacheFileURL: URL
    private let maxEntries = 30
    private let lock = NSLock()
    private let persistenceQueue = DispatchQueue(
        label: "Beans.DetailSongsCache.persistence",
        qos: .utility
    )
    private var entries: [String: Entry]

    /// 详情缓存保留 30 分钟；过期后仍先展示旧内容，再静默请求最新数据。
    let ttl: TimeInterval = 30 * 60

    private init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("BeansMetadataCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        cacheFileURL = dir.appendingPathComponent("detail_songs.json")
        if let data = try? Data(contentsOf: cacheFileURL),
           let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = decoded
        } else if let legacy = defaults.data(forKey: storageKey),
                  let decoded = try? JSONDecoder().decode([String: Entry].self, from: legacy) {
            entries = decoded
            try? legacy.write(to: cacheFileURL, options: .atomic)
            defaults.removeObject(forKey: storageKey)
        } else {
            entries = [:]
        }
    }

    func cachedSongs(for key: String) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        return entries[key]
    }

    func save(_ songs: [Song], for key: String) {
        guard !songs.isEmpty else { return }
        lock.lock()
        entries[key] = Entry(songs: songs, savedAt: Date())
        if entries.count > maxEntries {
            let sortedKeys = entries.sorted { $0.value.savedAt > $1.value.savedAt }.map(\.key)
            for staleKey in sortedKeys.dropFirst(maxEntries) {
                entries.removeValue(forKey: staleKey)
            }
        }
        lock.unlock()
        persistAsync()
    }

    func isFresh(_ entry: Entry, now: Date = Date()) -> Bool {
        now.timeIntervalSince(entry.savedAt) < ttl
    }

    private func persistAsync() {
        persistenceQueue.async { [self] in
            let snapshot: [String: Entry] = lock.withLock { entries }
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: cacheFileURL, options: .atomic)
        }
    }
}
