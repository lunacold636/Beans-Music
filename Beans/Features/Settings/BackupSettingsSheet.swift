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
        .confirmationDialog("导入备份将覆盖当前部分设置，是否继续？", isPresented: $showRestoreConfirm, titleVisibility: .visible) {
            Button("恢复", role: .destructive) {
                applyRestore(pendingRestore)
            }
            Button("取消", role: .cancel) {}
        }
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

    private static func isAccountBackupKey(_ key: String) -> Bool {
        key == "beans.user"
            || key.hasPrefix("beans.qqmusic.")
    }

    private static func isPrivacyBackupKey(_ key: String) -> Bool {
        key.hasPrefix("beans.search.")
            || key.hasPrefix("beans.log")
            || key.hasPrefix("beans.crash")
            || key.hasPrefix("beans.syncedPlaylistCache.")
            || key.hasPrefix("beans.detailSongsCache.")
            || key.hasPrefix("beans.player.playbackState")
            || key.hasPrefix("beans.fav.")
            || key == "beans.history"
            || key == "beans.playcounts"
            || key == "beans.launchInProgress"
    }

    private static func isSecretCredentialKey(_ key: String) -> Bool {
        key == "beans.qqmusic.cookie.v1" || key == "beans.qqmusic.refresh.v1"
    }

    private static func isSystemBackupKey(_ key: String) -> Bool {
        key.hasPrefix("Apple")
            || key.hasPrefix("NS")
            || key.hasPrefix("com.apple.")
            || key == "AddingEmojiKeybordHandled"
    }

    private static func isBackupCandidateKey(_ key: String) -> Bool {
        key.hasPrefix("beans.") && !isSystemBackupKey(key)
    }

    private static func isExcludedBackupKey(_ key: String, includeAccounts: Bool = false) -> Bool {
        (!includeAccounts && isAccountBackupKey(key))
            || isPrivacyBackupKey(key)
            || key == "beans.backup.meta"
            || key == "beans.font.restore"
    }

    /// 导出：收集本 App 设置，排除账号、搜索记录和日志，交给系统原生导出面板
    private func exportBackup(includeAccounts: Bool) {
        let defaults = UserDefaults.standard
        var payload: [String: Any] = [:]
        for (key, value) in defaults.dictionaryRepresentation() {
            guard Self.isBackupCandidateKey(key) else { continue }
            guard !Self.isExcludedBackupKey(key, includeAccounts: includeAccounts) else { continue }
            if let data = value as? Data, data.count > 2 * 1024 * 1024 { continue }
            let safe = backupJSONSafe(value)
            guard JSONSerialization.isValidJSONObject([key: safe]) else { continue }
            payload[key] = safe
        }
        if includeAccounts {
            let cookies = QQMusicAuth.shared.backupCookiesSnapshot
            if !cookies.isEmpty {
                payload["beans.qqmusic.cookie.v1"] = cookies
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
            "created": ISO8601DateFormatter().string(from: Date()),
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
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    /// 读取用户选择的备份文件并解析（后台线程读取 + 15MB 大小限制 + 清理临时副本），弹确认后恢复
    private func handleBackupImport(_ url: URL) {
        let maxBackupBytes: Int64 = 15 * 1024 * 1024
        Task.detached(priority: .userInitiated) {
            defer { try? FileManager.default.removeItem(at: url) }
            let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
            guard fileSize > 0, fileSize <= maxBackupBytes else {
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

    /// 恢复：把 JSON 备份中除账号敏感凭据、搜索记录和日志外的本 App 设置写回 UserDefaults；
    /// 登录凭据绝不落盘到明文 UserDefaults，仅经由 QQMusicAuth 写入 Keychain。
    private func applyRestore(_ json: [String: Any]?) {
        guard let json else { return }
        let defaults = UserDefaults.standard
        var count = 0
        for (key, value) in json {
            guard Self.isBackupCandidateKey(key) else { continue }
            guard !Self.isSecretCredentialKey(key) else { continue }
            guard !Self.isExcludedBackupKey(key, includeAccounts: true) else { continue }
            guard let restored = backupPlistSafe(value) else { continue }
            defaults.set(restored, forKey: key)
            count += 1
        }
        defaults.removeObject(forKey: "beans.qqmusic.cookie.v1")
        defaults.removeObject(forKey: "beans.qqmusic.refresh.v1")
        ThemeStore.shared.reloadFromDefaults()
        if let rawCookies = json["beans.qqmusic.cookie.v1"] as? [String: Any] {
            let cookies = rawCookies.reduce(into: [String: String]()) { result, pair in
                if let val = pair.value as? String, !val.isEmpty {
                    result[pair.key] = val
                }
            }
            var restoredMeta: QQMusicAuth.RefreshCredentialMeta?
            if let rawMeta = json["beans.qqmusic.refresh.v1"],
               JSONSerialization.isValidJSONObject(rawMeta),
               let metaData = try? JSONSerialization.data(withJSONObject: rawMeta) {
                restoredMeta = try? JSONDecoder().decode(QQMusicAuth.RefreshCredentialMeta.self, from: metaData)
            }
            if !cookies.isEmpty {
                let nick = json["beans.qqmusic.nickname.v1"] as? String
                QQMusicAuth.shared.importCookies(cookies, nickname: nick, refreshMeta: restoredMeta)
                count += 1
            }
        }
        BeansLogger.shared.log("恢复配置备份：\(count) 项设置", level: .info)
        if count > 0 {
            BeansHaptics.success()
            backupMessage = "已恢复 \(count) 项设置，部分设置需重启应用后完全生效"
            ToastCenter.shared.show("已恢复 \(count) 项设置")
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

    private func backupPlistSafe(_ value: Any) -> Any? {
        if let dict = value as? [String: Any], dict.count == 1,
           let b64 = dict["__beansData__"] as? String,
           let data = Data(base64Encoded: b64) {
            return data
        }
        if value is String || value is NSNumber { return value }
        if let array = value as? [Any] {
            let mapped = array.compactMap { backupPlistSafe($0) }
            return mapped.count == array.count ? mapped : nil
        }
        if let dict = value as? [String: Any] {
            var result: [String: Any] = [:]
            for (k, v) in dict {
                guard let mv = backupPlistSafe(v) else { return nil }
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
