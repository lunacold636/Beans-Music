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
    let totalTrackCount: Int
    let trimmedSearchText: String
    let isSearchBarVisible: Bool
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

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.listRevision == rhs.listRevision
            && lhs.totalTrackCount == rhs.totalTrackCount
            && lhs.trimmedSearchText == rhs.trimmedSearchText
            && lhs.isSearchBarVisible == rhs.isSearchBarVisible
            && lhs.canRemoveCloudSongs == rhs.canRemoveCloudSongs
            && lhs.canToggleCollect == rhs.canToggleCollect
            && lhs.isCollectedState == rhs.isCollectedState
            && lhs.collectInFlight == rhs.collectInFlight
            && lhs.accentToken == rhs.accentToken
            && lhs.playlist.id == rhs.playlist.id
            && lhs.playlist.name == rhs.playlist.name
            && lhs.playlist.coverURL == rhs.playlist.coverURL
            && lhs.playlist.creatorName == rhs.playlist.creatorName
    }

    var body: some View {
        List {
            header
                .padding(.top, isSearchBarVisible ? 60 : 0)
                .beansCollectionHeaderRowInsets()
            if totalTrackCount > 0 && rows.isEmpty {
                EmptyStateView(icon: "magnifyingglass", text: "未找到匹配的歌曲")
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else {
                Section {
                    ForEach(rows) { row in
                        SongCell(
                            song: row.song,
                            glassRow: true,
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
                    Color.clear
                        .frame(height: 150)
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
                CoverImage(url: playlist.coverURL, size: 92, cornerRadius: 18)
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

    var body: some View {
        let _ = theme.accent
        let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let showsLocateButton = !loading && errorMessage == nil && !isSearchExpanded && hasCurrentSongInPlaylist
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
                            totalTrackCount: tracks.count,
                            trimmedSearchText: trimmedSearch,
                            isSearchBarVisible: isSearchExpanded || !trimmedSearch.isEmpty,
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
            }
        }
        .navigationTitle(playlist.name)
        .navigationBarTitleDisplayMode(.inline)
        .beansCollectionSearchBar(
            isPresented: $isSearchExpanded,
            text: $searchText,
            placeholder: "搜索歌单内歌曲"
        )
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !tracks.isEmpty {
                    CollectionSearchToolbarButton(
                        isPresented: $isSearchExpanded,
                        searchText: $searchText
                    )
                    Menu {
                        Picker("排序", selection: $sortMode) {
                            ForEach(PlaylistSortMode.allCases) { mode in
                                Text(LocalizedStringKey(mode.rawValue)).tag(mode)
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .foregroundStyle(Color.beansAmber)
                    }
                    .accessibilityLabel("排序")
                }
            }
        }
        .beansHideSystemTabBar()
        .beansSongContextSheet($activeContextSheet)
        .onAppear {
            isCollectedState = playlist.qqKind == .collected
                || SyncedPlaylistCache.shared.isCollected(
                    playlistID: playlist.id,
                    source: .qq,
                    accountID: cacheAccountID
                )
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
                  let song = note.userInfo?["song"] as? Song,
                  let liked = note.userInfo?["liked"] as? Bool else { return }
            var updated = tracks
            updated.removeAll { existing in
                existing.identityKey == song.identityKey
                    || (existing.qqMid != nil && song.qqMid != nil && existing.qqMid == song.qqMid)
            }
            if liked {
                updated.insert(song, at: 0)
            }
            setTracks(updated)
        }
        .onReceive(NotificationCenter.default.publisher(for: .beansQQPlaylistSongsDidMutate)) { note in
            guard let targetID = note.userInfo?["playlistID"] as? Int,
                  targetID == playlist.id,
                  let song = note.userInfo?["song"] as? Song,
                  let added = note.userInfo?["added"] as? Bool else { return }
            if added {
                if !tracks.contains(where: { $0.matches(song) }) {
                    var updated = tracks
                    updated.append(song)
                    setTracks(updated)
                    if !loading && !updated.isEmpty {
                        SyncedPlaylistCache.shared.saveSongs(updated, playlist: playlist, accountID: cacheAccountID)
                    }
                }
            } else {
                var updated = tracks
                updated.removeAll { $0.matches(song) }
                setTracks(updated)
                if !loading && !updated.isEmpty {
                    SyncedPlaylistCache.shared.saveSongs(updated, playlist: playlist, accountID: cacheAccountID)
                }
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
}
