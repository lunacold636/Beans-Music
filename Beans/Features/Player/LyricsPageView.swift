import SwiftUI

struct ReferenceLyricCenterKey: PreferenceKey {
    static var defaultValue: [UUID: CGFloat] = [:]

    static func reduce(value: inout [UUID: CGFloat], nextValue: () -> [UUID: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

/// 非发布引用容器：保存歌词行位置而不触发 SwiftUI 每帧重绘
private final class LyricCentersBox {
    var centers: [UUID: CGFloat] = [:]
    var lastFocusUpdateAt: TimeInterval = 0
}

/// 全屏歌词页叶子视图（独立订阅 PlaybackClock，避免切回封面页时继续触发父视图重绘）
struct ReferenceLyricsPageView: View {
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
                                .onChange(of: viewport.size.height) { _, newHeight in lyricsViewportHeight = newHeight }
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
                    .onChange(of: lyrics) {
                        resumeTask?.cancel()
                        scrollSettleTask?.cancel()
                        previewLyricID = nil
                        focusedLyricID = nil
                        isDraggingLyrics = false
                        centersBox.centers = [:]
                        scrollToPlaybackLyric(proxy: proxy, animated: false)
                    }
                    .onChange(of: currentPlaybackLyricID) {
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

