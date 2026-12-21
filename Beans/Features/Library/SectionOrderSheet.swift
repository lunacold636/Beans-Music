import SwiftUI

/// 板块排序编辑器：List 常驻编辑模式，拖动调整上下位置
struct SectionOrderSheet: View {
    let title: String
    let sections: [String]
    @Binding var order: [String]
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let _ = theme.accent
        listView
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .onAppear {
            var merged = order
            for name in sections where !merged.contains(name) { merged.append(name) }
            merged = merged.filter { sections.contains($0) }
            if merged != order { order = merged }
        }
    }

    private var listView: some View {
        NavigationStack {
            List {
                Section("页面板块") {
                    ForEach(order, id: \.self) { name in
                        HStack(spacing: 12) {
                            Image(systemName: "line.3.horizontal")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Color.beansComment.opacity(0.55))
                            Text(name)
                                .font(BeansFont.appFont(15))
                                .foregroundStyle(Color.beansLabel)
                        }
                        .padding(.vertical, 4)
                        .listRowBackground(Color.clear)
                    }
                    .onMove { from, to in
                        withAnimation(.default) {
                            order.move(fromOffsets: from, toOffset: to)
                        }
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background {
                GlassBackdrop()
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("恢复默认") {
                        withAnimation(.default) {
                            order = sections
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
