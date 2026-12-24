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
    private let playlistsKey = AppSettings.Key.syncedPlaylistCachePlaylists
    private let songsKey = AppSettings.Key.syncedPlaylistCacheSongs
    private let cacheDirectory: URL
    private let playlistsFileURL: URL
    private let songsFileURL: URL
    private let maxCachedSongLists = 30
    private let lock = NSLock()
    private let persistenceQueue = DispatchQueue(label: "Beans.SyncedPlaylistCache.persistence", qos: .utility)
    private var playlistEntries: [String: PlaylistEntry] = [:]
    private var songEntries: [String: SongEntry] = [:]
    private var playlistsLoaded = false
    private var songsLoaded = false
    private var dirtyPlaylistKeys: Set<String> = []
    private var dirtySongKeys: Set<String> = []
    private var clearedPlaylistKeys: Set<String> = []
    private var clearedSongPrefixes: Set<String> = []

    /// 歌单列表缓存 15 分钟，歌曲详情缓存 30 分钟。
    let playlistTTL: TimeInterval = 15 * 60
    let songTTL: TimeInterval = 30 * 60

    private init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        cacheDirectory = base.appendingPathComponent("BeansMetadataCache", isDirectory: true)
        playlistsFileURL = cacheDirectory.appendingPathComponent("synced_playlists.json")
        songsFileURL = cacheDirectory.appendingPathComponent("synced_playlist_songs.json")

        persistenceQueue.async { [self] in
            loadFromDisk()
        }
    }

    func waitUntilLoaded() async {
        let alreadyLoaded = lock.withLock { playlistsLoaded && songsLoaded }
        if alreadyLoaded { return }
        await withCheckedContinuation { continuation in
            persistenceQueue.async {
                continuation.resume()
            }
        }
    }

    func cachedPlaylists(source: SongSource, accountID: String) -> PlaylistEntry? {
        lock.withLock {
            playlistEntries[cacheKey(source: source, accountID: accountID)]
        }
    }

    func savePlaylists(_ playlists: [Playlist], source: SongSource, accountID: String) {
        if playlists.isEmpty {
            invalidatePlaylists(source: source, accountID: accountID)
            return
        }
        let key = cacheKey(source: source, accountID: accountID)
        lock.withLock {
            playlistEntries[key] = PlaylistEntry(
                playlists: playlists,
                savedAt: Date()
            )
            if !playlistsLoaded {
                dirtyPlaylistKeys.insert(key)
                clearedPlaylistKeys.remove(key)
            }
        }
        persistPlaylistsAsync()
    }

    func invalidatePlaylists(source: SongSource, accountID: String) {
        let key = cacheKey(source: source, accountID: accountID)
        lock.withLock {
            playlistEntries.removeValue(forKey: key)
            if !playlistsLoaded {
                dirtyPlaylistKeys.insert(key)
            }
        }
        persistPlaylistsAsync()
    }

    func cachedSongs(playlist: Playlist, accountID: String) -> SongEntry? {
        lock.withLock {
            songEntries[songCacheKey(source: playlist.source, accountID: accountID, playlistID: playlist.id)]
        }
    }

    func saveSongs(_ songs: [Song], playlist: Playlist, accountID: String) {
        if songs.isEmpty {
            invalidateSongs(playlistID: playlist.id, source: playlist.source, accountID: accountID)
            return
        }
        let key = songCacheKey(source: playlist.source, accountID: accountID, playlistID: playlist.id)
        lock.withLock {
            songEntries[key] = SongEntry(
                songs: songs,
                savedAt: Date()
            )
            if !songsLoaded {
                dirtySongKeys.insert(key)
            }
            trimSongsLocked()
        }
        persistSongsAsync()
    }

    func invalidateSongs(playlistID: Int, source: SongSource, accountID: String) {
        let key = songCacheKey(source: source, accountID: accountID, playlistID: playlistID)
        lock.withLock {
            songEntries.removeValue(forKey: key)
            if !songsLoaded {
                dirtySongKeys.insert(key)
            }
        }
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
        let playlistKey = cacheKey(source: source, accountID: accountID)
        let songPrefix = "\(playlistKey)|"
        lock.withLock {
            playlistEntries.removeValue(forKey: playlistKey)
            songEntries = songEntries.filter { !$0.key.hasPrefix(songPrefix) }
            if !playlistsLoaded {
                clearedPlaylistKeys.insert(playlistKey)
                dirtyPlaylistKeys.remove(playlistKey)
            }
            if !songsLoaded {
                clearedSongPrefixes.insert(songPrefix)
                dirtySongKeys = dirtySongKeys.filter { !$0.hasPrefix(songPrefix) }
            }
        }
        persistPlaylistsAsync()
        persistSongsAsync()
    }

    private func trimSongsLocked() {
        guard songEntries.count > maxCachedSongLists else { return }
        let sortedKeys = songEntries.sorted { $0.value.savedAt > $1.value.savedAt }.map(\.key)
        for staleKey in sortedKeys.dropFirst(maxCachedSongLists) {
            songEntries.removeValue(forKey: staleKey)
        }
    }

    private func loadFromDisk() {
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        var loadedPlaylists: [String: PlaylistEntry] = [:]
        var playlistsMigrated = false
        if let data = try? Data(contentsOf: playlistsFileURL),
           let decoded = try? JSONDecoder().decode([String: PlaylistEntry].self, from: data) {
            loadedPlaylists = decoded
        } else if let legacy = defaults.data(forKey: playlistsKey),
                  let decoded = try? JSONDecoder().decode([String: PlaylistEntry].self, from: legacy) {
            loadedPlaylists = decoded
            playlistsMigrated = true
            try? legacy.write(to: playlistsFileURL, options: .atomic)
            defaults.removeObject(forKey: playlistsKey)
        }

        var loadedSongs: [String: SongEntry] = [:]
        var songsMigrated = false
        if let data = try? Data(contentsOf: songsFileURL),
           let decoded = try? JSONDecoder().decode([String: SongEntry].self, from: data) {
            loadedSongs = decoded
        } else if let legacy = defaults.data(forKey: songsKey),
                  let decoded = try? JSONDecoder().decode([String: SongEntry].self, from: legacy) {
            loadedSongs = decoded
            songsMigrated = true
            try? legacy.write(to: songsFileURL, options: .atomic)
            defaults.removeObject(forKey: songsKey)
        }

        let (playlistsToPersist, songsToPersist): ([String: PlaylistEntry]?, [String: SongEntry]?) = lock.withLock {
            let hadPlaylistMutations = !dirtyPlaylistKeys.isEmpty || !clearedPlaylistKeys.isEmpty
            for clearedKey in clearedPlaylistKeys {
                loadedPlaylists.removeValue(forKey: clearedKey)
            }
            for dirtyKey in dirtyPlaylistKeys {
                if let current = playlistEntries[dirtyKey] {
                    loadedPlaylists[dirtyKey] = current
                } else {
                    loadedPlaylists.removeValue(forKey: dirtyKey)
                }
            }
            playlistEntries = loadedPlaylists
            dirtyPlaylistKeys.removeAll()
            clearedPlaylistKeys.removeAll()
            playlistsLoaded = true

            let hadSongMutations = !dirtySongKeys.isEmpty || !clearedSongPrefixes.isEmpty
            if !clearedSongPrefixes.isEmpty {
                loadedSongs = loadedSongs.filter { pair in
                    !clearedSongPrefixes.contains(where: { pair.key.hasPrefix($0) })
                }
            }
            for dirtyKey in dirtySongKeys {
                if let current = songEntries[dirtyKey] {
                    loadedSongs[dirtyKey] = current
                } else {
                    loadedSongs.removeValue(forKey: dirtyKey)
                }
            }
            songEntries = loadedSongs
            trimSongsLocked()
            dirtySongKeys.removeAll()
            clearedSongPrefixes.removeAll()
            songsLoaded = true

            return (
                (hadPlaylistMutations || playlistsMigrated) ? playlistEntries : nil,
                (hadSongMutations || songsMigrated) ? songEntries : nil
            )
        }

        if let playlistsToPersist, let data = try? JSONEncoder().encode(playlistsToPersist) {
            try? data.write(to: playlistsFileURL, options: .atomic)
        }
        if let songsToPersist, let data = try? JSONEncoder().encode(songsToPersist) {
            try? data.write(to: songsFileURL, options: .atomic)
        }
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
            let snapshot: [String: PlaylistEntry]? = lock.withLock {
                playlistsLoaded ? playlistEntries : nil
            }
            guard let snapshot, let data = try? JSONEncoder().encode(snapshot) else { return }
            try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            try? data.write(to: playlistsFileURL, options: .atomic)
        }
    }

    private func persistSongsAsync() {
        persistenceQueue.async { [self] in
            let snapshot: [String: SongEntry]? = lock.withLock {
                songsLoaded ? songEntries : nil
            }
            guard let snapshot, let data = try? JSONEncoder().encode(snapshot) else { return }
            try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            try? data.write(to: songsFileURL, options: .atomic)
        }
    }
}
