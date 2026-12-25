import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct BackupSettingsSheet: View {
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
                    Button(AppCopy.Action.done) { dismiss() }
                }
            }
            .beansToastOverlay()
        }
        .fileExporter(
            isPresented: $showExportBackup,
            document: backupDoc,
            contentType: .json,
            defaultFilename: BackupService.defaultFilename()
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
            Button(AppCopy.Action.cancel, role: .cancel) {
                pendingRestore = nil
            }
        } message: {
            Text(restoreConfirmMessage)
        }
    }

    private var pendingRestoreContainsCredentials: Bool {
        BackupService.containsCredentials(pendingRestore)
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

    private func exportBackup(includeAccounts: Bool) {
        guard let result = BackupService.makeBackupData(includeAccounts: includeAccounts) else {
            backupMessage = "备份生成失败：存在无法序列化的设置项"
            ToastCenter.shared.show("备份生成失败")
            return
        }
        backupDoc = BackupDocument(data: result.data)
        backupMessage = nil
        showExportBackup = true
    }

    private func handleBackupImport(_ url: URL) {
        Task {
            let result = await BackupService.readBackupJSON(at: url)
            await MainActor.run {
                switch result {
                case .success(let json):
                    pendingRestore = json
                    showRestoreConfirm = true
                case .failure(let error):
                    let message = error.localizedDescription
                    backupMessage = "导入失败：\(message)"
                    ToastCenter.shared.show(message)
                }
            }
        }
    }

    private func applyRestore(_ json: [String: Any]?) {
        defer { pendingRestore = nil }
        guard let json else { return }
        let summary = BackupService.restore(from: json)
        let count = summary.restoredCount
        if count > 0 {
            BeansHaptics.success()
            if summary.credentialRejected {
                backupMessage = "已恢复 \(count) 项设置；备份中的账号凭证无效，已跳过导入"
                ToastCenter.shared.show("已恢复 \(count) 项设置（凭证无效已跳过）")
            } else {
                backupMessage = "已恢复 \(count) 项设置，部分设置需重启应用后完全生效"
                ToastCenter.shared.show("已恢复 \(count) 项设置")
            }
        } else if summary.credentialRejected {
            backupMessage = "备份中的账号凭证无效，未恢复任何设置"
            ToastCenter.shared.show("备份中的账号凭证无效")
        } else {
            backupMessage = "备份中未找到可恢复的设置"
        }
    }
}

// MARK: - 配置备份文档（SwiftUI 原生 fileExporter 导出）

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

// MARK: - 配置备份文件选择器（UIDocumentPicker 封装）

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
