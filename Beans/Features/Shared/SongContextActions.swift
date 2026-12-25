import SwiftUI
import UIKit

// MARK: - 通用歌曲长按菜单项与弹窗（歌单 / 搜索 / 榜单 / 歌手 / 本地歌曲 / 队列复用）

enum SongContextSheet: Identifiable {
    case info(Song)
    case addToPlaylist(Song)
    case addToPlaylistBatch([Song], onComplete: (() -> Void)? = nil)

    var id: String {
        switch self {
        case .info(let song): return "info-\(song.identityKey)"
        case .addToPlaylist(let song): return "add-\(song.identityKey)"
        case .addToPlaylistBatch(let songs, _):
            let firstKey = songs.first?.identityKey ?? "empty"
            return "add-batch-\(songs.count)-\(firstKey)"
        }
    }
}

/// 统一渲染歌曲上下文弹窗，供各 Feature 页复用，避免重复 switch 分发。
struct SongContextSheetContent: View {
    let sheet: SongContextSheet

    var body: some View {
        switch sheet {
        case .info(let song):
            SongInfoSheet(song: song)
        case .addToPlaylist(let song):
            AddToPlaylistSheet(song: song)
        case .addToPlaylistBatch(let songs, let onComplete):
            AddToPlaylistSheet(songs: songs, onComplete: onComplete)
        }
    }
}

/// 全 App 统一歌曲长按菜单：收口下一首播放、下载歌曲、立即播放、添加到歌单、复制与歌曲信息。
struct SongContextMenuContent: View {
    let song: Song
    var showPlayNext: Bool = true
    var showDownload: Bool = true
    var showPlayNow: Bool = true
    var onPlayNow: (() -> Void)? = nil
    let onAddToPlaylist: () -> Void
    let onShowInfo: () -> Void
    var onEnterMultiSelect: (() -> Void)? = nil

    var body: some View {
        if showPlayNext {
            Button {
                PlayerManager.active?.playNext(song)
            } label: {
                Label(AppCopy.Action.playNext, systemImage: "text.line.first.and.arrowtriangle.forward")
            }
        }
        if showDownload {
            Button {
                Task { await Self.downloadSong(song) }
            } label: {
                Label("下载歌曲", systemImage: "arrow.down.circle")
            }
        }
        if showPlayNow, let onPlayNow {
            Button(action: onPlayNow) {
                Label(AppCopy.Action.playNow, systemImage: "play.fill")
            }
        }
        if let onEnterMultiSelect {
            Button {
                BeansHaptics.tap()
                onEnterMultiSelect()
            } label: {
                Label(AppCopy.Action.multiSelect, systemImage: "checkmark.circle")
            }
        }
        SongCommonMenuActions(
            song: song,
            onAddToPlaylist: onAddToPlaylist,
            onShowInfo: onShowInfo
        )
    }

    @MainActor
    static func downloadSong(
        _ song: Song,
        quality requestedQuality: BeansAudioQuality? = nil,
        persistQuality: Bool = false
    ) async {
        guard !DownloadManager.shared.isDownloading(song) else {
            ToastCenter.shared.show("正在下载：\(song.name)")
            return
        }
        let quality = requestedQuality ?? BeansAudioQuality.downloadCurrent
        if persistQuality {
            UserDefaults.standard.set(quality.rawValue, forKey: BeansAudioQuality.downloadStorageKey)
        }
        BeansHaptics.medium()
        ToastCenter.shared.show("开始下载：\(song.name)（\(quality.displayName)）")
        let result = await DownloadManager.shared.download(song: song, quality: quality)
        switch result {
        case .success(let downloaded):
            BeansHaptics.success()
            if downloaded.downgraded {
                ToastCenter.shared.show("已保存到「本地歌曲」（降级为 \(downloaded.actualQuality.displayName)）", duration: 3)
            } else {
                ToastCenter.shared.show("已保存到「本地歌曲」（\(downloaded.actualQuality.displayName)）", duration: 2.5)
            }
            BeansLogger.shared.log(
                "下载完成并持久化到本地歌曲：\(song.name)（请求=\(downloaded.requestedQuality.rawValue) 实际=\(downloaded.actualQuality.rawValue)\(downloaded.downgraded ? "，已自动降级" : "")）",
                level: .info
            )
        case .failure(let error):
            BeansLogger.shared.log("下载失败：\(song.name) - \(error.localizedDescription)", level: .error)
            ToastCenter.shared.show("下载失败：\(error.localizedDescription)", duration: 3)
        }
    }
}

struct SongCommonMenuActions: View {
    let song: Song
    let onAddToPlaylist: () -> Void
    let onShowInfo: () -> Void

    var body: some View {
        Button {
            BeansHaptics.tap()
            onAddToPlaylist()
        } label: {
            Label(AppCopy.Action.addToPlaylist, systemImage: "text.badge.plus")
        }
        Divider()
        Button {
            let text = song.copyTitleAndArtistText
            UIPasteboard.general.string = text
            BeansHaptics.tap()
            ToastCenter.shared.show("已复制：\(text)")
        } label: {
            Label("复制歌名 - 歌手", systemImage: "doc.on.doc")
        }
        Button {
            BeansHaptics.tap()
            onShowInfo()
        } label: {
            Label("歌曲信息", systemImage: "info.circle")
        }
    }
}

private struct SongContextSheetModifier: ViewModifier {
    @Binding var sheet: SongContextSheet?

    func body(content: Content) -> some View {
        content
            .environment(\.beansSongContextAction) { action in
                sheet = action
            }
            .sheet(item: $sheet) { item in
                SongContextSheetContent(sheet: item)
            }
    }
}

extension View {
    func beansSongContextSheet(_ sheet: Binding<SongContextSheet?>) -> some View {
        modifier(SongContextSheetModifier(sheet: sheet))
    }
}

// MARK: - 歌曲信息弹窗

struct SongInfoSheet: View {
    let song: Song

    @Environment(\.dismiss) private var dismiss
    @State private var copiedFieldID: String?
    @State private var copyResetTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop()
                ScrollView {
                    VStack(spacing: 16) {
                        headerCard
                        detailsCard
                        GlassButton(title: "复制歌名 - 歌手", systemName: "doc.on.doc", prominent: true) {
                            copyValue(song.copyTitleAndArtistText, label: "歌名与歌手", fieldID: "combined")
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 84)
                }
            }
            .navigationTitle("歌曲信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppCopy.Action.done) { dismiss() }
                }
            }
            .overlay(alignment: .bottom) {
                ToastView(center: ToastCenter.shared)
            }
            .onDisappear {
                copyResetTask?.cancel()
                copyResetTask = nil
            }
        }
    }

    private var headerCard: some View {
        HStack(alignment: .center, spacing: 14) {
            CoverImage(url: song.coverURL, size: 72, cornerRadius: 14)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 6) {
                    Text(song.name)
                        .font(BeansFont.appFont(17, .bold))
                        .foregroundStyle(Color.beansLabel)
                        .fixedSize(horizontal: false, vertical: true)
                    if song.isVIP {
                        VIPBadgeView(text: "VIP")
                    }
                }
                Text(song.artists.isEmpty ? "未知歌手" : song.artists)
                    .font(BeansFont.appFont(14, .medium))
                    .foregroundStyle(Color.beansComment)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 20, style: .continuous)) }
    }

    private var detailsCard: some View {
        VStack(spacing: 0) {
            infoRow(
                id: "name",
                title: "歌名",
                value: song.name,
                copyable: !song.name.isEmpty
            )
            Divider().overlay(Color.beansComment.opacity(0.15))
            infoRow(
                id: "artists",
                title: "歌手",
                value: song.artists.isEmpty ? "未知歌手" : song.artists,
                copyable: !song.artists.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            )
            if !song.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Divider().overlay(Color.beansComment.opacity(0.15))
                infoRow(
                    id: "album",
                    title: "专辑",
                    value: song.album,
                    copyable: true
                )
            }
            Divider().overlay(Color.beansComment.opacity(0.15))
            infoRow(
                id: "duration",
                title: "时长",
                value: song.formattedDuration,
                copyable: false
            )
            Divider().overlay(Color.beansComment.opacity(0.15))
            infoRow(
                id: "rights",
                title: "曲库权益",
                value: song.isVIP ? "VIP / 付费" : "免费",
                copyable: false
            )
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 20, style: .continuous)) }
    }

    private func infoRow(id: String, title: String, value: String, copyable: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title)
                .font(BeansFont.appFont(13, .medium))
                .foregroundStyle(Color.beansComment)
                .frame(width: 58, alignment: .leading)
            Text(value)
                .font(BeansFont.appFont(14, .regular))
                .foregroundStyle(Color.beansLabel)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            if copyable {
                Button {
                    copyValue(value, label: title, fieldID: id)
                } label: {
                    Image(systemName: copiedFieldID == id ? "checkmark.circle.fill" : "doc.on.doc")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(copiedFieldID == id ? Color.beansSage : Color.beansAmber)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("复制\(title)")
            }
        }
        .padding(.vertical, 11)
    }

    private func copyValue(_ text: String, label: String, fieldID: String) {
        UIPasteboard.general.string = text
        BeansHaptics.tap()
        copiedFieldID = fieldID
        ToastCenter.shared.show("已复制\(label)：\(text)")
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            if copiedFieldID == fieldID {
                copiedFieldID = nil
            }
        }
    }
}
