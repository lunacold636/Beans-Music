import SwiftUI
import UIKit

struct PlayerView: View {
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var favorites: FavoritesStore
    @Environment(\.colorScheme) private var colorScheme
    @Binding var isPresented: Bool

    private enum ActiveSheet: Identifiable {
        case queue
        case sleepTimer
        case comments(Song)
        case artistHome(String)
        case artistPicker([String])
        case album(Album)
        case playerSettings

        var id: String {
            switch self {
            case .queue: return "queue"
            case .sleepTimer: return "sleepTimer"
            case .comments(let song): return "comments-\(song.identityKey)"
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
        let _ = theme.accent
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
        .onChange(of: showLyrics) { newValue in
            lastLyricsPage = newValue
        }
        .sheet(item: $activeSheet, onDismiss: handleSheetDismiss) { sheet in
            switch sheet {
            case .queue:
                QueueView()
                    .environmentObject(player)
                    .environmentObject(theme)
            case .sleepTimer:
                SleepTimerSheet(timerState: player.sleepTimerState)
                    .environmentObject(player)
                    .environmentObject(theme)
            case .comments(let commentSong):
                CommentsSheet(song: commentSong)
                    .environmentObject(theme)
            case .artistHome(let artistName):
                ArtistHomeSheet(artistName: artistName, artistSource: .qq)
                    .environmentObject(player)
                    .environmentObject(player.highlightState)
                    .environmentObject(theme)
            case .artistPicker(let names):
                ArtistPickerSheet(artists: names) { name in
                    pendingArtistHomeName = name
                    activeSheet = nil
                }
                .environmentObject(theme)
            case .album(let album):
                AlbumDetailView(album: album)
                    .environmentObject(player)
                    .environmentObject(player.highlightState)
                    .environmentObject(theme)
            case .playerSettings:
                PlayerSettingsSheet()
                    .environmentObject(theme)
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

    private func downloadCurrent(_ quality: DownloadQuality) async {
        guard let song else { return }
        guard !DownloadManager.shared.isDownloading(song) else {
            ToastCenter.shared.show("正在下载：\(song.name)")
            return
        }
        UserDefaults.standard.set(quality.rawValue, forKey: BeansAudioQuality.downloadStorageKey)
        BeansHaptics.medium()
        ToastCenter.shared.show("开始下载：\(song.name)（\(quality.displayName)）")
        let result = await DownloadManager.shared.download(song: song, quality: quality)
        switch result {
        case .success(let downloadResult):
            BeansHaptics.success()
            if downloadResult.downgraded {
                ToastCenter.shared.show("已保存到「本地歌曲」（降级为 \(downloadResult.actualQuality.displayName)）", duration: 3)
            } else {
                ToastCenter.shared.show("已保存到「本地歌曲」（\(downloadResult.actualQuality.displayName)）", duration: 2.5)
            }
            BeansLogger.shared.log(
                "下载完成并持久化到本地歌曲：\(song.name)（请求=\(downloadResult.requestedQuality.rawValue) 实际=\(downloadResult.actualQuality.rawValue)\(downloadResult.downgraded ? "，已自动降级" : "")）",
                level: .info
            )
        case .failure(let error):
            BeansLogger.shared.log("下载失败：\(song.name) - \(error.localizedDescription)", level: .error)
            ToastCenter.shared.show("下载失败：\(error.localizedDescription)", duration: 3)
        }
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

private struct ArtistPickerSheet: View {
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss
    let artists: [String]
    let onSelect: (String) -> Void

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop()
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(artists, id: \.self) { name in
                            Button {
                                BeansHaptics.tap()
                                onSelect(name)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "person.circle.fill")
                                        .font(.system(size: 22))
                                        .foregroundStyle(Color.beansAmber)
                                    Text(name)
                                        .font(BeansFont.appFont(16, .medium))
                                        .foregroundStyle(Color.beansLabel)
                                        .lineLimit(1)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(Color.beansComment.opacity(0.6))
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 14)
                                .background {
                                    BeansGlass(shape: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(GlassPressButtonStyle(scale: 0.98))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
            .navigationTitle("选择歌手")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .presentationDetents([.height(min(CGFloat(120 + artists.count * 64), 380))])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - 播放器设置（仅保留对当前播放页生效的真实设置项）

struct PlayerSettingsSheet: View {
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var player: PlayerManager
    @Environment(\.dismiss) private var dismiss
    private let onDismiss: (() -> Void)?

    @AppStorage(AppSettings.Key.autoSkipOnFailure) private var autoSkipOnFailure = true
    @AppStorage(AppSettings.Key.mixesWithOthers) private var mixesWithOthers = false
    @AppStorage(AppSettings.Key.lyricTranslation) private var lyricTranslation = true
    @AppStorage(AppSettings.Key.lyricOffset) private var lyricOffset = 0.0

    private let rateOptions: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    init(onDismiss: (() -> Void)? = nil) {
        self.onDismiss = onDismiss
    }

    private func closeSheet() {
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }

    private var lyricOffsetText: String {
        if abs(lyricOffset) < 0.05 { return "0.0s" }
        return String(format: "%+.1fs", lyricOffset)
    }

    var body: some View {
        let _ = theme.accent
        NavigationStack {
            ZStack {
                GlassBackdrop()
                ScrollView {
                    VStack(spacing: 16) {
                        playbackCard
                        lyricsCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 36)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.hidden)
            }
            .navigationTitle("播放器设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        BeansHaptics.tap()
                        closeSheet()
                    }
                }
            }
            .beansToastOverlay()
        }
    }

    private func formattedRate(_ value: Double) -> String {
        String(format: "%.3gx", value)
    }

    private var playbackCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("播放控制")
                .font(BeansFont.appFont(13, .semibold))
                .foregroundStyle(Color.beansComment)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("播放倍速")
                        .font(BeansFont.appFont(15))
                        .foregroundStyle(Color.beansLabel)
                    Spacer()
                    Text(formattedRate(player.rate))
                        .font(BeansFont.appFont(13, .semibold, .monospaced))
                        .foregroundStyle(Color.beansAmber)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(rateOptions, id: \.self) { option in
                            let selected = abs(player.rate - option) < 0.01
                            Button {
                                player.setRate(option)
                                BeansHaptics.select()
                            } label: {
                                Text(formattedRate(option))
                                    .font(BeansFont.appFont(12, selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? Color.beansAmber : Color.beansLabel)
                                    .padding(.horizontal, 12)
                                    .frame(height: 30)
                                    .background {
                                        Capsule()
                                            .fill(selected ? Color.beansAmber.opacity(0.14) : Color.beansLabel.opacity(0.055))
                                    }
                                    .overlay {
                                        Capsule()
                                            .strokeBorder(selected ? Color.beansAmber.opacity(0.42) : Color.beansLabel.opacity(0.08), lineWidth: 0.8)
                                    }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Divider().overlay(Color.beansComment.opacity(0.15))

            Toggle("播放失败自动切下一首", isOn: $autoSkipOnFailure)
                .font(BeansFont.appFont(15))
                .tint(Color.beansAmber)

            Toggle("与其他音频同时播放", isOn: $mixesWithOthers)
                .font(BeansFont.appFont(15))
                .tint(Color.beansAmber)
                .onChange(of: mixesWithOthers) { value in
                    PlayerManager.applyAudioMixPreference(value)
                }
        }
        .padding(16)
        .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous)) }
    }

    private var lyricsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("歌词")
                .font(BeansFont.appFont(13, .semibold))
                .foregroundStyle(Color.beansComment)

            Toggle("显示歌词翻译", isOn: $lyricTranslation)
                .font(BeansFont.appFont(15))
                .tint(Color.beansAmber)

            Divider().overlay(Color.beansComment.opacity(0.15))

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("歌词时间偏移")
                        .font(BeansFont.appFont(15))
                        .foregroundStyle(Color.beansLabel)
                    Spacer()
                    Text(lyricOffsetText)
                        .font(BeansFont.appFont(13, .semibold, .monospaced))
                        .foregroundStyle(Color.beansAmber)
                    if abs(lyricOffset) >= 0.05 {
                        Button("重置") {
                            lyricOffset = 0
                            BeansHaptics.select()
                        }
                        .font(BeansFont.appFont(12, .medium))
                        .foregroundStyle(Color.beansAmber)
                        .buttonStyle(.plain)
                    }
                }
                Slider(value: $lyricOffset, in: -5.0...5.0, step: 0.1)
                    .tint(Color.beansAmber)
                Text("正数提前，负数延后，用于微调不同步歌词")
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(Color.beansComment)
            }
        }
        .padding(16)
        .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous)) }
    }
}

// MARK: - 下载文件分享（Identifiable 包装，供 sheet(item:) 使用）

struct ShareFileItem: Identifiable {
    let id = UUID()
    let url: URL
}

// MARK: - 原生系统分享面板（UIActivityViewController 封装，直接调系统自带分享）

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        // iPad 弹出需要有效 popover 锚点，指向当前窗口根视图居中位置避免崩溃
        if let popover = controller.popoverPresentationController {
            let hostView = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow)?
                .rootViewController?.view
            if let hostView {
                popover.sourceView = hostView
                popover.sourceRect = CGRect(x: hostView.bounds.midX, y: hostView.bounds.midY, width: 1, height: 1)
            }
            popover.permittedArrowDirections = []
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

