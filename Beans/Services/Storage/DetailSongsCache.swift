import Foundation

/// 持久化详情页歌曲缓存。
/// 详情页优先展示上次成功加载的内容，过期后在后台静默刷新，避免每次进入都先显示转圈。
final class DetailSongsCache {
    static let shared = DetailSongsCache()

    struct Entry: Codable {
        let songs: [Song]
        let savedAt: Date
    }

    /// 详情缓存保留 30 分钟；过期后仍先展示旧内容，再静默请求最新数据。
    let ttl: TimeInterval = 30 * 60

    private let store: DiskJSONCache<Entry>

    private init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let directory = base.appendingPathComponent("BeansMetadataCache", isDirectory: true)
        store = DiskJSONCache<Entry>(
            directory: directory,
            fileName: "detail_songs.json",
            legacyDefaultsKey: AppSettings.Key.detailSongsCache,
            maxEntries: 30,
            timestamp: \.savedAt,
            queueLabel: "Beans.DetailSongsCache.persistence"
        )
    }

    func waitUntilLoaded() async {
        await store.waitUntilLoaded()
    }

    func cachedSongs(for key: String) -> Entry? {
        store.value(forKey: key)
    }

    func save(_ songs: [Song], for key: String) {
        if songs.isEmpty {
            store.remove(forKey: key)
            return
        }
        store.set(Entry(songs: songs, savedAt: Date()), forKey: key)
    }

    func invalidate(for key: String) {
        store.remove(forKey: key)
    }

    func isFresh(_ entry: Entry, now: Date = Date()) -> Bool {
        now.timeIntervalSince(entry.savedAt) < ttl
    }
}
