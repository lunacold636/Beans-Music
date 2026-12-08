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

    @State private var showHistory = false
    @State private var showSectionSort = false
    @State private var showSyncedPlaylistSort = false
    @State private var showSettings = false
    @State private var libraryOrder = SectionOrderStore.load(SectionOrderStore.libraryKey, defaults: SectionOrderStore.libraryDefaults)
    @State private var navigationPath: [LibraryRoute] = []
    @State private var legacyRoute: LibraryRoute?
    @State private var showCreatePlaylist = false
    @State private var newPlaylistName = ""
    @State private var pendingActionPlaylist: Playlist?
    @State private var showPlaylistActionConfirm = false
    @State private var playlistActionInFlight = false
    @AppStorage("beans.homeHeaderHideSort") private var hideSortButton = true
    @State private var qqPlaylists: [Playlist] = []
    @State private var qqLoading = false
    @State private var qqSavedAt = Date.distantPast
    @AppStorage("beans.uiStyle") private var uiStyleRaw = BeansUIStyle.nativeClean.rawValue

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
        let raw = qqAuth.rawUin
        return raw.isEmpty ? qqAuth.playlistUin : raw
    }

    private var syncedPlaylistBinding: Binding<[Playlist]> {
        Binding(
            get: { orderedQQPlaylists },
            set: { value in
                qqPlaylists = value
                SyncedPlaylistOrderStore.shared.save(value, source: .qq)
            }
        )
    }

    private var isNativeClean: Bool {
        BeansUIStyle(rawValue: uiStyleRaw) == .nativeClean
    }

    var body: some View {
        let _ = theme.accent
        BeansNavigationStackWithPath(path: $navigationPath) {
            ZStack {
                GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
                TabBarAppearanceConfigurator()
                if #unavailable(iOS 16.0) {
                    NavigationLink(
                        destination: libraryDestination(legacyRoute ?? .playlist(Playlist(id: 0, name: "", coverURL: nil))),
                        isActive: Binding(
                            get: { legacyRoute != nil },
                            set: { if !$0 { legacyRoute = nil } }
                        )
                    ) {
                        EmptyView()
                    }
                    .hidden()
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: isNativeClean ? 30 : 24) {
                        if isNativeClean {
                            appleHeader
                        } else {
                            header
                        }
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
                    .padding(.horizontal, isNativeClean ? 24 : 16)
                    .padding(.top, isNativeClean ? 20 : 8)
                    .padding(.bottom, 190)
                    .frame(maxWidth: 860)
                    .frame(maxWidth: .infinity)
                }
                .beansScrollIndicatorsHidden()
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
            .sheet(isPresented: $showHistory) {
                HistoryView()
                    .environmentObject(player)
                    .environmentObject(theme)
            }
            .sheet(isPresented: $showSectionSort) {
                SectionOrderSheet(
                    title: "音乐库板块排序",
                    sections: SectionOrderStore.libraryDefaults,
                    order: $libraryOrder
                )
                .onDisappear { SectionOrderStore.save(SectionOrderStore.libraryKey, libraryOrder) }
            }
            .sheet(isPresented: $showSyncedPlaylistSort) {
                SyncedPlaylistOrderSheet(
                    title: "QQ 音乐歌单排序",
                    source: .qq,
                    playlists: syncedPlaylistBinding
                )
                .environmentObject(theme)
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
                    .environmentObject(theme)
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
            .beansNavigationDestination(for: LibraryRoute.self) { route in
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
                .environmentObject(theme)
        case .localSongs:
            LocalSongsView()
                .environmentObject(player)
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
                iconColor: Color(red: 0.93, green: 0.25, blue: 0.30)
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
        if #available(iOS 16.0, *) {
            navigationPath.append(route)
        } else {
            legacyRoute = route
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("音乐库")
                        .font(BeansFont.appFont(28, .bold))
                        .foregroundStyle(Color.beansLabel)
                    Text("QQ 音乐收藏与歌单")
                        .font(BeansFont.appFont(13))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer()
                HStack(spacing: 10) {
                    if !hideSortButton {
                        GlassIconButton(systemName: "arrow.up.arrow.down", forceLiquid: isNativeClean) {
                            BeansHaptics.tap()
                            showSectionSort = true
                        }
                        GlassIconButton(systemName: "list.number", forceLiquid: isNativeClean) {
                            BeansHaptics.tap()
                            showSyncedPlaylistSort = true
                        }
                    }
                    GlassIconButton(systemName: "gearshape", forceLiquid: isNativeClean) {
                        BeansHaptics.tap()
                        showSettings = true
                    }
                }
            }
        }
        .padding(.top, 8)
    }

    private var appleHeader: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center) {
                Text("音乐库")
                    .font(BeansFont.appFont(34, .bold))
                    .foregroundStyle(Color.beansLabel)
                Spacer(minLength: 12)
                if !hideSortButton {
                    GlassIconButton(systemName: "arrow.up.arrow.down", forceLiquid: isNativeClean) {
                        BeansHaptics.tap()
                        showSectionSort = true
                    }
                    GlassIconButton(systemName: "list.number", forceLiquid: isNativeClean) {
                        BeansHaptics.tap()
                        showSyncedPlaylistSort = true
                    }
                }
                GlassIconButton(systemName: "gearshape", forceLiquid: isNativeClean) {
                    BeansHaptics.tap()
                    showSettings = true
                }
            }
            Text("QQ 音乐收藏与歌单")
                .font(BeansFont.appFont(12, .medium))
                .foregroundStyle(Color.beansComment)
                .lineLimit(1)
            Rectangle()
                .fill(Color.beansLabel.opacity(0.10))
                .frame(height: 1)
        }
        .padding(.top, 4)
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "最近播放", trailing: "查看全部") {
                showHistory = true
            }
            if player.history.isEmpty {
                EmptyStateView(icon: "clock.arrow.circlepath", text: "暂无播放记录")
            } else {
                VStack(spacing: 0) {
                    ForEach(player.history.prefix(5), id: \.identityKey) { song in
                        SongCell(song: song, suppressNativeCleanRowGlass: isNativeClean) {
                            playFromHistory(song)
                        }
                        Divider().overlay(Color.beansComment.opacity(0.15))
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

    private func loadQQPlaylists(force: Bool = false) async {
        guard qqAuth.isLoggedIn else {
            qqPlaylists = []
            qqLoading = false
            return
        }
        let cache = SyncedPlaylistCache.shared
        if qqPlaylists.isEmpty,
           let cached = cache.cachedPlaylists(source: .qq, accountID: qqCacheAccountID) {
            qqPlaylists = cached.playlists
            qqSavedAt = cached.savedAt
        }
        if !force, !qqPlaylists.isEmpty,
           Date().timeIntervalSince(qqSavedAt) < cache.playlistTTL,
           !qqPlaylists.contains(where: { $0.id != QQMusicAPI.qqLikedPlaylistID && $0.qqKind == .discover }) {
            return
        }
        qqLoading = qqPlaylists.isEmpty
        let list = (try? await QQMusicAPI.shared.userPlaylists(uin: qqAuth.uin)) ?? []
        if !list.isEmpty {
            qqPlaylists = list
            cache.savePlaylists(list, source: .qq, accountID: qqCacheAccountID)
        }
        await favorites.syncQQFromCloud()
        if !list.isEmpty { qqSavedAt = Date() }
        qqLoading = false
        if !list.isEmpty { await fillQQPlaylistCovers(list) }
        if !qqPlaylists.isEmpty {
            cache.savePlaylists(qqPlaylists, source: .qq, accountID: qqCacheAccountID)
        }
    }

    private func fillQQPlaylistCovers(_ list: [Playlist]) async {
        let missing = list.filter { $0.coverURL == nil }
        guard !missing.isEmpty else { return }
        var covers: [Int: URL] = [:]
        await withTaskGroup(of: (Int, URL?).self) { group in
            for playlist in missing {
                group.addTask {
                    let cover = try? await QQMusicAPI.shared.firstSongCover(listID: playlist.id)
                    return (playlist.id, cover)
                }
            }
            for await (id, url) in group {
                if let url { covers[id] = url }
            }
        }
        for i in qqPlaylists.indices where qqPlaylists[i].coverURL == nil {
            if let url = covers[qqPlaylists[i].id] { qqPlaylists[i].coverURL = url }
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
        Task {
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

    private func confirmPlaylistAction() {
        guard !playlistActionInFlight, let target = pendingActionPlaylist else { return }
        pendingActionPlaylist = nil
        playlistActionInFlight = true
        Task {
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
