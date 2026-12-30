import SwiftUI
import UIKit

// MARK: - 通用歌曲长按菜单项与弹窗（歌单 / 搜索 / 榜单 / 歌手 / 本地歌曲 / 队列复用）

enum SongContextSheet: Identifiable {
    case info(Song)
    case addToPlaylist(Song)
    case addToPlaylistBatch([Song], onComplete: (() -> Void)? = nil)
    case viewArtist(Song)
    case viewAlbum(Song)

    var id: String {
        switch self {
        case .info(let song): return "info-\(song.identityKey)"
        case .addToPlaylist(let song): return "add-\(song.identityKey)"
        case .addToPlaylistBatch(let songs, _):
            let firstKey = songs.first?.identityKey ?? "empty"
            return "add-batch-\(songs.count)-\(firstKey)"
        case .viewArtist(let song): return "artist-\(song.identityKey)"
        case .viewAlbum(let song): return "album-\(song.identityKey)"
        }
    }
}

/// 统一渲染歌曲上下文弹窗，供各 Feature 页复用，避免重复 switch 分发。
struct SongContextSheetContent: View {
    @EnvironmentObject private var player: PlayerManager
    let sheet: SongContextSheet

    var body: some View {
        switch sheet {
        case .info(let song):
            SongInfoSheet(song: song)
        case .addToPlaylist(let song):
            AddToPlaylistSheet(song: song)
        case .addToPlaylistBatch(let songs, let onComplete):
            AddToPlaylistSheet(songs: songs, onComplete: onComplete)
        case .viewArtist(let song):
            SongArtistContextSheet(song: song)
                .environmentObject(player)
                .environmentObject(player.highlightState)
        case .viewAlbum(let song):
            SongAlbumContextSheet(song: song)
                .environmentObject(player)
                .environmentObject(player.highlightState)
        }
    }
}

private struct SongArtistContextSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: PlayerManager
    let song: Song
    @State private var selectedArtist: String?
    @State private var selectedDetent: PresentationDetent

    private let names: [String]
    private let pickerDetent: PresentationDetent

    init(song: Song) {
        self.song = song
        let normalized = song.artists
            .replacingOccurrences(of: " / ", with: "/")
            .replacingOccurrences(of: "、", with: "/")
            .replacingOccurrences(of: "，", with: "/")
            .replacingOccurrences(of: ", ", with: "/")
        var seen = Set<String>()
        let parsed = normalized
            .split(separator: "/")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        self.names = parsed
        let detent: PresentationDetent = .height(min(CGFloat(120 + parsed.count * 64), 380))
        self.pickerDetent = detent
        _selectedDetent = State(initialValue: parsed.count > 1 ? detent : .large)
    }

    var body: some View {
        Group {
            if let chosen = selectedArtist {
                ArtistHomeSheet(
                    artistName: chosen,
                    artistSource: .qq,
                    managesPresentationDetents: false
                )
                .environmentObject(player)
                .environmentObject(player.highlightState)
            } else if names.count == 1 {
                ArtistHomeSheet(
                    artistName: names[0],
                    artistSource: .qq,
                    managesPresentationDetents: false
                )
                .environmentObject(player)
                .environmentObject(player.highlightState)
            } else if names.count > 1 {
                ArtistPickerSheet(
                    artists: names,
                    managesPresentationDetents: false
                ) { selected in
                    withAnimation(.easeInOut(duration: 0.25)) {
                        selectedDetent = .large
                        selectedArtist = selected
                    }
                }
            } else {
                NavigationStack {
                    ZStack {
                        GlassBackdrop()
                        EmptyStateView(icon: "person.circle", text: "当前歌曲暂无歌手信息")
                    }
                    .navigationTitle("查看歌手")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(AppCopy.Action.done) { dismiss() }
                        }
                    }
                }
            }
        }
        .presentationDetents(
            names.count > 1 ? [pickerDetent, .large] : [.large],
            selection: $selectedDetent
        )
        .presentationDragIndicator(.visible)
    }
}

private struct SongAlbumContextSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: PlayerManager
    let song: Song
    @State private var resolvedAlbum: Album?
    @State private var isResolving = false

    private var immediateAlbum: Album? {
        guard let mid = song.qqAlbumMid, !mid.isEmpty else { return nil }
        let albumName = song.album.trimmingCharacters(in: .whitespacesAndNewlines)
        return Album(
            id: mid,
            name: albumName.isEmpty ? song.name : albumName,
            artistName: song.artists,
            coverURL: song.coverURL,
            source: .qq
        )
    }

    var body: some View {
        if let album = immediateAlbum ?? resolvedAlbum {
            AlbumDetailView(album: album)
                .environmentObject(player)
                .environmentObject(player.highlightState)
        } else {
            NavigationStack {
                ZStack {
                    GlassBackdrop()
                    if isResolving {
                        LoadingStateView()
                    } else {
                        EmptyStateView(icon: "opticaldisc", text: "当前歌曲暂无专辑信息")
                    }
                }
                .navigationTitle("查看专辑")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(AppCopy.Action.done) { dismiss() }
                    }
                }
            }
            .task(id: song.identityKey) {
                guard immediateAlbum == nil, resolvedAlbum == nil else { return }
                isResolving = true
                let found = await QQMusicAPI.shared.resolveAlbum(for: song)
                guard !Task.isCancelled else { return }
                resolvedAlbum = found
                isResolving = false
            }
        }
    }
}

private struct SongDownloadContextMenuItem: View {
    @ObservedObject private var downloadedSongs = DownloadedSongsStore.shared
    @ObservedObject private var downloadManager = DownloadManager.shared
    let song: Song

    var body: some View {
        if downloadManager.isDownloading(song) {
            Button {} label: {
                Label("正在下载...", systemImage: "arrow.down.circle")
            }
            .disabled(true)
        } else if let record = downloadedSongs.match(song) {
            Menu {
                Menu("切换音质重新下载") {
                    ForEach(BeansAudioQuality.allCases) { quality in
                        Button(quality.displayName) {
                            Task { await SongContextMenuContent.downloadSong(song, quality: quality, persistQuality: true) }
                        }
                    }
                }
                Button("删除本地文件", role: .destructive) {
                    DownloadedSongsStore.shared.delete(record)
                    BeansHaptics.tap()
                    ToastCenter.shared.show("已删除本地文件「\(song.name)」")
                }
            } label: {
                Label("已下载（\(record.qualityBadge)）", systemImage: "checkmark.circle.fill")
            }
        } else {
            Button {
                Task { await SongContextMenuContent.downloadSong(song) }
            } label: {
                Label("下载歌曲", systemImage: "arrow.down.circle")
            }
        }
    }
}

/// 全 App 统一歌曲长按菜单（按语义分组）：
/// 组 1（歌曲操作）：下一首播放 / 添加到歌单 / 下载歌曲
/// 组 2（查看与信息）：查看歌手 / 查看专辑 / 歌曲信息 / 复制歌名 - 歌手
struct SongContextMenuContent: View {
    let song: Song
    var showPlayNext: Bool = true
    var showDownload: Bool = true
    var showViewArtist: Bool = true
    var showViewAlbum: Bool = true
    let onAddToPlaylist: () -> Void
    let onViewArtist: () -> Void
    let onViewAlbum: () -> Void
    let onShowInfo: () -> Void

    var body: some View {
        // 组 1：歌曲操作
        if showPlayNext {
            Button {
                PlayerManager.active?.playNext(song)
            } label: {
                Label(AppCopy.Action.playNext, systemImage: "text.line.first.and.arrowtriangle.forward")
            }
        }
        Button {
            BeansHaptics.tap()
            onAddToPlaylist()
        } label: {
            Label(AppCopy.Action.addToPlaylist, systemImage: "text.badge.plus")
        }
        if showDownload {
            SongDownloadContextMenuItem(song: song)
        }

        Divider()

        // 组 2：查看与信息
        if showViewArtist {
            Button {
                BeansHaptics.tap()
                onViewArtist()
            } label: {
                Label("查看歌手", systemImage: "person.circle")
            }
        }
        if showViewAlbum {
            Button {
                BeansHaptics.tap()
                onViewAlbum()
            } label: {
                Label("查看专辑", systemImage: "opticaldisc")
            }
        }
        Button {
            BeansHaptics.tap()
            onShowInfo()
        } label: {
            Label("歌曲信息", systemImage: "info.circle")
        }
        Button {
            let text = song.copyTitleAndArtistText
            UIPasteboard.general.string = text
            BeansHaptics.tap()
            ToastCenter.shared.show("已复制：\(text)")
        } label: {
            Label("复制歌名 - 歌手", systemImage: "doc.on.doc")
        }
    }

    @MainActor
    static func toggleFavorite(_ song: Song) {
        let store = FavoritesStore.shared
        guard !store.isInFlight(song) else { return }
        let targetLiked = !store.isLiked(song)
        Task { @MainActor in
            let ok = await store.setLiked(song, liked: targetLiked)
            if ok {
                BeansHaptics.select()
                if QQMusicAuth.shared.isLoggedIn {
                    ToastCenter.shared.show(targetLiked ? "已添加到 QQ 音乐「我的喜欢」" : "已从「我的喜欢」取消喜欢")
                } else {
                    ToastCenter.shared.show(targetLiked ? "已添加到本地「我的喜欢」" : "已取消喜欢")
                }
            } else {
                ToastCenter.shared.show("同步到 QQ 音乐「我的喜欢」失败，请检查登录状态")
            }
        }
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

/// 统一红心收藏按钮（复用在歌单 / 搜索 / 歌手 / 专辑列表右侧，`...` 菜单左侧）。
struct SongFavoriteButton: View {
    let isLiked: Bool
    var isInFlight: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isLiked ? "heart.fill" : "heart")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isLiked ? Color.beansFavorite : Color.beansComment)
                .frame(width: 34, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isInFlight)
        .accessibilityLabel(isLiked ? "取消喜欢" : "喜欢")
    }
}

/// 统一右侧「...」菜单按钮，代替列表行长按操作（主页推荐方块仍保留长按）。
/// 使用 `UIDeferredMenuElement.uncached` 在点击瞬间按需读取下载状态，避免每个列表行订阅全局下载 Store 引发级联重绘。
struct SongMoreMenuButton: View {
    let song: Song
    var showPlayNext: Bool = true
    var showDownload: Bool = true
    var showViewArtist: Bool = true
    var showViewAlbum: Bool = true
    let onAddToPlaylist: () -> Void
    let onViewArtist: () -> Void
    let onViewAlbum: () -> Void
    let onShowInfo: () -> Void
    var onDeleteLocal: (() -> Void)? = nil

    var body: some View {
        SongMoreMenuButtonRepresentable(
            song: song,
            showPlayNext: showPlayNext,
            showDownload: showDownload,
            showViewArtist: showViewArtist,
            showViewAlbum: showViewAlbum,
            onAddToPlaylist: onAddToPlaylist,
            onViewArtist: onViewArtist,
            onViewAlbum: onViewAlbum,
            onShowInfo: onShowInfo,
            onDeleteLocal: onDeleteLocal
        )
        .frame(width: 36, height: 36)
        .accessibilityLabel("更多操作：\(song.name)")
    }
}

private struct SongMoreMenuButtonRepresentable: UIViewRepresentable {
    let song: Song
    let showPlayNext: Bool
    let showDownload: Bool
    let showViewArtist: Bool
    let showViewAlbum: Bool
    let onAddToPlaylist: () -> Void
    let onViewArtist: () -> Void
    let onViewAlbum: () -> Void
    let onShowInfo: () -> Void
    let onDeleteLocal: (() -> Void)?

    final class Coordinator {
        var config: SongMoreMenuButtonRepresentable

        init(config: SongMoreMenuButtonRepresentable) {
            self.config = config
        }

        @MainActor
        func buildMenuElements() -> [UIMenuElement] {
            let current = config
            let song = current.song
            var result: [UIMenuElement] = []

            // 组 1：歌曲操作
            var actionItems: [UIMenuElement] = []
            if current.showPlayNext {
                actionItems.append(UIAction(
                    title: AppCopy.Action.playNext,
                    image: UIImage(systemName: "text.line.first.and.arrowtriangle.forward")
                ) { _ in
                    PlayerManager.active?.playNext(song)
                })
            }
            actionItems.append(UIAction(
                title: AppCopy.Action.addToPlaylist,
                image: UIImage(systemName: "text.badge.plus")
            ) { _ in
                BeansHaptics.tap()
                current.onAddToPlaylist()
            })
            if current.showDownload {
                if DownloadManager.shared.isDownloading(song) {
                    actionItems.append(UIAction(
                        title: "正在下载...",
                        image: UIImage(systemName: "arrow.down.circle"),
                        attributes: [.disabled]
                    ) { _ in })
                } else if let record = DownloadedSongsStore.shared.match(song) {
                    let qualityActions = BeansAudioQuality.allCases.map { quality in
                        UIAction(title: quality.displayName) { _ in
                            Task {
                                await SongContextMenuContent.downloadSong(
                                    song,
                                    quality: quality,
                                    persistQuality: true
                                )
                            }
                        }
                    }
                    let qualityMenu = UIMenu(title: "切换音质重新下载", children: qualityActions)
                    let deleteAction = UIAction(
                        title: "删除本地文件",
                        image: UIImage(systemName: "trash"),
                        attributes: [.destructive]
                    ) { _ in
                        DownloadedSongsStore.shared.delete(record)
                        BeansHaptics.tap()
                        ToastCenter.shared.show("已删除本地文件「\(song.name)」")
                    }
                    actionItems.append(UIMenu(
                        title: "已下载（\(record.qualityBadge)）",
                        image: UIImage(systemName: "checkmark.circle.fill"),
                        children: [qualityMenu, deleteAction]
                    ))
                } else {
                    actionItems.append(UIAction(
                        title: "下载歌曲",
                        image: UIImage(systemName: "arrow.down.circle")
                    ) { _ in
                        Task { await SongContextMenuContent.downloadSong(song) }
                    })
                }
            }
            result.append(UIMenu(options: .displayInline, children: actionItems))

            // 组 2：查看与信息
            var infoItems: [UIMenuElement] = []
            if current.showViewArtist {
                infoItems.append(UIAction(
                    title: "查看歌手",
                    image: UIImage(systemName: "person.circle")
                ) { _ in
                    BeansHaptics.tap()
                    current.onViewArtist()
                })
            }
            if current.showViewAlbum {
                infoItems.append(UIAction(
                    title: "查看专辑",
                    image: UIImage(systemName: "opticaldisc")
                ) { _ in
                    BeansHaptics.tap()
                    current.onViewAlbum()
                })
            }
            infoItems.append(UIAction(
                title: "歌曲信息",
                image: UIImage(systemName: "info.circle")
            ) { _ in
                BeansHaptics.tap()
                current.onShowInfo()
            })
            infoItems.append(UIAction(
                title: "复制歌名 - 歌手",
                image: UIImage(systemName: "doc.on.doc")
            ) { _ in
                let text = song.copyTitleAndArtistText
                UIPasteboard.general.string = text
                BeansHaptics.tap()
                ToastCenter.shared.show("已复制：\(text)")
            })
            result.append(UIMenu(options: .displayInline, children: infoItems))

            // 组 3：本地歌曲删除（可选）
            if let onDeleteLocal = current.onDeleteLocal {
                let deleteLocal = UIAction(
                    title: "删除本地文件",
                    image: UIImage(systemName: "trash"),
                    attributes: [.destructive]
                ) { _ in
                    onDeleteLocal()
                }
                result.append(UIMenu(options: .displayInline, children: [deleteLocal]))
            }

            return result
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(config: self)
    }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        let imageConfig = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        button.setImage(UIImage(systemName: "ellipsis", withConfiguration: imageConfig), for: .normal)
        button.tintColor = UIColor.beansSecondary
        button.showsMenuAsPrimaryAction = true
        button.preferredMenuElementOrder = .fixed
        button.accessibilityLabel = "更多操作：\(song.name)"
        let coordinator = context.coordinator
        button.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { completion in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        completion(coordinator.buildMenuElements())
                    }
                }
            }
        ])
        return button
    }

    func updateUIView(_ uiView: UIButton, context: Context) {
        context.coordinator.config = self
        uiView.accessibilityLabel = "更多操作：\(song.name)"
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
            if let downloaded = DownloadedSongsStore.shared.match(song),
               DownloadedSongsStore.shared.fileURL(for: downloaded) != nil {
                Divider().overlay(Color.beansComment.opacity(0.15))
                infoRow(
                    id: "localFileSize",
                    title: "文件大小",
                    value: "\(downloaded.formattedSize)（\(downloaded.quality.displayName)）",
                    copyable: false
                )
            }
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
