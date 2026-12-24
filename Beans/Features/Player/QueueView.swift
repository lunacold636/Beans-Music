import SwiftUI

private struct QueueSongRow: Identifiable {
    let id: String
    let index: Int
    let song: Song
}

struct QueueView: View {
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var player: PlayerManager
    @State private var activeContextSheet: SongContextSheet?
    @State private var confirmClearQueue = false

    private var queueRows: [QueueSongRow] {
        var counts: [String: Int] = [:]
        counts.reserveCapacity(player.queue.count)
        return player.queue.enumerated().map { index, song in
            let key = song.identityKey
            let occ = counts[key, default: 0]
            counts[key] = occ + 1
            return QueueSongRow(id: "\(key)#\(occ)", index: index, song: song)
        }
    }

    var body: some View {
        let _ = theme.accent
        NavigationStack {
            ZStack {
                GlassBackdrop()
                if player.queue.isEmpty {
                    EmptyStateView(icon: "music.note.list", text: "播放队列为空")
                } else {
                    List {
                        Section(String(format: NSLocalizedString("接下来 (%d 首)", comment: ""), player.queue.count)) {
                            ForEach(queueRows) { item in
                                row(item.song, index: item.index)
                                    .listRowInsets(EdgeInsets(top: 3, leading: 16, bottom: 3, trailing: 16))
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                                    .deleteDisabled(player.queue.count <= 1)
                            }
                            .onDelete { offsets in
                                let indices = offsets.map { $0 }
                                for index in indices.sorted(by: >) where player.queue.indices.contains(index) {
                                    player.removeFromQueue(at: index)
                                }
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .listStyle(.plain)
                }
            }
            .beansSongContextSheet($activeContextSheet)
            .beansToastOverlay()
            .navigationTitle("播放队列")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if !player.queue.isEmpty {
                        Menu {
                            Button(role: .destructive) {
                                BeansHaptics.tap()
                                confirmClearQueue = true
                            } label: {
                                Label("清空队列", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel("队列操作")
                    }
                }
            }
            .confirmationDialog("确定清空整个播放队列吗？", isPresented: $confirmClearQueue, titleVisibility: .visible) {
                Button("清空队列", role: .destructive) {
                    player.clearQueue()
                    BeansHaptics.success()
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    @ViewBuilder
    private func row(_ song: Song, index: Int) -> some View {
        let isCurrent = index == player.currentIndex
        HStack(spacing: 12) {
            CoverImage(url: song.coverURL, size: 42, cornerRadius: 9)
            VStack(alignment: .leading, spacing: 3) {
                Text(song.name)
                    .font(BeansFont.appFont(15, isCurrent ? .semibold : .regular))
                    .foregroundStyle(isCurrent ? Color.beansAmber : Color.beansLabel)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                Text(song.artists)
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            if isCurrent {
                if player.isPlaying {
                    NowPlayingIndicator()
                } else {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.beansAmber)
                }
            } else {
                Text(song.formattedDuration)
                    .font(BeansFont.appFont(12, .regular, .monospaced))
                    .foregroundStyle(Color.beansComment)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .background {
                        BeansGlass(shape: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .onTapGesture {
            if player.queue.indices.contains(index) {
                player.playQueueIndex(index)
            }
        }
        .contextMenu {
            SongContextMenuContent(
                song: song,
                showPlayNow: !isCurrent,
                onPlayNow: {
                    if player.queue.indices.contains(index) {
                        player.playQueueIndex(index)
                    }
                },
                onAddToPlaylist: { activeContextSheet = .addToPlaylist(song) },
                onShowInfo: { activeContextSheet = .info(song) }
            )
        }
    }
}
