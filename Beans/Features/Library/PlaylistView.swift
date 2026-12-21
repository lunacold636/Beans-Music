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
    @FocusState private var searchFocused: Bool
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
                            header
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                            Section {
                                ForEach(Array(songs.enumerated()), id: \.element.identityKey) { index, song in
                                    SongCell(song: song, glassRow: true, playbackContext: songs, playbackIndex: index) {
                                        player.play(songs: songs, startAt: index)
                                    }
                                    .id(song.identityKey)
                                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                        if canRemoveCloudSongs {
                                            Button(role: .destructive) {
                                                removeTrackFromCloud(song)
                                            } label: {
                                                Label(
                                                    playlist.id == QQMusicAPI.qqLikedPlaylistID ? "取消喜欢" : "移出歌单",
                                                    systemImage: "trash"
                                                )
                                            }
                                        }
                                    }
                                    .listRowInsets(EdgeInsets(top: 3, leading: 16, bottom: 3, trailing: 16))
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                                }
                                Color.clear
                                    .frame(height: 150)
                                    .listRowInsets(EdgeInsets())
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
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

                if !loading, errorMessage == nil, currentSongInPlaylist != nil, !searchFocused {
                    LocateCurrentSongButton {
                        scrollToCurrentSong(with: scrollProxy)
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
                    SyncedPlaylistCache.shared.saveSongs(tracks, playlist: playlist, accountID: cacheAccountID)
                }
            } else {
                tracks.removeAll { $0.matches(song) }
                SyncedPlaylistCache.shared.saveSongs(tracks, playlist: playlist, accountID: cacheAccountID)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 18) {
                CoverImage(url: playlist.coverURL, size: 96, cornerRadius: 18)
                VStack(alignment: .leading, spacing: 6) {
                    Text(playlist.name)
                        .font(BeansFont.appFont(18, .bold))
                        .foregroundStyle(Color.beansLabel)
                        .lineLimit(2)
                    if !playlist.creatorName.isEmpty {
                        Text(playlist.creatorName)
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(Color.beansComment)
                    }
                    Text(beansSongCountText(tracks.count))
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                GlassButton(title: "播放全部", systemName: "play.fill", prominent: true) {
                    player.play(songs: displayedTracks, startAt: 0)
                }
                GlassButton(title: "随机播放", systemName: "shuffle") {
                    if !displayedTracks.isEmpty {
                        player.play(songs: displayedTracks.shuffled(), startAt: 0)
                    }
                }
                if canToggleCollect {
                    GlassButton(
                        title: isCollectedState ? "已收藏" : "收藏",
                        systemName: isCollectedState ? "heart.fill" : "heart"
                    ) {
                        toggleCollectPlaylist()
                    }
                    .disabled(collectInFlight)
                }
            }
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.beansComment)
                    TextField("搜索歌单内歌曲", text: $searchText)
                        .font(BeansFont.appFont(14))
                        .autocorrectionDisabled()
                        .focused($searchFocused)
                        .submitLabel(.search)
                        .onSubmit { searchFocused = false }
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(Color.beansComment)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }

                if searchFocused {
                    Button {
                        searchFocused = false
                    } label: {
                        Text("完成")
                            .font(BeansFont.appFont(14, .semibold))
                            .foregroundStyle(Color.beansAmber)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }

                Menu {
                    Picker("排序", selection: $sortMode) {
                        ForEach(PlaylistSortMode.allCases) { mode in
                            Text(LocalizedStringKey(mode.rawValue)).tag(mode)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.beansAmber)
                        .frame(width: 38, height: 38)
                        .background { BeansSurface(shape: Circle()) }
                }
                .buttonStyle(GlassPressButtonStyle())
            }
            .animation(.easeInOut(duration: 0.18), value: searchFocused)
        }
        .padding(14)
        .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 24, style: .continuous)) }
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

    private func scrollToCurrentSong(with proxy: ScrollViewProxy) {
        guard let current = player.currentSong else { return }
        BeansHaptics.tap()
        if let target = displayedTracks.first(where: { $0.matches(current) }) {
            withAnimation(.easeInOut(duration: 0.3)) {
                proxy.scrollTo(target.identityKey, anchor: .center)
            }
            return
        }
        guard let target = tracks.first(where: { $0.matches(current) }) else { return }
        // 当前播放歌曲被歌单内搜索过滤时，清空搜索后再定位，避免滚空。
        searchText = ""
        searchFocused = false
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.3)) {
                proxy.scrollTo(target.identityKey, anchor: .center)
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
    private func removeTrackFromCloud(_ song: Song) {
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
                tracks.removeAll { $0.identityKey == key }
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
