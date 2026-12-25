import Foundation

/// 持久化缓存云端歌单列表和歌单歌曲。
/// 网络请求失败或切回音乐库时，先展示上次成功结果，再在后台刷新。
final class SyncedPlaylistCache {
    static let shared = SyncedPlaylistCache()

    struct PlaylistEntry: Codable {
        let playlists: [Playlist]
        let savedAt: Date
    }

    struct SongEntry: Codable {
        let songs: [Song]
        let savedAt: Date
    }

    /// 歌单列表缓存 15 分钟，歌曲详情缓存 30 分钟。
    let playlistTTL: TimeInterval = 15 * 60
    let songTTL: TimeInterval = 30 * 60

    private let playlistsStore: DiskJSONCache<PlaylistEntry>
    private let songsStore: DiskJSONCache<SongEntry>

    private init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let directory = base.appendingPathComponent("BeansMetadataCache", isDirectory: true)
        playlistsStore = DiskJSONCache<PlaylistEntry>(
            directory: directory,
            fileName: "synced_playlists.json",
            legacyDefaultsKey: AppSettings.Key.syncedPlaylistCachePlaylists,
            queueLabel: "Beans.SyncedPlaylistCache.playlists"
        )
        songsStore = DiskJSONCache<SongEntry>(
            directory: directory,
            fileName: "synced_playlist_songs.json",
            legacyDefaultsKey: AppSettings.Key.syncedPlaylistCacheSongs,
            maxEntries: 30,
            timestamp: \.savedAt,
            queueLabel: "Beans.SyncedPlaylistCache.songs"
        )
    }

    func waitUntilLoaded() async {
        await playlistsStore.waitUntilLoaded()
        await songsStore.waitUntilLoaded()
    }

    func cachedPlaylists(source: SongSource = .qq, accountID: String) -> PlaylistEntry? {
        playlistsStore.value(forKey: cacheKey(source: source, accountID: accountID))
    }

    func savePlaylists(_ playlists: [Playlist], source: SongSource = .qq, accountID: String) {
        if playlists.isEmpty {
            invalidatePlaylists(source: source, accountID: accountID)
            return
        }
        playlistsStore.set(
            PlaylistEntry(playlists: playlists, savedAt: Date()),
            forKey: cacheKey(source: source, accountID: accountID)
        )
    }

    func invalidatePlaylists(source: SongSource = .qq, accountID: String) {
        playlistsStore.remove(forKey: cacheKey(source: source, accountID: accountID))
    }

    func cachedSongs(playlist: Playlist, accountID: String) -> SongEntry? {
        songsStore.value(forKey: songCacheKey(source: playlist.source, accountID: accountID, playlistID: playlist.id))
    }

    func saveSongs(_ songs: [Song], playlist: Playlist, accountID: String) {
        if songs.isEmpty {
            invalidateSongs(playlistID: playlist.id, source: playlist.source, accountID: accountID)
            return
        }
        songsStore.set(
            SongEntry(songs: songs, savedAt: Date()),
            forKey: songCacheKey(source: playlist.source, accountID: accountID, playlistID: playlist.id)
        )
    }

    func invalidateSongs(playlistID: Int, source: SongSource = .qq, accountID: String) {
        songsStore.remove(forKey: songCacheKey(source: source, accountID: accountID, playlistID: playlistID))
    }

    func isCollected(playlistID: Int, source: SongSource = .qq, accountID: String) -> Bool {
        guard let entry = cachedPlaylists(source: source, accountID: accountID) else { return false }
        return entry.playlists.contains { $0.id == playlistID && $0.qqKind == .collected }
    }

    func isFresh(_ entry: PlaylistEntry, now: Date = Date()) -> Bool {
        now.timeIntervalSince(entry.savedAt) < playlistTTL
    }

    func isFresh(_ entry: SongEntry, now: Date = Date()) -> Bool {
        now.timeIntervalSince(entry.savedAt) < songTTL
    }

    func clear(source: SongSource = .qq, accountID: String) {
        let playlistKey = cacheKey(source: source, accountID: accountID)
        playlistsStore.remove(forKey: playlistKey)
        songsStore.removeAll(matchingPrefix: "\(playlistKey)|")
    }

    private func cacheKey(source: SongSource, accountID: String) -> String {
        let normalizedAccount = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(source.rawValue)|\(normalizedAccount.isEmpty ? "default" : normalizedAccount)"
    }

    private func songCacheKey(source: SongSource, accountID: String, playlistID: Int) -> String {
        "\(cacheKey(source: source, accountID: accountID))|\(playlistID)"
    }
}
