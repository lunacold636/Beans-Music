import SwiftUI

private struct BeansSongContextActionKey: EnvironmentKey {
    static let defaultValue: (SongContextSheet) -> Void = { _ in }
}

extension EnvironmentValues {
    var beansSongContextAction: (SongContextSheet) -> Void {
        get { self[BeansSongContextActionKey.self] }
        set { self[BeansSongContextActionKey.self] = newValue }
    }
}

/// 通用歌曲列表行基础组件（纯展示与点击/长按事件分发，弹窗业务位于 Features/Shared）。
struct SongCell: View {
    @EnvironmentObject private var highlight: PlaybackHighlightState
    @Environment(\.beansSongContextAction) private var presentContextSheet
    @AppStorage(AppSettings.Key.showSongVIPBadge) private var showSongVIPBadge = true

    let song: Song
    var showCover = true
    /// 玻璃行模式：为行添加清透液态玻璃底（二级列表页统一风格用）
    var glassRow = false
    /// 需要整体玻璃容器时，单行保持纯净背景
    var suppressNativeCleanRowGlass = false
    var onEnterMultiSelect: (() -> Void)? = nil
    var playbackContext: [Song] = []
    var playbackIndex: Int?
    var onTap: (() -> Void)?

    private var isCurrent: Bool {
        highlight.currentSongKey == song.identityKey
    }

    private var rowContent: some View {
        HStack(spacing: 12) {
            if showCover {
                CoverImage(url: song.coverURL, size: 42, cornerRadius: 9)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(song.name)
                        .font(BeansFont.appFont(15, isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? Color.beansAmber : Color.beansLabel)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    if showSongVIPBadge, song.isVIP {
                        VIPBadgeView(text: "VIP")
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                Text(song.artists.isEmpty ? song.album : song.artists)
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            if isCurrent && highlight.isPlaying {
                NowPlayingIndicator()
            } else {
                Text(song.formattedDuration)
                    .font(BeansFont.appFont(12, .regular, .monospaced))
                    .foregroundStyle(Color.beansComment)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityAddTraits(.isButton)
        .onTapGesture {
            onTap?()
        }
        .contextMenu {
            SongContextMenuContent(
                song: song,
                showPlayNow: !isCurrent,
                onPlayNow: {
                    guard let player = PlayerManager.active else { return }
                    if let playbackIndex, !playbackContext.isEmpty {
                        player.play(songs: playbackContext, startAt: playbackIndex)
                    } else if let index = player.queue.firstIndex(where: { $0.matches(song) }) {
                        player.playQueueIndex(index)
                    } else {
                        player.play(songs: [song], startAt: 0)
                    }
                },
                onAddToPlaylist: { presentContextSheet(.addToPlaylist(song)) },
                onShowInfo: { presentContextSheet(.info(song)) },
                onEnterMultiSelect: onEnterMultiSelect
            )
        }
    }

    var body: some View {
        Group {
            if glassRow || !suppressNativeCleanRowGlass {
                rowContent
                    .padding(.horizontal, 10)
                    // 列表行用平面矩形底色（不带圆角蒙版），避免每行一个圆角遮罩层导致长列表滚动掉帧。
                    .background(Color(UIColor.secondarySystemBackground))
            } else {
                rowContent
            }
        }
    }
}
