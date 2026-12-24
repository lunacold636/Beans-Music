import SwiftUI
import UIKit

struct SettingsView: View {
    private enum SettingsSheet: Identifiable {
        case qqLogin
        case qqAccountDetail
        case playbackSettings
        case backupSettings
        case equalizer
        case logViewer

        var id: String {
            switch self {
            case .qqLogin: return "qqLogin"
            case .qqAccountDetail: return "qqAccountDetail"
            case .playbackSettings: return "playbackSettings"
            case .backupSettings: return "backupSettings"
            case .equalizer: return "equalizer"
            case .logViewer: return "logViewer"
            }
        }
    }

    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppSettings.Key.audioQuality) private var playbackAudioQualityRaw = BeansAudioQuality.hires.rawValue
    @ObservedObject private var equalizer = BeansEqualizer.shared
    @ObservedObject private var qqAuth = QQMusicAuth.shared

    @State private var activeSheet: SettingsSheet?
    @State private var pendingOpenQQLogin = false
    @State private var confirmClearLogs = false

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        qqAccountSection
                        playbackSection
                        equalizerSection
                        backupSection
                        logSection
                        aboutSection
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 40)
                    .frame(maxWidth: 860)
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.hidden)
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .overlay(alignment: .bottom) {
            ToastView(center: ToastCenter.shared)
        }
        .sheet(item: $activeSheet, onDismiss: {
            if pendingOpenQQLogin {
                pendingOpenQQLogin = false
                activeSheet = .qqLogin
            }
        }) { sheet in
            switch sheet {
            case .qqLogin:
                QQLoginSheet()
                    .environmentObject(theme)
            case .qqAccountDetail:
                QQAccountDetailSheet {
                    pendingOpenQQLogin = true
                    activeSheet = nil
                }
                .environmentObject(theme)
            case .logViewer:
                LogViewerSheet(importedText: nil)
                    .environmentObject(theme)
            case .equalizer:
                EqualizerSettingsView()
                    .environmentObject(theme)
            case .playbackSettings:
                PlaybackSettingsSheet()
                    .environmentObject(theme)
            case .backupSettings:
                BackupSettingsSheet()
                    .environmentObject(theme)
            }
        }
        .confirmationDialog("确定清空全部运行日志与本地日志文件吗？", isPresented: $confirmClearLogs, titleVisibility: .visible) {
            Button("清空日志", role: .destructive) {
                BeansLogger.shared.clear()
                BeansHaptics.success()
                ToastCenter.shared.show("日志已清空")
            }
            Button("取消", role: .cancel) {}
        }
    }

    /// QQ 音乐登录栏目：进入粘贴 Cookie 登录流程，已登录时支持更换或退出。
    private var qqAccountSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("账号")
                .font(BeansFont.appFont(13, .semibold))
                .foregroundStyle(Color.beansComment)
                .padding(.horizontal, 4)

            Button {
                BeansHaptics.tap()
                if qqAuth.isLoggedIn {
                    activeSheet = .qqAccountDetail
                } else {
                    activeSheet = .qqLogin
                }
            } label: {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(.white.opacity(0.06))
                            .frame(width: 46, height: 46)
                        Image("BrandQQ")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 46, height: 46)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("QQ 音乐登录")
                            .font(BeansFont.appFont(15, .semibold))
                            .foregroundStyle(Color.beansLabel)
                        HStack(spacing: 6) {
                            Group {
                                if qqAuth.isLoggedIn {
                                    Text(qqAuth.nickname.isEmpty ? "已登录" : qqAuth.nickname)
                                } else {
                                    Text("未登录 · 支持手机号验证码或导入 Cookie")
                                }
                            }
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(Color.beansComment)
                            .lineLimit(1)
                            if qqAuth.isLoggedIn, let badge = qqAuth.vipBadge {
                                VIPBadgeView(text: badge)
                            }
                        }
                    }
                    Spacer(minLength: 6)
                    if qqAuth.isLoggedIn {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.beansComment.opacity(0.6))
                    } else {
                        Text("登录")
                            .font(BeansFont.appFont(13, .medium))
                            .foregroundStyle(Color.beansAmber)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background { BeansSurface(shape: Capsule()) }
                    }
                }
                .padding(14)
                .contentShape(Rectangle())
            }
            .buttonStyle(GlassPressButtonStyle(scale: 0.98))
            .background {
                BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
        }
    }

    private var equalizerSection: some View {
        Button {
            BeansHaptics.select()
            activeSheet = .equalizer
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.beansAmber)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("均衡器")
                        .font(BeansFont.appFont(15))
                        .foregroundStyle(Color.beansLabel)
                    Text("调节低音、人声与高音")
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer()
                Text(equalizer.isEnabled ? "已开启" : "已关闭")
                    .font(BeansFont.appFont(12, .medium))
                    .foregroundStyle(equalizer.isEnabled ? Color.beansAmber : Color.beansComment)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.beansComment.opacity(0.6))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .background {
                BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.98))
    }

    private var playbackSection: some View {
        let currentQuality = BeansAudioQuality(rawValue: playbackAudioQualityRaw) ?? .hires
        return Button {
            BeansHaptics.select()
            activeSheet = .playbackSettings
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.beansAmber)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("播放设置")
                        .font(BeansFont.appFont(15))
                        .foregroundStyle(Color.beansLabel)
                    Text("音质、音频缓存与后台播放")
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer()
                Text(currentQuality.displayName)
                    .font(BeansFont.appFont(12, .medium))
                    .foregroundStyle(Color.beansAmber)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.beansComment.opacity(0.6))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .background {
                BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.98))
    }

    private var backupSection: some View {
        Button {
            BeansHaptics.select()
            activeSheet = .backupSettings
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "externaldrive.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.beansAmber)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("备份与恢复")
                        .font(BeansFont.appFont(15))
                        .foregroundStyle(Color.beansLabel)
                    Text("导出配置或从备份文件恢复")
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.beansComment.opacity(0.6))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .background {
                BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.98))
    }

    /// 日志：查看 / 清空（导出入口放在日志查看器右上角）
    private var logSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "日志")
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    logActionButton(icon: "doc.text.magnifyingglass", title: "查看日志") {
                        activeSheet = .logViewer
                    }
                    logActionButton(icon: "trash", title: "清空日志") {
                        BeansHaptics.tap()
                        confirmClearLogs = true
                    }
                }
            }
            .padding(14)
            .background {
                BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
        }
    }

    private func logActionButton(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                Text(LocalizedStringKey(title))
            }
            .font(BeansFont.appFont(13, .semibold))
            .foregroundStyle(Color.beansLabel)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .background {
                BeansGlass(shape: RoundedRectangle(cornerRadius: 13, style: .continuous))
            }
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.95))
    }

    private var aboutSection: some View {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        let versionText = "v\(version) (Build \(build))"
        return VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "关于")
            Button {
                UIPasteboard.general.string = versionText
                BeansHaptics.tap()
                ToastCenter.shared.show("已复制版本号：\(versionText)")
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.beansAmber)
                        .frame(width: 28)
                    Text("版本号")
                        .font(BeansFont.appFont(15))
                        .foregroundStyle(Color.beansLabel)
                    Spacer()
                    Text(versionText)
                        .font(BeansFont.appFont(13, .medium))
                        .foregroundStyle(Color.beansComment)
                }
                .padding(16)
                .background {
                    BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .beansCardShadow(radius: 8, y: 3)

            signingExpiryRow
        }
    }

    /// 签名到期时间：方便判断何时需要重新签名（Xcode ⌘R / 侧载包读取 embedded.mobileprovision）
    private var signingExpiryRow: some View {
        let expiry = SigningInfo.expiry
        return Button {
            BeansHaptics.tap()
            guard let expiry else {
                ToastCenter.shared.show("当前构建无法读取签名到期时间")
                return
            }
            let dateStr = Self.signingExpiryFormatter.string(from: expiry.date)
            let text = "签名到期：\(dateStr)（\(expiry.remainingSummaryText)）"
            UIPasteboard.general.string = text
            ToastCenter.shared.show("已复制：\(text)")
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(signingExpiryColor(expiry))
                    .frame(width: 28)
                Text("签名到期")
                    .font(BeansFont.appFont(15))
                    .foregroundStyle(Color.beansLabel)
                Spacer()
                Text(signingExpiryText(expiry))
                    .font(BeansFont.appFont(13, .medium))
                    .foregroundStyle(signingExpiryColor(expiry))
            }
            .padding(16)
            .background {
                BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .beansCardShadow(radius: 8, y: 3)
    }

    private static let signingExpiryFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    private func signingExpiryText(_ expiry: SigningInfo.Expiry?) -> String {
        guard let expiry else { return "无法读取" }
        let day = Self.signingExpiryFormatter.string(from: expiry.date)
        if expiry.isExpired { return "已过期（\(day)）" }
        return "\(day) · \(expiry.remainingSummaryText)"
    }

    private func signingExpiryColor(_ expiry: SigningInfo.Expiry?) -> Color {
        guard let expiry else { return Color.beansComment }
        if expiry.isExpired { return .red }
        if expiry.isExpiringSoon { return .orange }
        return Color.beansComment
    }
}
