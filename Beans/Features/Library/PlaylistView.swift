import SwiftUI

/// 歌单内排序方式
enum PlaylistSortMode: String, CaseIterable, Identifiable {
    case original = "默认"
    case name = "歌名"
    case duration = "时长"
    var id: String { rawValue }
}

/// 歌单列表展示行：稳定唯一 ID（兼容同歌单内重复歌曲），避免搜索筛选时用数组下标导致可见行销毁重建。
private struct PlaylistSongRow: Identifiable {
    let id: String
    let index: Int
    let song: Song
}

/// 隔离于搜索栏展开状态的歌单列表子视图：
/// 通过 Equatable + listRevision 短路 diff，开关搜索框时完全跳过大列表重算与行重绘。
private struct PlaylistSongsListView: View, Equatable {
    let playlist: Playlist
    let resolvedCoverURL: URL?
    let totalTrackCount: Int
    let trimmedSearchText: String
    let isSearchBarVisible: Bool
    let isSelecting: Bool
    let selectedRowIDs: Set<String>
    let rows: [PlaylistSongRow]
    let displayedSongs: [Song]
    let listRevision: Int
    let canRemoveCloudSongs: Bool
    let canToggleCollect: Bool
    let isCollectedState: Bool
    let collectInFlight: Bool
    let accentToken: String
    let onRefresh: () async -> Void
    let onPlayAt: (Int) -> Void
    let onRemoveSong: (Song, Int) -> Void
    let onToggleCollect: () -> Void
    let onToggleSelect: (String) -> Void
    let onEnterMultiSelect: (String) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.listRevision == rhs.listRevision
            && lhs.totalTrackCount == rhs.totalTrackCount
            && lhs.trimmedSearchText == rhs.trimmedSearchText
            && lhs.isSearchBarVisible == rhs.isSearchBarVisible
            && lhs.isSelecting == rhs.isSelecting
            && lhs.selectedRowIDs == rhs.selectedRowIDs
            && lhs.canRemoveCloudSongs == rhs.canRemoveCloudSongs
            && lhs.canToggleCollect == rhs.canToggleCollect
            && lhs.isCollectedState == rhs.isCollectedState
            && lhs.collectInFlight == rhs.collectInFlight
            && lhs.accentToken == rhs.accentToken
            && lhs.playlist.id == rhs.playlist.id
            && lhs.playlist.name == rhs.playlist.name
            && lhs.resolvedCoverURL == rhs.resolvedCoverURL
            && lhs.playlist.creatorName == rhs.playlist.creatorName
    }

    var body: some View {
        List {
            if !isSelecting {
                header
                    .padding(.top, isSearchBarVisible ? 60 : 0)
                    .beansCollectionHeaderRowInsets()
            } else if isSearchBarVisible {
                Color.clear
                    .frame(height: 60)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if totalTrackCount > 0 && rows.isEmpty {
                EmptyStateView(icon: "magnifyingglass", text: "未找到匹配的歌曲")
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else {
                Section {
                    ForEach(rows) { row in
                        if isSelecting {
                            PlaylistSelectableSongRow(
                                song: row.song,
                                isSelected: selectedRowIDs.contains(row.id)
                            ) {
                                onToggleSelect(row.id)
                            }
                            .id(row.id)
                            .beansCollectionSongRowInsets()
                        } else {
                            SongCell(
                                song: row.song,
                                glassRow: true,
                                onEnterMultiSelect: { onEnterMultiSelect(row.id) },
                                playbackContext: displayedSongs,
                                playbackIndex: row.index
                            ) {
                                onPlayAt(row.index)
                            }
                            .id(row.id)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if canRemoveCloudSongs {
                                    Button(role: .destructive) {
                                        onRemoveSong(row.song, row.index)
                                    } label: {
                                        Label(
                                            playlist.id == QQMusicAPI.qqLikedPlaylistID ? "取消喜欢" : "移出歌单",
                                            systemImage: "trash"
                                        )
                                    }
                                }
                            }
                            .beansCollectionSongRowInsets()
                        }
                    }
                    Color.clear
                        .frame(height: isSelecting ? 100 : 150)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .listStyle(.plain)
        .refreshable {
            guard !isSelecting else { return }
            await onRefresh()
        }
    }

    private var header: some View {
        let meta = trimmedSearchText.isEmpty
            ? beansSongCountText(totalTrackCount)
            : "筛选出 \(rows.count) / \(totalTrackCount) 首"
        return CollectionHeaderCard(
            title: playlist.name,
            subtitle: playlist.creatorName.isEmpty ? nil : playlist.creatorName,
            metaText: meta,
            songs: displayedSongs,
            playContextDescription: "歌单中的歌曲",
            showsPlayButton: totalTrackCount > 0,
            cover: {
                CoverImage(url: resolvedCoverURL, size: 92, cornerRadius: 18)
            },
            actions: {
                if canToggleCollect {
                    GlassButton(
                        title: isCollectedState ? "已收藏" : "收藏",
                        systemName: isCollectedState ? "heart.fill" : "heart",
                        iconTint: isCollectedState ? Color.beansFavorite : nil
                    ) {
                        onToggleCollect()
                    }
                    .disabled(collectInFlight)
                }
            }
        )
    }
}

struct PlaylistView: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var theme: ThemeStore
    @ObservedObject private var favorites = FavoritesStore.shared
    @ObservedObject private var qqAuth = QQMusicAuth.shared

    let playlist: Playlist
    @State private var tracks: [Song] = []
    @State private var displayedSongs: [Song] = []
    @State private var displayedRows: [PlaylistSongRow] = []
    @State private var trackMids: Set<String> = []
    @State private var trackPositiveIDs: Set<Int> = []
    @State private var listRevision = 0
    @State private var loading = true
    @State private var loadGeneration = 0
    @State private var errorMessage: String?
    @State private var searchText = ""
    @State private var isSearchExpanded = false
    @State private var sortMode: PlaylistSortMode = .original
    @State private var isCollectedState: Bool = false
    @State private var collectInFlight = false
    @State private var removingSongKeys: Set<String> = []
    @State private var activeContextSheet: SongContextSheet?
    @State private var isSelecting = false
    @State private var selectedRowIDs: Set<String> = []
    @State private var batchActionInFlight = false
    @State private var showBatchRemoveConfirm = false

    private var activeSelectedRows: [PlaylistSongRow] {
        displayedRows.filter { selectedRowIDs.contains($0.id) }
    }

    private var activeSelectedSongs: [Song] {
        activeSelectedRows.map(\.song)
    }

    private var isAllDisplayedSelected: Bool {
        !displayedRows.isEmpty && displayedRows.allSatisfy { selectedRowIDs.contains($0.id) }
    }

    private var isLikedPlaylist: Bool {
        playlist.id == QQMusicAPI.qqLikedPlaylistID || playlist.qqKind == .liked
    }

    private var canRemoveCloudSongs: Bool {
        guard qqAuth.isLoggedIn else { return false }
        if playlist.qqKind == .liked || playlist.id == QQMusicAPI.qqLikedPlaylistID { return true }
        return playlist.qqKind == .created && (playlist.qqDirID ?? 0) > 0
    }

    private var canToggleCollect: Bool {
        qqAuth.isLoggedIn
            && playlist.id > 0
            && (playlist.qqKind == .discover || playlist.qqKind == .collected)
    }

    private var cacheAccountID: String {
        QQMusicAuth.shared.cacheAccountID
    }

    private var accentToken: String {
        "\(theme.accent.rawValue)#\(theme.customAccentHex ?? "")"
    }

    private var hasCurrentSongInPlaylist: Bool {
        guard let current = player.currentSong else { return false }
        let hasMidHit = current.qqMid.map { !$0.isEmpty && trackMids.contains($0) } ?? false
        let hasIDHit = current.id > 0 && trackPositiveIDs.contains(current.id)
        if !hasMidHit && !hasIDHit && !(current.id == 0 && (current.qqMid?.isEmpty ?? true)) {
            return false
        }
        return tracks.contains(where: { $0.matches(current) })
    }

    private var resolvedCoverURL: URL? {
        if let url = playlist.coverURL,
           !QQMusicAPI.isDefaultPlaylistCoverURL(url),
           !QQMusicAPI.isAutoAlbumCoverURL(url) {
            return url
        }
        if let trackCover = tracks.compactMap(\.coverURL).first(where: { !QQMusicAPI.isDefaultPlaylistCoverURL($0) }) {
            return trackCover
        }
        if let url = playlist.coverURL, !QQMusicAPI.isDefaultPlaylistCoverURL(url) {
            return url
        }
        return nil
    }

    var body: some View {
        let _ = theme.accent
        let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let selectedCount = activeSelectedRows.count
        let showsLocateButton = !isSelecting && !loading && errorMessage == nil && !isSearchExpanded && hasCurrentSongInPlaylist
        return ScrollViewReader { scrollProxy in
            ZStack(alignment: .bottomTrailing) {
                GlassBackdrop()
                Group {
                    if loading {
                        LoadingStateView()
                    } else if let errorMessage {
                        ErrorStateView(message: errorMessage) {
                            Task { await load(force: true) }
                        }
                    } else {
                        PlaylistSongsListView(
                            playlist: playlist,
                            resolvedCoverURL: resolvedCoverURL,
                            totalTrackCount: tracks.count,
                            trimmedSearchText: trimmedSearch,
                            isSearchBarVisible: isSearchExpanded || !trimmedSearch.isEmpty,
                            isSelecting: isSelecting,
                            selectedRowIDs: selectedRowIDs,
                            rows: displayedRows,
                            displayedSongs: displayedSongs,
                            listRevision: listRevision,
                            canRemoveCloudSongs: canRemoveCloudSongs,
                            canToggleCollect: canToggleCollect,
                            isCollectedState: isCollectedState,
                            collectInFlight: collectInFlight,
                            accentToken: accentToken,
                            onRefresh: { await load(force: true) },
                            onPlayAt: { index in
                                player.play(songs: displayedSongs, startAt: index)
                            },
                            onRemoveSong: { song, index in
                                removeTrackFromCloud(song, occurrenceIndex: index)
                            },
                            onToggleCollect: {
                                toggleCollectPlaylist()
                            },
                            onToggleSelect: { rowID in
                                toggleRowSelection(rowID)
                            },
                            onEnterMultiSelect: { rowID in
                                enterSelectionMode(initialRowID: rowID)
                            }
                        )
                        .equatable()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if showsLocateButton {
                    LocateCurrentSongButton {
                        scrollToCurrentSong(with: scrollProxy)
                    }
                    .padding(.trailing, 18)
                    .padding(.bottom, 128)
                    .ignoresSafeArea(.keyboard, edges: .bottom)
                    .transition(.opacity)
                }

                if isSelecting {
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        PlaylistMultiSelectActionBar(
                            selectedCount: selectedCount,
                            canRemoveCloudSongs: canRemoveCloudSongs,
                            removeTitle: isLikedPlaylist ? "取消喜欢" : "移出歌单",
                            isBusy: batchActionInFlight,
                            onPlayNext: { batchPlayNext() },
                            onAddToPlaylist: { batchAddToPlaylist() },
                            onDownload: { batchDownload() },
                            onRemove: { showBatchRemoveConfirm = true }
                        )
                    }
                    .ignoresSafeArea(.keyboard, edges: .bottom)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.22), value: isSelecting)
        }
        .navigationTitle(isSelecting ? (selectedCount == 0 ? "选择歌曲" : "已选 \(selectedCount) 首") : playlist.name)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isSelecting)
        .beansCollectionSearchBar(
            isPresented: $isSearchExpanded,
            text: $searchText,
            placeholder: "搜索歌单内歌曲"
        )
        .toolbar {
            if isSelecting {
                ToolbarItem(placement: .topBarLeading) {
                    Button(isAllDisplayedSelected ? "取消全选" : "全选") {
                        toggleSelectAllDisplayed()
                    }
                    .foregroundStyle(Color.beansAmber)
                    .disabled(displayedRows.isEmpty || batchActionInFlight)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    CollectionSearchToolbarButton(
                        isPresented: $isSearchExpanded,
                        searchText: $searchText
                    )
                    Button("完成") {
                        exitSelectionMode()
                    }
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.beansAmber)
                    .disabled(batchActionInFlight)
                }
            } else {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !tracks.isEmpty {
                        CollectionSearchToolbarButton(
                            isPresented: $isSearchExpanded,
                            searchText: $searchText
                        )
                        Menu {
                            Button {
                                enterSelectionMode()
                            } label: {
                                Label("多选管理", systemImage: "checkmark.circle")
                            }
                            Divider()
                            Picker("排序", selection: $sortMode) {
                                ForEach(PlaylistSortMode.allCases) { mode in
                                    Text(LocalizedStringKey(mode.rawValue)).tag(mode)
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .foregroundStyle(Color.beansAmber)
                        }
                        .accessibilityLabel("更多操作")
                    }
                }
            }
        }
        .beansHideSystemTabBar()
        .beansSongContextSheet($activeContextSheet)
        .confirmationDialog(
            isLikedPlaylist
                ? "确定取消喜欢已选的 \(selectedCount) 首歌曲吗？将同步到 QQ 音乐。"
                : "确定从歌单移出已选的 \(selectedCount) 首歌曲吗？将同步到 QQ 音乐。",
            isPresented: $showBatchRemoveConfirm,
            titleVisibility: .visible
        ) {
            Button(isLikedPlaylist ? "取消喜欢" : "移出歌单", role: .destructive) {
                batchRemoveFromCloud()
            }
            Button("取消", role: .cancel) {}
        }
        .onAppear {
            isCollectedState = playlist.qqKind == .collected
                || SyncedPlaylistCache.shared.isCollected(
                    playlistID: playlist.id,
                    source: .qq,
                    accountID: cacheAccountID
                )
        }
        .onDisappear {
            if isSelecting {
                notifyRootMultiSelect(active: false)
                isSelecting = false
                selectedRowIDs.removeAll()
            }
        }
        .onChange(of: searchText) { newValue in
            rebuildDisplayedTracks(searchText: newValue)
        }
        .onChange(of: sortMode) { newMode in
            rebuildDisplayedTracks(sortMode: newMode)
        }
        .task { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .beansQQFavoritesDidMutate)) { note in
            guard playlist.id == QQMusicAPI.qqLikedPlaylistID,
                  let liked = note.userInfo?["liked"] as? Bool else { return }
            let mutatedSongs: [Song]
            if let batch = note.userInfo?["songs"] as? [Song], !batch.isEmpty {
                mutatedSongs = batch
            } else if let single = note.userInfo?["song"] as? Song {
                mutatedSongs = [single]
            } else {
                return
            }
            var updated = tracks
            let keySet = Set(mutatedSongs.map(\.identityKey))
            let midSet = Set(mutatedSongs.compactMap { ($0.qqMid?.isEmpty == false) ? $0.qqMid : nil })
            updated.removeAll { existing in
                keySet.contains(existing.identityKey)
                    || (existing.qqMid.map { midSet.contains($0) } ?? false)
            }
            if liked {
                updated.insert(contentsOf: mutatedSongs, at: 0)
            }
            setTracks(updated)
        }
        .onReceive(NotificationCenter.default.publisher(for: .beansQQPlaylistSongsDidMutate)) { note in
            guard let targetID = note.userInfo?["playlistID"] as? Int,
                  targetID == playlist.id,
                  let added = note.userInfo?["added"] as? Bool else { return }
            let mutatedSongs: [Song]
            if let batch = note.userInfo?["songs"] as? [Song], !batch.isEmpty {
                mutatedSongs = batch
            } else if let single = note.userInfo?["song"] as? Song {
                mutatedSongs = [single]
            } else {
                return
            }
            var updated = tracks
            if added {
                var changed = false
                for song in mutatedSongs where !updated.contains(where: { $0.matches(song) }) {
                    updated.append(song)
                    changed = true
                }
                guard changed else { return }
            } else {
                updated.removeAll { existing in
                    mutatedSongs.contains(where: { existing.matches($0) })
                }
            }
            setTracks(updated)
            if !loading && !updated.isEmpty {
                SyncedPlaylistCache.shared.saveSongs(updated, playlist: playlist, accountID: cacheAccountID)
            }
        }
    }

    private func setTracks(_ newTracks: [Song]) {
        tracks = newTracks
        var mids = Set<String>()
        var ids = Set<Int>()
        mids.reserveCapacity(newTracks.count)
        ids.reserveCapacity(newTracks.count)
        for song in newTracks {
            if let mid = song.qqMid, !mid.isEmpty {
                mids.insert(mid)
            }
            if song.id > 0 {
                ids.insert(song.id)
            }
        }
        trackMids = mids
        trackPositiveIDs = ids
        rebuildDisplayedTracks(tracks: newTracks)
    }

    /// 缓存歌单内搜索 + 排序后的列表与稳定行 ID，避免 body 求值（如展开搜索框）时重复过滤/排序。
    private func rebuildDisplayedTracks(
        tracks sourceTracks: [Song]? = nil,
        searchText query: String? = nil,
        sortMode mode: PlaylistSortMode? = nil
    ) {
        let base = sourceTracks ?? tracks
        let trimmed = (query ?? searchText).trimmingCharacters(in: .whitespacesAndNewlines)
        let activeSort = mode ?? sortMode

        var list: [Song]
        if trimmed.isEmpty {
            list = base
        } else {
            list = base.filter { song in
                song.name.range(of: trimmed, options: .caseInsensitive) != nil
                    || song.artists.range(of: trimmed, options: .caseInsensitive) != nil
                    || song.album.range(of: trimmed, options: .caseInsensitive) != nil
            }
        }

        switch activeSort {
        case .original: break
        case .name:
            list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .duration:
            list.sort { $0.duration < $1.duration }
        }

        var seenCounts: [String: Int] = [:]
        seenCounts.reserveCapacity(list.count)
        var rows: [PlaylistSongRow] = []
        rows.reserveCapacity(list.count)
        for (index, song) in list.enumerated() {
            let key = song.identityKey
            let occurrence = seenCounts[key, default: 0]
            seenCounts[key] = occurrence + 1
            rows.append(PlaylistSongRow(id: "\(key)#\(occurrence)", index: index, song: song))
        }

        displayedSongs = list
        displayedRows = rows
        listRevision &+= 1
    }

    private func scrollToCurrentSong(with proxy: ScrollViewProxy) {
        guard let current = player.currentSong else { return }
        BeansHaptics.tap()
        if let target = displayedRows.first(where: { $0.song.matches(current) }) {
            withAnimation(.easeInOut(duration: 0.3)) {
                proxy.scrollTo(target.id, anchor: .center)
            }
            return
        }
        guard tracks.contains(where: { $0.matches(current) }) else { return }
        // 当前播放歌曲被歌单内搜索过滤时，清空搜索后再定位，避免滚空。
        searchText = ""
        isSearchExpanded = false
        rebuildDisplayedTracks(searchText: "")
        DispatchQueue.main.async {
            guard let target = displayedRows.first(where: { $0.song.matches(current) }) else { return }
            withAnimation(.easeInOut(duration: 0.3)) {
                proxy.scrollTo(target.id, anchor: .center)
            }
        }
    }

    @MainActor
    private func load(force: Bool = false) async {
        loadGeneration += 1
        let generation = loadGeneration
        let cache = SyncedPlaylistCache.shared
        await cache.waitUntilLoaded()
        guard !Task.isCancelled, generation == loadGeneration else { return }
        if !isCollectedState {
            isCollectedState = playlist.qqKind == .collected
                || cache.isCollected(playlistID: playlist.id, source: .qq, accountID: cacheAccountID)
        }
        if let cached = cache.cachedSongs(playlist: playlist, accountID: cacheAccountID) {
            setTracks(cached.songs)
            loading = false
            if !force, cache.isFresh(cached) {
                return
            }
        } else {
            loading = true
        }
        defer {
            if generation == loadGeneration {
                loading = false
            }
        }
        errorMessage = nil
        BeansLogger.shared.log("歌单页面打开 source=\(playlist.source.rawValue) id=\(playlist.id) name=\(playlist.name) advertisedCount=\(playlist.trackCount)", level: .info)
        do {
            var fetched = try await QQMusicAPI.shared.playlistSongs(listID: playlist.id)
            guard !Task.isCancelled, generation == loadGeneration else { return }
            if fetched.isEmpty, playlist.id == QQMusicAPI.qqLikedPlaylistID {
                fetched = favorites.qqFavoriteSongs
                BeansLogger.shared.log("QQ 我的喜欢页面网络结果为空，使用本地收藏回退 count=\(fetched.count)", level: fetched.isEmpty ? .warn : .info)
            }
            // 网络瞬态返回空时保留现有有效缓存列表，避免清空页面
            if !fetched.isEmpty {
                setTracks(fetched)
                cache.saveSongs(fetched, playlist: playlist, accountID: cacheAccountID)
            } else if tracks.isEmpty {
                setTracks([])
            }
            BeansLogger.shared.log("歌单页面加载完成 source=\(playlist.source.rawValue) id=\(playlist.id) name=\(playlist.name) count=\(tracks.count) error=无", level: tracks.isEmpty ? .warn : .info)
            loading = false
        } catch {
            guard !Task.isCancelled, generation == loadGeneration else { return }
            if tracks.isEmpty {
                errorMessage = error.localizedDescription
            } else {
                BeansLogger.shared.log("歌单页面刷新失败，继续使用缓存 source=\(playlist.source.rawValue) id=\(playlist.id) error=\(error.localizedDescription)", level: .warn)
            }
            BeansLogger.shared.log("歌单页面加载失败 source=\(playlist.source.rawValue) id=\(playlist.id) name=\(playlist.name) error=\(error.localizedDescription)", level: .error)
            loading = false
        }
    }

    @MainActor
    private func toggleCollectPlaylist() {
        guard !collectInFlight else { return }
        let targetState = !isCollectedState
        collectInFlight = true
        Task { @MainActor in
            defer { collectInFlight = false }
            do {
                let ok = try await QQMusicAPI.shared.setPlaylistCollected(dissid: playlist.id, collected: targetState)
                if ok {
                    isCollectedState = targetState
                    BeansHaptics.success()
                    ToastCenter.shared.show(targetState ? "已收藏到 QQ 音乐歌单" : "已取消收藏该歌单")
                    NotificationCenter.default.post(name: .beansQQPlaylistsDidUpdate, object: nil)
                } else {
                    ToastCenter.shared.show("同步失败，请检查 QQ 音乐登录态")
                }
            } catch {
                ToastCenter.shared.show("操作失败：\(error.localizedDescription)")
            }
        }
    }

    @MainActor
    private func removeTrackFromCloud(_ song: Song, occurrenceIndex: Int? = nil) {
        let key = song.identityKey
        guard !removingSongKeys.contains(key) else { return }
        removingSongKeys.insert(key)
        Task { @MainActor in
            defer { removingSongKeys.remove(key) }
            let isLikedPlaylist = playlist.id == QQMusicAPI.qqLikedPlaylistID || playlist.qqKind == .liked
            let ok: Bool
            if isLikedPlaylist {
                ok = await favorites.setLiked(song, liked: false)
            } else if let dirid = playlist.qqDirID, dirid > 0 {
                ok = (try? await QQMusicAPI.shared.removeSongsFromPlaylist(dirid: dirid, tid: playlist.id, songs: [song])) ?? false
            } else {
                ok = false
            }
            if ok {
                BeansHaptics.success()
                var updated = tracks
                if isLikedPlaylist {
                    updated.removeAll { $0.identityKey == key }
                } else if let occurrenceIndex,
                          sortMode == .original,
                          searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          updated.indices.contains(occurrenceIndex),
                          updated[occurrenceIndex].identityKey == key {
                    updated.remove(at: occurrenceIndex)
                } else if let firstIdx = updated.firstIndex(where: { $0.identityKey == key }) {
                    updated.remove(at: firstIdx)
                }
                setTracks(updated)
                SyncedPlaylistCache.shared.saveSongs(updated, playlist: playlist, accountID: cacheAccountID)
                ToastCenter.shared.show(
                    isLikedPlaylist
                        ? "已取消喜欢「\(song.name)」"
                        : "已从云端歌单移除「\(song.name)」"
                )
                // 「我的喜欢」分支已由 FavoritesStore.setLiked 统一延后通知，避免重复触发两轮刷新。
                if !isLikedPlaylist {
                    NotificationCenter.default.post(name: .beansQQPlaylistsDidUpdate, object: nil)
                }
            } else {
                ToastCenter.shared.show("云端移除失败，请检查登录状态或稍后重试")
            }
        }
    }

    // MARK: - 多选管理与批量操作

    private func notifyRootMultiSelect(active: Bool) {
        NotificationCenter.default.post(
            name: .beansMultiSelectActiveDidChange,
            object: nil,
            userInfo: ["active": active]
        )
    }

    private func enterSelectionMode(initialRowID: String? = nil) {
        BeansHaptics.tap()
        selectedRowIDs = initialRowID.map { [$0] } ?? []
        isSelecting = true
        notifyRootMultiSelect(active: true)
    }

    private func exitSelectionMode() {
        BeansHaptics.tap()
        isSelecting = false
        selectedRowIDs.removeAll()
        notifyRootMultiSelect(active: false)
    }

    private func toggleRowSelection(_ rowID: String) {
        BeansHaptics.select()
        if selectedRowIDs.contains(rowID) {
            selectedRowIDs.remove(rowID)
        } else {
            selectedRowIDs.insert(rowID)
        }
    }

    private func toggleSelectAllDisplayed() {
        BeansHaptics.select()
        let visibleIDs = Set(displayedRows.map(\.id))
        if isAllDisplayedSelected {
            selectedRowIDs.subtract(visibleIDs)
        } else {
            selectedRowIDs.formUnion(visibleIDs)
        }
    }

    private func batchPlayNext() {
        let songs = activeSelectedSongs
        guard !songs.isEmpty else { return }
        BeansHaptics.tap()
        player.playNext(songs)
        exitSelectionMode()
    }

    private func batchAddToPlaylist() {
        let songs = activeSelectedSongs
        guard !songs.isEmpty else { return }
        guard qqAuth.isLoggedIn else {
            ToastCenter.shared.show("请先在「音乐库 → 右上角设置」中登录 QQ 音乐")
            return
        }
        BeansHaptics.tap()
        activeContextSheet = .addToPlaylistBatch(songs) {
            exitSelectionMode()
        }
    }

    private func batchDownload() {
        let songs = activeSelectedSongs
        guard !songs.isEmpty else { return }
        let quality = BeansAudioQuality.downloadCurrent
        BeansHaptics.medium()
        ToastCenter.shared.show("开始批量下载 \(songs.count) 首歌曲（\(quality.displayName)）")
        exitSelectionMode()
        Task {
            let summary = await DownloadManager.shared.downloadBatch(songs: songs, quality: quality)
            await MainActor.run {
                if summary.failed == 0 {
                    BeansHaptics.success()
                    if summary.skipped > 0 && summary.succeeded == 0 {
                        ToastCenter.shared.show("所选 \(summary.skipped) 首歌曲均已下载在「本地歌曲」")
                    } else if summary.skipped > 0 {
                        ToastCenter.shared.show("批量下载完成：新增 \(summary.succeeded) 首，跳过已下载 \(summary.skipped) 首", duration: 3)
                    } else {
                        ToastCenter.shared.show("已将 \(summary.succeeded) 首歌曲保存到「本地歌曲」", duration: 3)
                    }
                } else {
                    ToastCenter.shared.show(
                        "批量下载结束：成功 \(summary.succeeded) 首，跳过 \(summary.skipped) 首，失败 \(summary.failed) 首",
                        duration: 3.5
                    )
                }
            }
        }
    }

    @MainActor
    private func batchRemoveFromCloud() {
        guard !batchActionInFlight else { return }
        let selectedSongs = activeSelectedSongs
        guard !selectedSongs.isEmpty else { return }
        batchActionInFlight = true
        Task { @MainActor in
            defer { batchActionInFlight = false }
            let ok: Bool
            if isLikedPlaylist {
                ok = await favorites.setLikedBatch(selectedSongs, liked: false)
            } else if let dirid = playlist.qqDirID, dirid > 0 {
                ok = (try? await QQMusicAPI.shared.removeSongsFromPlaylist(dirid: dirid, tid: playlist.id, songs: selectedSongs)) ?? false
            } else {
                ok = false
            }
            if ok {
                BeansHaptics.success()
                let keySet = Set(selectedSongs.map(\.identityKey))
                let midSet = Set(selectedSongs.compactMap { ($0.qqMid?.isEmpty == false) ? $0.qqMid : nil })
                var updated = tracks
                updated.removeAll { existing in
                    keySet.contains(existing.identityKey)
                        || (existing.qqMid.map { midSet.contains($0) } ?? false)
                }
                setTracks(updated)
                SyncedPlaylistCache.shared.saveSongs(updated, playlist: playlist, accountID: cacheAccountID)
                ToastCenter.shared.show(
                    isLikedPlaylist
                        ? "已批量取消喜欢 \(selectedSongs.count) 首歌曲"
                        : "已从云端歌单移出 \(selectedSongs.count) 首歌曲"
                )
                if !isLikedPlaylist {
                    NotificationCenter.default.post(name: .beansQQPlaylistsDidUpdate, object: nil)
                }
                exitSelectionMode()
            } else {
                ToastCenter.shared.show("批量移出失败，请检查登录状态或稍后重试")
            }
        }
    }
}

// MARK: - 多选行与底部批量操作栏

private struct PlaylistSelectableSongRow: View {
    @EnvironmentObject private var theme: ThemeStore
    @AppStorage(AppSettings.Key.showSongVIPBadge) private var showSongVIPBadge = true

    let song: Song
    let isSelected: Bool
    let onToggle: () -> Void

    var body: some View {
        let _ = theme.accent
        Button(action: onToggle) {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.beansAmber : Color.beansComment.opacity(0.6))
                    .frame(width: 26, height: 26)

                CoverImage(url: song.coverURL, size: 42, cornerRadius: 9)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(song.name)
                            .font(BeansFont.appFont(15, .regular))
                            .foregroundStyle(Color.beansLabel)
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

                Text(song.formattedDuration)
                    .font(BeansFont.appFont(12, .regular, .monospaced))
                    .foregroundStyle(Color.beansComment)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            .padding(.horizontal, 10)
            .background(isSelected ? Color.beansAmber.opacity(0.10) : Color(UIColor.secondarySystemBackground))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

private struct PlaylistMultiSelectActionBar: View {
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.colorScheme) private var colorScheme

    let selectedCount: Int
    let canRemoveCloudSongs: Bool
    let removeTitle: String
    let isBusy: Bool
    let onPlayNext: () -> Void
    let onAddToPlaylist: () -> Void
    let onDownload: () -> Void
    let onRemove: () -> Void

    private var isDisabled: Bool {
        selectedCount == 0 || isBusy
    }

    var body: some View {
        let _ = theme.accent
        HStack(spacing: 0) {
            actionItem(
                title: "下一首播放",
                icon: "text.line.first.and.arrowtriangle.forward",
                tint: Color.beansLabel,
                action: onPlayNext
            )
            actionItem(
                title: "加到歌单",
                icon: "text.badge.plus",
                tint: Color.beansLabel,
                action: onAddToPlaylist
            )
            actionItem(
                title: "下载",
                icon: "arrow.down.circle",
                tint: Color.beansLabel,
                action: onDownload
            )
            if canRemoveCloudSongs {
                actionItem(
                    title: removeTitle,
                    icon: "trash",
                    tint: .red,
                    action: onRemove
                )
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 58)
        .overlay {
            if isBusy {
                ProgressView()
                    .tint(Color.beansAmber)
            }
        }
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08))
                .frame(height: 0.5)
        }
        .background(.bar, ignoresSafeAreaEdges: .bottom)
    }

    private func actionItem(
        title: String,
        icon: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .medium))
                Text(title)
                    .font(BeansFont.appFont(10.5, .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(tint)
            .opacity(isDisabled ? 0.35 : 1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }
}
