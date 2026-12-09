import SwiftUI
import MediaPlayer

private struct ReferenceLyricCenterKey: PreferenceKey {
    static var defaultValue: [UUID: CGFloat] = [:]

    static func reduce(value: inout [UUID: CGFloat], nextValue: () -> [UUID: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

private struct ReferencePlaybackPresentationMetrics {
    static let headerTopSpacing: CGFloat = 20
}

struct ReferencePlaybackView: View {
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var favorites: FavoritesStore
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var appleLayout = AppleMusicLayoutStore.shared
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
    let onAddToLocalPlaylist: () -> Void
    let onDownloadQuality: (DownloadQuality) -> Void
    let onDeleteDownloaded: (DownloadedSong) -> Void
    let onViewArtist: () -> Void
    let onViewAlbum: () -> Void
    let onPlayerSettings: () -> Void

    @AppStorage("beans.lyricOffset") private var lyricOffset = 0.0
    @AppStorage("beans.appleMusic.showVolume") private var showVolumeControl = false
    @AppStorage("beans.appleMusic.primaryHex") private var primaryHex = ""
    @AppStorage("beans.appleMusic.secondaryHex") private var secondaryHex = ""
    @AppStorage("beans.appleMusic.accentHex") private var accentHex = ""
    @AppStorage("beans.appleMusic.volumeHex") private var volumeHex = ""
    @AppStorage("beans.appleMusic.syncWallpaper") private var syncWallpaper = false
    @AppStorage("beans.appleMusic.wallpaperBlur") private var wallpaperBlur = 14.0
    @AppStorage("beans.showSongVIPBadge") private var showSongVIPBadge = true
    @AppStorage("beans.appleMusic.showLyricPreview") private var showLyricPreview = true
    private let downloadFeatureUnlocked = true

    private func layoutEntry(_ part: AppleMusicLayoutPart) -> PlayerLayoutEntry {
        appleLayout.entry(for: part)
    }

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
                        active: isLiked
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
            Button {
                onPlayerSettings()
            } label: {
                Label("播放器设置", systemImage: "slider.horizontal.3")
            }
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
                onAddToLocalPlaylist()
            } label: {
                Label("添加到歌单", systemImage: "text.badge.plus")
            }
            Button {
                onSleepTimer()
            } label: {
                Label("定时关闭", systemImage: "moon.zzz")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(primaryColor.opacity(0.84))
                .frame(width: 38, height: 38)
                .contentShape(Circle())
        }
    }

    @ViewBuilder
    private var playerBackground: some View {
        ZStack {
            // Full-screen covers need an opaque base so the home page cannot show through
            // while the cover image is loading or when a presentation uses a clear surface.
            Color(uiColor: .systemBackground)
                .ignoresSafeArea()

            if syncWallpaper, let image = theme.customBackgroundImage(for: colorScheme) {
                WallpaperImage(image: image)
                    .blur(radius: CGFloat(wallpaperBlur))
                    .scaleEffect(wallpaperBlur > 0 ? 1.08 : 1)
                    .overlay(Color.black.opacity(colorScheme == .dark ? 0.44 : 0.16))
                    .ignoresSafeArea()
            } else if syncWallpaper, let color = theme.customBackground(for: colorScheme) {
                LinearGradient(
                    colors: [color.opacity(0.92), color.opacity(0.58), colorScheme == .dark ? .black.opacity(0.88) : .white.opacity(0.70)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .blur(radius: CGFloat(wallpaperBlur * 0.35))
                .ignoresSafeArea()
            } else {
                CoverBlurBackground(url: song?.coverURL, scheme: colorScheme)
                    .overlay(Color.black.opacity(colorScheme == .dark ? 0.48 : 0.14))
                    .ignoresSafeArea()
            }
        }
    }

    private func coverPage(size: CGSize) -> some View {
        let contentWidth = max(size.width - 56, 0)
        let artworkSize = min(contentWidth, min(size.height * 0.43, 360))

        return VStack(spacing: 0) {
            Spacer(minLength: 8)

            CoverImage(
                url: song?.coverURL,
                size: artworkSize,
                cornerRadius: 18,
                emptyHint: player.isBuffering ? "等待开始播放…" : nil
            )
            .frame(width: artworkSize, height: artworkSize)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: .black.opacity(0.46), radius: 32, y: 16)
            .scaleEffect(player.isPlaying ? 1 : 0.965)
            .modifier(AppleMusicLayoutTransform(entry: layoutEntry(.cover)))
            .animation(.spring(response: 0.36, dampingFraction: 0.84), value: player.isPlaying)
            .onTapGesture {
                guard !lyrics.isEmpty else { return }
                BeansHaptics.tap()
                showLyrics = true
            }

            if showLyricPreview, !lyrics.isEmpty {
                ReferenceLiveLyricsPreview(
                    lyrics: lyrics,
                    lyricOffset: lyricOffset,
                    primary: primaryColor,
                    secondary: secondaryColor
                ) {
                    BeansHaptics.tap()
                    showLyrics = true
                }
                .padding(.top, 16)
                .modifier(AppleMusicLayoutTransform(entry: layoutEntry(.previewLyric)))
            }

            Spacer(minLength: 14)

            trackInfoAndActionRow
                .padding(.bottom, 6)
        }
        .padding(.horizontal, 28)
    }

    /// 曲名 / 歌手 + 红心 / 下载 / 更多操作按钮（QQ 音乐式排布）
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
                        Text("VIP")
                            .font(BeansFont.appFont(9, .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color(red: 0.93, green: 0.25, blue: 0.22), in: Capsule())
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
                    active: isLiked
                ) { onFavorite() }

                if downloadFeatureUnlocked {
                    downloadActionButton
                }

                moreActionsMenu
            }
        }
        .frame(maxWidth: 440)
        .modifier(AppleMusicLayoutTransform(entry: layoutEntry(.title)))
    }

    private var lyricsHeader: some View {
        HStack(spacing: 12) {
            Button {
                BeansHaptics.tap()
                showLyrics = false
            } label: {
                CoverImage(url: song?.coverURL, size: 48, cornerRadius: 10)
                    .shadow(color: .black.opacity(0.26), radius: 9, y: 4)
            }
            .buttonStyle(GlassPressButtonStyle(scale: 0.94))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(song?.name ?? "未在播放")
                        .font(BeansFont.appFont(15, .semibold))
                        .foregroundStyle(primaryColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Text(subtitle)
                    .font(BeansFont.appFont(12, .medium))
                    .foregroundStyle(secondaryColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                compactActionButton(
                    icon: isLiked ? "heart.fill" : "heart",
                    active: isLiked
                ) {
                    onFavorite()
                }
                Menu {
                    Button("查看歌手", action: onViewArtist)
                    Button("查看专辑", action: onViewAlbum)
                    Button("定时关闭", action: onSleepTimer)
                    Button("添加到歌单", action: onAddToLocalPlaylist)
                    Button("播放器设置", action: onPlayerSettings)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(primaryColor.opacity(0.78))
                        .frame(width: 38, height: 38)
                        .contentShape(Rectangle())
                }
            }
        }
    }

    private func playbackControls(bottomInset: CGFloat) -> some View {
        VStack(spacing: 16) {
            ReferenceScrubber()
                .modifier(AppleMusicLayoutTransform(entry: layoutEntry(.progress)))

            if showVolumeControl {
                ReferenceVolumeControl(accent: volumeColor, secondary: secondaryColor)
                    .frame(maxWidth: 440)
                    .modifier(AppleMusicLayoutTransform(entry: layoutEntry(.volume)))
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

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
                .modifier(AppleMusicLayoutTransform(entry: layoutEntry(.previous)))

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
                .modifier(AppleMusicLayoutTransform(entry: layoutEntry(.play)))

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
                .modifier(AppleMusicLayoutTransform(entry: layoutEntry(.next)))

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
            }
            .frame(maxWidth: 440)
            .padding(.bottom, 4)
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, max(16, bottomInset + 6))
        .gesture(commentsGesture)
    }

    private func referenceActionButton(icon: String, active: Bool = false, tint: Color = .white, action: @escaping () -> Void) -> some View {
        Button {
            BeansHaptics.tap()
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(active ? accentColor : primaryColor.opacity(0.78))
                .frame(width: 58, height: 58)
                .background { BeansGlass(shape: Circle(), forceLiquid: true) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
                        ForEach(DownloadQuality.allCases) { quality in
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
                    ForEach(DownloadQuality.allCases) { quality in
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
            .modifier(FixedMenuOrderModifier())
            .accessibilityLabel("下载歌曲")
        }
    }

    private func compactActionButton(icon: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            BeansHaptics.tap()
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(active ? accentColor : primaryColor.opacity(0.78))
                .frame(width: 38, height: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var subtitle: String {
        guard let song else { return "" }
        let parts = [song.artists, song.album].filter { !$0.isEmpty }
        return parts.isEmpty ? "未知歌曲" : parts.joined(separator: " · ")
    }

    private var commentsGesture: some Gesture {
        DragGesture(minimumDistance: 25)
            .onEnded { value in
                guard value.translation.height < -54, abs(value.translation.height) > abs(value.translation.width) else { return }
                BeansHaptics.medium()
                onComments()
            }
    }

    private var primaryColor: Color {
        if primaryHex.hasPrefix("#"), let color = Color(hex: primaryHex) { return color }
        return .white
    }

    private var secondaryColor: Color {
        if secondaryHex.hasPrefix("#"), let color = Color(hex: secondaryHex) { return color }
        return .white.opacity(0.58)
    }

    private var accentColor: Color {
        if accentHex.hasPrefix("#"), let color = Color(hex: accentHex) { return color }
        return Color(red: 1.0, green: 0.28, blue: 0.36)
    }

    private var volumeColor: Color {
        if volumeHex.hasPrefix("#"), let color = Color(hex: volumeHex) { return color }
        return primaryColor
    }
}

/// 封面页底部 2 行实时歌词预览（仅该叶子视图订阅 PlaybackClock，避免封面与背景以 5Hz 重绘）
private struct ReferenceLiveLyricsPreview: View {
    @EnvironmentObject private var clock: PlaybackClock
    let lyrics: [LyricLine]
    let lyricOffset: Double
    let primary: Color
    let secondary: Color
    let onTap: () -> Void

    private var previewLines: [LyricLine] {
        guard !lyrics.isEmpty else { return [] }
        let progress = LyricTiming.effectiveProgress(clock.progress, userOffset: lyricOffset)
        var low = 0
        var high = lyrics.count - 1
        var answer = 0
        while low <= high {
            let mid = (low + high) / 2
            if lyrics[mid].time <= progress {
                answer = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        let start = max(answer - 1, 0)
        let end = min(start + 2, lyrics.count)
        return Array(lyrics[start..<end])
    }

    var body: some View {
        if !previewLines.isEmpty {
            MiniLyricsPreview(lines: previewLines, primary: primary, secondary: secondary, action: onTap)
        }
    }
}

/// 全屏歌词页叶子视图（独立订阅 PlaybackClock，避免切回封面页时继续触发父视图重绘）
private struct ReferenceLyricsPageView: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var clock: PlaybackClock

    let lyrics: [LyricLine]
    let lyricOffset: Double
    let primaryColor: Color
    let secondaryColor: Color
    let onDismissLyrics: () -> Void

    @State private var lyricCenters: [UUID: CGFloat] = [:]
    @State private var focusedLyricID: UUID?
    @State private var previewLyricID: UUID?
    @State private var lyricsViewportHeight: CGFloat = 0
    @State private var isDraggingLyrics = false
    @State private var resumeTask: Task<Void, Never>?
    @AppStorage("beans.lyricTranslation") private var showLyricTranslation = true

    private var currentPlaybackLyricIndex: Int? {
        guard !lyrics.isEmpty else { return nil }
        let progress = LyricTiming.effectiveProgress(clock.progress, userOffset: lyricOffset)
        var low = 0
        var high = lyrics.count - 1
        var answer: Int?
        while low <= high {
            let mid = (low + high) / 2
            if lyrics[mid].time <= progress {
                answer = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return answer
    }

    private var currentPlaybackLyricID: UUID? {
        guard let index = currentPlaybackLyricIndex, lyrics.indices.contains(index) else { return nil }
        return lyrics[index].id
    }

    private var currentVisualLyricID: UUID? {
        if let previewLyricID { return previewLyricID }
        return isDraggingLyrics ? focusedLyricID : currentPlaybackLyricID
    }

    var body: some View {
        VStack(spacing: 0) {
            if lyrics.isEmpty {
                emptyLyricsView
            } else {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 26) {
                            Color.clear.frame(height: max(88, lyricsViewportHeight * 0.30))
                            ForEach(lyrics) { line in
                                lyricLine(line, isFocused: line.id == currentVisualLyricID, proxy: proxy)
                                    .id(line.id)
                                    .background {
                                        GeometryReader { rowGeometry in
                                            Color.clear.preference(
                                                key: ReferenceLyricCenterKey.self,
                                                value: [line.id: rowGeometry.frame(in: .named("referenceLyricsViewport")).midY]
                                            )
                                        }
                                    }
                            }
                            Color.clear.frame(height: max(110, lyricsViewportHeight * 0.34))
                        }
                        .padding(.horizontal, 28)
                    }
                    .coordinateSpace(name: "referenceLyricsViewport")
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .black, location: 0.12),
                                .init(color: .black, location: 0.84),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .background {
                        GeometryReader { viewport in
                            Color.clear
                                .onAppear { lyricsViewportHeight = viewport.size.height }
                                .onChange(of: viewport.size.height) { lyricsViewportHeight = $0 }
                        }
                    }
                    .onPreferenceChange(ReferenceLyricCenterKey.self) { centers in
                        lyricCenters = centers
                        if previewLyricID == nil {
                            updateFocusedLyric(from: centers)
                        }
                    }
                    .simultaneousGesture(lyricsDragGesture(proxy: proxy))
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                            scrollToPlaybackLyric(proxy: proxy, animated: false)
                        }
                    }
                    .onChange(of: currentPlaybackLyricID) { _ in
                        guard !isDraggingLyrics, previewLyricID == nil else { return }
                        scrollToPlaybackLyric(proxy: proxy, animated: true)
                    }
                }
            }
        }
        .onDisappear { resumeTask?.cancel() }
    }

    private var emptyLyricsView: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "quote.bubble")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.white.opacity(0.42))
            Text("暂无歌词")
                .font(BeansFont.appFont(15, .semibold))
                .foregroundStyle(.white.opacity(0.86))
            Text("点击封面区域返回歌曲页面")
                .font(BeansFont.appFont(12))
                .foregroundStyle(.white.opacity(0.46))
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            BeansHaptics.tap()
            onDismissLyrics()
        }
    }

    private func lyricLine(_ line: LyricLine, isFocused: Bool, proxy: ScrollViewProxy) -> some View {
        let showSeekAction = line.id == previewLyricID || (isFocused && isDraggingLyrics && previewLyricID == nil)
        return HStack(alignment: .center, spacing: 10) {
            Button {
                BeansHaptics.tap()
                selectLyricForPreview(line.id, proxy: proxy)
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(line.text.isEmpty ? " " : line.text)
                        .font(BeansFont.appFont(isFocused ? 27 : 23, isFocused ? .bold : .semibold))
                        .foregroundStyle(primaryColor.opacity(isFocused ? 1 : 0.36))
                        .fixedSize(horizontal: false, vertical: true)
                    if showLyricTranslation, let translation = line.translation, !translation.isEmpty {
                        Text(translation)
                            .font(BeansFont.appFont(isFocused ? 16 : 14, .medium))
                            .foregroundStyle(secondaryColor.opacity(isFocused ? 0.82 : 0.42))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .scaleEffect(isFocused ? 1.04 : 0.84, anchor: .leading)
                .blur(radius: isFocused ? 0 : 0.7)
            }
            .buttonStyle(.plain)

            if showSeekAction {
                Button {
                    BeansHaptics.select()
                    resumeTask?.cancel()
                    previewLyricID = nil
                    isDraggingLyrics = false
                    player.seek(to: LyricTiming.seekTime(for: line, userOffset: lyricOffset))
                } label: {
                    HStack(spacing: 5) {
                        Text(beansTimeString(line.time))
                            .font(BeansFont.appFont(11, .semibold, .monospaced))
                            .foregroundStyle(secondaryColor.opacity(0.9))
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(primaryColor)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(primaryColor.opacity(0.14), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.9))
                .transition(.scale(scale: 0.85).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.88), value: isFocused)
        .animation(.easeInOut(duration: 0.2), value: showSeekAction)
    }

    private func selectLyricForPreview(_ id: UUID, proxy: ScrollViewProxy) {
        resumeTask?.cancel()
        previewLyricID = id
        focusedLyricID = id
        isDraggingLyrics = true
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
            proxy.scrollTo(id, anchor: .center)
        }
        schedulePreviewReset(proxy: proxy)
    }

    private func schedulePreviewReset(proxy: ScrollViewProxy) {
        resumeTask?.cancel()
        resumeTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            previewLyricID = nil
            isDraggingLyrics = false
            scrollToPlaybackLyric(proxy: proxy, animated: true)
        }
    }

    private func updateFocusedLyric(from centers: [UUID: CGFloat]) {
        guard lyricsViewportHeight > 0, !centers.isEmpty else { return }
        let center = lyricsViewportHeight / 2
        focusedLyricID = centers.min { abs($0.value - center) < abs($1.value - center) }?.key
    }

    private func scrollToPlaybackLyric(proxy: ScrollViewProxy, animated: Bool) {
        guard let id = currentPlaybackLyricID else { return }
        let action = { proxy.scrollTo(id, anchor: .center) }
        if animated {
            withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.38)) { action() }
        } else {
            action()
        }
    }

    private func lyricsDragGesture(proxy: ScrollViewProxy) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { _ in
                isDraggingLyrics = true
                previewLyricID = nil
                resumeTask?.cancel()
                updateFocusedLyric(from: lyricCenters)
            }
            .onEnded { _ in
                resumeTask?.cancel()
                if let id = focusedLyricID {
                    previewLyricID = id
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
                schedulePreviewReset(proxy: proxy)
            }
    }
}

private struct ReferenceScrubber: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var clock: PlaybackClock
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geometry in
                let total = max(max(clock.duration, player.currentSong?.duration ?? 0), 1)
                let progress = min(max((scrubbing ? scrubValue : clock.progress) / total, 0), 1)
                let width = geometry.size.width

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(0.18))
                        .frame(height: 4)
                    Capsule()
                        .fill(.white.opacity(0.88))
                        .frame(width: width * progress, height: 4)
                    Circle()
                        .fill(.white)
                        .frame(width: scrubbing ? 18 : 12, height: scrubbing ? 18 : 12)
                        .shadow(color: .white.opacity(scrubbing ? 0.55 : 0.28), radius: scrubbing ? 10 : 3)
                        .offset(x: max(0, min(width - (scrubbing ? 18 : 12), width * progress - (scrubbing ? 9 : 6))))
                }
                .frame(height: 30)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if !scrubbing {
                                scrubValue = clock.progress
                                BeansHaptics.medium()
                            }
                            scrubbing = true
                            scrubValue = min(max(value.location.x / max(width, 1), 0), 1) * total
                        }
                        .onEnded { _ in
                            player.seek(to: scrubValue)
                            scrubbing = false
                            BeansHaptics.tap()
                        }
                )
                .overlay(alignment: .topLeading) {
                    if scrubbing {
                        Text(beansTimeString(scrubValue))
                            .font(BeansFont.appFont(11, .semibold, .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(.black.opacity(0.44), in: Capsule())
                            .offset(x: max(0, min(width - 62, width * progress - 31)), y: -28)
                            .transition(.scale(scale: 0.92).combined(with: .opacity))
                    }
                }
            }
            .frame(height: 30)

            HStack {
                Text(beansTimeString(scrubbing ? scrubValue : clock.progress))
                Spacer()
                Text(beansTimeString(max(clock.duration, player.currentSong?.duration ?? 0)))
            }
            .font(BeansFont.appFont(11, .regular, .monospaced))
            .foregroundStyle(.white.opacity(0.52))
        }
        .frame(maxWidth: 420)
        .animation(.spring(response: 0.24, dampingFraction: 0.82), value: scrubbing)
    }
}

private struct ReferenceVolumeControl: View {
    let accent: Color
    let secondary: Color

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(secondary.opacity(0.84))
            ReferenceSystemVolumeView(accent: accent, secondary: secondary)
                .frame(height: 32)
            Image(systemName: "speaker.wave.2.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(secondary.opacity(0.84))
        }
        .frame(height: 34)
    }
}

private struct ReferenceSystemVolumeView: UIViewRepresentable {
    let accent: Color
    let secondary: Color

    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: .zero)
        styleVolumeSlider(in: view)
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {
        styleVolumeSlider(in: uiView)
    }

    private func styleVolumeSlider(in view: MPVolumeView) {
        let applyStyle = {
            let sliders = allSubviews(in: view).compactMap { $0 as? UISlider }
            sliders.forEach { slider in
                slider.minimumTrackTintColor = UIColor(accent.opacity(0.88))
                slider.maximumTrackTintColor = UIColor(secondary.opacity(0.32))
                slider.thumbTintColor = UIColor(accent)
            }
        }

        // MPVolumeView creates its internal slider during layout, so apply the tint once more after it settles.
        applyStyle()
        DispatchQueue.main.async {
            applyStyle()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                applyStyle()
            }
        }
    }

    private func allSubviews(in view: UIView) -> [UIView] {
        view.subviews + view.subviews.flatMap { allSubviews(in: $0) }
    }
}

private struct MiniLyricsPreview: View {
    let lines: [LyricLine]
    let primary: Color
    let secondary: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                if lines.isEmpty {
                    Text("暂无歌词")
                        .font(BeansFont.appFont(15, .semibold))
                        .foregroundStyle(secondary.opacity(0.54))
                } else {
                    ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                        Text(line.text.isEmpty ? " " : line.text)
                            .font(BeansFont.appFont(index == 1 ? 17 : 15, index == 1 ? .semibold : .medium))
                            .foregroundStyle((index == 1 ? primary : secondary).opacity(index == 1 ? 0.86 : 0.5))
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                    }
                }
            }
            .frame(maxWidth: 420, minHeight: 92)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct FixedMenuOrderModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.menuOrder(.fixed)
        } else {
            content
        }
    }
}
