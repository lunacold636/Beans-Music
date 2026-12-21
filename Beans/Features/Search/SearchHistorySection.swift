import SwiftUI

// MARK: - 搜索历史（顶部胶囊列表）
struct SearchHistorySection: View {
    @ObservedObject var store = SearchHistoryStore.shared
    let onSelect: (String) -> Void
    @State private var confirmClear = false

    var body: some View {
        if store.history.isEmpty {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("历史搜索")
                        .font(BeansFont.appFont(15, .bold))
                        .foregroundStyle(Color.beansLabel)
                    Spacer()
                    Button {
                        BeansHaptics.tap()
                        confirmClear = true
                    } label: {
                        Label("清空", systemImage: "trash")
                            .font(BeansFont.appFont(12, .medium))
                            .foregroundStyle(Color.beansComment)
                    }
                    .buttonStyle(.plain)
                }
                FlowLayout(spacing: 8) {
                    ForEach(store.history, id: \.self) { word in
                        historyChip(word)
                    }
                }
            }
            .confirmationDialog("确定清空全部搜索历史吗？", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("清空历史", role: .destructive) {
                    store.clear()
                    BeansHaptics.success()
                    ToastCenter.shared.show("已清空搜索历史")
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private func historyChip(_ word: String) -> some View {
        HStack(spacing: 6) {
            Button {
                BeansHaptics.tap()
                onSelect(word)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 10, weight: .medium))
                    Text(word)
                        .font(BeansFont.appFont(13, .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(Color.beansLabel)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background {
                    BeansGlass(shape: Capsule())
                }
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            Button {
                BeansHaptics.tap()
                store.remove(word)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.beansComment.opacity(0.8))
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.beansGlassFill))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .frame(width: 24, height: 28)
            .buttonStyle(.plain)
            .accessibilityLabel("删除搜索记录\(word)")
        }
    }
}
