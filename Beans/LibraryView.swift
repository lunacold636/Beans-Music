import SwiftUI

private enum LibraryRoute: Hashable {
    case playlist(Playlist)
}

struct LibraryView: View {
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var favorites: FavoritesStore
    @ObservedObject private var qqAuth = QQMusicAuth.shared

    @State private var showHistory = false
    @State private var showSectionSort = false
    @State private var showSyncedPlaylistSort = false
    @State private var showSettings = false
    @State private var libraryOrder = SectionOrderStore.load(SectionOrderStore.libraryKey, defaults: SectionOrderStore.libraryDefaults)
    @State private var navigationPath: [LibraryRoute] = []
    @State private var legacyRoute: LibraryRoute?
    @AppStorage("beans.homeHeaderHideSort") private var hideSortButton = true
    @State private var qqPlaylists: [Playlist] = []
    @State private var qqLoading = false
    @State private var qqSavedAt = Date.distantPast
    @State private var hiddenQQPlaylistIDs: Set<Int> = Self.loadHiddenQQPlaylistIDs()
    @AppStorage("beans.uiStyle") private var uiStyleRaw = BeansUIStyle.nativeClean.rawValue

    private static let hiddenQQPlaylistsKey = "beans.qq.hiddenPlaylists.v1"

    private static func loadHiddenQQPlaylistIDs() -> Set<Int> {
        Set(UserDefaults.standard.array(forKey: hiddenQQPlaylistsKey) as? [Int] ?? [])
    }

    private func hideQQPlaylist(_ playlist: Playlist) {
        guard playlist.id != QQMusicAPI.qqLikedPlaylistID else { return }
        hiddenQQPlaylistIDs.insert(playlist.id)
        UserDefaults.standard.set(Array(hiddenQQPlaylistIDs), forKey: Self.hiddenQQPlaylistsKey)
        ToastCenter.shared.show("已在本机隐藏「\(playlist.name)」，不影响 QQ 音乐云端")
    }

    private func restoreHiddenQQPlaylists() {
        hiddenQQPlaylistIDs.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.hiddenQQPlaylistsKey)
        ToastCenter.shared.show("已恢复全部隐藏的 QQ 歌单")
    }

    private var orderedQQPlaylists: [Playlist] {
        SyncedPlaylistOrderStore.shared
            .ordered(qqPlaylists, source: .qq)
            .filter { !hiddenQQPlaylistIDs.contains($0.id) }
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
                        ForEach(libraryOrder, id: \.self) { key in
                            switch key {
                            case "本地音乐库":
                                LocalMusicSection()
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
        }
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
        let hiddenCount = qqPlaylists.filter { hiddenQQPlaylistIDs.contains($0.id) }.count
        return VStack(alignment: .leading, spacing: 12) {
            SectionHeader(
                title: "我的歌单",
                trailing: qqAuth.isLoggedIn && !orderedQQPlaylists.isEmpty
                    ? (hiddenCount > 0 ? "恢复隐藏(\(hiddenCount))" : "\(orderedQQPlaylists.count) 个")
                    : (hiddenCount > 0 ? "恢复隐藏(\(hiddenCount))" : nil),
                onTrailingTap: hiddenCount > 0 ? {
                    BeansHaptics.tap()
                    restoreHiddenQQPlaylists()
                } : nil
            )
            if !qqAuth.isLoggedIn {
                EmptyStateView(icon: "music.note.list", text: "在右上角设置中登录 QQ 音乐后即可同步歌单")
            } else if qqLoading {
                LoadingStateView()
            } else if qqPlaylists.isEmpty {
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
                                    Text(beansSongCountText(playlist.trackCount))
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
                            if playlist.id != QQMusicAPI.qqLikedPlaylistID {
                                Button(role: .destructive) {
                                    BeansHaptics.tap()
                                    hideQQPlaylist(playlist)
                                } label: {
                                    Label("从本机列表隐藏", systemImage: "eye.slash")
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
        if !force, !qqPlaylists.isEmpty, Date().timeIntervalSince(qqSavedAt) < cache.playlistTTL { return }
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

    private func playFromHistory(_ song: Song) {
        if let index = player.history.firstIndex(of: song) {
            player.play(songs: player.history, startAt: index)
        }
    }
}
