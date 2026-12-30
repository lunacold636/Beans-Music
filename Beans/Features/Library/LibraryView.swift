import SwiftUI

private enum LibraryRoute: Hashable {
    case playlist(Playlist)
    case localSongs
    case search(String)
}

private enum LibrarySection {
    case playlists
    case history
}

struct LibraryView: View {
    @Binding var isPushed: Bool
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var favorites: FavoritesStore
    @ObservedObject private var qqAuth = QQMusicAuth.shared
    @ObservedObject private var downloadedSongs = DownloadedSongsStore.shared

    init(isPushed: Binding<Bool> = .constant(false)) {
        _isPushed = isPushed
    }

    private enum ActiveSheet: Identifiable {
        case history
        case syncedPlaylistSort
        case settings
        case songContext(SongContextSheet)

        var id: String {
            switch self {
            case .history: return "history"
            case .syncedPlaylistSort: return "syncedPlaylistSort"
            case .settings: return "settings"
            case .songContext(let sheet): return "song-\(sheet.id)"
            }
        }
    }

    private static let fixedSections: [LibrarySection] = [.playlists, .history]

    @State private var activeSheet: ActiveSheet?
    @State private var isSearchExpanded = false
    @State private var searchText = ""
    @State private var navigationPath: [LibraryRoute] = []
    @State private var showCreatePlaylist = false
    @State private var newPlaylistName = ""
    @State private var isDeletingPlaylists = false
    @State private var selectedPlaylistIDs: Set<Int> = []
    @State private var showPlaylistActionConfirm = false
    @State private var playlistActionInFlight = false
    @State private var qqPlaylists: [Playlist] = []
    @State private var qqLoading = false
    @State private var qqSavedAt = Date.distantPast
    @State private var qqLoadGeneration = 0
    @State private var lastLoadedAccountID = ""

    /// 「我的歌单」列表：排除已单独提取到顶部「收藏」入口的「我的喜欢」歌单。
    private var orderedQQPlaylists: [Playlist] {
        let regular = qqPlaylists.filter { !$0.isQQLikedPlaylist }
        return SyncedPlaylistOrderStore.shared.ordered(regular, source: .qq)
    }

    private var deletableQQPlaylists: [Playlist] {
        orderedQQPlaylists.filter { $0.qqKind == .created || $0.qqKind == .collected }
    }

    private var selectedDeletablePlaylists: [Playlist] {
        deletableQQPlaylists.filter { selectedPlaylistIDs.contains($0.id) }
    }

    private var playlistDeleteConfirmTitle: String {
        let targets = selectedDeletablePlaylists
        if targets.count == 1, let single = targets.first {
            return single.qqKind == .collected
                ? "确定取消收藏歌单「\(single.name)」吗？将同步到 QQ 音乐。"
                : "确定删除 QQ 音乐云端歌单「\(single.name)」吗？此操作会同步删除 QQ 音乐中的该歌单。"
        }
        return "确定删除/取消收藏选中的 \(targets.count) 个歌单吗？此操作将同步到 QQ 音乐。"
    }

    private var playlistDeleteConfirmButtonTitle: String {
        let targets = selectedDeletablePlaylists
        if targets.count == 1, let single = targets.first {
            return single.qqKind == .collected ? "取消收藏" : "删除歌单"
        }
        return "删除选中的 \(targets.count) 个歌单"
    }

    private var resolvedLikedPlaylist: Playlist {
        if let existing = qqPlaylists.first(where: \.isQQLikedPlaylist) {
            return existing
        }
        return Playlist.defaultQQLiked(trackCount: favorites.qqFavoriteSongs.count)
    }

    private var likedSongCount: Int {
        let cloudCount = qqPlaylists.first(where: \.isQQLikedPlaylist)?.trackCount ?? 0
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
                let likedItems = qqPlaylists.filter(\.isQQLikedPlaylist)
                qqPlaylists = likedItems + value
                SyncedPlaylistOrderStore.shared.save(value, source: .qq)
            }
        )
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            ZStack {
                GlassBackdrop()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 30) {
                        header
                        quickActionsRow
                        ForEach(Self.fixedSections, id: \.self) { section in
                            switch section {
                            case .playlists:
                                qqPlaylistsSection
                            case .history:
                                historySection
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
            .beansCollectionSearchBar(
                isPresented: $isSearchExpanded,
                text: $searchText,
                placeholder: "搜索歌曲、歌手、专辑",
                collapseOnDismissKeyboard: true,
                showsDismissBackdrop: true
            ) { query in
                openRoute(.search(query))
            }
            .toolbar(.hidden, for: .navigationBar)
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
                case .syncedPlaylistSort:
                    SyncedPlaylistOrderSheet(
                        title: "QQ 音乐歌单排序",
                        playlists: syncedPlaylistBinding
                    )
                case .settings:
                    SettingsView()
                case .songContext(let context):
                    SongContextSheetContent(sheet: context)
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
                playlistDeleteConfirmTitle,
                isPresented: $showPlaylistActionConfirm,
                titleVisibility: .visible
            ) {
                Button(playlistDeleteConfirmButtonTitle, role: .destructive) {
                    confirmDeleteSelectedPlaylists()
                }
                Button("取消", role: .cancel) {}
            }
            .navigationDestination(for: LibraryRoute.self) { route in
                libraryDestination(route)
            }
            .onAppear {
                isPushed = !navigationPath.isEmpty
            }
            .onChange(of: navigationPath.isEmpty) { _, isEmpty in
                isPushed = !isEmpty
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
        case .localSongs:
            LocalSongsView()
                .environmentObject(player)
                .environmentObject(player.highlightState)
        case .search(let query):
            SearchView(initialKeyword: query)
                .environmentObject(player)
                .environmentObject(player.highlightState)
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

    private func exitDeletePlaylistsMode() {
        guard isDeletingPlaylists else { return }
        isDeletingPlaylists = false
        selectedPlaylistIDs.removeAll()
    }

    private func openRoute(_ route: LibraryRoute) {
        exitDeletePlaylistsMode()
        navigationPath.append(route)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Text("音乐库")
                .font(BeansFont.appFont(34, .bold))
                .foregroundStyle(Color.beansLabel)
            Spacer(minLength: 0)
            GlassIconButton(systemName: "magnifyingglass", forceLiquid: true, accessibilityLabel: "搜索") {
                BeansHaptics.tap()
                exitDeletePlaylistsMode()
                isSearchExpanded = true
            }
            GlassIconButton(systemName: "gearshape", forceLiquid: true, accessibilityLabel: "设置") {
                BeansHaptics.tap()
                activeSheet = .settings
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
                            onTap: {
                                playFromHistory(song)
                            }
                        )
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
            qqPlaylistsHeader
            if !qqAuth.isLoggedIn {
                EmptyStateView(icon: "music.note.list", text: "在右上角设置中登录 QQ 音乐后即可同步歌单")
            } else if qqLoading {
                LoadingStateView()
            } else if orderedQQPlaylists.isEmpty {
                EmptyStateView(icon: "music.note.list", text: "暂无歌单，下拉刷新试试")
            } else {
                VStack(spacing: 0) {
                    let playlists = orderedQQPlaylists
                    ForEach(Array(playlists.enumerated()), id: \.element.id) { idx, playlist in
                        let canDelete = playlist.qqKind == .created || playlist.qqKind == .collected
                        let isSelected = selectedPlaylistIDs.contains(playlist.id)
                        Button {
                            if isDeletingPlaylists {
                                guard canDelete else { return }
                                BeansHaptics.select()
                                if isSelected {
                                    selectedPlaylistIDs.remove(playlist.id)
                                } else {
                                    selectedPlaylistIDs.insert(playlist.id)
                                }
                            } else {
                                openRoute(LibraryRoute.playlist(playlist))
                            }
                        } label: {
                            HStack(spacing: 12) {
                                if isDeletingPlaylists {
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 21, weight: .semibold))
                                        .foregroundStyle(
                                            canDelete
                                                ? (isSelected ? Color.beansAmber : Color.beansComment.opacity(0.6))
                                                : Color.beansComment.opacity(0.22)
                                        )
                                        .frame(width: 24)
                                }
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
                                if !isDeletingPlaylists {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(Color.beansComment.opacity(0.6))
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isDeletingPlaylists && !canDelete)
                        if idx < playlists.count - 1 {
                            Divider().overlay(Color.beansComment.opacity(0.12))
                        }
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

    private var qqPlaylistsHeader: some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("我的歌单")
                    .font(BeansFont.appFont(26, .bold))
                    .foregroundStyle(Color.beansLabel)
                if qqAuth.isLoggedIn && !orderedQQPlaylists.isEmpty {
                    Text("\(orderedQQPlaylists.count)")
                        .font(BeansFont.appFont(13, .medium))
                        .foregroundStyle(Color.beansComment)
                }
            }
            Spacer(minLength: 8)
            if qqAuth.isLoggedIn {
                if isDeletingPlaylists {
                    Button {
                        BeansHaptics.tap()
                        isDeletingPlaylists = false
                        selectedPlaylistIDs.removeAll()
                    } label: {
                        Text("取消")
                            .font(BeansFont.appFont(13, .medium))
                            .foregroundStyle(Color.beansComment)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.beansGlassFill, in: Capsule())
                    }
                    .buttonStyle(GlassPressButtonStyle(scale: 0.94))

                    Button {
                        guard !selectedDeletablePlaylists.isEmpty, !playlistActionInFlight else { return }
                        BeansHaptics.tap()
                        showPlaylistActionConfirm = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "trash")
                                .font(.system(size: 12.5, weight: .semibold))
                            if !selectedDeletablePlaylists.isEmpty {
                                Text("\(selectedDeletablePlaylists.count)")
                                    .font(BeansFont.appFont(13, .semibold))
                            }
                        }
                        .foregroundStyle(selectedDeletablePlaylists.isEmpty ? Color.beansComment.opacity(0.45) : Color.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            selectedDeletablePlaylists.isEmpty ? Color.beansGlassFill : Color.red.opacity(0.88),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(GlassPressButtonStyle(scale: 0.94))
                    .disabled(selectedDeletablePlaylists.isEmpty || playlistActionInFlight)
                    .accessibilityLabel("删除选中歌单")
                } else {
                    if !orderedQQPlaylists.isEmpty {
                        Button {
                            BeansHaptics.tap()
                            activeSheet = .syncedPlaylistSort
                        } label: {
                            Image(systemName: "list.number")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Color.beansComment)
                                .frame(width: 34, height: 34)
                                .background(Color.beansGlassFill, in: Circle())
                        }
                        .buttonStyle(GlassPressButtonStyle(scale: 0.94))
                        .accessibilityLabel("歌单排序")
                    }

                    Button {
                        BeansHaptics.tap()
                        newPlaylistName = ""
                        showCreatePlaylist = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Color.beansLabel)
                            .frame(width: 34, height: 34)
                            .background(Color.beansGlassFill, in: Circle())
                    }
                    .buttonStyle(GlassPressButtonStyle(scale: 0.94))
                    .accessibilityLabel("新建歌单")

                    if !deletableQQPlaylists.isEmpty {
                        Button {
                            BeansHaptics.tap()
                            selectedPlaylistIDs.removeAll()
                            isDeletingPlaylists = true
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Color.beansComment)
                                .frame(width: 34, height: 34)
                                .background(Color.beansGlassFill, in: Circle())
                        }
                        .buttonStyle(GlassPressButtonStyle(scale: 0.94))
                        .accessibilityLabel("删除歌单")
                    }
                }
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
            isDeletingPlaylists = false
            selectedPlaylistIDs.removeAll()
            return
        }
        let accountID = qqCacheAccountID
        if lastLoadedAccountID != accountID {
            // 账号切换后清空旧账号歌单，避免残留上一账号数据
            qqPlaylists = []
            qqSavedAt = .distantPast
            lastLoadedAccountID = accountID
            isDeletingPlaylists = false
            selectedPlaylistIDs.removeAll()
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
            let missingFromCache = qqPlaylists.filter { !$0.isQQLikedPlaylist && $0.coverURL == nil }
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
        let missingCoverPlaylists = list.filter { !$0.isQQLikedPlaylist && $0.coverURL == nil }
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
        guard !playlist.isQQLikedPlaylist,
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
    private func confirmDeleteSelectedPlaylists() {
        let targets = selectedDeletablePlaylists
        guard !playlistActionInFlight, !targets.isEmpty else { return }
        let expectedSessionGeneration = qqAuth.currentSessionGeneration
        let expectedAccountID = qqCacheAccountID
        let expectedUin = qqAuth.uin
        playlistActionInFlight = true
        Task { @MainActor in
            defer { playlistActionInFlight = false }
            var dirIDMap: [Int: Int] = [:]
            if targets.contains(where: { $0.qqKind == .created && ($0.qqDirID ?? 0) <= 0 }) {
                let refreshed = (try? await QQMusicAPI.shared.userPlaylists(uin: expectedUin)) ?? []
                guard qqAuth.currentSessionGeneration == expectedSessionGeneration,
                      qqCacheAccountID == expectedAccountID else { return }
                for item in refreshed {
                    if let dir = item.qqDirID, dir > 0 {
                        dirIDMap[item.id] = dir
                    }
                }
            }

            var succeededIDs: [Int] = []
            var failedNames: [String] = []
            for target in targets {
                guard qqAuth.currentSessionGeneration == expectedSessionGeneration,
                      qqCacheAccountID == expectedAccountID else { return }
                do {
                    let ok: Bool
                    if target.qqKind == .collected {
                        ok = try await QQMusicAPI.shared.setPlaylistCollected(dissid: target.id, collected: false)
                    } else {
                        let dirid = (target.qqDirID ?? 0) > 0 ? (target.qqDirID ?? 0) : (dirIDMap[target.id] ?? 0)
                        guard dirid > 0 else {
                            failedNames.append(target.name)
                            continue
                        }
                        ok = try await QQMusicAPI.shared.deletePlaylist(dirid: dirid)
                    }
                    if ok {
                        succeededIDs.append(target.id)
                    } else {
                        failedNames.append(target.name)
                    }
                } catch {
                    failedNames.append(target.name)
                }
            }

            guard qqAuth.currentSessionGeneration == expectedSessionGeneration,
                  qqCacheAccountID == expectedAccountID else { return }

            if !succeededIDs.isEmpty {
                let removedSet = Set(succeededIDs)
                qqPlaylists.removeAll { removedSet.contains($0.id) }
                for id in succeededIDs {
                    SyncedPlaylistCache.shared.invalidateSongs(
                        playlistID: id,
                        source: .qq,
                        accountID: expectedAccountID
                    )
                }
                SyncedPlaylistCache.shared.savePlaylists(qqPlaylists, source: .qq, accountID: expectedAccountID)
                qqSavedAt = Date()
            }
            selectedPlaylistIDs.removeAll()
            isDeletingPlaylists = false

            if failedNames.isEmpty {
                BeansHaptics.success()
                if targets.count == 1, let single = targets.first {
                    ToastCenter.shared.show(
                        single.qqKind == .collected
                            ? "已取消收藏「\(single.name)」"
                            : "已删除云端歌单「\(single.name)」"
                    )
                } else {
                    ToastCenter.shared.show("已删除/取消收藏 \(succeededIDs.count) 个歌单")
                }
                // QQ 音乐歌单删除/取消收藏存在 1~3 秒最终一致性延迟，延迟后台校准避免立刻拉回旧数据。
                Task {
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    guard !Task.isCancelled,
                          qqAuth.currentSessionGeneration == expectedSessionGeneration,
                          qqCacheAccountID == expectedAccountID else { return }
                    await loadQQPlaylists(force: true)
                }
            } else if succeededIDs.isEmpty {
                ToastCenter.shared.show("操作失败，请检查 QQ 音乐登录态或稍后再试")
            } else {
                ToastCenter.shared.show("成功 \(succeededIDs.count) 个，失败 \(failedNames.count) 个")
                Task {
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    guard !Task.isCancelled,
                          qqAuth.currentSessionGeneration == expectedSessionGeneration,
                          qqCacheAccountID == expectedAccountID else { return }
                    await loadQQPlaylists(force: true)
                }
            }
        }
    }

    private func playFromHistory(_ song: Song) {
        if let index = player.history.firstIndex(of: song) {
            player.play(songs: player.history, startAt: index)
        }
    }
}
