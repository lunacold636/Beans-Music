import SwiftUI

/// 歌单内排序方式
enum PlaylistSortMode: String, CaseIterable, Identifiable {
    case original = "默认"
    case name = "歌名"
    case duration = "时长"
    var id: String { rawValue }
}

struct PlaylistView: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var theme: ThemeStore
    @ObservedObject private var favorites = FavoritesStore.shared
    @ObservedObject private var qqAuth = QQMusicAuth.shared

    let playlist: Playlist
    @State private var tracks: [Song] = []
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

    private var currentSongInPlaylist: Song? {
        guard let current = player.currentSong else { return nil }
        return tracks.first(where: { $0.matches(current) })
    }

    var body: some View {
        let _ = theme.accent
        // 只在 body 求值时计算一次展示列表，避免每行重复 filter/sort（大歌单卡顿根因）。
        let songs = displayedTracks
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
                        List {
                            header(songs: songs)
                                .beansCollectionHeaderRowInsets()
                            if !tracks.isEmpty && songs.isEmpty {
                                EmptyStateView(icon: "magnifyingglass", text: "未找到匹配的歌曲")
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                            } else {
                                Section {
                                    ForEach(Array(songs.enumerated()), id: \.offset) { index, song in
                                        SongCell(song: song, glassRow: true, playbackContext: songs, playbackIndex: index) {
                                            player.play(songs: songs, startAt: index)
                                        }
                                        .id("\(index)-\(song.identityKey)")
                                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                            if canRemoveCloudSongs {
                                                Button(role: .destructive) {
                                                    removeTrackFromCloud(song, occurrenceIndex: index)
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
                            await load(force: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !loading, errorMessage == nil, currentSongInPlaylist != nil, !isSearchExpanded {
                    LocateCurrentSongButton {
                        scrollToCurrentSong(with: scrollProxy, displayedSongs: songs)
                    }
                    .padding(.trailing, 18)
                    .padding(.bottom, 128)
                    .ignoresSafeArea(.keyboard, edges: .bottom)
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: currentSongInPlaylist?.identityKey)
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
        .task { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .beansQQFavoritesDidMutate)) { note in
            guard playlist.id == QQMusicAPI.qqLikedPlaylistID,
                  let song = note.userInfo?["song"] as? Song,
                  let liked = note.userInfo?["liked"] as? Bool else { return }
            tracks.removeAll { existing in
                existing.identityKey == song.identityKey
                    || (existing.qqMid != nil && song.qqMid != nil && existing.qqMid == song.qqMid)
            }
            if liked {
                tracks.insert(song, at: 0)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .beansQQPlaylistSongsDidMutate)) { note in
            guard let targetID = note.userInfo?["playlistID"] as? Int,
                  targetID == playlist.id,
                  let song = note.userInfo?["song"] as? Song,
                  let added = note.userInfo?["added"] as? Bool else { return }
            if added {
                if !tracks.contains(where: { $0.matches(song) }) {
                    tracks.append(song)
                    if !loading && !tracks.isEmpty {
                        SyncedPlaylistCache.shared.saveSongs(tracks, playlist: playlist, accountID: cacheAccountID)
                    }
                }
            } else {
                tracks.removeAll { $0.matches(song) }
                if !loading && !tracks.isEmpty {
                    SyncedPlaylistCache.shared.saveSongs(tracks, playlist: playlist, accountID: cacheAccountID)
                }
            }
        }
    }

    private func header(songs: [Song]) -> some View {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let meta = trimmed.isEmpty
            ? beansSongCountText(tracks.count)
            : "筛选出 \(songs.count) / \(tracks.count) 首"
        return CollectionHeaderCard(
            title: playlist.name,
            subtitle: playlist.creatorName.isEmpty ? nil : playlist.creatorName,
            metaText: meta,
            songs: songs,
            playContextDescription: "歌单中的歌曲",
            showsPlayButton: !tracks.isEmpty,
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
                        toggleCollectPlaylist()
                    }
                    .disabled(collectInFlight)
                }
            }
        )
    }

    /// 歌单内搜索 + 排序后的列表
    private var displayedTracks: [Song] {
        var list = tracks
        let kw = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !kw.isEmpty {
            list = list.filter { song in
                song.name.lowercased().contains(kw)
                    || song.artists.lowercased().contains(kw)
                    || song.album.lowercased().contains(kw)
            }
        }
        switch sortMode {
        case .original: break
        case .name:
            list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .duration:
            list.sort { $0.duration < $1.duration }
        }
        return list
    }

    private func scrollToCurrentSong(with proxy: ScrollViewProxy, displayedSongs: [Song]) {
        guard let current = player.currentSong else { return }
        BeansHaptics.tap()
        if let index = displayedSongs.firstIndex(where: { $0.matches(current) }) {
            let targetID = "\(index)-\(displayedSongs[index].identityKey)"
            withAnimation(.easeInOut(duration: 0.3)) {
                proxy.scrollTo(targetID, anchor: .center)
            }
            return
        }
        guard tracks.contains(where: { $0.matches(current) }) else { return }
        // 当前播放歌曲被歌单内搜索过滤时，清空搜索后再定位，避免滚空。
        searchText = ""
        isSearchExpanded = false
        DispatchQueue.main.async {
            let updated = displayedTracks
            guard let index = updated.firstIndex(where: { $0.matches(current) }) else { return }
            let targetID = "\(index)-\(updated[index].identityKey)"
            withAnimation(.easeInOut(duration: 0.3)) {
                proxy.scrollTo(targetID, anchor: .center)
            }
        }
    }

    @MainActor
    private func load(force: Bool = false) async {
        loadGeneration += 1
        let generation = loadGeneration
        let cache = SyncedPlaylistCache.shared
        if let cached = cache.cachedSongs(playlist: playlist, accountID: cacheAccountID) {
            tracks = cached.songs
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
                tracks = fetched
                cache.saveSongs(fetched, playlist: playlist, accountID: cacheAccountID)
            } else if tracks.isEmpty {
                tracks = []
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
                if isLikedPlaylist {
                    tracks.removeAll { $0.identityKey == key }
                } else if let occurrenceIndex,
                          sortMode == .original,
                          searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          tracks.indices.contains(occurrenceIndex),
                          tracks[occurrenceIndex].identityKey == key {
                    tracks.remove(at: occurrenceIndex)
                } else if let firstIdx = tracks.firstIndex(where: { $0.identityKey == key }) {
                    tracks.remove(at: firstIdx)
                }
                SyncedPlaylistCache.shared.saveSongs(tracks, playlist: playlist, accountID: cacheAccountID)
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
