import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct BackupSettingsSheet: View {
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss

    @State private var backupIncludeAccounts = false
    @State private var backupDoc: BackupDocument?
    @State private var showExportBackup = false
    @State private var showRestorePicker = false
    @State private var pickedBackupURL: URL?
    @State private var pendingRestore: [String: Any]?
    @State private var showRestoreConfirm = false
    @State private var backupMessage: String?

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(spacing: 10) {
                            Toggle("备份登录信息", isOn: $backupIncludeAccounts)
                                .tint(Color.beansAmber)
                                .font(BeansFont.appFont(14))
                            Divider().opacity(0.35)
                            Text("默认不带账号登录信息；开启后会将登录凭证（含续期密钥）明文写入备份文件，请妥善保管勿分享他人")
                                .font(BeansFont.appFont(11))
                                .foregroundStyle(Color.beansComment)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(16)
                        .background {
                            BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        }

                        HStack(spacing: 10) {
                            backupActionButton(icon: "square.and.arrow.up", title: "导出备份") {
                                BeansHaptics.tap()
                                exportBackup(includeAccounts: backupIncludeAccounts)
                            }
                            backupActionButton(icon: "square.and.arrow.down", title: "导入恢复") {
                                BeansHaptics.tap()
                                showRestorePicker = true
                            }
                        }

                        if let backupMessage {
                            Text(backupMessage)
                                .font(BeansFont.appFont(12))
                                .foregroundStyle(Color.beansComment)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 4)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .scrollIndicators(.hidden)
            }
            .navigationTitle("备份与恢复")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .beansToastOverlay()
        }
        .fileExporter(
            isPresented: $showExportBackup,
            document: backupDoc,
            contentType: .json,
            defaultFilename: "Beans设置备份-\(Self.backupDateString())"
        ) { result in
            switch result {
            case .success:
                backupMessage = "配置备份已导出"
                ToastCenter.shared.show("配置备份已导出")
            case .failure(let error):
                backupMessage = "导出失败：\(error.localizedDescription)"
                ToastCenter.shared.show("导出失败")
            }
        }
        .fullScreenCover(isPresented: $showRestorePicker, onDismiss: {
            if let url = pickedBackupURL {
                pickedBackupURL = nil
                handleBackupImport(url)
            }
        }) {
            BackupDocumentPicker(
                onPick: { url in
                    pickedBackupURL = url
                    showRestorePicker = false
                },
                onCancel: {
                    showRestorePicker = false
                }
            )
            .ignoresSafeArea()
        }
        .confirmationDialog(
            restoreConfirmTitle,
            isPresented: $showRestoreConfirm,
            titleVisibility: .visible
        ) {
            Button("恢复", role: .destructive) {
                let snapshot = pendingRestore
                pendingRestore = nil
                applyRestore(snapshot)
            }
            Button("取消", role: .cancel) {
                pendingRestore = nil
            }
        } message: {
            Text(restoreConfirmMessage)
        }
    }

    private var pendingRestoreContainsCredentials: Bool {
        guard let pendingRestore else { return false }
        if let rawCookies = pendingRestore["beans.qqmusic.cookie.v1"] as? [String: Any], !rawCookies.isEmpty {
            return true
        }
        if pendingRestore["beans.qqmusic.refresh.v1"] != nil {
            return true
        }
        return false
    }

    private var restoreConfirmTitle: String {
        pendingRestoreContainsCredentials
            ? "此备份包含账号登录凭证"
            : "导入备份将覆盖当前部分设置，是否继续？"
    }

    private var restoreConfirmMessage: String {
        pendingRestoreContainsCredentials
            ? "恢复后将覆盖当前设置及已登录的 QQ 音乐账号凭证，请确认该备份来源可信。"
            : "将仅恢复允许的应用偏好设置，不会影响账号凭证与播放历史。"
    }

    private func backupActionButton(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                Text(LocalizedStringKey(title))
            }
            .font(BeansFont.appFont(14, .semibold))
            .foregroundStyle(Color.beansLabel)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background {
                BeansGlass(shape: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.95))
    }

    private static let maxPerKeyDataBytes = 2 * 1024 * 1024
    private static let maxTotalDecodedBytes = 10 * 1024 * 1024

    private static let isoFormatter: ISO8601DateFormatter = ISO8601DateFormatter()
    private static let backupDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    /// 显式白名单：仅允许备份/恢复非凭据、非隐私、非缓存的应用设置键。
    private static let safeBackupKeys: Set<String> = [
        AppSettings.Key.audioQuality,
        AppSettings.Key.downloadAudioQuality,
        AppSettings.Key.autoResumeLast,
        AppSettings.Key.autoSkipOnFailure,
        AppSettings.Key.mixesWithOthers,
        AppSettings.Key.hapticsEnabled,
        AppSettings.Key.showSongVIPBadge,
        AppSettings.Key.tabLabelsVisible,
        AppSettings.Key.lyricTranslation,
        AppSettings.Key.lyricOffset,
        AppSettings.Key.accent,
        AppSettings.Key.customAccent,
        AppSettings.Key.librarySectionOrder,
        AppSettings.Key.syncedPlaylistOrder,
        AppSettings.Key.playMode,
        AppSettings.Key.lastLyricsPage,
        AppSettings.Key.audioCacheMaxSizeMB,
        AppSettings.Key.audioCacheWifiOnly,
        AppSettings.Key.equalizerEnabled,
        AppSettings.Key.equalizerBandGains,
        AppSettings.Key.equalizerPreset,
        AppSettings.Key.equalizerCustomPresetName,
        AppSettings.Key.equalizerCustomPresets,
        AppSettings.Key.equalizerPreampGain,
    ]

    /// 导出：收集白名单内本 App 设置，按需附带登录凭证（写入独立字段），交给系统原生导出面板
    private func exportBackup(includeAccounts: Bool) {
        let defaults = UserDefaults.standard
        var payload: [String: Any] = [:]
        for key in Self.safeBackupKeys {
            guard let value = defaults.object(forKey: key) else { continue }
            if let data = value as? Data, data.count > Self.maxPerKeyDataBytes { continue }
            let safe = backupJSONSafe(value)
            guard JSONSerialization.isValidJSONObject([key: safe]) else { continue }
            payload[key] = safe
        }
        if includeAccounts {
            let cookies = QQMusicAuth.shared.backupCookiesSnapshot
            if !cookies.isEmpty {
                payload["beans.qqmusic.cookie.v1"] = cookies
            }
            if !QQMusicAuth.shared.nickname.isEmpty {
                payload["beans.qqmusic.nickname.v1"] = QQMusicAuth.shared.nickname
            }
            if let meta = QQMusicAuth.shared.loadRefreshMetaFromKeychain(),
               let metaData = try? JSONEncoder().encode(meta),
               let metaObj = try? JSONSerialization.jsonObject(with: metaData) {
                payload["beans.qqmusic.refresh.v1"] = metaObj
            }
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        payload["beans.backup.meta"] = [
            "app": "Beans Music",
            "created": Self.isoFormatter.string(from: Date()),
            "version": version,
            "includedAccounts": includeAccounts,
            "excluded": [
                includeAccounts ? nil : "account",
                "search history",
                "logs",
            ].compactMap { $0 }.joined(separator: ", "),
        ] as [String: Any]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else {
            backupMessage = "备份生成失败：存在无法序列化的设置项"
            ToastCenter.shared.show("备份生成失败")
            return
        }
        backupDoc = BackupDocument(data: data)
        backupMessage = nil
        BeansLogger.shared.log("导出配置备份（\(payload.count) 项，账号=\(includeAccounts ? "包含" : "排除")）", level: .info)
        showExportBackup = true
    }

    private static func backupDateString() -> String {
        backupDateFormatter.string(from: Date())
    }

    /// 读取用户选择的备份文件并解析（后台线程读取 + 15MB 大小限制 + 常规文件校验 + 清理临时副本），弹确认后恢复
    private func handleBackupImport(_ url: URL) {
        let maxBackupBytes = 15 * 1024 * 1024
        Task.detached(priority: .userInitiated) {
            defer { try? FileManager.default.removeItem(at: url) }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let fileSize = values.fileSize,
                  fileSize > 0,
                  fileSize <= maxBackupBytes else {
                await MainActor.run {
                    backupMessage = "导入失败：备份文件过大或不可读取"
                    ToastCenter.shared.show("备份文件过大或不可读取")
                }
                return
            }
            guard let data = try? Data(contentsOf: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                await MainActor.run {
                    backupMessage = "导入失败：备份文件解析失败"
                    ToastCenter.shared.show("备份文件解析失败")
                }
                return
            }
            await MainActor.run {
                pendingRestore = json
                showRestoreConfirm = true
            }
        }
    }

    /// 恢复：仅把白名单内的本 App 设置写回 UserDefaults；
    /// 登录凭据绝不落盘到明文 UserDefaults，仅在通过有效性校验后经由 QQMusicAuth 写入 Keychain。
    private func applyRestore(_ json: [String: Any]?) {
        defer { pendingRestore = nil }
        guard let json else { return }
        let defaults = UserDefaults.standard
        var count = 0
        var totalDecodedBytes = 0
        for (key, value) in json {
            guard Self.safeBackupKeys.contains(key) else { continue }
            guard let restored = backupPlistSafe(value, totalDecodedBytes: &totalDecodedBytes) else { continue }
            defaults.set(restored, forKey: key)
            count += 1
        }
        if json[AppSettings.Key.accent] != nil && json[AppSettings.Key.customAccent] == nil {
            defaults.removeObject(forKey: AppSettings.Key.customAccent)
        }
        defaults.removeObject(forKey: "beans.qqmusic.cookie.v1")
        defaults.removeObject(forKey: "beans.qqmusic.refresh.v1")
        ThemeStore.shared.reloadFromDefaults()
        BeansEqualizer.shared.reloadFromDefaults()
        PlayerManager.active?.reloadPreferencesFromDefaults()
        AudioCacheManager.shared.enforceLimit()
        NotificationCenter.default.post(name: .beansLibrarySectionOrderDidUpdate, object: nil)
        var credentialRejected = false
        if let rawCookies = json["beans.qqmusic.cookie.v1"] as? [String: Any] {
            let cookies = rawCookies.reduce(into: [String: String]()) { result, pair in
                if let val = pair.value as? String, !val.isEmpty {
                    result[pair.key] = val
                }
            }
            if QQMusicAuth.shared.hasValidLogin(cookies) {
                var restoredMeta: QQMusicAuth.RefreshCredentialMeta?
                if let rawMeta = json["beans.qqmusic.refresh.v1"],
                   JSONSerialization.isValidJSONObject(rawMeta),
                   let metaData = try? JSONSerialization.data(withJSONObject: rawMeta) {
                    restoredMeta = try? JSONDecoder().decode(QQMusicAuth.RefreshCredentialMeta.self, from: metaData)
                }
                let nick = json["beans.qqmusic.nickname.v1"] as? String
                QQMusicAuth.shared.importCookies(cookies, nickname: nick, refreshMeta: restoredMeta)
                count += 1
            } else if !cookies.isEmpty {
                credentialRejected = true
            }
        }
        BeansLogger.shared.log("恢复配置备份：\(count) 项设置", level: .info)
        if count > 0 {
            BeansHaptics.success()
            if credentialRejected {
                backupMessage = "已恢复 \(count) 项设置；备份中的账号凭证无效，已跳过导入"
                ToastCenter.shared.show("已恢复 \(count) 项设置（凭证无效已跳过）")
            } else {
                backupMessage = "已恢复 \(count) 项设置，部分设置需重启应用后完全生效"
                ToastCenter.shared.show("已恢复 \(count) 项设置")
            }
        } else if credentialRejected {
            backupMessage = "备份中的账号凭证无效，未恢复任何设置"
            ToastCenter.shared.show("备份中的账号凭证无效")
        } else {
            backupMessage = "备份中未找到可恢复的设置"
        }
    }

    private func backupJSONSafe(_ value: Any) -> Any {
        if let data = value as? Data {
            return ["__beansData__": data.base64EncodedString()]
        }
        if let date = value as? Date { return date.timeIntervalSince1970 }
        if let dict = value as? [String: Any] { return dict.mapValues { backupJSONSafe($0) } }
        if let array = value as? [Any] { return array.map { backupJSONSafe($0) } }
        if let dict = value as? [String: String] { return dict }
        if let array = value as? [String] { return array }
        return value
    }

    private func backupPlistSafe(_ value: Any, totalDecodedBytes: inout Int) -> Any? {
        if let dict = value as? [String: Any], dict.count == 1,
           let b64 = dict["__beansData__"] as? String {
            // 先按 base64 长度预估上限，避免先分配超大缓冲再丢弃
            let maxEncodedLength = ((Self.maxPerKeyDataBytes + 2) / 3) * 4 + 4
            guard b64.utf8.count <= maxEncodedLength,
                  let data = Data(base64Encoded: b64),
                  data.count <= Self.maxPerKeyDataBytes,
                  totalDecodedBytes + data.count <= Self.maxTotalDecodedBytes else {
                return nil
            }
            totalDecodedBytes += data.count
            return data
        }
        if value is String || value is NSNumber { return value }
        if let array = value as? [Any] {
            var mapped: [Any] = []
            mapped.reserveCapacity(array.count)
            for item in array {
                guard let mv = backupPlistSafe(item, totalDecodedBytes: &totalDecodedBytes) else { return nil }
                mapped.append(mv)
            }
            return mapped
        }
        if let dict = value as? [String: Any] {
            var result: [String: Any] = [:]
            for (k, v) in dict {
                guard let mv = backupPlistSafe(v, totalDecodedBytes: &totalDecodedBytes) else { return nil }
                result[k] = mv
            }
            return result
        }
        return nil
    }
}

// MARK: - 配置备份文档（SwiftUI 原生 fileExporter 导出，稳定可靠）

struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
// MARK: - 配置备份文件选择器（UIDocumentPicker 封装：比 SwiftUI fileImporter 稳定，所有文件可选）

struct BackupDocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    var onCancel: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.json, .plainText, .item], asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: BackupDocumentPicker
        init(_ parent: BackupDocumentPicker) { self.parent = parent }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else {
                parent.onCancel?()
                return
            }
            parent.onPick(url)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.onCancel?()
        }
    }
}
