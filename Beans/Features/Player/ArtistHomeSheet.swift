import SwiftUI

// MARK: - 歌手主页（点击播放器顶部歌手名跳转：热门歌曲 + 专辑）

struct ArtistHomeSheet: View {
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var player: PlayerManager
    @Environment(\.dismiss) private var dismiss
    let artistName: String
    var artistSource: SongSource = .qq
    var artistID: String?

    init(artist: Artist) {
        self.artistName = artist.name
        self.artistSource = artist.source
        self.artistID = artist.id
        _artist = State(initialValue: artist)
    }

    init(artistName: String, artistSource: SongSource = .qq) {
        self.artistName = artistName
        self.artistSource = artistSource
        self.artistID = nil
        _artist = State(initialValue: nil)
    }

    private enum ArtistTab: String, CaseIterable {
        case songs = "歌曲"
        case albums = "专辑"
    }

    private enum ArtistSongSort: String, CaseIterable {
        case hot = "热度"
        case latest = "最新"
    }

    @State private var artist: Artist?
    @State private var resolvedMid: String?
    @State private var activeTab: ArtistTab = .songs
    @State private var songSort: ArtistSongSort = .hot
    @State private var hotSongs: [Song] = []
    @State private var latestSongs: [Song] = []
    @State private var latestSongsLoaded = false
    @State private var loadingLatestSongs = false
    @State private var albums: [Album] = []
    @State private var albumsLoaded = false
    @State private var loadingAlbums = false
    @State private var latestSongsError: String?
    @State private var albumsError: String?
    @State private var selectedAlbum: Album?
    @State private var activeContextSheet: SongContextSheet?
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop()
                Group {
                    if loading {
                        LoadingStateView()
                    } else if let errorMessage {
                        ErrorStateView(message: errorMessage) {
                            Task { await load() }
                        }
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                artistHeader
                                tabSelector
                                if activeTab == .songs {
                                    songsSection
                                } else {
                                    albumsSection
                                }
                            }
                            .padding(.top, 6)
                            .padding(.bottom, 24)
                        }
                        .scrollIndicators(.hidden)
                        .scrollDismissesKeyboard(.interactively)
                    }
                }
            }
            .navigationTitle("歌手主页")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .beansSongContextSheet($activeContextSheet)
            .beansToastOverlay()
        }
        .sheet(item: $selectedAlbum) { album in
            AlbumDetailView(album: album)
                .environmentObject(player)
                .environmentObject(player.highlightState)
                .environmentObject(theme)
        }
        .task { await load() }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var artistHeader: some View {
        HStack(spacing: 14) {
            AsyncImage(url: artist?.coverURL) { phase in
                if case .success(let image) = phase {
                    image.resizable().scaledToFill()
                } else {
                    Image(systemName: "person.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(Color.beansComment)
                }
            }
            .frame(width: 72, height: 72)
            .clipShape(Circle())
            .background(Color.beansGlassFill, in: Circle())

            VStack(alignment: .leading, spacing: 6) {
                Text(artist?.name ?? artistName)
                    .font(BeansFont.appFont(20, .bold))
                    .foregroundStyle(Color.beansLabel)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                Text(headerSubtitle)
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
    }

    private var headerSubtitle: String {
        if albumsLoaded && !albums.isEmpty {
            return "歌曲 \(hotSongs.count) 首 · 专辑 \(albums.count) 张"
        }
        return "歌曲 \(hotSongs.count) 首"
    }

    private var tabSelector: some View {
        HStack(spacing: 8) {
            ForEach(ArtistTab.allCases, id: \.self) { tab in
                let selected = activeTab == tab
                Button {
                    guard activeTab != tab else { return }
                    BeansHaptics.select()
                    withAnimation(.easeInOut(duration: 0.18)) {
                        activeTab = tab
                    }
                    if tab == .albums, !albumsLoaded {
                        Task { await loadAlbumsIfNeeded() }
                    }
                } label: {
                    Text(tab.rawValue)
                        .font(BeansFont.appFont(14, selected ? .bold : .medium))
                        .foregroundStyle(selected ? .white : Color.beansLabel)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background {
                            if selected {
                                Capsule().fill(Color.beansAmber)
                            } else {
                                BeansSurface(shape: Capsule())
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
    }

    private var activeSongs: [Song] {
        songSort == .hot ? hotSongs : latestSongs
    }

    private var songsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(songSort == .hot ? "热门歌曲" : "最新歌曲")
                    .font(BeansFont.appFont(17, .bold))
                    .foregroundStyle(Color.beansLabel)
                Spacer()
                HStack(spacing: 4) {
                    ForEach(ArtistSongSort.allCases, id: \.self) { sort in
                        let selected = songSort == sort
                        Button {
                            guard songSort != sort else { return }
                            BeansHaptics.select()
                            songSort = sort
                            if sort == .latest, !latestSongsLoaded {
                                Task { await loadLatestSongsIfNeeded() }
                            }
                        } label: {
                            Text(sort.rawValue)
                                .font(BeansFont.appFont(12, selected ? .semibold : .medium))
                                .foregroundStyle(selected ? Color.beansAmber : Color.beansComment)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background {
                                    if selected {
                                        Capsule().fill(Color.beansAmber.opacity(0.16))
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background { BeansSurface(shape: Capsule()) }
            }
            .padding(.horizontal, 16)

            if songSort == .latest && loadingLatestSongs {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
            } else if songSort == .latest, let latestSongsError {
                ErrorStateView(message: latestSongsError) {
                    Task { await loadLatestSongsIfNeeded(force: true) }
                }
            } else {
                if !activeSongs.isEmpty {
                    let currentDisplayed = displayedSongs
                    if !currentDisplayed.isEmpty {
                        HStack(spacing: 10) {
                            Button {
                                BeansHaptics.tap()
                                player.play(songs: currentDisplayed, startAt: 0)
                                dismiss()
                            } label: {
                                Label("播放全部", systemImage: "play.fill")
                                    .font(BeansFont.appFont(13, .semibold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 9)
                                    .background(Capsule().fill(Color.beansAmber))
                            }
                            .buttonStyle(.plain)
                            Button {
                                BeansHaptics.tap()
                                player.play(songs: currentDisplayed.shuffled(), startAt: 0)
                                dismiss()
                            } label: {
                                Label("随机播放", systemImage: "shuffle")
                                    .font(BeansFont.appFont(13, .semibold))
                                    .foregroundStyle(Color.beansAmber)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 9)
                                    .background(Capsule().strokeBorder(Color.beansAmber.opacity(0.5), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 2)
                    }

                    HStack(spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 13))
                                .foregroundStyle(Color.beansComment)
                            TextField("搜索歌手歌曲", text: $searchText)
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
                    }
                    .animation(.easeInOut(duration: 0.18), value: searchFocused)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 2)
                }

                if displayedSongs.isEmpty {
                    Text(activeSongs.isEmpty ? "暂无歌曲" : "没有匹配的歌曲")
                        .font(BeansFont.appFont(13))
                        .foregroundStyle(Color.beansComment)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(displayedSongs.enumerated()), id: \.element.identityKey) { index, song in
                            Button {
                                BeansHaptics.tap()
                                player.play(songs: displayedSongs, startAt: index)
                            } label: {
                                HStack(spacing: 12) {
                                    Text("\(index + 1)")
                                        .font(BeansFont.appFont(13, .semibold, .rounded))
                                        .foregroundStyle(index < 3 ? Color.beansAmber : Color.beansComment)
                                        .frame(width: 22)
                                    CoverImage(url: song.coverURL, size: 40, cornerRadius: 8)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(song.name)
                                            .font(BeansFont.appFont(14, .medium))
                                            .foregroundStyle(Color.beansLabel)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                                        Text(song.album)
                                            .font(BeansFont.appFont(11))
                                            .foregroundStyle(Color.beansComment)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                                    }
                                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                                    Spacer(minLength: 0)
                                }
                                .padding(.vertical, 6)
                                .padding(.horizontal, 16)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                SongContextMenuContent(
                                    song: song,
                                    onPlayNow: { player.play(songs: displayedSongs, startAt: index) },
                                    onAddToPlaylist: { activeContextSheet = .addToPlaylist(song) },
                                    onShowInfo: { activeContextSheet = .info(song) }
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    private var albumsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("全部专辑")
                .font(BeansFont.appFont(17, .bold))
                .foregroundStyle(Color.beansLabel)
                .padding(.horizontal, 16)

            if loadingAlbums {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
            } else if let albumsError {
                ErrorStateView(message: albumsError) {
                    Task { await loadAlbumsIfNeeded(force: true) }
                }
            } else if albums.isEmpty {
                Text("暂无专辑")
                    .font(BeansFont.appFont(13))
                    .foregroundStyle(Color.beansComment)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(albums) { album in
                        Button {
                            BeansHaptics.tap()
                            selectedAlbum = album
                        } label: {
                            HStack(spacing: 12) {
                                CoverImage(url: album.coverURL, size: 56, cornerRadius: 10)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(album.name)
                                        .font(BeansFont.appFont(15, .semibold))
                                        .foregroundStyle(Color.beansLabel)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Text(albumMetaText(album))
                                        .font(BeansFont.appFont(12))
                                        .foregroundStyle(Color.beansComment)
                                        .lineLimit(1)
                                }
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Color.beansComment.opacity(0.6))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 16)
                    }
                }
            }
        }
    }

    private func albumMetaText(_ album: Album) -> String {
        var parts: [String] = []
        if let date = album.publishDate, !date.isEmpty {
            parts.append(date)
        }
        if let count = album.trackCount, count > 0 {
            parts.append("\(count) 首")
        }
        if parts.isEmpty {
            return album.artistName
        }
        return parts.joined(separator: " · ")
    }

    private var displayedSongs: [Song] {
        let kw = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !kw.isEmpty else { return activeSongs }
        return activeSongs.filter { song in
            song.name.lowercased().contains(kw)
                || song.artists.lowercased().contains(kw)
                || song.album.lowercased().contains(kw)
        }
    }

    @MainActor
    private func load() async {
        loading = true
        errorMessage = nil
        await loadQQArtist()
    }

    /// QQ 歌手：优先用歌手 mid 拉热门歌曲与专辑（按发行时间倒序），失败则按歌手名分页搜索补全
    @MainActor
    private func loadQQArtist() async {
        var mid: String? = nil
        var encounteredError: Error?
        if let artistID, !artistID.hasPrefix("qq-") {
            mid = artistID
        } else {
            do {
                if let first = try await QQMusicAPI.shared.searchArtists(keyword: artistName, limit: 5).first {
                    artist = first
                    mid = first.id
                }
            } catch {
                encounteredError = error
            }
        }
        guard !Task.isCancelled else {
            loading = false
            return
        }
        resolvedMid = mid
        var songs: [Song] = []
        var fetchedAlbums: [Album] = []
        do {
            songs = try await QQMusicAPI.shared.artistHotSongs(mid: mid, name: artistName, limit: 300, order: 1)
        } catch {
            encounteredError = error
        }
        do {
            fetchedAlbums = try await QQMusicAPI.shared.artistAlbums(mid: mid, name: artistName, limit: 60)
        } catch {
            if encounteredError == nil { encounteredError = error }
        }
        guard !Task.isCancelled else {
            loading = false
            return
        }

        if songs.isEmpty {
            var fallback: [Song] = []
            for offset in stride(from: 0, to: 300, by: 30) {
                guard !Task.isCancelled else {
                    loading = false
                    return
                }
                do {
                    let page = try await QQMusicAPI.shared.searchSongs(keyword: artistName, limit: 30, offset: offset)
                    if page.isEmpty { break }
                    fallback.append(contentsOf: page)
                    if page.count < 30 { break }
                } catch {
                    if encounteredError == nil { encounteredError = error }
                    break
                }
            }
            var seen = Set<String>()
            songs = fallback.filter { seen.insert($0.identityKey).inserted }
        }
        guard !Task.isCancelled else {
            loading = false
            return
        }
        hotSongs = songs
        albums = fetchedAlbums
        albumsLoaded = !fetchedAlbums.isEmpty
        if songs.isEmpty && fetchedAlbums.isEmpty, let encounteredError {
            errorMessage = encounteredError.localizedDescription
        }
        loading = false
    }

    @MainActor
    private func loadLatestSongsIfNeeded(force: Bool = false) async {
        guard (force || !latestSongsLoaded), !loadingLatestSongs else { return }
        loadingLatestSongs = true
        defer { loadingLatestSongs = false }
        latestSongsError = nil
        do {
            let fetched = try await QQMusicAPI.shared.artistHotSongs(mid: resolvedMid, name: artistName, limit: 300, order: 0)
            guard !Task.isCancelled else { return }
            latestSongs = fetched
            latestSongsLoaded = true
        } catch {
            if !Task.isCancelled {
                latestSongsError = "加载最新歌曲失败，请重试"
            }
        }
    }

    @MainActor
    private func loadAlbumsIfNeeded(force: Bool = false) async {
        guard (force || !albumsLoaded), !loadingAlbums else { return }
        loadingAlbums = true
        defer { loadingAlbums = false }
        albumsError = nil
        do {
            let fetched = try await QQMusicAPI.shared.artistAlbums(mid: resolvedMid, name: artistName, limit: 60)
            guard !Task.isCancelled else { return }
            albums = fetched
            albumsLoaded = true
        } catch {
            if !Task.isCancelled {
                albumsError = "加载专辑列表失败，请重试"
            }
        }
    }
}
