import SwiftUI
import WebKit

/// QQ 音乐登录页：支持手机号验证码登录（Android 协议 + 滑块安全验证）与粘贴 Cookie / cred.json 导入
struct QQLoginSheet: View {
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss

    private enum LoginMode: String, CaseIterable {
        case phone = "手机号登录"
        case cookie = "导入 Cookie"
    }

    @State private var mode: LoginMode = .phone

    var body: some View {
        let _ = theme.accent
        ZStack {
            GlassBackdrop()
            VStack(spacing: 14) {
                Capsule()
                    .fill(Color.beansComment.opacity(0.3))
                    .frame(width: 38, height: 4)
                    .padding(.top, 12)

                HStack {
                    Text("登录 QQ 音乐")
                        .font(BeansFont.appFont(20, .bold))
                        .foregroundStyle(Color.beansLabel)
                    Spacer()
                    Button {
                        BeansHaptics.tap()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(Color.beansComment)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(GlassPressButtonStyle(scale: 0.9))
                    .accessibilityLabel("关闭")
                }
                .padding(.horizontal, 24)

                Picker("登录方式", selection: $mode) {
                    ForEach(LoginMode.allCases, id: \.self) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 24)

                if mode == .phone {
                    QQPhoneLoginPanel(onSuccess: { dismiss() })
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    QQCookieImportPanel(onSuccess: { dismiss() })
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }
}

private struct CaptchaWebItem: Identifiable {
    let id = UUID()
    let url: URL
}

private struct QQPhoneLoginPanel: View {
    let onSuccess: () -> Void

    @State private var phone = ""
    @State private var code = ""
    @State private var sending = false
    @State private var loggingIn = false
    @AppStorage("beans.phoneAuthCooldownUntil") private var cooldownUntil: Double = 0
    @State private var cooldownSeconds = 0
    @State private var message: String?
    @State private var isSuccess = false
    @State private var captchaItem: CaptchaWebItem?
    @State private var cooldownTask: Task<Void, Never>?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("使用 QQ 音乐绑定的国内手机号接收短信验证码登录（若账号为纯微信登录且未绑定手机号，请切换右侧「导入 Cookie」）")
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)

                HStack(spacing: 8) {
                    Text("+86")
                        .font(BeansFont.appFont(14, .semibold))
                        .foregroundStyle(Color.beansComment)
                    TextField("QQ 音乐绑定手机号", text: $phone)
                        .keyboardType(.numberPad)
                        .font(BeansFont.appFont(15))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }

                HStack(spacing: 10) {
                    TextField("短信验证码", text: $code)
                        .keyboardType(.numberPad)
                        .font(BeansFont.appFont(15))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }

                    Button {
                        Task { await sendCode() }
                    } label: {
                        Text(sendButtonTitle)
                            .font(BeansFont.appFont(13, .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(canSendCode ? Color.beansAmber : Color.beansComment.opacity(0.4))
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSendCode)
                }

                Button {
                    Task { await submitLogin() }
                } label: {
                    HStack(spacing: 6) {
                        if loggingIn {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                        }
                        Text(loggingIn ? "正在登录…" : "验证并登录")
                            .font(BeansFont.appFont(15, .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(canSubmitLogin ? Color.beansAmber : Color.beansComment.opacity(0.4))
                    )
                }
                .buttonStyle(.plain)
                .disabled(!canSubmitLogin)

                if let message {
                    Text(message)
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(isSuccess ? Color.beansAmber : .red)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 4)
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear { syncCooldownFromStorage() }
        .onDisappear { cooldownTask?.cancel() }
        .sheet(item: $captchaItem) { item in
            SecurityCaptchaSheet(url: item.url) {
                message = "已完成安全验证，请重新点击「获取验证码」"
                isSuccess = true
            }
        }
    }

    private var canSendCode: Bool {
        !sending && cooldownSeconds == 0 && phone.filter(\.isNumber).count >= 7
    }

    private var canSubmitLogin: Bool {
        !loggingIn && phone.filter(\.isNumber).count >= 7 && !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var sendButtonTitle: String {
        if sending { return "发送中…" }
        if cooldownSeconds > 0 { return "\(cooldownSeconds)s" }
        return "获取验证码"
    }

    private func sendCode() async {
        sending = true
        message = nil
        isSuccess = false
        let result = await QQMusicAuth.shared.sendPhoneAuthCode(phone: phone)
        sending = false
        switch result {
        case .sent:
            isSuccess = true
            message = "验证码已发送，请查收短信"
            startCooldown()
        case .captcha(let url):
            if Self.isAllowedCaptchaURL(url) {
                message = "需要完成安全滑块验证"
                captchaItem = CaptchaWebItem(url: url)
            } else {
                message = "安全验证链接不受信任，请稍后重试或改用导入 Cookie"
            }
        case .frequencyLimit:
            message = "请求过于频繁，请稍后再试"
        case .failure(let err):
            message = err
        }
    }

    private static func isAllowedCaptchaURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else {
            return false
        }
        return host == "qq.com" || host.hasSuffix(".qq.com")
            || host == "tencent.com" || host.hasSuffix(".tencent.com")
    }

    private func syncCooldownFromStorage() {
        let remaining = Int(ceil(cooldownUntil - Date().timeIntervalSince1970))
        if remaining > 0 {
            startCooldown(seconds: remaining)
        } else {
            cooldownSeconds = 0
        }
    }

    private func startCooldown(seconds: Int = 60) {
        cooldownTask?.cancel()
        cooldownUntil = Date().timeIntervalSince1970 + TimeInterval(seconds)
        cooldownSeconds = seconds
        cooldownTask = Task {
            while cooldownSeconds > 0, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if !Task.isCancelled && cooldownSeconds > 0 {
                    cooldownSeconds -= 1
                }
            }
        }
    }

    private func submitLogin() async {
        loggingIn = true
        message = nil
        isSuccess = false
        do {
            try await QQMusicAuth.shared.loginWithPhoneAuthCode(phone: phone, code: code)
            loggingIn = false
            isSuccess = true
            message = "✓ QQ 音乐登录成功"
            BeansHaptics.success()
            ToastCenter.shared.show("QQ 音乐登录成功")
            Task { await FavoritesStore.shared.syncQQFromCloud(force: true) }
            onSuccess()
        } catch {
            loggingIn = false
            message = error.localizedDescription
        }
    }
}

private struct SecurityCaptchaSheet: View {
    let url: URL
    let onDismissComplete: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var reloadToken = 0

    var body: some View {
        NavigationStack {
            ZStack {
                CaptchaWebView(
                    url: url,
                    isLoading: $isLoading,
                    loadError: $loadError,
                    reloadToken: reloadToken
                )
                if let loadError {
                    VStack(spacing: 12) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.system(size: 32, weight: .light))
                            .foregroundStyle(Color.beansComment)
                        Text(loadError)
                            .font(BeansFont.appFont(13))
                            .foregroundStyle(Color.beansComment)
                            .multilineTextAlignment(.center)
                        Button("重试") {
                            self.loadError = nil
                            self.isLoading = true
                            self.reloadToken += 1
                        }
                        .font(BeansFont.appFont(14, .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(Color.beansAmber))
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(UIColor.systemBackground))
                } else if isLoading {
                    ProgressView("正在加载安全验证…")
                        .padding(16)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
            .navigationTitle("安全验证")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        onDismissComplete()
                        dismiss()
                    }
                    .disabled(loadError != nil || isLoading)
                }
            }
        }
    }
}

private struct CaptchaWebView: UIViewRepresentable {
    let url: URL
    @Binding var isLoading: Bool
    @Binding var loadError: String?
    let reloadToken: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(isLoading: $isLoading, loadError: $loadError)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        context.coordinator.lastReloadToken = reloadToken
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.lastReloadToken = reloadToken
            uiView.stopLoading()
            uiView.load(URLRequest(url: url))
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.stopLoading()
        uiView.navigationDelegate = nil
        uiView.uiDelegate = nil
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        @Binding var isLoading: Bool
        @Binding var loadError: String?
        var lastReloadToken = 0

        init(isLoading: Binding<Bool>, loadError: Binding<String?>) {
            _isLoading = isLoading
            _loadError = loadError
        }

        private static func isAllowedNavigationURL(_ url: URL) -> Bool {
            if url.absoluteString == "about:blank" { return true }
            guard url.scheme?.lowercased() == "https",
                  let host = url.host?.lowercased() else {
                return false
            }
            return host == "qq.com" || host.hasSuffix(".qq.com")
                || host == "tencent.com" || host.hasSuffix(".tencent.com")
                || host == "gtimg.cn" || host.hasSuffix(".gtimg.cn")
                || host == "qcloud.com" || host.hasSuffix(".qcloud.com")
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let targetURL = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(Self.isAllowedNavigationURL(targetURL) ? .allow : .cancel)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil,
               let targetURL = navigationAction.request.url,
               Self.isAllowedNavigationURL(targetURL) {
                webView.load(URLRequest(url: targetURL))
            }
            return nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoading = false
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            handleError(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            handleError(error)
        }

        private func handleError(_ error: Error) {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                return
            }
            isLoading = false
            loadError = "安全验证页面加载失败：\(error.localizedDescription)"
        }
    }
}
