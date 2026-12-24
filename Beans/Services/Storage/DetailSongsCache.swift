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
    private let storageKey = AppSettings.Key.detailSongsCache
    private let cacheDirectory: URL
    private let cacheFileURL: URL
    private let maxEntries = 30
    private let lock = NSLock()
    private let persistenceQueue = DispatchQueue(
        label: "Beans.DetailSongsCache.persistence",
        qos: .utility
    )
    private var entries: [String: Entry] = [:]
    private var isLoaded = false
    private var dirtyKeys: Set<String> = []

    /// 详情缓存保留 30 分钟；过期后仍先展示旧内容，再静默请求最新数据。
    let ttl: TimeInterval = 30 * 60

    private init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        cacheDirectory = base.appendingPathComponent("BeansMetadataCache", isDirectory: true)
        cacheFileURL = cacheDirectory.appendingPathComponent("detail_songs.json")
        persistenceQueue.async { [self] in
            loadFromDisk()
        }
    }

    func waitUntilLoaded() async {
        let alreadyLoaded = lock.withLock { isLoaded }
        if alreadyLoaded { return }
        await withCheckedContinuation { continuation in
            persistenceQueue.async {
                continuation.resume()
            }
        }
    }

    func cachedSongs(for key: String) -> Entry? {
        lock.withLock {
            entries[key]
        }
    }

    func save(_ songs: [Song], for key: String) {
        if songs.isEmpty {
            invalidate(for: key)
            return
        }
        lock.withLock {
            entries[key] = Entry(songs: songs, savedAt: Date())
            if !isLoaded {
                dirtyKeys.insert(key)
            }
            trimLocked()
        }
        persistAsync()
    }

    func invalidate(for key: String) {
        lock.withLock {
            entries.removeValue(forKey: key)
            if !isLoaded {
                dirtyKeys.insert(key)
            }
        }
        persistAsync()
    }

    func isFresh(_ entry: Entry, now: Date = Date()) -> Bool {
        now.timeIntervalSince(entry.savedAt) < ttl
    }

    private func trimLocked() {
        guard entries.count > maxEntries else { return }
        let sortedKeys = entries.sorted { $0.value.savedAt > $1.value.savedAt }.map(\.key)
        for staleKey in sortedKeys.dropFirst(maxEntries) {
            entries.removeValue(forKey: staleKey)
        }
    }

    private func loadFromDisk() {
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        var loaded: [String: Entry] = [:]
        var migrated = false
        if let data = try? Data(contentsOf: cacheFileURL),
           let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            loaded = decoded
        } else if let legacy = defaults.data(forKey: storageKey),
                  let decoded = try? JSONDecoder().decode([String: Entry].self, from: legacy) {
            loaded = decoded
            migrated = true
            try? legacy.write(to: cacheFileURL, options: .atomic)
            defaults.removeObject(forKey: storageKey)
        }

        let snapshotToPersist: [String: Entry]? = lock.withLock {
            let hadDirty = !dirtyKeys.isEmpty
            for key in dirtyKeys {
                if let current = entries[key] {
                    loaded[key] = current
                } else {
                    loaded.removeValue(forKey: key)
                }
            }
            entries = loaded
            trimLocked()
            dirtyKeys.removeAll()
            isLoaded = true
            return (hadDirty || migrated) ? entries : nil
        }

        if let snapshotToPersist, let data = try? JSONEncoder().encode(snapshotToPersist) {
            try? data.write(to: cacheFileURL, options: .atomic)
        }
    }

    private func persistAsync() {
        persistenceQueue.async { [self] in
            let snapshot: [String: Entry]? = lock.withLock {
                isLoaded ? entries : nil
            }
            guard let snapshot, let data = try? JSONEncoder().encode(snapshot) else { return }
            try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            try? data.write(to: cacheFileURL, options: .atomic)
        }
    }
}
