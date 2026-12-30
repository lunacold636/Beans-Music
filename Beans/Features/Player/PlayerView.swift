import SwiftUI
import UIKit

struct PlayerView: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var favorites: FavoritesStore
    @Binding var isPresented: Bool

    private enum ActiveSheet: Identifiable {
        case queue
        case sleepTimer
        case comments(Song)
        case addToPlaylist(Song)
        case songInfo(Song)
        case artistHome(String)
        case artistPicker([String])
        case album(Album)
        case playerSettings

        var id: String {
            switch self {
            case .queue: return "queue"
            case .sleepTimer: return "sleepTimer"
            case .comments(let song): return "comments-\(song.identityKey)"
            case .addToPlaylist(let song): return "addToPlaylist-\(song.identityKey)"
            case .songInfo(let song): return "songInfo-\(song.identityKey)"
            case .artistHome(let name): return "artistHome-\(name)"
            case .artistPicker(let names): return "artistPicker-\(names.joined(separator: ","))"
            case .album(let album): return "album-\(album.id)"
            case .playerSettings: return "playerSettings"
            }
        }
    }

    @State private var lyrics: [LyricLine] = []
    @State private var showLyrics = false
    @AppStorage(AppSettings.Key.lastLyricsPage) private var lastLyricsPage = false
    @State private var activeSheet: ActiveSheet?
    @State private var pendingArtistHomeName: String?
    @State private var favoriteInFlightKeys: Set<String> = []
    @State private var albumLookupTask: Task<Void, Never>?

    private var song: Song? { player.currentSong }

    var body: some View {
        ZStack {
            ReferencePlaybackView(
                song: song,
                lyrics: lyrics,
                showLyrics: $showLyrics,
                onClose: {
                    closePlayer()
                },
                onFavorite: {
                    guard let song else { return }
                    let songKey = song.identityKey
                    guard !favoriteInFlightKeys.contains(songKey) else { return }
                    let targetLiked = !favorites.isLiked(song)
                    favoriteInFlightKeys.insert(songKey)
                    Task { @MainActor in
                        defer { favoriteInFlightKeys.remove(songKey) }
                        let ok = await favorites.setLiked(song, liked: targetLiked)
                        if ok {
                            BeansHaptics.select()
                            if QQMusicAuth.shared.isLoggedIn {
                                ToastCenter.shared.show(targetLiked ? "已添加到 QQ 音乐「我的喜欢」" : "已从「我的喜欢」取消喜欢")
                            } else {
                                ToastCenter.shared.show(targetLiked ? "已添加到本地「我的喜欢」" : "已取消喜欢")
                            }
                        } else {
                            ToastCenter.shared.show("同步到 QQ 音乐「我的喜欢」失败，请检查登录状态")
                        }
                    }
                },
                onQueue: {
                    activeSheet = .queue
                },
                onComments: {
                    if let song { activeSheet = .comments(song) }
                },
                onSleepTimer: {
                    activeSheet = .sleepTimer
                },
                onDownloadQuality: { quality in
                    Task { await downloadCurrent(quality) }
                },
                onDeleteDownloaded: { record in
                    DownloadedSongsStore.shared.delete(record)
                    BeansHaptics.tap()
                    ToastCenter.shared.show("已删除本地文件")
                },
                onAddToPlaylist: {
                    guard let song else { return }
                    BeansHaptics.tap()
                    activeSheet = .addToPlaylist(song)
                },
                onCopyTitleAndArtist: {
                    guard let song else { return }
                    let text = song.copyTitleAndArtistText
                    UIPasteboard.general.string = text
                    BeansHaptics.tap()
                    ToastCenter.shared.show("已复制：\(text)")
                },
                onSongInfo: {
                    guard let song else { return }
                    BeansHaptics.tap()
                    activeSheet = .songInfo(song)
                },
                onViewArtist: {
                    openArtistAction()
                },
                onViewAlbum: {
                    openAlbumAction()
                },
                onPlayerSettings: {
                    activeSheet = .playerSettings
                }
            )
        }
        .task(id: song?.identityKey) {
            await loadLyrics()
        }
        .onAppear {
            showLyrics = lastLyricsPage
            player.beginProgressObservation()
        }
        .onDisappear {
            player.endProgressObservation()
            albumLookupTask?.cancel()
            albumLookupTask = nil
        }
        .onChange(of: showLyrics) { _, newValue in
            lastLyricsPage = newValue
        }
        .sheet(item: $activeSheet, onDismiss: handleSheetDismiss) { sheet in
            switch sheet {
            case .queue:
                QueueView()
                    .environmentObject(player)
            case .sleepTimer:
                SleepTimerSheet(timerState: player.sleepTimerState)
                    .environmentObject(player)
            case .comments(let commentSong):
                CommentsSheet(song: commentSong)
            case .addToPlaylist(let targetSong):
                AddToPlaylistSheet(song: targetSong)
            case .songInfo(let targetSong):
                SongInfoSheet(song: targetSong)
            case .artistHome(let artistName):
                ArtistHomeSheet(artistName: artistName, artistSource: .qq)
                    .environmentObject(player)
                    .environmentObject(player.highlightState)
            case .artistPicker(let names):
                ArtistPickerSheet(artists: names) { name in
                    pendingArtistHomeName = name
                    activeSheet = nil
                }
            case .album(let album):
                AlbumDetailView(album: album)
                    .environmentObject(player)
                    .environmentObject(player.highlightState)
            case .playerSettings:
                PlayerSettingsSheet()
                    .environmentObject(player)
            }
        }
        .overlay(alignment: .bottom) {
            ToastView(center: ToastCenter.shared)
        }
    }

    private func handleSheetDismiss() {
        if let name = pendingArtistHomeName, !name.isEmpty {
            pendingArtistHomeName = nil
            activeSheet = .artistHome(name)
        }
    }

    // MARK: - 下载

    private func downloadCurrent(_ quality: BeansAudioQuality) async {
        guard let song else { return }
        await SongContextMenuContent.downloadSong(song, quality: quality, persistQuality: true)
    }

    // MARK: - 动作 & 歌词

    private var artistNames: [String] {
        guard let artists = song?.artists else { return [] }
        let normalized = artists
            .replacingOccurrences(of: " / ", with: "/")
            .replacingOccurrences(of: "、", with: "/")
            .replacingOccurrences(of: "，", with: "/")
            .replacingOccurrences(of: ", ", with: "/")
        var seen = Set<String>()
        return normalized
            .split(separator: "/")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private func openArtistAction() {
        let names = artistNames
        guard !names.isEmpty else {
            ToastCenter.shared.show("当前歌曲暂无歌手信息")
            return
        }
        if names.count == 1 {
            activeSheet = .artistHome(names[0])
        } else {
            activeSheet = .artistPicker(names)
        }
    }

    private func openAlbumAction() {
        guard let song else { return }
        if let mid = song.qqAlbumMid, !mid.isEmpty {
            let albumName = song.album.trimmingCharacters(in: .whitespacesAndNewlines)
            activeSheet = .album(Album(
                id: mid,
                name: albumName.isEmpty ? song.name : albumName,
                artistName: song.artists,
                coverURL: song.coverURL,
                source: .qq
            ))
            return
        }
        let targetSongKey = song.identityKey
        albumLookupTask?.cancel()
        albumLookupTask = Task {
            let resolved = await QQMusicAPI.shared.resolveAlbum(for: song)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self.isPresented, self.song?.identityKey == targetSongKey else { return }
                if let resolved {
                    activeSheet = .album(resolved)
                } else {
                    ToastCenter.shared.show("当前歌曲暂无专辑信息")
                }
            }
        }
    }

    private func closePlayer() {
        isPresented = false
    }

    private func loadLyrics() async {
        lyrics = []
        guard let song else { return }
        let identity = song.identityKey
        guard let mid = song.qqMid,
              let result = try? await QQMusicAPI.shared.lyricWithTranslation(songmid: mid),
              !Task.isCancelled else { return }
        let parsed = await Task.detached(priority: .userInitiated) {
            LyricParser.parse(result.lyric, translationRaw: result.translation)
        }.value
        guard !Task.isCancelled, self.song?.identityKey == identity else { return }
        self.lyrics = parsed
    }
}
