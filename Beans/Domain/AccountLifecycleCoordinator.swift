import Foundation

/// 账号生命周期协调器：统一收口登出与切换账号时的所有账号相关缓存与状态清理，
/// 避免各业务模块新增账号态缓存后在 `QQMusicAuth` 中遗漏清理导致跨账号数据泄漏。
final class AccountLifecycleCoordinator {
    static let shared = AccountLifecycleCoordinator()

    private init() {}

    /// 清理可跨线程安全操作的账号绑定缓存（如歌单缓存）。
    func resetBackgroundCaches(previousAccountIDs: Set<String>) {
        for accountID in previousAccountIDs where !accountID.isEmpty {
            SyncedPlaylistCache.shared.clear(source: .qq, accountID: accountID)
        }
    }

    /// 清理需在主线程执行的账号绑定状态（收藏、主页推荐缓存等）。
    @MainActor
    func resetMainActorState() {
        FavoritesStore.shared.clearQQFavorites()
        DiscoverCache.shared.clear()
    }
}
