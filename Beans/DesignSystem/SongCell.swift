import SwiftUI

private struct BeansSongContextActionKey: EnvironmentKey {
    static let defaultValue: (SongContextSheet) -> Void = { _ in }
}

extension EnvironmentValues {
    var beansSongContextAction: (SongContextSheet) -> Void {
        get { self[BeansSongContextActionKey.self] }
        set { self[BeansSongContextActionKey.self] = newValue }
    }
}

struct SongCell: View {
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var highlight: PlaybackHighlightState
    @Environment(\.beansSongContextAction) private var presentContextSheet
    @AppStorage(AppSettings.Key.showSongVIPBadge) private var showSongVIPBadge = true

    let song: Song
    var showCover = true
    /// 玻璃行模式：为行添加清透液态玻璃底（二级列表页统一风格用）
    var glassRow = false
    /// 需要整体玻璃容器时，单行保持纯净背景
    var suppressNativeCleanRowGlass = false
    var onEnterMultiSelect: (() -> Void)? = nil
    var playbackContext: [Song] = []
    var playbackIndex: Int?
    var onTap: (() -> Void)?

    private var isCurrent: Bool {
        highlight.currentSongKey == song.identityKey
    }

    private var rowContent: some View {
        HStack(spacing: 12) {
            if showCover {
                CoverImage(url: song.coverURL, size: 42, cornerRadius: 9)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(song.name)
                        .font(BeansFont.appFont(15, isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? Color.beansAmber : Color.beansLabel)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    if showSongVIPBadge, song.isVIP {
                        VIPBadgeView(text: "VIP")
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                Text(song.artists.isEmpty ? song.album : song.artists)
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            if isCurrent && highlight.isPlaying {
                NowPlayingIndicator()
            } else {
                Text(song.formattedDuration)
                    .font(BeansFont.appFont(12, .regular, .monospaced))
                    .foregroundStyle(Color.beansComment)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityAddTraits(.isButton)
        .onTapGesture {
            onTap?()
        }
        .contextMenu {
            SongContextMenuContent(
                song: song,
                showPlayNow: !isCurrent,
                onPlayNow: {
                    guard let player = PlayerManager.active else { return }
                    if let playbackIndex, !playbackContext.isEmpty {
                        player.play(songs: playbackContext, startAt: playbackIndex)
                    } else if let index = player.queue.firstIndex(where: { $0.matches(song) }) {
                        player.playQueueIndex(index)
                    } else {
                        player.play(songs: [song], startAt: 0)
                    }
                },
                onAddToPlaylist: { presentContextSheet(.addToPlaylist(song)) },
                onShowInfo: { presentContextSheet(.info(song)) },
                onEnterMultiSelect: onEnterMultiSelect
            )
        }
    }

    var body: some View {
        let _ = theme.accent
        Group {
            if glassRow || !suppressNativeCleanRowGlass {
                rowContent
                    .padding(.horizontal, 10)
                    // 列表行用平面矩形底色（不带圆角蒙版），避免每行一个圆角遮罩层导致长列表滚动掉帧。
                    .background(Color(UIColor.secondarySystemBackground))
            } else {
                rowContent
            }
        }
    }
}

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
                Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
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
                Label("立即播放", systemImage: "play.fill")
            }
        }
        if let onEnterMultiSelect {
            Button {
                BeansHaptics.tap()
                onEnterMultiSelect()
            } label: {
                Label("多选歌曲", systemImage: "checkmark.circle")
            }
        }
        SongCommonMenuActions(
            song: song,
            onAddToPlaylist: onAddToPlaylist,
            onShowInfo: onShowInfo
        )
    }

    @MainActor
    static func downloadSong(_ song: Song) async {
        guard !DownloadManager.shared.isDownloading(song) else {
            ToastCenter.shared.show("正在下载：\(song.name)")
            return
        }
        let quality = BeansAudioQuality.downloadCurrent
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
        case .failure(let error):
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
            Label("添加到歌单", systemImage: "text.badge.plus")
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
                switch item {
                case .info(let song):
                    SongInfoSheet(song: song)
                        .environmentObject(ThemeStore.shared)
                case .addToPlaylist(let song):
                    AddToPlaylistSheet(song: song)
                        .environmentObject(ThemeStore.shared)
                case .addToPlaylistBatch(let songs, let onComplete):
                    AddToPlaylistSheet(songs: songs, onComplete: onComplete)
                        .environmentObject(ThemeStore.shared)
                }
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

    @ObservedObject private var theme = ThemeStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var copiedFieldID: String?
    @State private var copyResetTask: Task<Void, Never>?

    var body: some View {
        let _ = theme.accent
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
                    Button("完成") { dismiss() }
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

// MARK: - 添加到歌单弹窗

struct AddToPlaylistSheet: View {
    let songs: [Song]
    var onComplete: (() -> Void)? = nil

    init(song: Song, onComplete: (() -> Void)? = nil) {
        self.songs = [song]
        self.onComplete = onComplete
    }

    init(songs: [Song], onComplete: (() -> Void)? = nil) {
        self.songs = songs
        self.onComplete = onComplete
    }

    @ObservedObject private var theme = ThemeStore.shared
    @ObservedObject private var qqAuth = QQMusicAuth.shared
    @ObservedObject private var favorites = FavoritesStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var playlists: [Playlist] = []
    @State private var isLoading = true
    @State private var submittingPlaylistID: Int?

    private var cacheAccountID: String {
        qqAuth.cacheAccountID
    }

    var body: some View {
        let _ = theme.accent
        NavigationStack {
            ZStack {
                GlassBackdrop()
                VStack(spacing: 0) {
                    songBanner
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .padding(.bottom, 8)

                    if !qqAuth.isLoggedIn {
                        Spacer()
                        EmptyStateView(
                            icon: "person.crop.circle.badge.exclamationmark",
                            text: "请先在「音乐库 → 右上角设置」中登录 QQ 音乐后添加到歌单"
                        )
                        Spacer()
                    } else if isLoading && playlists.isEmpty {
                        Spacer()
                        LoadingStateView()
                        Spacer()
                    } else if playlists.isEmpty {
                        Spacer()
                        EmptyStateView(icon: "music.note.list", text: "暂无可添加的自建歌单")
                        Spacer()
                    } else {
                        List {
                            Section {
                                ForEach(playlists) { playlist in
                                    playlistRow(playlist)
                                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                                        .listRowBackground(Color.clear)
                                        .listRowSeparator(.hidden)
                                }
                            } header: {
                                Text("选择现有歌单")
                                    .font(BeansFont.appFont(13, .semibold))
                                    .foregroundStyle(Color.beansComment)
                                    .textCase(nil)
                            }
                        }
                        .scrollContentBackground(.hidden)
                        .listStyle(.plain)
                        .refreshable {
                            await loadPlaylists(force: true)
                        }
                    }
                }
            }
            .navigationTitle("添加到歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .overlay(alignment: .bottom) {
                ToastView(center: ToastCenter.shared)
            }
        }
        .task {
            await loadPlaylists(force: false)
        }
    }

    private var songBanner: some View {
        let primary = songs.first
        return HStack(spacing: 12) {
            CoverImage(url: primary?.coverURL, size: 44, cornerRadius: 9)
            VStack(alignment: .leading, spacing: 2) {
                if songs.count > 1 {
                    Text("已选择 \(songs.count) 首歌曲")
                        .font(BeansFont.appFont(15, .semibold))
                        .foregroundStyle(Color.beansLabel)
                        .lineLimit(1)
                    Text(primary.map { "\($0.name) 等 \(songs.count) 首" } ?? "")
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(1)
                } else if let primary {
                    Text(primary.name)
                        .font(BeansFont.appFont(15, .semibold))
                        .foregroundStyle(Color.beansLabel)
                        .lineLimit(1)
                    Text(primary.artists.isEmpty ? primary.album : primary.artists)
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 16, style: .continuous)) }
    }

    private func playlistRow(_ playlist: Playlist) -> some View {
        let isSubmitting = submittingPlaylistID == playlist.id
        let isLikedPlaylist = playlist.id == QQMusicAPI.qqLikedPlaylistID || playlist.qqKind == .liked
        return Button {
            addSong(to: playlist)
        } label: {
            HStack(spacing: 12) {
                CoverImage(url: playlist.coverURL, size: 48, cornerRadius: 10)
                VStack(alignment: .leading, spacing: 3) {
                    Text(playlist.name)
                        .font(BeansFont.appFont(15, .medium))
                        .foregroundStyle(Color.beansLabel)
                        .lineLimit(1)
                    Text(isLikedPlaylist
                         ? beansSongCountText(max(playlist.trackCount, favorites.qqFavoriteSongs.count))
                         : "自建 · \(beansSongCountText(playlist.trackCount))")
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer(minLength: 8)
                if isSubmitting {
                    ProgressView()
                        .tint(Color.beansAmber)
                } else {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Color.beansAmber)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 16, style: .continuous)) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(submittingPlaylistID != nil)
    }

    @MainActor
    private func loadPlaylists(force: Bool) async {
        guard qqAuth.isLoggedIn else {
            playlists = []
            isLoading = false
            return
        }
        let cache = SyncedPlaylistCache.shared
        await cache.waitUntilLoaded()
        if let cached = cache.cachedPlaylists(source: .qq, accountID: cacheAccountID) {
            playlists = buildWritablePlaylists(from: cached.playlists)
            isLoading = false
            if !force, cache.isFresh(cached),
               playlists.allSatisfy({ $0.qqKind == .liked || ($0.qqDirID ?? 0) > 0 }) {
                return
            }
        } else {
            isLoading = true
        }
        let fetched = (try? await QQMusicAPI.shared.userPlaylists(uin: qqAuth.uin)) ?? []
        if !fetched.isEmpty {
            let merged = mergeCachedCovers(into: fetched, cache: cache)
            cache.savePlaylists(merged, source: .qq, accountID: cacheAccountID)
            playlists = buildWritablePlaylists(from: merged)
        }
        isLoading = false
    }

    private func mergeCachedCovers(into fetched: [Playlist], cache: SyncedPlaylistCache) -> [Playlist] {
        guard let existing = cache.cachedPlaylists(source: .qq, accountID: cacheAccountID)?.playlists else {
            return fetched
        }
        let existingCovers = Dictionary(
            uniqueKeysWithValues: existing.compactMap { item -> (Int, URL)? in
                guard let url = item.coverURL, !QQMusicAPI.isDefaultPlaylistCoverURL(url) else { return nil }
                return (item.id, url)
            }
        )
        return fetched.map { item in
            guard item.coverURL == nil, let cachedCover = existingCovers[item.id] else { return item }
            var copy = item
            copy.coverURL = cachedCover
            return copy
        }
    }

    private func buildWritablePlaylists(from raw: [Playlist]) -> [Playlist] {
        let liked = raw.first(where: { $0.id == QQMusicAPI.qqLikedPlaylistID || $0.qqKind == .liked })
            ?? Playlist(
                id: QQMusicAPI.qqLikedPlaylistID,
                name: "我的喜欢",
                coverURL: URL(string: "https://y.gtimg.cn/mediastyle/global/img/cover_like.png"),
                trackCount: favorites.qqFavoriteSongs.count,
                source: .qq,
                qqDirID: 201,
                qqKind: .liked
            )
        let created = raw.filter { $0.qqKind == .created && $0.id != QQMusicAPI.qqLikedPlaylistID }
        let orderedCreated = SyncedPlaylistOrderStore.shared.ordered(created, source: .qq)
        return [liked] + orderedCreated
    }

    @MainActor
    private func addSong(to target: Playlist) {
        guard submittingPlaylistID == nil, !songs.isEmpty else { return }
        submittingPlaylistID = target.id
        BeansHaptics.tap()
        Task { @MainActor in
            defer { submittingPlaylistID = nil }
            let isLikedTarget = target.id == QQMusicAPI.qqLikedPlaylistID || target.qqKind == .liked
            if isLikedTarget {
                let ok: Bool
                if songs.count == 1, let single = songs.first {
                    ok = await favorites.setLiked(single, liked: true)
                } else {
                    ok = await favorites.setLikedBatch(songs, liked: true)
                }
                if ok {
                    BeansHaptics.success()
                    if songs.count > 1 {
                        ToastCenter.shared.show("已将 \(songs.count) 首歌曲添加到「\(target.name)」")
                    } else {
                        ToastCenter.shared.show("已添加到「\(target.name)」")
                    }
                    onComplete?()
                    dismiss()
                } else {
                    ToastCenter.shared.show("添加失败，请检查 QQ 音乐登录态")
                }
                return
            }

            do {
                var dirid = target.qqDirID ?? 0
                if dirid <= 0 {
                    let refreshed = (try? await QQMusicAPI.shared.userPlaylists(uin: qqAuth.uin)) ?? []
                    if !refreshed.isEmpty {
                        let cache = SyncedPlaylistCache.shared
                        let merged = mergeCachedCovers(into: refreshed, cache: cache)
                        cache.savePlaylists(merged, source: .qq, accountID: cacheAccountID)
                    }
                    dirid = refreshed.first(where: { $0.id == target.id })?.qqDirID ?? 0
                }
                guard dirid > 0 else {
                    ToastCenter.shared.show("未获取到歌单目录 ID，请下拉刷新歌单后重试")
                    return
                }
                let ok = try await QQMusicAPI.shared.addSongsToPlaylist(dirid: dirid, tid: target.id, songs: songs)
                if ok {
                    BeansHaptics.success()
                    SyncedPlaylistCache.shared.invalidateSongs(
                        playlistID: target.id,
                        source: .qq,
                        accountID: cacheAccountID
                    )
                    var userInfo: [AnyHashable: Any] = ["playlistID": target.id, "songs": songs, "added": true]
                    if songs.count == 1, let single = songs.first {
                        userInfo["song"] = single
                    }
                    NotificationCenter.default.post(
                        name: .beansQQPlaylistSongsDidMutate,
                        object: nil,
                        userInfo: userInfo
                    )
                    Task {
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        guard !Task.isCancelled else { return }
                        NotificationCenter.default.post(name: .beansQQPlaylistsDidUpdate, object: nil)
                    }
                    if songs.count > 1 {
                        ToastCenter.shared.show("已将 \(songs.count) 首歌曲添加到「\(target.name)」")
                    } else {
                        ToastCenter.shared.show("已添加到「\(target.name)」")
                    }
                    onComplete?()
                    dismiss()
                } else {
                    ToastCenter.shared.show("添加失败，请检查 QQ 音乐登录态或稍后重试")
                }
            } catch {
                ToastCenter.shared.show("添加失败：\(error.localizedDescription)")
            }
        }
    }
}
