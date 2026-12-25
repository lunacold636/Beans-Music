import SwiftUI

/// 添加单曲或批量歌曲到 QQ 音乐云端歌单（含「我的喜欢」与自建歌单）。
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
                            text: AppCopy.Auth.requireQQLoginForPlaylist
                        )
                        Spacer()
                    } else if isLoading && playlists.isEmpty {
                        Spacer()
                        LoadingStateView()
                        Spacer()
                    } else if playlists.isEmpty {
                        Spacer()
                        EmptyStateView(icon: "music.note.list", text: AppCopy.Playlist.noWritablePlaylists)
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
            .navigationTitle(AppCopy.Action.addToPlaylist)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppCopy.Action.cancel) { dismiss() }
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
        let isLikedPlaylist = playlist.isQQLikedPlaylist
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
                         : "\(AppCopy.Playlist.createdPrefix) · \(beansSongCountText(playlist.trackCount))")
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
        let liked = raw.first(where: \.isQQLikedPlaylist)
            ?? Playlist.defaultQQLiked(trackCount: favorites.qqFavoriteSongs.count)
        let created = raw.filter { $0.qqKind == .created && !$0.isQQLikedPlaylist }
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
            let isLikedTarget = target.isQQLikedPlaylist
            if isLikedTarget {
                let ok: Bool
                if songs.count == 1, let single = songs.first {
                    ok = await favorites.setLiked(single, liked: true)
                } else {
                    ok = await favorites.setLikedBatch(songs, liked: true)
                }
                if ok {
                    BeansHaptics.success()
                    ToastCenter.shared.show(
                        songs.count > 1
                            ? AppCopy.Playlist.addedBatch(count: songs.count, to: target.name)
                            : AppCopy.Playlist.addedSingle(to: target.name)
                    )
                    onComplete?()
                    dismiss()
                } else {
                    ToastCenter.shared.show(AppCopy.Playlist.addFailed(AppCopy.Auth.checkLoginStatus))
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
                    ToastCenter.shared.show(AppCopy.Playlist.missingDirID)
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
                        try? await Task.sleep(nanoseconds: QQMusicConstants.playlistMutationRefreshDelayNs)
                        guard !Task.isCancelled else { return }
                        NotificationCenter.default.post(name: .beansQQPlaylistsDidUpdate, object: nil)
                    }
                    ToastCenter.shared.show(
                        songs.count > 1
                            ? AppCopy.Playlist.addedBatch(count: songs.count, to: target.name)
                            : AppCopy.Playlist.addedSingle(to: target.name)
                    )
                    onComplete?()
                    dismiss()
                } else {
                    ToastCenter.shared.show(AppCopy.Playlist.addFailed(AppCopy.Auth.checkLoginOrRetry))
                }
            } catch {
                ToastCenter.shared.show(AppCopy.Playlist.addFailed(error.localizedDescription))
            }
        }
    }
}
