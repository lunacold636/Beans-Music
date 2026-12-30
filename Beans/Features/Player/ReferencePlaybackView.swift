import SwiftUI

struct ReferencePlaybackView: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var favorites: FavoritesStore
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var downloadedSongs = DownloadedSongsStore.shared
    @ObservedObject private var downloadManager = DownloadManager.shared

    let song: Song?
    let lyrics: [LyricLine]
    @Binding var showLyrics: Bool
    let onClose: () -> Void
    let onFavorite: () -> Void
    let onQueue: () -> Void
    let onComments: () -> Void
    let onSleepTimer: () -> Void
    let onDownloadQuality: (BeansAudioQuality) -> Void
    let onDeleteDownloaded: (DownloadedSong) -> Void
    let onAddToPlaylist: () -> Void
    let onCopyTitleAndArtist: () -> Void
    let onSongInfo: () -> Void
    let onViewArtist: () -> Void
    let onViewAlbum: () -> Void
    let onPlayerSettings: () -> Void

    @AppStorage(AppSettings.Key.lyricOffset) private var lyricOffset = 0.0
    @AppStorage(AppSettings.Key.showSongVIPBadge) private var showSongVIPBadge = true

    private var isLiked: Bool {
        favorites.isLiked(song)
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                playerBackground

                VStack(spacing: 0) {
                    topBar
                        .padding(.horizontal, 20)
                        .padding(.top, 8)

                    ZStack {
                        if showLyrics {
                            ReferenceLyricsPageView(
                                lyrics: lyrics,
                                lyricOffset: lyricOffset,
                                primaryColor: primaryColor,
                                secondaryColor: secondaryColor,
                                onDismissLyrics: { showLyrics = false }
                            )
                            .transition(.asymmetric(
                                insertion: .move(edge: .bottom).combined(with: .opacity),
                                removal: .move(edge: .top).combined(with: .opacity)
                            ))
                        } else {
                            coverPage(size: geometry.size)
                                .transition(.asymmetric(
                                    insertion: .move(edge: .top).combined(with: .opacity),
                                    removal: .move(edge: .top).combined(with: .opacity)
                                ))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .animation(.easeInOut(duration: 0.22), value: showLyrics)

                    playbackControls(bottomInset: geometry.safeAreaInsets.bottom)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }

    /// 顶部栏：左上角退出按钮（歌词页时右侧顺带展示当前歌曲缩略信息）
    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                BeansHaptics.tap()
                onClose()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(primaryColor.opacity(0.9))
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
            }
            .buttonStyle(GlassPressButtonStyle(scale: 0.9))
            .accessibilityLabel("退出播放页")

            if showLyrics {
                Button {
                    BeansHaptics.tap()
                    showLyrics = false
                } label: {
                    HStack(spacing: 10) {
                        CoverImage(url: song?.coverURL, size: 38, cornerRadius: 8)
                            .shadow(color: .black.opacity(0.24), radius: 6, y: 3)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(song?.name ?? "未在播放")
                                .font(BeansFont.appFont(14, .semibold))
                                .foregroundStyle(primaryColor)
                                .lineLimit(1)
                            Text(artistDisplayText)
                                .font(BeansFont.appFont(11.5, .medium))
                                .foregroundStyle(secondaryColor)
                                .lineLimit(1)
                        }
                    }
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                HStack(spacing: 2) {
                    compactActionButton(
                        icon: isLiked ? "heart.fill" : "heart",
                        active: isLiked,
                        activeColor: Color.beansFavoriteOnDark,
                        accessibilityLabel: isLiked ? "取消喜欢" : "喜欢"
                    ) { onFavorite() }
                    moreActionsMenu
                }
            } else {
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: 460)
    }

    private var artistDisplayText: String {
        guard let song else { return "" }
        if !song.artists.isEmpty { return song.artists }
        if !song.album.isEmpty { return song.album }
        return "未知歌手"
    }

    private var moreActionsMenu: some View {
        Menu {
            if song != nil {
                // 组 1：歌曲操作
                Button {
                    onAddToPlaylist()
                } label: {
                    Label(AppCopy.Action.addToPlaylist, systemImage: "text.badge.plus")
                }
                Divider()
                // 组 2：查看与信息
                Button {
                    onViewArtist()
                } label: {
                    Label("查看歌手", systemImage: "person.circle")
                }
                Button {
                    onViewAlbum()
                } label: {
                    Label("查看专辑", systemImage: "opticaldisc")
                }
                Button {
                    onSongInfo()
                } label: {
                    Label("歌曲信息", systemImage: "info.circle")
                }
                Button {
                    onCopyTitleAndArtist()
                } label: {
                    Label("复制歌名 - 歌手", systemImage: "doc.on.doc")
                }
                Divider()
            }
            // 组 3：播放页专属
            Button {
                onSleepTimer()
            } label: {
                Label("定时关闭", systemImage: "moon.zzz")
            }
            Button {
                onPlayerSettings()
            } label: {
                Label("播放器设置", systemImage: "slider.horizontal.3")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(primaryColor.opacity(0.84))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .menuOrder(.fixed)
        .accessibilityLabel("更多操作")
    }

    @ViewBuilder
    private var playerBackground: some View {
        ZStack {
            // 播放页前景控件固定为浅色，底色统一使用深色不透明基底，避免浅色模式或封面加载中时白字不可读。
            Color(red: 0.08, green: 0.08, blue: 0.11)
                .ignoresSafeArea()

            CoverBlurBackground(url: song?.coverURL, scheme: colorScheme)
                .overlay(Color.black.opacity(colorScheme == .dark ? 0.16 : 0.12))
                .ignoresSafeArea()
        }
    }

    private func coverPage(size: CGSize) -> some View {
        let contentWidth = max(size.width - 56, 0)
        let artworkSize = max(0, min(contentWidth, min(size.height * 0.43, 360)))

        return VStack(spacing: 0) {
            Spacer(minLength: 8)

            Button {
                BeansHaptics.tap()
                if lyrics.isEmpty {
                    ToastCenter.shared.show("当前歌曲暂无歌词")
                } else {
                    showLyrics = true
                }
            } label: {
                ReferenceCoverArtwork(
                    url: song?.coverURL,
                    size: artworkSize
                )
                .frame(width: artworkSize, height: artworkSize)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .shadow(color: .black.opacity(0.46), radius: 32, y: 16)
                .scaleEffect(player.isPlaying ? 1 : 0.965)
                .animation(.spring(response: 0.36, dampingFraction: 0.84), value: player.isPlaying)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(lyrics.isEmpty ? "专辑封面" : "专辑封面，轻点查看歌词")

            Spacer(minLength: 14)

            trackInfoAndActionRow
                .padding(.bottom, 6)
        }
        .padding(.horizontal, 28)
    }

    /// 曲名 / 歌手 + 红心 / 下载 / 评论 / 更多操作按钮（QQ 音乐式排布）
    private var trackInfoAndActionRow: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Text(song?.name ?? "未在播放")
                        .font(BeansFont.appFont(21, .bold))
                        .foregroundStyle(primaryColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                    if showSongVIPBadge, song?.isVIP == true {
                        VIPBadgeView(text: "VIP")
                    }
                }
                Text(artistDisplayText)
                    .font(BeansFont.appFont(14, .medium))
                    .foregroundStyle(secondaryColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 2) {
                compactActionButton(
                    icon: isLiked ? "heart.fill" : "heart",
                    active: isLiked,
                    activeColor: Color.beansFavoriteOnDark,
                    accessibilityLabel: isLiked ? "取消喜欢" : "喜欢"
                ) { onFavorite() }

                downloadActionButton

                compactActionButton(
                    icon: "bubble.left",
                    accessibilityLabel: "查看歌曲评论"
                ) { onComments() }

                moreActionsMenu
            }
        }
        .frame(maxWidth: 440)
    }

    private func playbackControls(bottomInset: CGFloat) -> some View {
        VStack(spacing: 16) {
            ReferenceScrubber()

            // 底部 5 键单排布局：播放模式 / 上一曲 / 播放暂停 / 下一曲 / 播放列表
            HStack(spacing: 0) {
                Button {
                    BeansHaptics.tap()
                    player.togglePlayMode()
                } label: {
                    Image(systemName: player.playMode.icon)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(player.playMode == .sequential ? primaryColor.opacity(0.74) : accentColor)
                        .frame(width: 46, height: 46)
                        .contentShape(Circle())
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.9))
                .accessibilityLabel("切换播放模式")

                Spacer(minLength: 4)

                Button {
                    BeansHaptics.tap()
                    player.previous()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(primaryColor)
                        .frame(width: 56, height: 56)
                        .contentShape(Circle())
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.9))
                .accessibilityLabel("上一曲")

                Spacer(minLength: 4)

                Button {
                    BeansHaptics.tap()
                    player.togglePlayPause()
                } label: {
                    PlayPauseMorphIcon(isPlaying: player.isPlaying, size: 28)
                        .foregroundStyle(primaryColor)
                        .frame(width: 68, height: 68)
                        .background(primaryColor.opacity(0.14), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.92))
                .accessibilityLabel(player.isPlaying ? "暂停" : "播放")

                Spacer(minLength: 4)

                Button {
                    BeansHaptics.tap()
                    player.next()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(primaryColor)
                        .frame(width: 56, height: 56)
                        .contentShape(Circle())
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.9))
                .accessibilityLabel("下一曲")

                Spacer(minLength: 4)

                Button {
                    BeansHaptics.tap()
                    onQueue()
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(primaryColor.opacity(0.84))
                        .frame(width: 46, height: 46)
                        .contentShape(Circle())
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.9))
                .accessibilityLabel("播放列表")
            }
            .frame(maxWidth: 440)
            .padding(.bottom, 4)
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, max(16, bottomInset + 6))
    }

    private var isCurrentSongDownloading: Bool {
        guard let song else { return false }
        return downloadManager.isDownloading(song)
    }

    private var downloadedRecordForCurrent: DownloadedSong? {
        guard let song else { return nil }
        return downloadedSongs.match(song)
    }

    private var isCurrentSongDownloaded: Bool {
        guard let song else { return false }
        return downloadedSongs.isDownloaded(song)
    }

    @ViewBuilder
    private var downloadActionButton: some View {
        if isCurrentSongDownloading {
            ProgressView()
                .controlSize(.small)
                .tint(primaryColor)
                .frame(width: 38, height: 38)
        } else if let record = downloadedRecordForCurrent, isCurrentSongDownloaded {
            Menu {
                Section("已下载（\(record.quality.displayName)）") {
                    Menu("切换音质重新下载") {
                        ForEach(BeansAudioQuality.allCases) { quality in
                            Button(quality.displayName) {
                                onDownloadQuality(quality)
                            }
                        }
                    }
                    Button("删除本地文件", role: .destructive) {
                        onDeleteDownloaded(record)
                    }
                }
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(accentColor)
                    Image(systemName: "checkmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, accentColor)
                        .font(.system(size: 10, weight: .bold))
                        .offset(x: 3.5, y: 2.5)
                }
                .frame(width: 38, height: 38)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("已下载，点击管理")
        } else {
            Menu {
                Section("选择下载音质") {
                    ForEach(BeansAudioQuality.allCases) { quality in
                        Button(quality.displayName) {
                            onDownloadQuality(quality)
                        }
                    }
                }
            } label: {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(primaryColor.opacity(0.78))
                    .frame(width: 38, height: 38)
                    .contentShape(Rectangle())
            }
            .menuOrder(.fixed)
            .accessibilityLabel("下载歌曲")
        }
    }

    private func compactActionButton(
        icon: String,
        active: Bool = false,
        activeColor: Color? = nil,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            BeansHaptics.tap()
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(active ? (activeColor ?? accentColor) : primaryColor.opacity(0.78))
                .frame(width: 38, height: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }

    private var primaryColor: Color {
        .white
    }

    private var secondaryColor: Color {
        .white.opacity(0.58)
    }

    private var accentColor: Color {
        Color.beansHighlight
    }
}

private struct ReferenceCoverArtwork: View {
    @EnvironmentObject private var clock: PlaybackClock
    let url: URL?
    let size: CGFloat

    var body: some View {
        CoverImage(
            url: url,
            size: size,
            cornerRadius: 18,
            emptyHint: clock.isBuffering ? "等待开始播放…" : nil
        )
    }
}

