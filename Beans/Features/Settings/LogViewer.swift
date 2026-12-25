import SwiftUI
import UIKit

private extension BeansLogLevel {
    var tint: Color {
        switch self {
        case .debug: return .secondary
        case .info: return .blue
        case .warn: return .orange
        case .error: return .red
        }
    }
}

/// 日志查看器：展示内存日志（可按级别筛选）或导入的日志文件原文
struct LogViewerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let importedText: String?

    @State private var filter: BeansLogLevel? = nil
    @State private var shareFile: ShareFileItem?
    @State private var exportedTempURL: URL?

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop()
                VStack(spacing: 0) {
                    if let importedText {
                        ImportedLogContentView(text: importedText)
                    } else {
                        LiveLogContentView(filter: $filter)
                    }
                }
            }
            .navigationTitle(importedText == nil ? "日志" : "导入的日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button {
                            if let importedText {
                                UIPasteboard.general.string = importedText
                            } else {
                                UIPasteboard.general.string = BeansLogger.shared.text(filteredBy: filter)
                            }
                            ToastCenter.shared.show("日志已复制")
                        } label: {
                            Label("复制当前日志", systemImage: "doc.on.doc")
                        }
                        if importedText == nil {
                            Button {
                                let currentFilter = filter
                                Task {
                                    let url = await BeansLogger.shared.exportLogURLAsync(filter: currentFilter)
                                    await MainActor.run {
                                        if let old = exportedTempURL, old != url {
                                            try? FileManager.default.removeItem(at: old)
                                        }
                                        exportedTempURL = url
                                        shareFile = ShareFileItem(url: url)
                                    }
                                }
                            } label: {
                                Label("导出日志", systemImage: "square.and.arrow.up")
                            }
                        }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("导出或复制日志")
                }
            }
        }
        .overlay(alignment: .bottom) {
            ToastView(center: ToastCenter.shared)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .sheet(item: $shareFile, onDismiss: {
            if let url = exportedTempURL {
                try? FileManager.default.removeItem(at: url)
                exportedTempURL = nil
            }
        }) { item in
            ShareSheet(items: [item.url])
        }
    }
}

/// 独立订阅实时日志流，避免导入的静态日志文件被新日志持续触发重绘
private struct LiveLogContentView: View {
    @ObservedObject private var logger = BeansLogger.shared
    @Binding var filter: BeansLogLevel?

    private var filtered: [BeansLogEntry] {
        guard let filter else { return logger.entries }
        return logger.entries.filter { $0.level == filter }
    }

    var body: some View {
        Picker("级别", selection: $filter) {
            Text("全部").tag(nil as BeansLogLevel?)
            ForEach(BeansLogLevel.allCases, id: \.self) { level in
                Text(level.rawValue).tag(level as BeansLogLevel?)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        if filtered.isEmpty {
            EmptyStateView(icon: "doc.text", text: "暂无日志")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(filtered) { entry in
                        HStack(alignment: .top, spacing: 8) {
                            Text(entry.level.rawValue)
                                .font(BeansFont.appFont(9, .bold, .monospaced))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(entry.level.tint))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.message)
                                    .font(BeansFont.appFont(12, .medium))
                                    .foregroundStyle(Color.beansLabel)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(BeansLogger.dateString(entry.date))
                                    .font(BeansFont.appFont(9, .regular, .monospaced))
                                    .foregroundStyle(Color.beansComment)
                            }
                        }
                        .padding(9)
                        .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 12, style: .continuous)) }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
            }
            .scrollIndicators(.hidden)
        }
    }
}

/// 静态导入日志按行懒加载，避免整份大文件在单个 Text 中全量排版卡顿
private struct ImportedLogContentView: View {
    let text: String

    private var lines: [String] {
        text.components(separatedBy: .newlines)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 3) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color.beansLabel)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(14)
        }
        .scrollIndicators(.hidden)
    }
}
