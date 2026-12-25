import SwiftUI

enum SearchResultType: String, CaseIterable, Identifiable {
    case song = "歌曲"
    case artist = "歌手"
    case album = "专辑"

    var id: String { rawValue }
}

struct SearchView: View {
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var player: PlayerManager
    @Environment(\.colorScheme) private var colorScheme

    private let pageSize = 30

    @State private var keyword = ""
    @State private var activeQuery = ""
    @State private var resultType: SearchResultType = .song

    @State private var songResults: [Song] = []
    @State private var songPage = 1
    @State private var songHasMore = true
    @State private var loadingMoreSongs = false

    @State private var artistResults: [Artist] = []
    @State private var artistPage = 1
    @State private var artistHasMore = true
    @State private var loadingMoreArtists = false

    @State private var albumResults: [Album] = []
    @State private var albumPage = 1
    @State private var albumHasMore = true
    @State private var loadingMoreAlbums = false

    private enum ActiveSheet: Identifiable {
        case artist(Artist)
        case album(Album)
        case songContext(SongContextSheet)

        var id: String {
            switch self {
            case .artist(let artist): return "artist-\(artist.id)"
            case .album(let album): return "album-\(album.id)"
            case .songContext(let sheet): return "song-\(sheet.id)"
            }
        }
    }

    @State private var searching = false
    @State private var searchRequestID = 0
    @State private var suppressNextDebounce = false
    @State private var errorMessage: String?
    @State private var activeSheet: ActiveSheet?
    @ObservedObject private var historyStore = SearchHistoryStore.shared
    @State private var debounceTask: Task<Void, Never>?
    @State private var searchTask: Task<Void, Never>?
    @State private var loadMoreSongsTask: Task<Void, Never>?
    @State private var loadMoreArtistsTask: Task<Void, Never>?
    @State private var loadMoreAlbumsTask: Task<Void, Never>?
    @State private var searchController = SearchFieldController()

    var body: some View {
        let _ = theme.accent
        ZStack(alignment: .top) {
            GlassBackdrop()
            VStack(spacing: 0) {
                headerTitle
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 10)

                searchField
                    .padding(.horizontal, 20)
                    .padding(.bottom, 10)

                contentArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onChange(of: keyword) { newValue in
            debounceTask?.cancel()
            if suppressNextDebounce {
                suppressNextDebounce = false
                return
            }
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                clearResults()
                return
            }
            debounceTask = Task {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard !Task.isCancelled else { return }
                await startSearch(trimmed)
            }
        }
        .onChange(of: resultType) { _ in
            debounceTask?.cancel()
            let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            // 切换到还没加载过的类型时立即搜索
            let needsLoad: Bool
            switch resultType {
            case .song: needsLoad = songResults.isEmpty || activeQuery != trimmed
            case .artist: needsLoad = artistResults.isEmpty || activeQuery != trimmed
            case .album: needsLoad = albumResults.isEmpty || activeQuery != trimmed
            }
            if needsLoad {
                Task { await startSearch(trimmed) }
            }
        }
        .beansHideSystemTabBar()
        .onDisappear {
            debounceTask?.cancel()
            searchTask?.cancel()
            loadMoreSongsTask?.cancel()
            loadMoreArtistsTask?.cancel()
            loadMoreAlbumsTask?.cancel()
        }
        .environment(\.beansSongContextAction) { action in
            activeSheet = .songContext(action)
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .artist(let artist):
                ArtistHomeSheet(artist: artist)
                    .environmentObject(player)
                    .environmentObject(player.highlightState)
                    .environmentObject(theme)
            case .album(let album):
                AlbumDetailView(album: album)
                    .environmentObject(player)
                    .environmentObject(player.highlightState)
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
    }

    // MARK: - 顶部标题

    private var headerTitle: some View {
        HStack(alignment: .center, spacing: 10) {
            Text("搜索")
                .font(BeansFont.appFont(32, .bold))
                .foregroundStyle(Color.beansLabel)
            Spacer(minLength: 0)
        }
    }

    // MARK: - 内容区

    @ViewBuilder
    private var contentArea: some View {
        if keyword.isEmpty {
            hotSection
        } else {
            VStack(spacing: 0) {
                typeTabs
                resultsArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    // MARK: - 搜索框

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.beansComment)
            SearchTextField(
                text: $keyword,
                controller: searchController,
                placeholder: "搜索歌曲、歌手、专辑",
                textColor: UIColor.beansLabel,
                onSubmit: { text in
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    debounceTask?.cancel()
                    if keyword != trimmed {
                        suppressNextDebounce = true
                        keyword = trimmed
                    }
                    historyStore.record(trimmed)
                    Task { await startSearch(trimmed) }
                }
            )
            .frame(height: 32)
            .frame(maxWidth: .infinity)
            ZStack {
                ProgressView()
                    .controlSize(.small)
                    .tint(Color.beansAmber)
                    .opacity(searching ? 1 : 0)
            }
            .frame(width: 20, height: 22)
            .animation(nil, value: searching)
            ZStack {
                Button {
                    keyword = ""
                    clearResults()
                    debounceTask?.cancel()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.beansComment.opacity(0.85))
                }
                .buttonStyle(.plain)
                .opacity(keyword.isEmpty ? 0 : 1)
                .disabled(keyword.isEmpty)
                .accessibilityLabel("清空搜索词")
            }
            .frame(width: 20, height: 22)
            Button {
                let previousKeyword = keyword
                suppressNextDebounce = true
                let text = searchController.commit()
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                debounceTask?.cancel()
                guard !trimmed.isEmpty else {
                    if keyword == previousKeyword {
                        suppressNextDebounce = false
                    }
                    return
                }
                if keyword != trimmed {
                    keyword = trimmed
                } else if keyword == previousKeyword {
                    suppressNextDebounce = false
                }
                historyStore.record(trimmed)
                Task { await startSearch(trimmed) }
            } label: {
                Text("搜索")
                    .font(BeansFont.appFont(13, .semibold))
                    .foregroundStyle(Color.beansAmber)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background { BeansSurface(shape: Capsule()) }
            }
            .buttonStyle(GlassPressButtonStyle(scale: 0.9))
            .frame(width: 54, height: 30)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .beansCardShadow(radius: 8, y: 3)
        .frame(maxWidth: .infinity)
    }

    // MARK: - 分类标签（歌曲 / 歌手 / 专辑）

    private var typeTabs: some View {
        HStack(spacing: 4) {
            ForEach(SearchResultType.allCases) { type in
                let selected = resultType == type
                Button {
                    BeansHaptics.select()
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                        resultType = type
                    }
                } label: {
                    Text(LocalizedStringKey(type.rawValue))
                        .font(BeansFont.appFont(14, selected ? .bold : .medium))
                        .foregroundStyle(selected ? Color.beansLabel : Color.beansComment)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background {
                            if selected {
                                Capsule().fill(Color.beansAmber.opacity(0.14))
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 6)
    }

    // MARK: - 搜索历史

    private var hotSection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SearchHistorySection { word in
                    searchBy(word)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 180)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: - 结果区（支持无限下拉分页加载）

    @ViewBuilder
    private var resultsArea: some View {
        switch resultType {
        case .song: songResultsArea
        case .artist: artistResultsArea
        case .album: albumResultsArea
        }
    }

    private var songResultsArea: some View {
        Group {
            if let errorMessage, songResults.isEmpty {
                ErrorStateView(message: errorMessage) { submitSearch() }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if searching && songResults.isEmpty {
                LoadingStateView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if songResults.isEmpty {
                EmptyStateView(icon: "music.note", text: "未找到相关歌曲")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        HStack(spacing: 8) {
                            Text("已加载 \(songResults.count) 首")
                                .font(BeansFont.appFont(12))
                                .foregroundStyle(Color.beansComment)
                                .lineLimit(1)
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                            Button {
                                BeansHaptics.tap()
                                player.play(songs: songResults, startAt: 0)
                            } label: {
                                Label("播放全部", systemImage: "play.fill")
                                    .font(BeansFont.appFont(12, .semibold))
                                    .foregroundStyle(Color.beansAmber)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background { BeansSurface(shape: Capsule()) }
                            }
                            .buttonStyle(.plain)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 6)

                        ForEach(Array(songResults.enumerated()), id: \.element.identityKey) { index, song in
                            SongCell(song: song, suppressNativeCleanRowGlass: true, playbackContext: songResults, playbackIndex: index) {
                                BeansHaptics.tap()
                                player.play(songs: songResults, startAt: index)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 1)
                            .background {
                                BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .onAppear {
                                if index >= songResults.count - 5 {
                                    triggerLoadMoreSongs()
                                }
                            }
                        }

                        loadMoreFooter(
                            loading: loadingMoreSongs,
                            hasMore: songHasMore,
                            count: songResults.count,
                            onAppearTrigger: { triggerLoadMoreSongs() }
                        )
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 180)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Color.beansAmber)
                        .padding(.top, 10)
                        .opacity(searching ? 1 : 0)
                }
            }
        }
    }

    private var artistResultsArea: some View {
        Group {
            if let errorMessage, artistResults.isEmpty {
                ErrorStateView(message: errorMessage) { submitSearch() }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if searching && artistResults.isEmpty {
                LoadingStateView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if artistResults.isEmpty {
                EmptyStateView(icon: "person.crop.circle", text: "未找到相关歌手")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        HStack {
                            Text("已加载 \(artistResults.count) 位歌手")
                                .font(BeansFont.appFont(12))
                                .foregroundStyle(Color.beansComment)
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, 6)

                        ForEach(Array(artistResults.enumerated()), id: \.element.id) { index, artist in
                            Button {
                                BeansHaptics.tap()
                                searchController.dismissKeyboard()
                                activeSheet = .artist(artist)
                            } label: {
                                HStack(spacing: 12) {
                                    CoverImage(url: artist.coverURL, size: 44, cornerRadius: 22)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(artist.name)
                                            .font(BeansFont.appFont(15, .medium))
                                            .foregroundStyle(Color.beansLabel)
                                            .lineLimit(1)
                                        Text("查看歌手主页")
                                            .font(BeansFont.appFont(12))
                                            .foregroundStyle(Color.beansComment)
                                    }
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(Color.beansComment)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                                .background {
                                    BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                }
                            }
                            .buttonStyle(GlassPressButtonStyle(scale: 0.97))
                            .onAppear {
                                if index >= artistResults.count - 4 {
                                    triggerLoadMoreArtists()
                                }
                            }
                        }

                        loadMoreFooter(
                            loading: loadingMoreArtists,
                            hasMore: artistHasMore,
                            count: artistResults.count,
                            onAppearTrigger: { triggerLoadMoreArtists() }
                        )
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 180)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var albumResultsArea: some View {
        Group {
            if let errorMessage, albumResults.isEmpty {
                ErrorStateView(message: errorMessage) { submitSearch() }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if searching && albumResults.isEmpty {
                LoadingStateView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if albumResults.isEmpty {
                EmptyStateView(icon: "square.stack", text: "未找到相关专辑")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        HStack {
                            Text("已加载 \(albumResults.count) 张专辑")
                                .font(BeansFont.appFont(12))
                                .foregroundStyle(Color.beansComment)
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, 6)

                        ForEach(Array(albumResults.enumerated()), id: \.element.id) { index, album in
                            Button {
                                BeansHaptics.tap()
                                searchController.dismissKeyboard()
                                activeSheet = .album(album)
                            } label: {
                                HStack(spacing: 12) {
                                    CoverImage(url: album.coverURL, size: 44, cornerRadius: 9)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(album.name)
                                            .font(BeansFont.appFont(15, .medium))
                                            .foregroundStyle(Color.beansLabel)
                                            .lineLimit(1)
                                        Text(album.artistName.isEmpty ? "未知歌手" : album.artistName)
                                            .font(BeansFont.appFont(12))
                                            .foregroundStyle(Color.beansComment)
                                    }
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(Color.beansComment)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                                .background {
                                    BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                }
                            }
                            .buttonStyle(GlassPressButtonStyle(scale: 0.97))
                            .onAppear {
                                if index >= albumResults.count - 4 {
                                    triggerLoadMoreAlbums()
                                }
                            }
                        }

                        loadMoreFooter(
                            loading: loadingMoreAlbums,
                            hasMore: albumHasMore,
                            count: albumResults.count,
                            onAppearTrigger: { triggerLoadMoreAlbums() }
                        )
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 180)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func loadMoreFooter(loading: Bool, hasMore: Bool, count: Int, onAppearTrigger: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            if loading {
                ProgressView()
                    .controlSize(.small)
                    .tint(Color.beansAmber)
                Text("正在加载更多…")
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
            } else if hasMore {
                Color.clear
                    .frame(height: 24)
                    .onAppear(perform: onAppearTrigger)
            } else {
                Text("已加载全部 \(count) 条结果")
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment.opacity(0.75))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
    }

    // MARK: - 搜索与分页逻辑

    private func clearResults() {
        searchRequestID += 1
        searchTask?.cancel()
        loadMoreSongsTask?.cancel()
        loadMoreArtistsTask?.cancel()
        loadMoreAlbumsTask?.cancel()
        searching = false
        activeQuery = ""
        songResults = []
        artistResults = []
        albumResults = []
        songPage = 1
        artistPage = 1
        albumPage = 1
        songHasMore = true
        artistHasMore = true
        albumHasMore = true
        loadingMoreSongs = false
        loadingMoreArtists = false
        loadingMoreAlbums = false
        errorMessage = nil
    }

    private func submitSearch() {
        debounceTask?.cancel()
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        historyStore.record(trimmed)
        Task { await startSearch(trimmed) }
    }

    private func searchBy(_ name: String) {
        BeansHaptics.tap()
        debounceTask?.cancel()
        if keyword != name {
            suppressNextDebounce = true
            keyword = name
        }
        searchController.dismissKeyboard()
        historyStore.record(name)
        resultType = .song
        Task { await startSearch(name) }
    }

    @MainActor
    private func startSearch(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchTask?.cancel()
        loadMoreSongsTask?.cancel()
        loadMoreArtistsTask?.cancel()
        loadMoreAlbumsTask?.cancel()
        searchRequestID += 1
        let requestID = searchRequestID
        let selectedType = resultType
        let isNewKeyword = activeQuery != trimmed
        searching = true
        errorMessage = nil
        loadingMoreSongs = false
        loadingMoreArtists = false
        loadingMoreAlbums = false
        if isNewKeyword {
            activeQuery = trimmed
            songResults = []
            artistResults = []
            albumResults = []
            songPage = 1
            artistPage = 1
            albumPage = 1
            songHasMore = true
            artistHasMore = true
            albumHasMore = true
        }
        searchTask = Task {
            BeansLogger.shared.log("QQ 搜索：[\(selectedType.rawValue)] \(trimmed)", level: .info)
            defer {
                Task { @MainActor in
                    if searchRequestID == requestID {
                        searching = false
                    }
                }
            }
            do {
                switch selectedType {
                case .song:
                    let songs = try await QQMusicAPI.shared.searchSongs(keyword: trimmed, limit: pageSize, offset: 0)
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        guard searchRequestID == requestID else { return }
                        var seen = Set<String>()
                        songResults = songs.filter { seen.insert($0.identityKey).inserted }
                        songPage = 1
                        songHasMore = songs.count >= pageSize
                        if !songResults.isEmpty { BeansHaptics.success() }
                    }
                case .artist:
                    let artists = try await QQMusicAPI.shared.searchArtists(keyword: trimmed, limit: pageSize, page: 1)
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        guard searchRequestID == requestID else { return }
                        var seen = Set<String>()
                        artistResults = artists.filter { seen.insert($0.id).inserted }
                        artistPage = 1
                        artistHasMore = artists.count >= pageSize
                    }
                case .album:
                    let albums = try await QQMusicAPI.shared.searchAlbums(keyword: trimmed, limit: pageSize, page: 1)
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        guard searchRequestID == requestID else { return }
                        var seen = Set<String>()
                        albumResults = albums.filter { seen.insert($0.id).inserted }
                        albumPage = 1
                        albumHasMore = albums.count >= pageSize
                    }
                }
            } catch {
                guard !Task.isCancelled, (error as? URLError)?.code != .cancelled else { return }
                await MainActor.run {
                    guard searchRequestID == requestID else { return }
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func triggerLoadMoreSongs() {
        guard !searching, !loadingMoreSongs, songHasMore else { return }
        let query = activeQuery
        guard !query.isEmpty else { return }
        let requestID = searchRequestID
        let nextPage = songPage + 1
        let offset = (nextPage - 1) * pageSize
        loadingMoreSongs = true
        loadMoreSongsTask?.cancel()
        loadMoreSongsTask = Task {
            defer {
                Task { @MainActor in
                    if searchRequestID == requestID { loadingMoreSongs = false }
                }
            }
            do {
                let batch = try await QQMusicAPI.shared.searchSongs(keyword: query, limit: pageSize, offset: offset)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard searchRequestID == requestID, activeQuery == query else { return }
                    var existing = Set(songResults.map(\.identityKey))
                    let fresh = batch.filter { existing.insert($0.identityKey).inserted }
                    if fresh.isEmpty {
                        songHasMore = false
                    } else {
                        songResults.append(contentsOf: fresh)
                        songPage = nextPage
                        songHasMore = batch.count >= pageSize
                    }
                }
            } catch {
                guard !Task.isCancelled, (error as? URLError)?.code != .cancelled else { return }
                await MainActor.run {
                    if searchRequestID == requestID, activeQuery == query {
                        ToastCenter.shared.show("加载更多歌曲失败，请稍后重试")
                    }
                }
            }
        }
    }

    private func triggerLoadMoreArtists() {
        guard !searching, !loadingMoreArtists, artistHasMore else { return }
        let query = activeQuery
        guard !query.isEmpty else { return }
        let requestID = searchRequestID
        let nextPage = artistPage + 1
        loadingMoreArtists = true
        loadMoreArtistsTask?.cancel()
        loadMoreArtistsTask = Task {
            defer {
                Task { @MainActor in
                    if searchRequestID == requestID { loadingMoreArtists = false }
                }
            }
            do {
                let batch = try await QQMusicAPI.shared.searchArtists(keyword: query, limit: pageSize, page: nextPage)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard searchRequestID == requestID, activeQuery == query else { return }
                    var existing = Set(artistResults.map(\.id))
                    let fresh = batch.filter { existing.insert($0.id).inserted }
                    if fresh.isEmpty {
                        artistHasMore = false
                    } else {
                        artistResults.append(contentsOf: fresh)
                        artistPage = nextPage
                        artistHasMore = batch.count >= pageSize
                    }
                }
            } catch {
                guard !Task.isCancelled, (error as? URLError)?.code != .cancelled else { return }
                await MainActor.run {
                    if searchRequestID == requestID, activeQuery == query {
                        ToastCenter.shared.show("加载更多歌手失败，请稍后重试")
                    }
                }
            }
        }
    }

    private func triggerLoadMoreAlbums() {
        guard !searching, !loadingMoreAlbums, albumHasMore else { return }
        let query = activeQuery
        guard !query.isEmpty else { return }
        let requestID = searchRequestID
        let nextPage = albumPage + 1
        loadingMoreAlbums = true
        loadMoreAlbumsTask?.cancel()
        loadMoreAlbumsTask = Task {
            defer {
                Task { @MainActor in
                    if searchRequestID == requestID { loadingMoreAlbums = false }
                }
            }
            do {
                let batch = try await QQMusicAPI.shared.searchAlbums(keyword: query, limit: pageSize, page: nextPage)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard searchRequestID == requestID, activeQuery == query else { return }
                    var existing = Set(albumResults.map(\.id))
                    let fresh = batch.filter { existing.insert($0.id).inserted }
                    if fresh.isEmpty {
                        albumHasMore = false
                    } else {
                        albumResults.append(contentsOf: fresh)
                        albumPage = nextPage
                        albumHasMore = batch.count >= pageSize
                    }
                }
            } catch {
                guard !Task.isCancelled, (error as? URLError)?.code != .cancelled else { return }
                await MainActor.run {
                    if searchRequestID == requestID, activeQuery == query {
                        ToastCenter.shared.show("加载更多专辑失败，请稍后重试")
                    }
                }
            }
        }
    }
}
