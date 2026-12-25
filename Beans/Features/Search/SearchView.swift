import SwiftUI

enum SearchResultType: String, CaseIterable, Identifiable {
    case song = "歌曲"
    case artist = "歌手"
    case album = "专辑"

    var id: String { rawValue }
}

private struct IndexedSearchItem<Item, ID: Hashable>: Identifiable {
    let id: ID
    let index: Int
    let item: Item
}

private struct PagedSearchState<Item> {
    var items: [Item] = []
    var page: Int = 1
    var hasMore: Bool = true
    var isLoadingMore: Bool = false

    mutating func reset() {
        items = []
        page = 1
        hasMore = true
        isLoadingMore = false
    }

    mutating func applyFirstPage(_ batch: [Item], pageSize: Int, key: (Item) -> String) {
        var seen = Set<String>()
        items = batch.filter { seen.insert(key($0)).inserted }
        page = 1
        hasMore = batch.count >= pageSize
    }

    mutating func appendPage(_ batch: [Item], nextPage: Int, pageSize: Int, key: (Item) -> String) {
        var existing = Set(items.map(key))
        let fresh = batch.filter { existing.insert(key($0)).inserted }
        if fresh.isEmpty {
            hasMore = false
        } else {
            items.append(contentsOf: fresh)
            page = nextPage
            hasMore = batch.count >= pageSize
        }
    }
}

struct SearchView: View {
    @EnvironmentObject private var player: PlayerManager

    private let pageSize = 30

    @State private var keyword = ""
    @State private var activeQuery = ""
    @State private var resultType: SearchResultType = .song

    @State private var songsState = PagedSearchState<Song>()
    @State private var artistsState = PagedSearchState<Artist>()
    @State private var albumsState = PagedSearchState<Album>()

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
    @State private var loadMoreTasks: [SearchResultType: Task<Void, Never>] = [:]
    @State private var searchController = SearchFieldController()

    var body: some View {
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
            let needsLoad: Bool
            switch resultType {
            case .song: needsLoad = songsState.items.isEmpty || activeQuery != trimmed
            case .artist: needsLoad = artistsState.items.isEmpty || activeQuery != trimmed
            case .album: needsLoad = albumsState.items.isEmpty || activeQuery != trimmed
            }
            if needsLoad {
                Task { await startSearch(trimmed) }
            }
        }
        .beansHideSystemTabBar()
        .onDisappear {
            debounceTask?.cancel()
            searchTask?.cancel()
            cancelAllLoadMoreTasks()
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
            case .album(let album):
                AlbumDetailView(album: album)
                    .environmentObject(player)
                    .environmentObject(player.highlightState)
            case .songContext(let context):
                SongContextSheetContent(sheet: context)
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
            searchHistoryArea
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

    private var searchHistoryArea: some View {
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

    // MARK: - 结果区（统一泛型分页容器）

    @ViewBuilder
    private var resultsArea: some View {
        switch resultType {
        case .song:
            pagedResultList(
                state: songsState,
                idKeyPath: \.identityKey,
                emptyIcon: "music.note",
                emptyText: "未找到相关歌曲",
                prefetchThreshold: 5,
                showsTopRefreshSpinner: true,
                onLoadMore: { triggerLoadMore(for: .song) },
                header: {
                    HStack(spacing: 8) {
                        Text("已加载 \(songsState.items.count) 首")
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(Color.beansComment)
                            .lineLimit(1)
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        Button {
                            BeansHaptics.tap()
                            player.play(songs: songsState.items, startAt: 0)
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
                },
                row: { index, song in
                    SongCell(
                        song: song,
                        suppressNativeCleanRowGlass: true,
                        playbackContext: songsState.items,
                        playbackIndex: index
                    ) {
                        BeansHaptics.tap()
                        player.play(songs: songsState.items, startAt: index)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 1)
                    .background {
                        BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
            )
        case .artist:
            pagedResultList(
                state: artistsState,
                idKeyPath: \.id,
                emptyIcon: "person.crop.circle",
                emptyText: "未找到相关歌手",
                prefetchThreshold: 4,
                onLoadMore: { triggerLoadMore(for: .artist) },
                header: {
                    resultCountHeader("已加载 \(artistsState.items.count) 位歌手")
                },
                row: { _, artist in
                    entityResultRow(
                        coverURL: artist.coverURL,
                        cornerRadius: 22,
                        title: artist.name,
                        subtitle: "查看歌手主页"
                    ) {
                        activeSheet = .artist(artist)
                    }
                }
            )
        case .album:
            pagedResultList(
                state: albumsState,
                idKeyPath: \.id,
                emptyIcon: "square.stack",
                emptyText: "未找到相关专辑",
                prefetchThreshold: 4,
                onLoadMore: { triggerLoadMore(for: .album) },
                header: {
                    resultCountHeader("已加载 \(albumsState.items.count) 张专辑")
                },
                row: { _, album in
                    entityResultRow(
                        coverURL: album.coverURL,
                        cornerRadius: 9,
                        title: album.name,
                        subtitle: album.artistName.isEmpty ? "未知歌手" : album.artistName
                    ) {
                        activeSheet = .album(album)
                    }
                }
            )
        }
    }

    @ViewBuilder
    private func pagedResultList<Item, ID: Hashable, Header: View, Row: View>(
        state: PagedSearchState<Item>,
        idKeyPath: KeyPath<Item, ID>,
        emptyIcon: String,
        emptyText: String,
        prefetchThreshold: Int,
        showsTopRefreshSpinner: Bool = false,
        onLoadMore: @escaping () -> Void,
        @ViewBuilder header: () -> Header,
        @ViewBuilder row: @escaping (Int, Item) -> Row
    ) -> some View {
        if let errorMessage, state.items.isEmpty {
            ErrorStateView(message: errorMessage) { submitSearch() }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if searching && state.items.isEmpty {
            LoadingStateView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if state.items.isEmpty {
            EmptyStateView(icon: emptyIcon, text: emptyText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 6) {
                    header()
                    let indexedItems = state.items.enumerated().map {
                        IndexedSearchItem(id: $0.element[keyPath: idKeyPath], index: $0.offset, item: $0.element)
                    }
                    ForEach(indexedItems) { entry in
                        row(entry.index, entry.item)
                            .onAppear {
                                if entry.index >= state.items.count - prefetchThreshold {
                                    onLoadMore()
                                }
                            }
                    }
                    loadMoreFooter(
                        loading: state.isLoadingMore,
                        hasMore: state.hasMore,
                        count: state.items.count,
                        onAppearTrigger: onLoadMore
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
                if showsTopRefreshSpinner {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Color.beansAmber)
                        .padding(.top, 10)
                        .opacity(searching ? 1 : 0)
                }
            }
        }
    }

    private func resultCountHeader(_ text: String) -> some View {
        HStack {
            Text(text)
                .font(BeansFont.appFont(12))
                .foregroundStyle(Color.beansComment)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 6)
    }

    private func entityResultRow(
        coverURL: URL?,
        cornerRadius: CGFloat,
        title: String,
        subtitle: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            BeansHaptics.tap()
            searchController.dismissKeyboard()
            action()
        } label: {
            HStack(spacing: 12) {
                CoverImage(url: coverURL, size: 44, cornerRadius: cornerRadius)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(BeansFont.appFont(15, .medium))
                        .foregroundStyle(Color.beansLabel)
                        .lineLimit(1)
                    Text(subtitle)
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

    private func cancelAllLoadMoreTasks() {
        loadMoreTasks.values.forEach { $0.cancel() }
        loadMoreTasks.removeAll()
    }

    private func clearResults() {
        searchRequestID += 1
        searchTask?.cancel()
        cancelAllLoadMoreTasks()
        searching = false
        activeQuery = ""
        songsState.reset()
        artistsState.reset()
        albumsState.reset()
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
        cancelAllLoadMoreTasks()
        searchRequestID += 1
        let requestID = searchRequestID
        let selectedType = resultType
        let isNewKeyword = activeQuery != trimmed
        searching = true
        errorMessage = nil
        songsState.isLoadingMore = false
        artistsState.isLoadingMore = false
        albumsState.isLoadingMore = false
        if isNewKeyword {
            activeQuery = trimmed
            songsState.reset()
            artistsState.reset()
            albumsState.reset()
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
                        songsState.applyFirstPage(songs, pageSize: pageSize, key: \.identityKey)
                        if !songsState.items.isEmpty { BeansHaptics.success() }
                    }
                case .artist:
                    let artists = try await QQMusicAPI.shared.searchArtists(keyword: trimmed, limit: pageSize, page: 1)
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        guard searchRequestID == requestID else { return }
                        artistsState.applyFirstPage(artists, pageSize: pageSize, key: \.id)
                    }
                case .album:
                    let albums = try await QQMusicAPI.shared.searchAlbums(keyword: trimmed, limit: pageSize, page: 1)
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        guard searchRequestID == requestID else { return }
                        albumsState.applyFirstPage(albums, pageSize: pageSize, key: \.id)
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

    private func triggerLoadMore(for type: SearchResultType) {
        guard !searching, !activeQuery.isEmpty else { return }
        let nextPage: Int
        switch type {
        case .song:
            guard !songsState.isLoadingMore, songsState.hasMore else { return }
            nextPage = songsState.page + 1
            songsState.isLoadingMore = true
        case .artist:
            guard !artistsState.isLoadingMore, artistsState.hasMore else { return }
            nextPage = artistsState.page + 1
            artistsState.isLoadingMore = true
        case .album:
            guard !albumsState.isLoadingMore, albumsState.hasMore else { return }
            nextPage = albumsState.page + 1
            albumsState.isLoadingMore = true
        }

        let query = activeQuery
        let requestID = searchRequestID
        loadMoreTasks[type]?.cancel()
        loadMoreTasks[type] = Task {
            defer {
                Task { @MainActor in
                    guard searchRequestID == requestID else { return }
                    switch type {
                    case .song: songsState.isLoadingMore = false
                    case .artist: artistsState.isLoadingMore = false
                    case .album: albumsState.isLoadingMore = false
                    }
                }
            }
            do {
                switch type {
                case .song:
                    let batch = try await QQMusicAPI.shared.searchSongs(
                        keyword: query,
                        limit: pageSize,
                        offset: (nextPage - 1) * pageSize
                    )
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        guard searchRequestID == requestID, activeQuery == query else { return }
                        songsState.appendPage(batch, nextPage: nextPage, pageSize: pageSize, key: \.identityKey)
                    }
                case .artist:
                    let batch = try await QQMusicAPI.shared.searchArtists(keyword: query, limit: pageSize, page: nextPage)
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        guard searchRequestID == requestID, activeQuery == query else { return }
                        artistsState.appendPage(batch, nextPage: nextPage, pageSize: pageSize, key: \.id)
                    }
                case .album:
                    let batch = try await QQMusicAPI.shared.searchAlbums(keyword: query, limit: pageSize, page: nextPage)
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        guard searchRequestID == requestID, activeQuery == query else { return }
                        albumsState.appendPage(batch, nextPage: nextPage, pageSize: pageSize, key: \.id)
                    }
                }
            } catch {
                guard !Task.isCancelled, (error as? URLError)?.code != .cancelled else { return }
                await MainActor.run {
                    if searchRequestID == requestID, activeQuery == query {
                        ToastCenter.shared.show("加载更多\(type.rawValue)失败，请稍后重试")
                    }
                }
            }
        }
    }
}
