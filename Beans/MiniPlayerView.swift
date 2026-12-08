import SwiftUI

struct MiniPlayerView: View {
    enum Presentation {
        case dock
        case accessory

        var showsCardSurface: Bool { self == .dock }
    }

    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var clock: PlaybackClock
    @Binding var showPlayer: Bool
    var presentation: Presentation = .dock
    var transitionNamespace: Namespace.ID?
    @State private var miniLyrics: [LyricLine] = []
    @State private var swipeOffset: CGFloat = 0
    @State private var suppressTapAfterSwipe = false
    @AppStorage("beans.lyricOffset") private var lyricOffset = 0.0
    @AppStorage("beans.uiStyle") private var uiStyleRaw = BeansUIStyle.nativeClean.rawValue
    @AppStorage("beans.showSongVIPBadge") private var showSongVIPBadge = true

    private var coverSize: CGFloat { 44 }
    private var controlSize: CGFloat { 38 }
    private var containerRadius: CGFloat { 22 }
    private var verticalPadding: CGFloat { 8 }

    private var currentLyricLine: LyricLine? {
        guard !miniLyrics.isEmpty else { return nil }
        var low = 0
        var high = miniLyrics.count - 1
        var answer: LyricLine?
        while low <= high {
            let mid = (low + high) / 2
            if miniLyrics[mid].time <= LyricTiming.effectiveProgress(clock.progress, userOffset: lyricOffset) {
                answer = miniLyrics[mid]
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return answer
    }

    var body: some View {
        let _ = theme.accent
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(theme.accent.highlight.opacity(0.32))
                        .frame(width: 48, height: 48)
                        .blur(radius: 9)
                    CoverImage(url: player.currentSong?.coverURL, size: coverSize, cornerRadius: 9)
                }
                .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(player.currentSong?.name ?? "")
                            .font(BeansFont.appFont(14, .semibold))
                            .foregroundStyle(Color.beansLabel)
                            .lineLimit(1)
                        if showSongVIPBadge, player.currentSong?.isVIP == true {
                            Text("VIP")
                                .font(BeansFont.appFont(8, .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(Color(red: 0.93, green: 0.25, blue: 0.22)))
                        }
                    }
                    Text(currentLyricLine?.text ?? player.currentSong?.artists ?? "")
                        .font(BeansFont.appFont(11.5))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .animation(.easeInOut(duration: 0.25), value: currentLyricLine?.text)
                }
                Spacer(minLength: 4)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard !suppressTapAfterSwipe else { return }
                BeansHaptics.tap()
                showPlayer = true
            }

            Button {
                BeansHaptics.tap()
                player.togglePlayPause()
            } label: {
                PlayPauseMorphIcon(isPlaying: player.isPlaying, size: 18)
                    .foregroundStyle(Color.beansLabel)
                    .frame(width: controlSize, height: controlSize)
                    .contentShape(Circle())
            }
            .buttonStyle(GlassPressButtonStyle())
        }
        .padding(.leading, 12)
        .padding(.trailing, 10)
        .padding(.vertical, verticalPadding)
        .frame(minHeight: 60)
        .offset(x: swipeOffset)
        .background {
            if presentation.showsCardSurface {
                BeansGlass(
                    shape: RoundedRectangle(cornerRadius: containerRadius, style: .continuous),
                    forceLiquid: false
                )
                .overlay {
                    LinearGradient(
                        colors: [.white.opacity(0.25), .clear, .white.opacity(0.05)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                }
                .overlay {
                    RoundedRectangle(cornerRadius: containerRadius, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(0.45), .white.opacity(0.08)],
                                startPoint: .top, endPoint: .bottom
                            ),
                            lineWidth: 0.8
                        )
                }
            } else {
                RoundedRectangle(cornerRadius: containerRadius, style: .continuous)
                    .fill(.clear)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: containerRadius, style: .continuous))
        .shadow(color: presentation.showsCardSurface ? .black.opacity(0.16) : .clear, radius: 12, y: 6)
        .scaleEffect(showPlayer ? 0.985 : 1)
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: showPlayer)
        .highPriorityGesture(
            DragGesture(minimumDistance: 14)
                .onChanged { value in
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    suppressTapAfterSwipe = true
                    swipeOffset = max(-36, min(36, value.translation.width * 0.35))
                }
                .onEnded { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                        swipeOffset = 0
                    }
                    if abs(dx) > 36, abs(dx) > abs(dy) * 1.15 {
                        suppressTapAfterSwipe = true
                        BeansHaptics.medium()
                        if dx < 0 {
                            player.next()
                        } else {
                            player.previous()
                        }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                        suppressTapAfterSwipe = false
                    }
                }
        )
        .transitionSource(in: transitionNamespace)
        .padding(.horizontal, presentation.showsCardSurface ? 12 : 0)
        .task(id: player.currentSong?.identityKey) {
            await loadMiniLyrics()
        }
    }

    private func loadMiniLyrics() async {
        miniLyrics = []
        guard let song = player.currentSong else { return }
        let identity = song.identityKey
        var raw: String?
        if let mid = song.qqMid {
            raw = try? await QQMusicAPI.shared.lyric(songmid: mid)
        }
        guard player.currentSong?.identityKey == identity, let raw else { return }
        miniLyrics = LyricParser.parse(raw)
    }
}

enum BeansNowPlayingTransitionID {
    static let surface = "beans.nowPlaying.surface"
}

private extension View {
    @ViewBuilder
    func transitionSource(in namespace: Namespace.ID?) -> some View {
        if #available(iOS 18.0, *), let namespace {
            self.matchedTransitionSource(id: BeansNowPlayingTransitionID.surface, in: namespace)
        } else {
            self
        }
    }
}
