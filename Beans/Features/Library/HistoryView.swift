import SwiftUI

struct HistoryView: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var theme: ThemeStore
    @State private var activeContextSheet: SongContextSheet?
    @State private var confirmClearHistory = false

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop()
                if player.history.isEmpty {
                    EmptyStateView(icon: "clock.arrow.circlepath", text: "暂无播放历史")
                } else {
                    List {
                        ForEach(Array(player.history.enumerated()), id: \.element.identityKey) { index, song in
                            SongCell(song: song, playbackContext: player.history, playbackIndex: index) {
                                player.play(songs: player.history, startAt: index)
                            }
                            .listRowInsets(EdgeInsets(top: 3, leading: 16, bottom: 3, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                        }
                        .onDelete { offsets in
                            player.removeHistory(at: offsets)
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .listStyle(.plain)
                }
            }
            .beansSongContextSheet($activeContextSheet)
            .beansToastOverlay()
            .navigationTitle("最近播放")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if !player.history.isEmpty {
                        Button("清空", role: .destructive) {
                            BeansHaptics.tap()
                            confirmClearHistory = true
                        }
                    }
                }
            }
            .confirmationDialog("确定清空全部播放历史吗？", isPresented: $confirmClearHistory, titleVisibility: .visible) {
                Button("清空历史", role: .destructive) {
                    player.clearHistory()
                    BeansHaptics.success()
                    ToastCenter.shared.show("已清空播放历史")
                }
                Button("取消", role: .cancel) {}
            }
        }
    }
}
