import SwiftUI

struct MiniPlayerView: View {
    enum Presentation {
        case dock
        case accessory

        var showsCardSurface: Bool { self == .dock }
    }

    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var player: PlayerManager
    @Binding var showPlayer: Bool
    var presentation: Presentation = .dock
    var transitionNamespace: Namespace.ID?
    @State private var suppressTapAfterSwipe = false
    @State private var swipeResetWorkItem: DispatchWorkItem?
    @AppStorage("beans.showSongVIPBadge") private var showSongVIPBadge = true

    private var coverSize: CGFloat { 40 }
    private var controlSize: CGFloat { 36 }
    private var containerRadius: CGFloat { 18 }
    private var verticalPadding: CGFloat { 6 }

    var body: some View {
        let _ = theme.accent
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color.beansHighlight.opacity(0.32),
                                    Color.beansHighlight.opacity(0.08),
                                    .clear
                                ],
                                center: .center,
                                startRadius: 8,
                                endRadius: 26
                            )
                        )
                        .frame(width: 52, height: 52)
                    CoverImage(url: player.currentSong?.coverURL, size: coverSize, cornerRadius: 9)
                }
                .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(player.currentSong?.name ?? "")
                            .font(BeansFont.appFont(14, .semibold))
                            .foregroundStyle(Color.beansLabel)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if showSongVIPBadge, player.currentSong?.isVIP == true {
                            Text("VIP")
                                .font(BeansFont.appFont(8, .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(Color(red: 0.93, green: 0.25, blue: 0.22)))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    MiniPlayerSubtitle(text: player.currentSong?.artists ?? "")
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 4)
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(player.currentSong.map { "正在播放 \($0.name)，点击展开播放器" } ?? "展开播放器")
            .onTapGesture {
                guard !suppressTapAfterSwipe else { return }
                BeansHaptics.tap()
                showPlayer = true
            }
            .gesture(
                DragGesture(minimumDistance: 18)
                    .onEnded { value in
                        let dx = value.translation.width
                        let dy = value.translation.height
                        // 只在明显横向滑动时切歌；拖动过程不移动/重绘胶囊，杜绝文案滞后与压封面。
                        guard abs(dx) > 40, abs(dx) > abs(dy) * 1.3 else { return }
                        suppressTapAfterSwipe = true
                        swipeResetWorkItem?.cancel()
                        BeansHaptics.medium()
                        if dx < 0 {
                            player.next()
                        } else {
                            player.previous()
                        }
                        let resetItem = DispatchWorkItem {
                            suppressTapAfterSwipe = false
                        }
                        swipeResetWorkItem = resetItem
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: resetItem)
                    }
            )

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
            .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .padding(.vertical, verticalPadding)
        .frame(minHeight: 54)
        .background {
            if presentation.showsCardSurface {
                BeansGlass(
                    shape: RoundedRectangle(cornerRadius: containerRadius, style: .continuous),
                    forceLiquid: false
                )
                .overlay {
                    // 半透明底色兜底：避免胶囊过于通透导致下方文字透上来、影响可读性。
                    RoundedRectangle(cornerRadius: containerRadius, style: .continuous)
                        .fill(Color(UIColor.systemBackground).opacity(0.55))
                }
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
        .transitionSource(in: transitionNamespace)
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

/// 迷你播放器第二行文案：固定显示歌手名。
/// 不做随播放进度刷新的实时歌词，避免播放期间底部安全区被定时器刷新、打断列表滚动惯性。
private struct MiniPlayerSubtitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(BeansFont.appFont(11.5))
            .foregroundStyle(Color.beansComment)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 15)
    }
}

