import SwiftUI
import UIKit

struct QQAccountDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var qqAuth = QQMusicAuth.shared

    let onSwitchAccount: () -> Void

    @State private var detail: QQMusicAuth.AccountDetailInfo?
    @State private var isLoading = true
    @State private var isRefreshingToken = false
    @State private var confirmLogout = false

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        headerCard
                        membershipCard
                        statsCardIfAvailable
                        credentialCard
                        actionsCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .scrollIndicators(.hidden)
            }
            .navigationTitle("QQ 音乐账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .beansToastOverlay()
        }
        .task {
            await loadDetail()
        }
        .confirmationDialog("确定退出 QQ 音乐登录吗？", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) {
                qqAuth.logout()
                ToastCenter.shared.show("已退出 QQ 音乐登录")
                dismiss()
            }
            Button("取消", role: .cancel) {}
        }
    }

    private var headerCard: some View {
        HStack(spacing: 14) {
            Group {
                if let urlString = detail?.avatarURL, let url = URL(string: urlString) {
                    CoverImage(url: url, size: 56, cornerRadius: 28)
                } else {
                    avatarPlaceholder
                }
            }
            .frame(width: 56, height: 56)
            .clipShape(Circle())
            .overlay {
                Circle().strokeBorder(.white.opacity(0.18), lineWidth: 1)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text((detail?.nickname.isEmpty == false ? detail?.nickname : nil) ?? (qqAuth.nickname.isEmpty ? "QQ 音乐用户" : qqAuth.nickname))
                        .font(BeansFont.appFont(17, .semibold))
                        .foregroundStyle(Color.beansLabel)
                        .lineLimit(1)
                    if let badge = detail?.vipBadge ?? qqAuth.vipBadge {
                        VIPBadgeView(text: badge)
                    }
                }

                let currentUin = detail?.uin ?? qqAuth.uin
                if !currentUin.isEmpty && currentUin != "0" {
                    Text("账号 ID：\(currentUin)")
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                }

                if let method = detail?.loginMethod {
                    Text(method)
                        .font(BeansFont.appFont(11, .medium))
                        .foregroundStyle(Color.beansAmber)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background {
                            Capsule().fill(Color.beansAmber.opacity(0.14))
                        }
                }
            }

            Spacer()
            if isLoading {
                ProgressView()
                    .tint(Color.beansAmber)
            }
        }
        .padding(16)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    private var avatarPlaceholder: some View {
        ZStack {
            Circle().fill(Color.beansAmber.opacity(0.16))
            Image(systemName: "person.fill")
                .font(.system(size: 24))
                .foregroundStyle(Color.beansAmber)
        }
    }

    private var membershipCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("会员状态")
                .font(BeansFont.appFont(13, .semibold))
                .foregroundStyle(Color.beansComment)

            detailRow(
                title: "当前等级",
                value: {
                    let badge = detail?.vipBadge ?? qqAuth.vipBadge
                    if let badge {
                        if let level = detail?.vipLevel {
                            return "\(badge) · Lv.\(level)"
                        }
                        return badge
                    }
                    return "普通用户"
                }()
            )

            if let expire = detail?.vipExpireText {
                Divider().opacity(0.3)
                detailRow(title: "会员到期", value: expire)
            }
        }
        .padding(16)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    @ViewBuilder
    private var statsCardIfAvailable: some View {
        if let d = detail,
           d.likedSongsCount != nil || d.createdPlaylistsCount != nil || d.followingCount != nil || d.followersCount != nil {
            VStack(alignment: .leading, spacing: 10) {
                Text("主页统计")
                    .font(BeansFont.appFont(13, .semibold))
                    .foregroundStyle(Color.beansComment)

                HStack(spacing: 0) {
                    if let liked = d.likedSongsCount {
                        statItem(title: "我喜欢", value: "\(liked)")
                    }
                    if let playlists = d.createdPlaylistsCount {
                        statItem(title: "歌单", value: "\(playlists)")
                    }
                    if let following = d.followingCount {
                        statItem(title: "关注", value: "\(following)")
                    }
                    if let followers = d.followersCount {
                        statItem(title: "粉丝", value: "\(followers)")
                    }
                }
            }
            .padding(16)
            .background {
                BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
        }
    }

    private func statItem(title: String, value: String) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(BeansFont.appFont(16, .semibold))
                .foregroundStyle(Color.beansLabel)
            Text(title)
                .font(BeansFont.appFont(11))
                .foregroundStyle(Color.beansComment)
        }
        .frame(maxWidth: .infinity)
    }

    private var credentialCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("登录凭证与续期")
                .font(BeansFont.appFont(13, .semibold))
                .foregroundStyle(Color.beansComment)

            detailRow(
                title: "自动续期",
                value: (detail?.hasAutoRefresh ?? false) ? "已开启" : "仅 Cookie（需手动更新）"
            )

            if let refreshedAt = detail?.lastRefreshedAt {
                Divider().opacity(0.3)
                detailRow(title: "上次刷新", value: Self.dateFormatter.string(from: refreshedAt))
            }

            if let expiresAt = detail?.tokenExpiresAt {
                Divider().opacity(0.3)
                detailRow(title: "凭证有效期至", value: Self.dateFormatter.string(from: expiresAt))
            }

            Divider().opacity(0.3)
            Button {
                BeansHaptics.tap()
                Task { await refreshAccountNow() }
            } label: {
                HStack {
                    Image(systemName: "arrow.clockwise")
                    Text(isRefreshingToken ? "正在刷新..." : "立即刷新资料与续期")
                }
                .font(BeansFont.appFont(13, .medium))
                .foregroundStyle(Color.beansAmber)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            .disabled(isRefreshingToken)
        }
        .padding(16)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    private var actionsCard: some View {
        VStack(spacing: 10) {
            Button {
                BeansHaptics.tap()
                onSwitchAccount()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                    Text("更换账号 / 更新 Cookie")
                }
                .font(BeansFont.appFont(14, .semibold))
                .foregroundStyle(Color.beansLabel)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background {
                    BeansGlass(shape: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .buttonStyle(GlassPressButtonStyle(scale: 0.97))

            NavigationLink {
                QQDeviceManageView()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "laptopcomputer.and.iphone")
                    Text("管理登录设备")
                }
                .font(BeansFont.appFont(14, .semibold))
                .foregroundStyle(Color.beansLabel)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background {
                    BeansGlass(shape: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .buttonStyle(GlassPressButtonStyle(scale: 0.97))

            Button(role: .destructive) {
                BeansHaptics.tap()
                confirmLogout = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "rectangle.portrait.and.arrow.right")
                    Text("退出登录")
                }
                .font(BeansFont.appFont(14, .semibold))
                .foregroundStyle(Color.red)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background {
                    BeansGlass(shape: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .buttonStyle(GlassPressButtonStyle(scale: 0.97))
        }
    }

    private func detailRow(title: String, value: String) -> some View {
        HStack {
            Text(title)
                .font(BeansFont.appFont(13))
                .foregroundStyle(Color.beansComment)
            Spacer()
            Text(value)
                .font(BeansFont.appFont(13, .medium))
                .foregroundStyle(Color.beansLabel)
        }
    }

    @MainActor
    private func loadDetail() async {
        isLoading = true
        detail = await qqAuth.fetchAccountDetail()
        isLoading = false
    }

    @MainActor
    private func refreshAccountNow() async {
        isRefreshingToken = true
        let refreshed = await qqAuth.refreshTokenIfNeeded(force: true)
        detail = await qqAuth.fetchAccountDetail()
        isRefreshingToken = false
        if refreshed {
            BeansHaptics.success()
            ToastCenter.shared.show("账号与凭证已刷新")
        } else {
            ToastCenter.shared.show("账号信息已刷新（当前凭证不支持或无需自动续期）")
        }
    }
}
