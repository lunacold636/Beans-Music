import SwiftUI

private enum LibraryRoute: Hashable {
    case playlist(Playlist)
    case localSongs
}

struct LibraryView: View {
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var favorites: FavoritesStore
    @ObservedObject private var qqAuth = QQMusicAuth.shared
    @ObservedObject private var downloadedSongs = DownloadedSongsStore.shared

    private enum ActiveSheet: Identifiable {
        case history
        case sectionSort
        case syncedPlaylistSort
        case settings
        case songContext(SongContextSheet)

        var id: String {
            switch self {
            case .history: return "history"
            case .sectionSort: return "sectionSort"
            case .syncedPlaylistSort: return "syncedPlaylistSort"
            case .settings: return "settings"
            case .songContext(let sheet): return "song-\(sheet.id)"
            }
        }
    }

    @State private var activeSheet: ActiveSheet?
    @State private var libraryOrder = SectionOrderStore.load(SectionOrderStore.libraryKey, defaults: SectionOrderStore.libraryDefaults)
    @State private var navigationPath: [LibraryRoute] = []
    @State private var showCreatePlaylist = false
    @State private var newPlaylistName = ""
    @State private var pendingActionPlaylist: Playlist?
    @State private var showPlaylistActionConfirm = false
    @State private var playlistActionInFlight = false
    @State private var qqPlaylists: [Playlist] = []
    @State private var qqLoading = false
    @State private var qqSavedAt = Date.distantPast
    @State private var qqLoadGeneration = 0
    @State private var lastLoadedAccountID = ""

    /// 「我的歌单」列表：排除已单独提取到顶部「收藏」入口的「我的喜欢」歌单。
    private var orderedQQPlaylists: [Playlist] {
        let regular = qqPlaylists.filter { $0.id != QQMusicAPI.qqLikedPlaylistID && $0.qqKind != .liked }
        return SyncedPlaylistOrderStore.shared.ordered(regular, source: .qq)
    }

    private var resolvedLikedPlaylist: Playlist {
        if let existing = qqPlaylists.first(where: { $0.id == QQMusicAPI.qqLikedPlaylistID || $0.qqKind == .liked }) {
            return existing
        }
        return Playlist(
            id: QQMusicAPI.qqLikedPlaylistID,
            name: "我的喜欢",
            coverURL: URL(string: "https://y.gtimg.cn/mediastyle/global/img/cover_like.png"),
            trackCount: favorites.qqFavoriteSongs.count,
            source: .qq,
            qqDirID: 201,
            qqKind: .liked
        )
    }

    private var likedSongCount: Int {
        let cloudCount = qqPlaylists.first(where: { $0.id == QQMusicAPI.qqLikedPlaylistID || $0.qqKind == .liked })?.trackCount ?? 0
        let localCount = favorites.qqFavoriteSongs.count
        return max(cloudCount, localCount)
    }

    private var qqCacheAccountID: String {
        qqAuth.cacheAccountID
    }

    private var syncedPlaylistBinding: Binding<[Playlist]> {
        Binding(
            get: { orderedQQPlaylists },
            set: { value in
                // 保留「我的喜欢」歌单条目，避免排序普通歌单时将其从 qqPlaylists 丢弃导致曲目数归零
                let likedItems = qqPlaylists.filter { $0.id == QQMusicAPI.qqLikedPlaylistID || $0.qqKind == .liked }
                qqPlaylists = likedItems + value
                SyncedPlaylistOrderStore.shared.save(value, source: .qq)
            }
        )
    }

    var body: some View {
        let _ = theme.accent
        NavigationStack(path: $navigationPath) {
            ZStack {
                GlassBackdrop()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 30) {
                        header
                        quickActionsRow
                        ForEach(libraryOrder, id: \.self) { key in
                            switch key {
                            case "我的歌单":
                                qqPlaylistsSection
                            case "最近播放":
                                historySection
                            default:
                                EmptyView()
                            }
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 20)
                    .padding(.bottom, 190)
                    .frame(maxWidth: 860)
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.hidden)
                .refreshable {
                    await loadQQPlaylists(force: true)
                }
            }
            .task {
                await loadQQPlaylists(force: false)
            }
            .onReceive(NotificationCenter.default.publisher(for: .beansQQLoginDidUpdate)) { _ in
                Task { await loadQQPlaylists(force: true) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .beansQQPlaylistsDidUpdate)) { _ in
                Task { await loadQQPlaylists(force: true) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .beansQQPlaylistSongsDidMutate)) { note in
                applyOptimisticPlaylistMutation(note)
            }
            .onReceive(NotificationCenter.default.publisher(for: .beansLibrarySectionOrderDidUpdate)) { _ in
                libraryOrder = SectionOrderStore.load(SectionOrderStore.libraryKey, defaults: SectionOrderStore.libraryDefaults)
            }
            .beansHideSystemTabBar()
            .environment(\.beansSongContextAction) { action in
                activeSheet = .songContext(action)
            }
            .sheet(item: $activeSheet) { sheet in
                switch sheet {
                case .history:
                    HistoryView()
                        .environmentObject(player)
                        .environmentObject(player.highlightState)
                        .environmentObject(theme)
                case .sectionSort:
                    SectionOrderSheet(
                        title: "音乐库板块排序",
                        sections: SectionOrderStore.libraryDefaults,
                        order: $libraryOrder
                    )
                    .environmentObject(theme)
                    .onDisappear { SectionOrderStore.save(SectionOrderStore.libraryKey, libraryOrder) }
                case .syncedPlaylistSort:
                    SyncedPlaylistOrderSheet(
                        title: "QQ 音乐歌单排序",
                        playlists: syncedPlaylistBinding
                    )
                    .environmentObject(theme)
                case .settings:
                    SettingsView()
                        .environmentObject(theme)
                case .songContext(let context):
                    switch context {
                    case .info(let song):
                        SongInfoSheet(song: song)
                            .environmentObject(theme)
                    case .addToPlaylist(let song):
                        AddToPlaylistSheet(song: song)
                            .environmentObject(theme)
                    case .addToPlaylistBatch(let songs, let onComplete):
                        AddToPlaylistSheet(songs: songs, onComplete: onComplete)
                            .environmentObject(theme)
                    }
                }
            }
            .alert("新建 QQ 云端歌单", isPresented: $showCreatePlaylist) {
                TextField("歌单名称", text: $newPlaylistName)
                Button("创建") { createPlaylist() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("输入歌单名称，创建后将同步到 QQ 音乐账号")
            }
            .confirmationDialog(
                pendingActionPlaylist?.qqKind == .collected
                    ? "确定取消收藏歌单「\(pendingActionPlaylist?.name ?? "")」吗？将同步到 QQ 音乐。"
                    : "确定删除 QQ 音乐云端歌单「\(pendingActionPlaylist?.name ?? "")」吗？此操作会同步删除 QQ 音乐中的该歌单。",
                isPresented: $showPlaylistActionConfirm,
                titleVisibility: .visible
            ) {
                Button(
                    pendingActionPlaylist?.qqKind == .collected ? "取消收藏" : "删除歌单",
                    role: .destructive
                ) {
                    confirmPlaylistAction()
                }
                Button("取消", role: .cancel) {}
            }
            .navigationDestination(for: LibraryRoute.self) { route in
                libraryDestination(route)
            }
        }
    }

    @ViewBuilder
    private func libraryDestination(_ route: LibraryRoute) -> some View {
        switch route {
        case .playlist(let playlist):
            PlaylistView(playlist: playlist)
                .environmentObject(player)
                .environmentObject(player.highlightState)
                .environmentObject(theme)
        case .localSongs:
            LocalSongsView()
                .environmentObject(player)
                .environmentObject(player.highlightState)
                .environmentObject(theme)
        }
    }

    /// 顶部快捷入口栏（参考 QQ 音乐：收藏 + 本地歌曲）
    private var quickActionsRow: some View {
        HStack(spacing: 12) {
            quickActionButton(
                title: "收藏",
                count: likedSongCount,
                icon: "heart.fill",
                iconColor: Color.beansFavorite
            ) {
                BeansHaptics.tap()
                openRoute(.playlist(resolvedLikedPlaylist))
            }

            quickActionButton(
                title: "本地歌曲",
                count: downloadedSongs.items.count,
                icon: "arrow.down.circle.fill",
                iconColor: Color.beansAmber
            ) {
                BeansHaptics.tap()
                openRoute(.localSongs)
            }
        }
    }

    private func quickActionButton(
        title: String,
        count: Int,
        icon: String,
        iconColor: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(iconColor)
                HStack(spacing: 4) {
                    Text(title)
                        .font(BeansFont.appFont(14, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    if count > 0 {
                        Text("\(count)")
                            .font(BeansFont.appFont(12.5, .medium))
                            .foregroundStyle(Color.beansComment)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background {
                BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .beansCardShadow(radius: 8, y: 3)
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.97))
    }

    private func openRoute(_ route: LibraryRoute) {
        navigationPath.append(route)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center) {
                Text("音乐库")
                    .font(BeansFont.appFont(34, .bold))
                    .foregroundStyle(Color.beansLabel)
                Spacer(minLength: 12)
                GlassIconButton(systemName: "arrow.up.arrow.down", forceLiquid: true, accessibilityLabel: "板块排序") {
                    BeansHaptics.tap()
                    activeSheet = .sectionSort
                }
                GlassIconButton(systemName: "list.number", forceLiquid: true, accessibilityLabel: "歌单排序") {
                    BeansHaptics.tap()
                    activeSheet = .syncedPlaylistSort
                }
                GlassIconButton(systemName: "gearshape", forceLiquid: true, accessibilityLabel: "设置") {
                    BeansHaptics.tap()
                    activeSheet = .settings
                }
            }
        }
        .padding(.top, 4)
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "最近播放", trailing: "查看全部") {
                activeSheet = .history
            }
            if player.history.isEmpty {
                EmptyStateView(icon: "clock.arrow.circlepath", text: "暂无播放记录")
            } else {
                VStack(spacing: 0) {
                    let recentHistory = Array(player.history.prefix(5))
                    ForEach(Array(recentHistory.enumerated()), id: \.element.identityKey) { index, song in
                        SongCell(
                            song: song,
                            suppressNativeCleanRowGlass: true,
                            playbackContext: player.history,
                            playbackIndex: index
                        ) {
                            playFromHistory(song)
                        }
                        if index < recentHistory.count - 1 {
                            Divider().overlay(Color.beansComment.opacity(0.15))
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background {
                    BeansGlass(shape: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
                .beansCardShadow(radius: 8, y: 3)
            }
        }
    }

    private var qqPlaylistsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(
                title: "我的歌单",
                trailing: qqAuth.isLoggedIn
                    ? (orderedQQPlaylists.isEmpty ? "新建" : "新建 · \(orderedQQPlaylists.count) 个")
                    : nil,
                onTrailingTap: qqAuth.isLoggedIn ? {
                    BeansHaptics.tap()
                    newPlaylistName = ""
                    showCreatePlaylist = true
                } : nil
            )
            if !qqAuth.isLoggedIn {
                EmptyStateView(icon: "music.note.list", text: "在右上角设置中登录 QQ 音乐后即可同步歌单")
            } else if qqLoading {
                LoadingStateView()
            } else if orderedQQPlaylists.isEmpty {
                EmptyStateView(icon: "music.note.list", text: "暂无歌单，下拉刷新试试")
            } else {
                VStack(spacing: 0) {
                    ForEach(orderedQQPlaylists) { playlist in
                        Button {
                            openRoute(LibraryRoute.playlist(playlist))
                        } label: {
                            HStack(spacing: 12) {
                                CoverImage(url: playlist.coverURL, size: 50, cornerRadius: 10)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(playlist.name)
                                        .font(BeansFont.appFont(15, .medium))
                                        .foregroundStyle(Color.beansLabel)
                                        .lineLimit(1)
                                    Text(playlistSubtitle(playlist))
                                        .font(BeansFont.appFont(12))
                                        .foregroundStyle(Color.beansComment)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Color.beansComment.opacity(0.6))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if playlist.qqKind == .created {
                                Button(role: .destructive) {
                                    BeansHaptics.tap()
                                    pendingActionPlaylist = playlist
                                    showPlaylistActionConfirm = true
                                } label: {
                                    Label("删除歌单（同步云端）", systemImage: "trash")
                                }
                            } else if playlist.qqKind == .collected {
                                Button(role: .destructive) {
                                    BeansHaptics.tap()
                                    pendingActionPlaylist = playlist
                                    showPlaylistActionConfirm = true
                                } label: {
                                    Label("取消收藏（同步云端）", systemImage: "heart.slash")
                                }
                            }
                        }
                        Divider().overlay(Color.beansComment.opacity(0.12))
                    }
                }
                .padding(.vertical, 6)
                .background {
                    BeansGlass(shape: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .beansCardShadow(radius: 8, y: 3)
            }
        }
    }

    @MainActor
    private func loadQQPlaylists(force: Bool = false) async {
        qqLoadGeneration += 1
        let generation = qqLoadGeneration
        guard qqAuth.isLoggedIn else {
            qqPlaylists = []
            qqLoading = false
            lastLoadedAccountID = ""
            return
        }
        let accountID = qqCacheAccountID
        if lastLoadedAccountID != accountID {
            // 账号切换后清空旧账号歌单，避免残留上一账号数据
            qqPlaylists = []
            qqSavedAt = .distantPast
            lastLoadedAccountID = accountID
        }
        let cache = SyncedPlaylistCache.shared
        await cache.waitUntilLoaded()
        guard !Task.isCancelled, generation == qqLoadGeneration, qqAuth.isLoggedIn else { return }
        if qqPlaylists.isEmpty,
           let cached = cache.cachedPlaylists(source: .qq, accountID: accountID) {
            qqPlaylists = cached.playlists.map(Self.sanitizingDefaultCover)
            qqSavedAt = cached.savedAt
        }
        if !force, !qqPlaylists.isEmpty,
           Date().timeIntervalSince(qqSavedAt) < cache.playlistTTL,
           !qqPlaylists.contains(where: { $0.id != QQMusicAPI.qqLikedPlaylistID && $0.qqKind == .discover }) {
            let missingFromCache = qqPlaylists.filter {
                $0.id != QQMusicAPI.qqLikedPlaylistID && $0.qqKind != .liked && $0.coverURL == nil
            }
            if !missingFromCache.isEmpty {
                await fillQQPlaylistCovers(missingFromCache, generation: generation)
                guard generation == qqLoadGeneration, qqAuth.isLoggedIn else { return }
                cache.savePlaylists(qqPlaylists, source: .qq, accountID: accountID)
            }
            return
        }
        qqLoading = qqPlaylists.isEmpty
        defer {
            if generation == qqLoadGeneration {
                qqLoading = false
            }
        }
        var list: [Playlist] = []
        do {
            list = try await QQMusicAPI.shared.userPlaylists(uin: qqAuth.uin)
        } catch {
            if !(error is CancellationError) && !Task.isCancelled && force {
                ToastCenter.shared.show("刷新歌单失败，已保留本地缓存")
            }
        }
        guard !Task.isCancelled, generation == qqLoadGeneration, qqAuth.isLoggedIn, qqCacheAccountID == accountID else {
            if generation == qqLoadGeneration { qqLoading = false }
            return
        }
        let missingCoverPlaylists = list.filter {
            $0.id != QQMusicAPI.qqLikedPlaylistID && $0.qqKind != .liked && $0.coverURL == nil
        }
        if !list.isEmpty {
            let previousCovers = Dictionary(
                uniqueKeysWithValues: qqPlaylists.compactMap { item -> (Int, URL)? in
                    guard let url = item.coverURL, !QQMusicAPI.isDefaultPlaylistCoverURL(url) else { return nil }
                    return (item.id, url)
                }
            )
            qqPlaylists = list.map { item in
                guard item.coverURL == nil, let prev = previousCovers[item.id] else { return item }
                var copy = item
                copy.coverURL = prev
                return copy
            }
            cache.savePlaylists(qqPlaylists, source: .qq, accountID: accountID)
        }
        await favorites.syncQQFromCloud(force: force)
        guard !Task.isCancelled, generation == qqLoadGeneration, qqAuth.isLoggedIn else { return }
        if !list.isEmpty { qqSavedAt = Date() }
        qqLoading = false
        if !missingCoverPlaylists.isEmpty {
            await fillQQPlaylistCovers(missingCoverPlaylists, generation: generation)
        }
        guard generation == qqLoadGeneration, qqAuth.isLoggedIn else { return }
        if !qqPlaylists.isEmpty {
            cache.savePlaylists(qqPlaylists, source: .qq, accountID: accountID)
        }
    }

    private static func sanitizingDefaultCover(_ playlist: Playlist) -> Playlist {
        guard playlist.id != QQMusicAPI.qqLikedPlaylistID,
              playlist.qqKind != .liked,
              let url = playlist.coverURL,
              QQMusicAPI.isDefaultPlaylistCoverURL(url) else {
            return playlist
        }
        var copy = playlist
        copy.coverURL = nil
        return copy
    }

    @MainActor
    private func applyOptimisticPlaylistMutation(_ note: Notification) {
        guard let info = note.userInfo,
              let targetID = info["playlistID"] as? Int,
              targetID != QQMusicAPI.qqLikedPlaylistID,
              let added = info["added"] as? Bool,
              let index = qqPlaylists.firstIndex(where: { $0.id == targetID }) else {
            return
        }
        let mutatedSongs: [Song]
        if let batch = info["songs"] as? [Song], !batch.isEmpty {
            mutatedSongs = batch
        } else if let single = info["song"] as? Song {
            mutatedSongs = [single]
        } else {
            return
        }
        guard added else { return }
        // 若歌单没有用户自定义封面（为空、默认占位图或自动专辑图），立即切到新添加歌曲的专辑封面；
        // 随后云端刷新会以歌单实际首曲封面校准。
        if let newCover = mutatedSongs.compactMap(\.coverURL).first(where: { !QQMusicAPI.isDefaultPlaylistCoverURL($0) }) {
            let current = qqPlaylists[index].coverURL
            let shouldUpdateCover = current == nil
                || current.map(QQMusicAPI.isDefaultPlaylistCoverURL) == true
                || current.map(QQMusicAPI.isAutoAlbumCoverURL) == true
            if shouldUpdateCover {
                qqPlaylists[index].coverURL = newCover
            }
        }
        SyncedPlaylistCache.shared.savePlaylists(qqPlaylists, source: .qq, accountID: qqCacheAccountID)
    }

    @MainActor
    private func fillQQPlaylistCovers(_ targets: [Playlist], generation: Int) async {
        guard !targets.isEmpty else { return }
        var covers: [Int: URL] = [:]
        // 分批并发拉取首曲封面，既不遗漏超过 12 个歌单的账号，也避免瞬间并发过多触发限流
        let batchSize = 6
        var offset = 0
        while offset < targets.count {
            guard !Task.isCancelled, generation == qqLoadGeneration, qqAuth.isLoggedIn else { return }
            let end = min(offset + batchSize, targets.count)
            let batch = targets[offset..<end]
            await withTaskGroup(of: (Int, URL?).self) { group in
                for playlist in batch {
                    group.addTask {
                        guard !Task.isCancelled else { return (playlist.id, nil) }
                        let cover = try? await QQMusicAPI.shared.firstSongCover(listID: playlist.id)
                        return (playlist.id, cover)
                    }
                }
                for await (id, url) in group {
                    if let url { covers[id] = url }
                }
            }
            offset = end
        }
        guard generation == qqLoadGeneration, qqAuth.isLoggedIn else { return }
        let targetIDs = Set(targets.map(\.id))
        for i in qqPlaylists.indices where targetIDs.contains(qqPlaylists[i].id) {
            if let url = covers[qqPlaylists[i].id] {
                qqPlaylists[i].coverURL = url
            }
        }
    }

    private func playlistSubtitle(_ playlist: Playlist) -> String {
        let countText = beansSongCountText(playlist.trackCount)
        switch playlist.qqKind {
        case .liked:
            return countText
        case .created:
            return "自建 · \(countText)"
        case .collected:
            if !playlist.creatorName.isEmpty {
                return "收藏 · \(playlist.creatorName) · \(countText)"
            }
            return "收藏 · \(countText)"
        case .discover:
            return countText
        }
    }

    @MainActor
    private func createPlaylist() {
        let name = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            ToastCenter.shared.show("请输入歌单名称")
            return
        }
        guard qqAuth.isLoggedIn else {
            ToastCenter.shared.show("请先在设置中登录 QQ 音乐")
            return
        }
        Task { @MainActor in
            do {
                let ok = try await QQMusicAPI.shared.createPlaylist(name: name)
                if ok {
                    BeansHaptics.success()
                    ToastCenter.shared.show("已创建云端歌单「\(name)」")
                    newPlaylistName = ""
                    await loadQQPlaylists(force: true)
                } else {
                    ToastCenter.shared.show("创建失败，请检查 QQ 音乐登录态是否有效")
                }
            } catch {
                ToastCenter.shared.show("创建失败：\(error.localizedDescription)")
            }
        }
    }

    @MainActor
    private func confirmPlaylistAction() {
        guard !playlistActionInFlight, let target = pendingActionPlaylist else { return }
        pendingActionPlaylist = nil
        playlistActionInFlight = true
        Task { @MainActor in
            defer { playlistActionInFlight = false }
            do {
                let ok: Bool
                let successMessage: String
                if target.qqKind == .collected {
                    ok = try await QQMusicAPI.shared.setPlaylistCollected(dissid: target.id, collected: false)
                    successMessage = "已取消收藏「\(target.name)」"
                } else {
                    var dirid = target.qqDirID ?? 0
                    if dirid <= 0 {
                        let refreshed = (try? await QQMusicAPI.shared.userPlaylists(uin: qqAuth.uin)) ?? []
                        dirid = refreshed.first(where: { $0.id == target.id })?.qqDirID ?? 0
                    }
                    guard dirid > 0 else {
                        ToastCenter.shared.show("未获取到歌单目录 ID，请下拉刷新后重试")
                        return
                    }
                    ok = try await QQMusicAPI.shared.deletePlaylist(dirid: dirid)
                    successMessage = "已删除云端歌单「\(target.name)」"
                }
                if ok {
                    BeansHaptics.success()
                    qqPlaylists.removeAll { $0.id == target.id }
                    SyncedPlaylistCache.shared.invalidateSongs(
                        playlistID: target.id,
                        source: .qq,
                        accountID: qqCacheAccountID
                    )
                    SyncedPlaylistCache.shared.savePlaylists(qqPlaylists, source: .qq, accountID: qqCacheAccountID)
                    qqSavedAt = Date()
                    ToastCenter.shared.show(successMessage)
                    // QQ 音乐歌单删除/取消收藏存在 1~3 秒最终一致性延迟，延迟后台校准避免立刻拉回旧数据。
                    Task {
                        try? await Task.sleep(nanoseconds: 2_500_000_000)
                        guard !Task.isCancelled else { return }
                        await loadQQPlaylists(force: true)
                    }
                } else {
                    ToastCenter.shared.show("同步失败，请检查 QQ 音乐登录态或稍后再试")
                }
            } catch {
                ToastCenter.shared.show("操作失败：\(error.localizedDescription)")
            }
        }
    }

    private func playFromHistory(_ song: Song) {
        if let index = player.history.firstIndex(of: song) {
            player.play(songs: player.history, startAt: index)
        }
    }
}
