import SwiftUI
import UIKit

// MARK: - 手动粘贴 Cookie（浏览器 F12 复制 / cred.json 导入）

struct QQCookieImportPanel: View {
    @EnvironmentObject private var theme: ThemeStore
    @State private var cookieText = ""
    @State private var message = ""
    @State private var didImport = false
    @State private var dismissTask: Task<Void, Never>?
    @FocusState private var editorFocused: Bool
    let onSuccess: () -> Void

    var body: some View {
        let _ = theme.accent
        ScrollView {
            VStack(spacing: 12) {
                Text("支持直接粘贴浏览器 y.qq.com 复制的 Cookie 字符串，或导出的 cred.json 内容")
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)

                TextEditor(text: $cookieText)
                    .font(BeansFont.appFont(11, .regular, .monospaced))
                    .focused($editorFocused)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .frame(height: 180)
                    .padding(.horizontal, 20)

                if !message.isEmpty {
                    Text(message)
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(message.hasPrefix("✓") ? Color.beansSage : Color.red.opacity(0.85))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                }

                HStack(spacing: 10) {
                    Button {
                        BeansHaptics.tap()
                        editorFocused = false
                        if let paste = UIPasteboard.general.string, !paste.isEmpty {
                            cookieText = paste
                            message = ""
                        } else {
                            message = "剪贴板为空"
                        }
                    } label: {
                        Label("粘贴", systemImage: "doc.on.clipboard")
                            .font(BeansFont.appFont(14, .medium))
                            .foregroundStyle(Color.beansLabel)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                            .background { BeansSurface(shape: Capsule()) }
                    }
                    .buttonStyle(GlassPressButtonStyle(scale: 0.96))
                    .disabled(didImport)

                    Button {
                        importCookie()
                    } label: {
                        Label("导入 Cookie", systemImage: "arrow.down.doc")
                            .font(BeansFont.appFont(14, .semibold))
                            .foregroundStyle(Color.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.beansAmber, in: Capsule())
                    }
                    .buttonStyle(GlassPressButtonStyle(scale: 0.96))
                    .disabled(didImport)
                }
                .padding(.horizontal, 20)

                Spacer(minLength: 8)
            }
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .onDisappear {
            dismissTask?.cancel()
            dismissTask = nil
            didImport = false
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") {
                    editorFocused = false
                }
            }
        }
    }

    private func importCookie() {
        guard !didImport else { return }
        editorFocused = false
        let dict = QQMusicAuth.parseCookieHeader(cookieText)
        let auth = QQMusicAuth.shared
        guard auth.hasValidLogin(dict) else {
            message = "Cookie 格式或登录态无效，请确认已完整复制"
            return
        }
        didImport = true
        let refreshMeta = QQMusicAuth.parseRefreshMeta(cookieText)
        auth.importCookies(dict, nickname: nil, refreshMeta: refreshMeta)
        message = "✓ QQ 音乐登录成功"
        BeansHaptics.success()
        ToastCenter.shared.show("QQ 音乐登录成功")
        Task { await FavoritesStore.shared.syncQQFromCloud(force: true) }
        dismissTask?.cancel()
        dismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            onSuccess()
        }
    }
}
