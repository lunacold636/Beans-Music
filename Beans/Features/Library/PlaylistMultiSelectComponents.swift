import SwiftUI

// MARK: - 多选行与底部批量操作栏

struct PlaylistSelectableSongRow: View {
    @AppStorage(AppSettings.Key.showSongVIPBadge) private var showSongVIPBadge = true

    let song: Song
    let isSelected: Bool
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.beansAmber : Color.beansComment.opacity(0.6))
                    .frame(width: 26, height: 26)

                CoverImage(url: song.coverURL, size: 42, cornerRadius: 9)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(song.name)
                            .font(BeansFont.appFont(15, .regular))
                            .foregroundStyle(Color.beansLabel)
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

                Text(song.formattedDuration)
                    .font(BeansFont.appFont(12, .regular, .monospaced))
                    .foregroundStyle(Color.beansComment)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            .padding(.horizontal, 10)
            .background(isSelected ? Color.beansAmber.opacity(0.10) : Color(UIColor.secondarySystemBackground))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

struct PlaylistMultiSelectActionBar: View {
    @Environment(\.colorScheme) private var colorScheme

    let selectedCount: Int
    let canRemoveCloudSongs: Bool
    let removeTitle: String
    let isBusy: Bool
    let onPlayNext: () -> Void
    let onAddToPlaylist: () -> Void
    let onDownload: () -> Void
    let onRemove: () -> Void

    private var isDisabled: Bool {
        selectedCount == 0 || isBusy
    }

    var body: some View {
        HStack(spacing: 0) {
            actionItem(
                title: "下一首播放",
                icon: "text.line.first.and.arrowtriangle.forward",
                tint: Color.beansLabel,
                action: onPlayNext
            )
            actionItem(
                title: "加到歌单",
                icon: "text.badge.plus",
                tint: Color.beansLabel,
                action: onAddToPlaylist
            )
            actionItem(
                title: "下载",
                icon: "arrow.down.circle",
                tint: Color.beansLabel,
                action: onDownload
            )
            if canRemoveCloudSongs {
                actionItem(
                    title: removeTitle,
                    icon: "trash",
                    tint: .red,
                    action: onRemove
                )
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 58)
        .overlay {
            if isBusy {
                ProgressView()
                    .tint(Color.beansAmber)
            }
        }
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08))
                .frame(height: 0.5)
        }
        .background(.bar, ignoresSafeAreaEdges: .bottom)
    }

    private func actionItem(
        title: String,
        icon: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .medium))
                Text(title)
                    .font(BeansFont.appFont(10.5, .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(tint)
            .opacity(isDisabled ? 0.35 : 1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }
}
