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

    private let defaults = UserDefaults.standard
    private let playlistsKey = "beans.syncedPlaylistCache.playlists.v1"
    private let songsKey = "beans.syncedPlaylistCache.songs.v1"
    private let cacheDirectory: URL
    private let playlistsFileURL: URL
    private let songsFileURL: URL
    private let maxCachedSongLists = 30
    private let lock = NSLock()
    private let persistenceQueue = DispatchQueue(label: "Beans.SyncedPlaylistCache.persistence", qos: .utility)
    private var playlistEntries: [String: PlaylistEntry]
    private var songEntries: [String: SongEntry]

    /// 歌单列表缓存 15 分钟，歌曲详情缓存 30 分钟。
    let playlistTTL: TimeInterval = 15 * 60
    let songTTL: TimeInterval = 30 * 60

    private init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        cacheDirectory = base.appendingPathComponent("BeansMetadataCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        playlistsFileURL = cacheDirectory.appendingPathComponent("synced_playlists.json")
        songsFileURL = cacheDirectory.appendingPathComponent("synced_playlist_songs.json")

        if let data = try? Data(contentsOf: playlistsFileURL),
           let decoded = try? JSONDecoder().decode([String: PlaylistEntry].self, from: data) {
            playlistEntries = decoded
        } else if let legacy = defaults.data(forKey: playlistsKey),
                  let decoded = try? JSONDecoder().decode([String: PlaylistEntry].self, from: legacy) {
            playlistEntries = decoded
            try? legacy.write(to: playlistsFileURL, options: .atomic)
            defaults.removeObject(forKey: playlistsKey)
        } else {
            playlistEntries = [:]
        }

        if let data = try? Data(contentsOf: songsFileURL),
           let decoded = try? JSONDecoder().decode([String: SongEntry].self, from: data) {
            songEntries = decoded
        } else if let legacy = defaults.data(forKey: songsKey),
                  let decoded = try? JSONDecoder().decode([String: SongEntry].self, from: legacy) {
            songEntries = decoded
            try? legacy.write(to: songsFileURL, options: .atomic)
            defaults.removeObject(forKey: songsKey)
        } else {
            songEntries = [:]
        }
    }

    func cachedPlaylists(source: SongSource, accountID: String) -> PlaylistEntry? {
        lock.lock()
        defer { lock.unlock() }
        return playlistEntries[cacheKey(source: source, accountID: accountID)]
    }

    func savePlaylists(_ playlists: [Playlist], source: SongSource, accountID: String) {
        guard !playlists.isEmpty else { return }
        lock.lock()
        playlistEntries[cacheKey(source: source, accountID: accountID)] = PlaylistEntry(
            playlists: playlists,
            savedAt: Date()
        )
        lock.unlock()
        persistPlaylistsAsync()
    }

    func cachedSongs(playlist: Playlist, accountID: String) -> SongEntry? {
        lock.lock()
        defer { lock.unlock() }
        return songEntries[songCacheKey(source: playlist.source, accountID: accountID, playlistID: playlist.id)]
    }

    func saveSongs(_ songs: [Song], playlist: Playlist, accountID: String) {
        if songs.isEmpty {
            invalidateSongs(playlistID: playlist.id, source: playlist.source, accountID: accountID)
            return
        }
        lock.lock()
        songEntries[songCacheKey(source: playlist.source, accountID: accountID, playlistID: playlist.id)] = SongEntry(
            songs: songs,
            savedAt: Date()
        )
        if songEntries.count > maxCachedSongLists {
            let sortedKeys = songEntries.sorted { $0.value.savedAt > $1.value.savedAt }.map(\.key)
            for staleKey in sortedKeys.dropFirst(maxCachedSongLists) {
                songEntries.removeValue(forKey: staleKey)
            }
        }
        lock.unlock()
        persistSongsAsync()
    }

    func invalidateSongs(playlistID: Int, source: SongSource, accountID: String) {
        lock.lock()
        songEntries.removeValue(forKey: songCacheKey(source: source, accountID: accountID, playlistID: playlistID))
        lock.unlock()
        persistSongsAsync()
    }

    func isCollected(playlistID: Int, source: SongSource, accountID: String) -> Bool {
        guard let entry = cachedPlaylists(source: source, accountID: accountID) else { return false }
        return entry.playlists.contains { $0.id == playlistID && $0.qqKind == .collected }
    }

    func isFresh(_ entry: PlaylistEntry, now: Date = Date()) -> Bool {
        now.timeIntervalSince(entry.savedAt) < playlistTTL
    }

    func isFresh(_ entry: SongEntry, now: Date = Date()) -> Bool {
        now.timeIntervalSince(entry.savedAt) < songTTL
    }

    func clear(source: SongSource, accountID: String) {
        lock.lock()
        let playlistKey = cacheKey(source: source, accountID: accountID)
        playlistEntries.removeValue(forKey: playlistKey)
        let songPrefix = "\(playlistKey)|"
        songEntries = songEntries.filter { !$0.key.hasPrefix(songPrefix) }
        lock.unlock()
        persistPlaylistsAsync()
        persistSongsAsync()
    }

    private func cacheKey(source: SongSource, accountID: String) -> String {
        let normalizedAccount = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(source.rawValue)|\(normalizedAccount.isEmpty ? "default" : normalizedAccount)"
    }

    private func songCacheKey(source: SongSource, accountID: String, playlistID: Int) -> String {
        "\(cacheKey(source: source, accountID: accountID))|\(playlistID)"
    }

    private func persistPlaylistsAsync() {
        persistenceQueue.async { [self] in
            let snapshot: [String: PlaylistEntry] = lock.withLock { playlistEntries }
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: playlistsFileURL, options: .atomic)
        }
    }

    private func persistSongsAsync() {
        persistenceQueue.async { [self] in
            let snapshot: [String: SongEntry] = lock.withLock { songEntries }
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: songsFileURL, options: .atomic)
        }
    }
}
