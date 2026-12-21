import Foundation

/// 主页数据内存缓存：避免每次切回主页 Tab 都重新请求接口。
/// 排行榜 / 歌单广场缓存 1 小时，每日推荐缓存 6 小时；下拉刷新强制重新加载。
@MainActor
final class DiscoverCache {
    static let shared = DiscoverCache()

    struct Snapshot {
        var dailySongs: [Song] = []
        var personalized: [Playlist] = []
        var qqTopLists: [QQTopInfo] = []
        var savedAt: Date = .distantPast

        var isEmpty: Bool {
            dailySongs.isEmpty && personalized.isEmpty && qqTopLists.isEmpty
        }
    }

    let listTTL: TimeInterval = 3600
    let dailyTTL: TimeInterval = 6 * 3600

    private var cachedSnapshot: Snapshot?

    private init() {}

    func cached() -> Snapshot? {
        cachedSnapshot
    }

    func save(_ snapshot: Snapshot) {
        cachedSnapshot = snapshot
    }

    func clear() {
        cachedSnapshot = nil
    }

    func isFresh(_ snapshot: Snapshot) -> Bool {
        let age = Date().timeIntervalSince(snapshot.savedAt)
        // 包含榜单/歌单广场时按较短的 listTTL 过期，避免榜单被每日推荐拖长到 6 小时。
        let hasShortTTLContent = !snapshot.personalized.isEmpty || !snapshot.qqTopLists.isEmpty
        let ttl = hasShortTTLContent ? listTTL : dailyTTL
        return age < ttl
    }
}
