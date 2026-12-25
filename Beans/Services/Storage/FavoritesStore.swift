import Foundation

/// QQ 音乐红心收藏管理：
/// - 已登录态：与 QQ 云端「我的喜欢」双向同步，持久化于 `qqFavorites`，退出或切号时清理防串号；
/// - 未登录态：独立持久化于 `localFavorites`，登录/登出不互相覆盖或污染云端账号状态。
@MainActor
final class FavoritesStore: ObservableObject {
    static let shared = FavoritesStore()

    @Published private(set) var qqFavoriteSongs: [Song] = []

    private let qqKey = AppSettings.Key.qqFavorites
    private let localKey = AppSettings.Key.localFavorites
    private var cloudFavoriteSongs: [Song] = []
    private var guestFavoriteSongs: [Song] = []
    private var inFlightKeys: Set<String> = []
    private var lastMutationAt: Date = .distantPast
    private var lastCloudSyncAt: Date = .distantPast
    private var cloudSyncTask: Task<Void, Never>?
    private var delayedPlaylistNotifyTask: Task<Void, Never>?
    private var loginObserver: NSObjectProtocol?
    private let persistenceQueue = DispatchQueue(label: "Beans.FavoritesStore.persistence", qos: .utility)

    private init() {
        cloudFavoriteSongs = Self.loadSongs(qqKey)
        guestFavoriteSongs = Self.loadSongs(localKey)
        refreshVisibleFavorites()
        loginObserver = NotificationCenter.default.addObserver(
            forName: .beansQQLoginDidUpdate,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshVisibleFavorites()
            }
        }
    }

    deinit {
        if let loginObserver {
            NotificationCenter.default.removeObserver(loginObserver)
        }
    }

    private func refreshVisibleFavorites() {
        let target = QQMusicAuth.shared.hasCredentials ? cloudFavoriteSongs : guestFavoriteSongs
        if qqFavoriteSongs != target {
            qqFavoriteSongs = target
        }
    }

    func isLiked(_ song: Song?) -> Bool {
        guard let song else { return false }
        if let mid = song.qqMid, !mid.isEmpty {
            return qqFavoriteSongs.contains { $0.qqMid == mid || $0.identityKey == song.identityKey }
        }
        return qqFavoriteSongs.contains { $0.identityKey == song.identityKey }
    }

    @discardableResult
    func toggle(_ song: Song) async -> Bool {
        await setLiked(song, liked: !isLiked(song))
    }

    /// 显式设置红心状态并返回真实同步结果（已登录时严格以 QQ 云端返回为准；未登录时写入独立本地收藏）。
    @discardableResult
    func setLiked(_ song: Song, liked: Bool) async -> Bool {
        let key = song.identityKey
        guard inFlightKeys.insert(key).inserted else { return false }
        defer { inFlightKeys.remove(key) }

        let qqAuth = QQMusicAuth.shared
        if qqAuth.hasCredentials {
            guard song.id > 0 || (song.qqMid?.isEmpty == false) else {
                BeansLogger.shared.log("QQ 红心缺少歌曲标识，无法同步：\(song.name) liked=\(liked)", level: .warn)
                return false
            }
            let expectedGeneration = qqAuth.currentSessionGeneration
            let ok = (try? await QQMusicAPI.shared.like(song: song, liked: liked)) ?? false
            guard ok else {
                BeansLogger.shared.log("QQ 红心云端同步失败：\(song.name) liked=\(liked)", level: .warn)
                return false
            }
            guard qqAuth.hasCredentials, qqAuth.currentSessionGeneration == expectedGeneration else {
                return false
            }
            let accountID = qqAuth.cacheAccountID
            SyncedPlaylistCache.shared.invalidateSongs(
                playlistID: QQMusicAPI.qqLikedPlaylistID,
                source: .qq,
                accountID: accountID
            )
            lastMutationAt = Date()
            updateSongs(&cloudFavoriteSongs, persistKey: qqKey, song: song, liked: liked)
            refreshVisibleFavorites()
            NotificationCenter.default.post(
                name: .beansQQFavoritesDidMutate,
                object: nil,
                userInfo: ["song": song, "liked": liked]
            )
            // QQ 音乐「我的喜欢」存在 1~2 秒最终一致性延迟，延后通知歌单列表刷新曲目数，避免立刻拉回旧快照。
            delayedPlaylistNotifyTask?.cancel()
            delayedPlaylistNotifyTask = Task {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { return }
                NotificationCenter.default.post(name: .beansQQPlaylistsDidUpdate, object: nil)
            }
            return true
        }

        updateSongs(&guestFavoriteSongs, persistKey: localKey, song: song, liked: liked)
        refreshVisibleFavorites()
        NotificationCenter.default.post(
            name: .beansQQFavoritesDidMutate,
            object: nil,
            userInfo: ["song": song, "liked": liked]
        )
        return true
    }

    /// 批量设置红心状态（多选批量加入/移出「我的喜欢」专用，走单次批量分片接口）。
    @discardableResult
    func setLikedBatch(_ songs: [Song], liked: Bool) async -> Bool {
        guard !songs.isEmpty else { return false }
        var seen = Set<String>()
        let uniqueSongs = songs.filter { seen.insert($0.identityKey).inserted }
        let keys = uniqueSongs.map(\.identityKey)
        guard keys.allSatisfy({ !inFlightKeys.contains($0) }) else { return false }
        for key in keys { inFlightKeys.insert(key) }
        defer { for key in keys { inFlightKeys.remove(key) } }

        let qqAuth = QQMusicAuth.shared
        if qqAuth.hasCredentials {
            let validSongs = uniqueSongs.filter { $0.id > 0 || ($0.qqMid?.isEmpty == false) }
            guard !validSongs.isEmpty else { return false }
            let expectedGeneration = qqAuth.currentSessionGeneration
            let ok: Bool
            if liked {
                ok = (try? await QQMusicAPI.shared.addSongsToPlaylist(dirid: 201, tid: 0, songs: validSongs)) ?? false
            } else {
                ok = (try? await QQMusicAPI.shared.removeSongsFromPlaylist(dirid: 201, tid: 0, songs: validSongs)) ?? false
            }
            guard ok else {
                BeansLogger.shared.log("QQ 红心批量同步失败：count=\(validSongs.count) liked=\(liked)", level: .warn)
                return false
            }
            guard qqAuth.hasCredentials, qqAuth.currentSessionGeneration == expectedGeneration else {
                return false
            }
            let accountID = qqAuth.cacheAccountID
            SyncedPlaylistCache.shared.invalidateSongs(
                playlistID: QQMusicAPI.qqLikedPlaylistID,
                source: .qq,
                accountID: accountID
            )
            lastMutationAt = Date()
            updateSongsBatch(&cloudFavoriteSongs, persistKey: qqKey, songs: validSongs, liked: liked)
            refreshVisibleFavorites()
            NotificationCenter.default.post(
                name: .beansQQFavoritesDidMutate,
                object: nil,
                userInfo: ["songs": validSongs, "liked": liked]
            )
            delayedPlaylistNotifyTask?.cancel()
            delayedPlaylistNotifyTask = Task {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { return }
                NotificationCenter.default.post(name: .beansQQPlaylistsDidUpdate, object: nil)
            }
            return true
        }

        updateSongsBatch(&guestFavoriteSongs, persistKey: localKey, songs: uniqueSongs, liked: liked)
        refreshVisibleFavorites()
        NotificationCenter.default.post(
            name: .beansQQFavoritesDidMutate,
            object: nil,
            userInfo: ["songs": uniqueSongs, "liked": liked]
        )
        return true
    }

    private func updateSongsBatch(_ list: inout [Song], persistKey: String, songs: [Song], liked: Bool) {
        let keySet = Set(songs.map(\.identityKey))
        let midSet = Set(songs.compactMap { ($0.qqMid?.isEmpty == false) ? $0.qqMid : nil })
        list.removeAll { existing in
            keySet.contains(existing.identityKey)
                || (existing.qqMid.map { midSet.contains($0) } ?? false)
        }
        if liked {
            list.insert(contentsOf: songs, at: 0)
        }
        saveSongs(list, key: persistKey)
    }

    func removeQQFavorite(_ song: Song) {
        if QQMusicAuth.shared.hasCredentials {
            lastMutationAt = Date()
            updateSongs(&cloudFavoriteSongs, persistKey: qqKey, song: song, liked: false)
        } else {
            updateSongs(&guestFavoriteSongs, persistKey: localKey, song: song, liked: false)
        }
        refreshVisibleFavorites()
    }

    /// 退出或切换 QQ 登录时清空本地缓存的云端红心列表，防止跨账号残留（保留未登录访客收藏）
    func clearQQFavorites() {
        cloudSyncTask?.cancel()
        cloudSyncTask = nil
        delayedPlaylistNotifyTask?.cancel()
        delayedPlaylistNotifyTask = nil
        lastCloudSyncAt = .distantPast
        lastMutationAt = .distantPast
        cloudFavoriteSongs = []
        let key = qqKey
        persistenceQueue.async {
            UserDefaults.standard.removeObject(forKey: key)
        }
        refreshVisibleFavorites()
    }

    /// 登录 QQ / 微信后从 QQ 音乐云端同步“我的喜欢”。
    /// 默认带 180 秒冷却节流，并自动取消上一次未完成的全量分页同步，避免高频歌单刷新反复全量拉取。
    func syncQQFromCloud(force: Bool = false) async {
        guard QQMusicAuth.shared.hasCredentials else {
            refreshVisibleFavorites()
            return
        }
        refreshVisibleFavorites()
        // 刚完成本地确认的红心写操作时，非强制同步跳过短暂窗口内的覆盖，防止 QQ 云端读副本延迟把红心回滚。
        if !force {
            guard Date().timeIntervalSince(lastMutationAt) >= 4.0 else { return }
            if Date().timeIntervalSince(lastCloudSyncAt) < 180 {
                return
            }
        }
        if let existing = cloudSyncTask {
            if !force {
                await existing.value
                return
            }
            existing.cancel()
        }
        let startedAt = Date()
        let expectedGeneration = QQMusicAuth.shared.currentSessionGeneration
        let task = Task { [weak self] in
            do {
                let songs = try await QQMusicAPI.shared.favoriteSongs()
                guard !Task.isCancelled else { return }
                guard let self,
                      !Task.isCancelled,
                      QQMusicAuth.shared.hasCredentials,
                      QQMusicAuth.shared.currentSessionGeneration == expectedGeneration,
                      self.lastMutationAt <= startedAt else { return }
                self.cloudFavoriteSongs = songs
                self.lastCloudSyncAt = Date()
                self.saveSongs(self.cloudFavoriteSongs, key: self.qqKey)
                self.refreshVisibleFavorites()
            } catch {
                if error is CancellationError || Task.isCancelled { return }
                BeansLogger.shared.log("QQ 我的喜欢云端同步失败，保留本地缓存：\(error.localizedDescription)", level: .warn)
            }
        }
        cloudSyncTask = task
        await task.value
        if cloudSyncTask == task {
            cloudSyncTask = nil
        }
    }

    private func updateSongs(_ list: inout [Song], persistKey: String, song: Song, liked: Bool) {
        list.removeAll { existing in
            existing.identityKey == song.identityKey
                || (existing.qqMid != nil && song.qqMid != nil && existing.qqMid == song.qqMid)
        }
        if liked {
            list.insert(song, at: 0)
        }
        saveSongs(list, key: persistKey)
    }

    private static func loadSongs(_ key: String) -> [Song] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let saved = try? JSONDecoder().decode([Song].self, from: data) else { return [] }
        return saved
    }

    private func saveSongs(_ songs: [Song], key: String) {
        persistenceQueue.async {
            if let data = try? JSONEncoder().encode(songs) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }
}
