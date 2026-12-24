import SwiftUI

private struct ReferenceLyricCenterKey: PreferenceKey {
    static var defaultValue: [UUID: CGFloat] = [:]

    static func reduce(value: inout [UUID: CGFloat], nextValue: () -> [UUID: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

struct ReferencePlaybackView: View {
    @EnvironmentObject private var theme: ThemeStore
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
    let onDownloadQuality: (DownloadQuality) -> Void
    let onDeleteDownloaded: (DownloadedSong) -> Void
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
                onSleepTimer()
            } label: {
                Label("定时关闭", systemImage: "moon.zzz")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(primaryColor.opacity(0.84))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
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
        .gesture(commentsGesture)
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
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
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
        .white
    }

    private var secondaryColor: Color {
        .white.opacity(0.58)
    }

    private var accentColor: Color {
        _ = theme.accent
        return Color.beansHighlight
    }
}
/// 非发布引用容器：保存歌词行位置而不触发 SwiftUI 每帧重绘
private final class LyricCentersBox {
    var centers: [UUID: CGFloat] = [:]
    var lastFocusUpdateAt: TimeInterval = 0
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

    @State private var centersBox = LyricCentersBox()
    @State private var focusedLyricID: UUID?
    @State private var previewLyricID: UUID?
    @State private var lyricsViewportHeight: CGFloat = 0
    @State private var isDraggingLyrics = false
    @State private var resumeTask: Task<Void, Never>?
    @State private var scrollSettleTask: Task<Void, Never>?
    @State private var initialScrollTask: Task<Void, Never>?
    @AppStorage(AppSettings.Key.lyricTranslation) private var showLyricTranslation = true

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
                        LazyVStack(alignment: .leading, spacing: 21) {
                            Color.clear.frame(height: max(88, lyricsViewportHeight * 0.30))
                            ForEach(lyrics) { line in
                                lyricLine(line, isFocused: line.id == currentVisualLyricID, proxy: proxy)
                                    .id(line.id)
                                    .background {
                                        if isDraggingLyrics {
                                            GeometryReader { rowGeometry in
                                                Color.clear.preference(
                                                    key: ReferenceLyricCenterKey.self,
                                                    value: [line.id: rowGeometry.frame(in: .named("referenceLyricsViewport")).midY]
                                                )
                                            }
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
                        centersBox.centers = centers
                        if isDraggingLyrics, previewLyricID == nil {
                            let now = ProcessInfo.processInfo.systemUptime
                            if now - centersBox.lastFocusUpdateAt >= 0.08 {
                                centersBox.lastFocusUpdateAt = now
                                updateFocusedLyric(from: centers)
                            }
                            scheduleScrollSettle(proxy: proxy)
                        }
                    }
                    .simultaneousGesture(lyricsDragGesture(proxy: proxy))
                    .onAppear {
                        initialScrollTask?.cancel()
                        initialScrollTask = Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 60_000_000)
                            guard !Task.isCancelled else { return }
                            scrollToPlaybackLyric(proxy: proxy, animated: false)
                        }
                    }
                    .onChange(of: lyrics) { _ in
                        resumeTask?.cancel()
                        scrollSettleTask?.cancel()
                        previewLyricID = nil
                        focusedLyricID = nil
                        isDraggingLyrics = false
                        centersBox.centers = [:]
                        scrollToPlaybackLyric(proxy: proxy, animated: false)
                    }
                    .onChange(of: currentPlaybackLyricID) { _ in
                        guard !isDraggingLyrics, previewLyricID == nil else { return }
                        scrollToPlaybackLyric(proxy: proxy, animated: true)
                    }
                }
            }
        }
        .onDisappear {
            resumeTask?.cancel()
            scrollSettleTask?.cancel()
            initialScrollTask?.cancel()
            initialScrollTask = nil
        }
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
            Text("轻点屏幕返回封面页")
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
        return Button {
            BeansHaptics.tap()
            selectLyricForPreview(line.id, proxy: proxy)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(line.text.isEmpty ? " " : line.text)
                    .font(BeansFont.appFont(22, .bold))
                    .foregroundStyle(primaryColor.opacity(isFocused ? 1 : 0.36))
                    .fixedSize(horizontal: false, vertical: true)
                if showLyricTranslation, let translation = line.translation, !translation.isEmpty {
                    Text(translation)
                        .font(BeansFont.appFont(14, .medium))
                        .foregroundStyle(secondaryColor.opacity(isFocused ? 0.82 : 0.42))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .scaleEffect(isFocused ? 1.0 : 0.94, anchor: .leading)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            // 悬浮覆盖在行尾右侧，不参与 HStack 宽度分配，确保手动拖动/点选预览时歌词绝不重新折行
            if showSeekAction {
                Button {
                    BeansHaptics.select()
                    resumeTask?.cancel()
                    previewLyricID = nil
                    isDraggingLyrics = false
                    player.seek(to: LyricTiming.seekTime(for: line, userOffset: lyricOffset))
                } label: {
                    HStack(spacing: 4) {
                        Text(beansTimeString(LyricTiming.seekTime(for: line, userOffset: lyricOffset)))
                            .font(BeansFont.appFont(11, .semibold, .monospaced))
                            .foregroundStyle(primaryColor.opacity(0.92))
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(primaryColor)
                    }
                    .padding(.leading, 9)
                    .padding(.trailing, 6)
                    .padding(.vertical, 5)
                    .background {
                        Capsule()
                            .fill(Color.black.opacity(0.52))
                            .overlay {
                                Capsule()
                                    .strokeBorder(.white.opacity(0.18), lineWidth: 0.7)
                            }
                    }
                    .shadow(color: .black.opacity(0.28), radius: 8, y: 2)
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
        let closest = centers.min { abs($0.value - center) < abs($1.value - center) }?.key
        if focusedLyricID != closest {
            focusedLyricID = closest
        }
    }

    private func scheduleScrollSettle(proxy: ScrollViewProxy) {
        scrollSettleTask?.cancel()
        scrollSettleTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard !Task.isCancelled, isDraggingLyrics else { return }
            updateFocusedLyric(from: centersBox.centers)
            if let id = focusedLyricID {
                previewLyricID = id
            }
            schedulePreviewReset(proxy: proxy)
        }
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
                if !isDraggingLyrics {
                    isDraggingLyrics = true
                }
                previewLyricID = nil
                resumeTask?.cancel()
                scrollSettleTask?.cancel()
                updateFocusedLyric(from: centersBox.centers)
            }
            .onEnded { _ in
                // 不在松手瞬间强制 scrollTo，保留 UIKit 惯性减速，待滚动静止后自动进入预览并定时回位。
                scheduleScrollSettle(proxy: proxy)
            }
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

private struct ReferenceScrubber: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var clock: PlaybackClock
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geometry in
                let rawDuration = max(clock.duration, player.currentSong?.duration ?? 0)
                let canScrub = player.currentSong != nil && rawDuration.isFinite && rawDuration > 0
                let total = max(rawDuration.isFinite ? rawDuration : 1, 1)
                let displayProgress = scrubbing ? scrubValue : clock.progress
                let progress = canScrub ? min(max(displayProgress / total, 0), 1) : 0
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
                            guard canScrub else { return }
                            if !scrubbing {
                                BeansHaptics.medium()
                            }
                            scrubbing = true
                            scrubValue = min(max(value.location.x / max(width, 1), 0), 1) * total
                        }
                        .onEnded { _ in
                            guard canScrub, scrubbing else {
                                scrubbing = false
                                return
                            }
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

            let rawTotal = max(clock.duration, player.currentSong?.duration ?? 0)
            let total = rawTotal.isFinite && rawTotal > 0 ? rawTotal : 0
            let displayedProgress = scrubbing ? scrubValue : clock.progress
            HStack {
                Text(beansTimeString(displayedProgress))
                Spacer()
                Text(beansTimeString(total))
            }
            .font(BeansFont.appFont(11, .regular, .monospaced))
            .foregroundStyle(.white.opacity(0.52))
        }
        .frame(maxWidth: 420)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(beansTimeString(scrubbing ? scrubValue : clock.progress)) / \(beansTimeString(max(clock.duration, player.currentSong?.duration ?? 0)))")
        .accessibilityAdjustableAction { direction in
            let total = max(clock.duration, player.currentSong?.duration ?? 0)
            guard player.currentSong != nil, total.isFinite, total > 0 else { return }
            let delta: Double = direction == .increment ? 10 : -10
            let target = min(max(clock.progress + delta, 0), total)
            player.seek(to: target)
        }
        .animation(.spring(response: 0.24, dampingFraction: 0.82), value: scrubbing)
        .onChange(of: player.currentSong?.identityKey) { _ in
            scrubbing = false
        }
    }
}
