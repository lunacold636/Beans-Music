import Foundation

/// QQ 音乐红心收藏管理：本地持久化，登录后尽力同步到 QQ 云端。
final class FavoritesStore: ObservableObject {
    static let shared = FavoritesStore()

    @Published private(set) var qqFavoriteSongs: [Song] = []

    private let defaults = UserDefaults.standard
    private let qqKey = "beans.fav.qq.v1"

    private init() {
        qqFavoriteSongs = Self.loadSongs(qqKey)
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
        let liked = !isLiked(song)
        await MainActor.run {
            updateQQ(song, liked: liked)
        }
        guard let mid = song.qqMid, !mid.isEmpty else {
            BeansLogger.shared.log("QQ 红心缺少 songmid，已保留本地收藏：\(song.name) liked=\(liked)", level: .warn)
            return true
        }
        if QQMusicAuth.shared.isLoggedIn {
            let ok = (try? await QQMusicAPI.shared.like(songmid: mid, liked: liked)) ?? false
            if !ok {
                BeansLogger.shared.log("QQ 红心云端同步失败，已保留本地收藏：\(song.name) liked=\(liked)", level: .warn)
            }
        }
        return true
    }

    func removeQQFavorite(_ song: Song) {
        updateQQ(song, liked: false)
    }

    /// 登录 QQ / 微信后从 QQ 音乐云端同步“我的喜欢”。
    @MainActor
    func syncQQFromCloud() async {
        guard QQMusicAuth.shared.isLoggedIn else { return }
        guard let songs = try? await QQMusicAPI.shared.favoriteSongs(), !songs.isEmpty else { return }
        qqFavoriteSongs = songs
        saveSongs(qqFavoriteSongs, key: qqKey)
    }

    private func updateQQ(_ song: Song, liked: Bool) {
        if liked {
            qqFavoriteSongs.removeAll { existing in
                existing.identityKey == song.identityKey
                    || (existing.qqMid != nil && song.qqMid != nil && existing.qqMid == song.qqMid)
            }
            qqFavoriteSongs.insert(song, at: 0)
        } else {
            qqFavoriteSongs.removeAll { existing in
                existing.identityKey == song.identityKey
                    || (existing.qqMid != nil && song.qqMid != nil && existing.qqMid == song.qqMid)
            }
        }
        saveSongs(qqFavoriteSongs, key: qqKey)
    }

    private static func loadSongs(_ key: String) -> [Song] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let saved = try? JSONDecoder().decode([Song].self, from: data) else { return [] }
        return saved
    }

    private func saveSongs(_ songs: [Song], key: String) {
        if let data = try? JSONEncoder().encode(songs) {
            defaults.set(data, forKey: key)
        }
    }
}
