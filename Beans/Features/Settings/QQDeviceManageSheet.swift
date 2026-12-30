import SwiftUI
import UIKit

struct QQDeviceManageView: View {
    enum Tab: Int, CaseIterable, Identifiable {
        case current = 0
        case all = 1

        var id: Int { rawValue }
        var title: String {
            switch self {
            case .current: return "当前设备"
            case .all: return "全部历史设备"
            }
        }
        var listCurrent: Bool { self == .current }
    }

    private struct PendingRemoval: Identifiable {
        let id = UUID()
        let device: QQMusicAuth.QQLoginDevice
        let delType: String?
        let screenName: String?

        var displayTitle: String {
            if let screenName, !screenName.isEmpty {
                return "\(device.name) · \(screenName)"
            }
            return device.name
        }
    }

    private struct CaptchaWebItem: Identifiable {
        let id = UUID()
        let url: URL
    }

    @ObservedObject private var qqAuth = QQMusicAuth.shared

    @State private var selectedTab: Tab = .current
    @State private var result: QQMusicAuth.QQDevicesListResult?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var expandedCarIDs: Set<String> = []
    @State private var removingKey: String?

    @State private var cachedSMSCode = ""
    @State private var pendingRemoval: PendingRemoval?
    @State private var verifySheetItem: PendingRemoval?
    @State private var confirmQuickRemove = false

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    var body: some View {
        ZStack {
            GlassBackdrop()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    tabPicker
                    if isLoading && result == nil {
                        loadingCard
                    } else if let errorMessage, result == nil {
                        errorCard(errorMessage)
                    } else if let result {
                        summaryCard(result)
                        if result.devices.isEmpty {
                            emptyCard
                        } else {
                            devicesListCard(result)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .scrollIndicators(.hidden)
            .refreshable {
                await loadDevices()
            }
        }
        .navigationTitle("管理登录设备")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    BeansHaptics.tap()
                    Task { await loadDevices() }
                } label: {
                    if isLoading {
                        ProgressView()
                            .tint(Color.beansAmber)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .foregroundStyle(Color.beansAmber)
                    }
                }
                .disabled(isLoading)
            }
        }
        .task {
            await loadDevices()
        }
        .onChange(of: selectedTab) { _, _ in
            Task { await loadDevices() }
        }
        .confirmationDialog(
            pendingRemoval.map { "确定移除「\($0.displayTitle)」吗？" } ?? "确定移除该设备吗？",
            isPresented: $confirmQuickRemove,
            titleVisibility: .visible
        ) {
            Button("移除", role: .destructive) {
                guard let target = pendingRemoval else { return }
                Task { _ = await executeRemove(target, smsCode: cachedSMSCode) }
            }
            Button("重新获取验证码") {
                verifySheetItem = pendingRemoval
            }
            Button("取消", role: .cancel) {
                pendingRemoval = nil
            }
        }
        .sheet(item: $verifySheetItem) { target in
            DeviceVerifyCodeSheet(
                deviceTitle: target.displayTitle,
                phoneNo: result?.phoneNo ?? "",
                initialCode: cachedSMSCode
            ) { code in
                cachedSMSCode = code
                return await executeRemove(target, smsCode: code)
            }
        }
    }

    private var tabPicker: some View {
        Picker("设备范围", selection: $selectedTab) {
            ForEach(Tab.allCases) { tab in
                Text(tab.title).tag(tab)
            }
        }
        .pickerStyle(.segmented)
    }

    private var loadingCard: some View {
        HStack(spacing: 12) {
            ProgressView().tint(Color.beansAmber)
            Text("正在获取登录设备…")
                .font(BeansFont.appFont(14))
                .foregroundStyle(Color.beansComment)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    private func errorCard(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Color.beansAmber)
            Text(message)
                .font(BeansFont.appFont(13))
                .foregroundStyle(Color.beansComment)
                .multilineTextAlignment(.center)
            Button("重试") {
                BeansHaptics.tap()
                Task { await loadDevices() }
            }
            .font(BeansFont.appFont(14, .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 22)
            .padding(.vertical, 9)
            .background(Capsule().fill(Color.beansAmber))
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    private var emptyCard: some View {
        VStack(spacing: 8) {
            Image(systemName: "desktopcomputer.and.arrow.down")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(Color.beansComment)
            Text("暂无登录设备记录")
                .font(BeansFont.appFont(13))
                .foregroundStyle(Color.beansComment)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    private func summaryCard(_ data: QQMusicAuth.QQDevicesListResult) -> some View {
        let localMissing = selectedTab == .current && !data.devices.contains(where: { $0.isLocalDevice })
        let effectiveCount = data.devicesNum + (localMissing ? 1 : 0)
        let isExceeded = data.maxLimitNum > 0 && effectiveCount > data.maxLimitNum

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(selectedTab == .current ? "当前登录设备" : "历史登录设备")
                    .font(BeansFont.appFont(13, .semibold))
                    .foregroundStyle(Color.beansComment)
                Spacer()
                Text(data.maxLimitNum > 0 ? "\(data.devices.count) / \(data.maxLimitNum) 台" : "\(data.devices.count) 台")
                    .font(BeansFont.appFont(13, .semibold))
                    .foregroundStyle(isExceeded ? Color.red : Color.beansLabel)
            }

            if isExceeded {
                Text("最多支持累计 \(data.maxLimitNum) 台设备登录，当前 \(effectiveCount) 台，请移除 \(effectiveCount - data.maxLimitNum) 台")
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.red)
            }

            if data.isPhoneUnbound {
                Text("当前账号未绑定手机号，需先前往 QQ 音乐 App 绑定手机号后才能移除设备。")
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansAmber)
            } else if data.errCodeGetPhoneNo == 20282, !data.tip.isEmpty {
                Text(data.tip)
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansAmber)
            } else if !data.phoneNo.isEmpty {
                Text("移除设备需通过绑定手机号（\(Self.maskedPhone(data.phoneNo))）验证")
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
            }
        }
        .padding(16)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    private func devicesListCard(_ data: QQMusicAuth.QQDevicesListResult) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(data.devices.enumerated()), id: \.element.id) { index, device in
                deviceRow(device, phoneUnbound: data.isPhoneUnbound || data.phoneNo.isEmpty)
                if index < data.devices.count - 1 {
                    Divider().opacity(0.28).padding(.leading, 56)
                }
            }
        }
        .padding(.vertical, 6)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    private func deviceRow(_ device: QQMusicAuth.QQLoginDevice, phoneUnbound: Bool) -> some View {
        let isExpanded = expandedCarIDs.contains(device.id)
        let isRemovingDevice = removingKey == device.id

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: Self.iconName(for: device))
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(device.isLocalDevice ? Color.beansAmber : Color.beansLabel)
                    .frame(width: 34, height: 34)
                    .background {
                        Circle()
                            .fill((device.isLocalDevice ? Color.beansAmber : Color.beansLabel).opacity(0.12))
                    }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(device.name)
                            .font(BeansFont.appFont(14, .semibold))
                            .foregroundStyle(Color.beansLabel)
                            .lineLimit(1)
                        if device.isPlayToday {
                            Text("今日播放")
                                .font(BeansFont.appFont(10, .medium))
                                .foregroundStyle(Color.beansAmber)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.beansAmber.opacity(0.14)))
                        }
                    }

                    let metaParts = deviceMetaParts(device)
                    if !metaParts.isEmpty {
                        Text(metaParts.joined(separator: " · "))
                            .font(BeansFont.appFont(11.5))
                            .foregroundStyle(Color.beansComment)
                            .lineLimit(2)
                    }
                }

                Spacer(minLength: 8)

                if device.isLocalDevice {
                    Text("本机")
                        .font(BeansFont.appFont(12, .medium))
                        .foregroundStyle(Color.beansComment)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.beansComment.opacity(0.12)))
                } else {
                    Button {
                        BeansHaptics.tap()
                        let delType = device.screens.isEmpty ? nil : "allScreens"
                        requestRemove(PendingRemoval(device: device, delType: delType, screenName: nil))
                    } label: {
                        if isRemovingDevice {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.red)
                                .frame(width: 44, height: 28)
                        } else {
                            Text("移除")
                                .font(BeansFont.appFont(12, .semibold))
                                .foregroundStyle(phoneUnbound ? Color.beansComment : Color.red)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background {
                                    Capsule()
                                        .fill((phoneUnbound ? Color.beansComment : Color.red).opacity(0.12))
                                }
                        }
                    }
                    .buttonStyle(GlassPressButtonStyle(scale: 0.95))
                    .disabled(isRemovingDevice || phoneUnbound)
                }
            }

            if !device.screens.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            if isExpanded {
                                expandedCarIDs.remove(device.id)
                            } else {
                                expandedCarIDs.insert(device.id)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text("当前车载设备共登录 \(device.screens.count) 个屏幕")
                                .font(BeansFont.appFont(11.5))
                                .foregroundStyle(Color.beansComment)
                            Spacer()
                            Text(isExpanded ? "收起" : "管理")
                                .font(BeansFont.appFont(11.5, .medium))
                                .foregroundStyle(Color.beansAmber)
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color.beansAmber)
                        }
                    }
                    .buttonStyle(.plain)

                    if isExpanded {
                        ForEach(device.screens) { screen in
                            HStack {
                                Text(screen.name)
                                    .font(BeansFont.appFont(12.5))
                                    .foregroundStyle(Color.beansLabel)
                                    .lineLimit(1)
                                Spacer()
                                Button {
                                    BeansHaptics.tap()
                                    requestRemove(PendingRemoval(device: device, delType: "oneScreen", screenName: screen.name))
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 12))
                                        .foregroundStyle(phoneUnbound ? Color.beansComment : Color.red)
                                        .padding(6)
                                }
                                .buttonStyle(.plain)
                                .disabled(phoneUnbound || removingKey != nil)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.beansComment.opacity(0.08))
                }
                .padding(.leading, 46)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func deviceMetaParts(_ device: QQMusicAuth.QQLoginDevice) -> [String] {
        var parts: [String] = []
        if device.lastLoginTime > 0 {
            let prefix = selectedTab == .current ? "最近登录 " : "历史登录 "
            parts.append(prefix + Self.dateFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(device.lastLoginTime))))
        }
        if !device.location.isEmpty {
            parts.append(device.location)
        }
        return parts
    }

    private func requestRemove(_ target: PendingRemoval) {
        guard let data = result else { return }
        if data.isPhoneUnbound || data.phoneNo.isEmpty {
            ToastCenter.shared.show("账号未绑定手机号，无法移除设备")
            return
        }
        pendingRemoval = target
        if !cachedSMSCode.isEmpty {
            confirmQuickRemove = true
        } else {
            verifySheetItem = target
        }
    }

    @MainActor
    private func loadDevices() async {
        isLoading = true
        errorMessage = nil
        do {
            result = try await qqAuth.fetchLoginDevices(listCurrent: selectedTab.listCurrent)
        } catch {
            errorMessage = error.localizedDescription
            if result != nil {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
        isLoading = false
    }

    @MainActor
    private func executeRemove(_ target: PendingRemoval, smsCode: String) async -> String? {
        guard let data = result else { return "设备列表未加载" }
        let localDevice = data.devices.first(where: { $0.isLocalDevice })
        let curDeviceName = localDevice?.name ?? UIDevice.current.name
        let curDeviceModel = localDevice?.type ?? UIDevice.current.model

        removingKey = target.device.id
        let outcome = await qqAuth.removeLoginDevice(
            target.device,
            phoneNo: data.phoneNo,
            smsCode: smsCode,
            curDeviceName: curDeviceName,
            curDeviceModel: curDeviceModel,
            delType: target.delType,
            screenName: target.screenName
        )
        removingKey = nil

        switch outcome {
        case .success(let msg):
            BeansHaptics.success()
            ToastCenter.shared.show(msg)
            pendingRemoval = nil
            await loadDevices()
            return nil
        case .stillExceeded(let msg):
            ToastCenter.shared.show(msg)
            await loadDevices()
            return nil
        case .smsCodeExpired(let msg), .smsCodeInvalid(let msg):
            cachedSMSCode = ""
            ToastCenter.shared.show(msg)
            if verifySheetItem == nil {
                verifySheetItem = target
            }
            return msg
        case .frequencyLimit(let msg), .ticketExpired(let msg), .failure(let msg):
            ToastCenter.shared.show(msg)
            return msg
        }
    }

    private static func maskedPhone(_ raw: String) -> String {
        let digits = raw.filter(\.isNumber)
        if digits.count >= 7 {
            let prefix = digits.prefix(3)
            let suffix = digits.suffix(4)
            return "\(prefix)****\(suffix)"
        }
        return raw
    }

    private static func iconName(for device: QQMusicAuth.QQLoginDevice) -> String {
        let text = (device.name + " " + device.type).lowercased()
        if text.contains("ipad") || text.contains("pad") || text.contains("平板") {
            return "ipad"
        }
        if text.contains("mac") || text.contains("pc") || text.contains("windows") || text.contains("电脑") || text.contains("desktop") {
            return "laptopcomputer"
        }
        if text.contains("car") || text.contains("车") || !device.screens.isEmpty {
            return "car"
        }
        if text.contains("tv") || text.contains("电视") {
            return "tv"
        }
        if text.contains("watch") || text.contains("手表") {
            return "applewatch"
        }
        return "iphone"
    }
}

private struct DeviceVerifyCodeSheet: View {
    private struct CaptchaWebItem: Identifiable {
        let id = UUID()
        let url: URL
    }

    let deviceTitle: String
    let phoneNo: String
    let initialCode: String
    let onConfirm: (String) async -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var sending = false
    @State private var submitting = false
    @State private var cooldownSeconds = 0
    @State private var cooldownTask: Task<Void, Never>?
    @State private var message: String?
    @State private var isSuccessMessage = false
    @State private var captchaItem: CaptchaWebItem?

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop()
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("移除设备")
                            .font(BeansFont.appFont(13, .semibold))
                            .foregroundStyle(Color.beansComment)
                        Text(deviceTitle)
                            .font(BeansFont.appFont(15, .semibold))
                            .foregroundStyle(Color.beansLabel)
                        Text("将向绑定手机号 \(maskedPhone) 发送短信验证码")
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(Color.beansComment)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background {
                        BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }

                    HStack(spacing: 10) {
                        TextField("输入短信验证码", text: $code)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                            .font(BeansFont.appFont(15))
                            .foregroundStyle(Color.beansLabel)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .background {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(Color.beansComment.opacity(0.10))
                            }

                        Button {
                            BeansHaptics.tap()
                            Task { await sendCode() }
                        } label: {
                            Text(sending ? "发送中…" : (cooldownSeconds > 0 ? "\(cooldownSeconds)s" : "获取验证码"))
                                .font(BeansFont.appFont(13, .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 100)
                                .padding(.vertical, 12)
                                .background {
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill((sending || cooldownSeconds > 0) ? Color.beansComment.opacity(0.45) : Color.beansAmber)
                                }
                        }
                        .disabled(sending || cooldownSeconds > 0)
                    }

                    if let message, !message.isEmpty {
                        Text(message)
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(isSuccessMessage ? Color.beansAmber : Color.red)
                    }

                    Button {
                        BeansHaptics.tap()
                        Task { await submit() }
                    } label: {
                        HStack(spacing: 8) {
                            if submitting {
                                ProgressView().controlSize(.small).tint(.white)
                            }
                            Text(submitting ? "正在移除…" : "确认移除")
                                .font(BeansFont.appFont(14, .semibold))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(canSubmit ? Color.red : Color.beansComment.opacity(0.38))
                        }
                    }
                    .disabled(!canSubmit || submitting)

                    Spacer()
                }
                .padding(16)
            }
            .navigationTitle("安全验证")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
        .onAppear {
            if code.isEmpty && !initialCode.isEmpty {
                code = initialCode
            }
        }
        .onDisappear {
            cooldownTask?.cancel()
            cooldownTask = nil
        }
        .sheet(item: $captchaItem) { item in
            SecurityCaptchaSheet(url: item.url) {
                Task { await sendCode() }
            }
        }
    }

    private var canSubmit: Bool {
        !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var maskedPhone: String {
        let digits = phoneNo.filter(\.isNumber)
        if digits.count >= 7 {
            return "\(digits.prefix(3))****\(digits.suffix(4))"
        }
        return phoneNo
    }

    @MainActor
    private func sendCode() async {
        sending = true
        message = nil
        isSuccessMessage = false
        let res = await QQMusicAuth.shared.sendDeviceManageAuthCode(phoneNo: phoneNo)
        sending = false
        switch res {
        case .sent:
            isSuccessMessage = true
            message = "验证码已发送，请查收短信"
            startCooldown()
        case .captcha(let url):
            message = "请先完成安全验证"
            captchaItem = CaptchaWebItem(url: url)
        case .frequencyLimit:
            message = "操作过于频繁，请稍后再试"
        case .failure(let err):
            message = err
        }
    }

    @MainActor
    private func submit() async {
        submitting = true
        message = nil
        isSuccessMessage = false
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let err = await onConfirm(trimmed)
        submitting = false
        if let err {
            message = err
        } else {
            dismiss()
        }
    }

    private func startCooldown(_ seconds: Int = 60) {
        cooldownTask?.cancel()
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
}
