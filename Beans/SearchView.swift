import SwiftUI

// MARK: - 流式标签布局（热搜标签云）

@available(iOS 16, *)
struct FlowLayout: Layout {
    var spacing: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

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
    @AppStorage("beans.uiStyle") private var uiStyleRaw = BeansUIStyle.nativeClean.rawValue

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

    @State private var hotWords: [String] = []
    @State private var hotLoaded = false
    @State private var searching = false
    @State private var errorMessage: String?
    @State private var showAddToPlaylist: Song?
    @State private var selectedArtist: Artist?
    @State private var selectedAlbum: Album?
    @ObservedObject private var historyStore = SearchHistoryStore.shared
    @State private var debounceTask: Task<Void, Never>?
    @State private var searchTask: Task<Void, Never>?
    @State private var loadMoreTask: Task<Void, Never>?
    @State private var searchController = SearchFieldController()

    private var isNativeClean: Bool {
        BeansUIStyle(rawValue: uiStyleRaw) == .nativeClean
    }

    var body: some View {
        let _ = theme.accent
        ZStack(alignment: .top) {
            GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
            TabBarAppearanceConfigurator()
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
        .task {
            guard !hotLoaded else { return }
            hotLoaded = true
            await loadHotWords()
        }
        .onChange(of: keyword) { newValue in
            debounceTask?.cancel()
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
        .sheet(item: $showAddToPlaylist) { song in
            AddToLocalPlaylistSheet(song: song)
                .environmentObject(theme)
        }
        .sheet(item: $selectedArtist) { artist in
            ArtistHomeSheet(artist: artist)
                .environmentObject(player)
        }
        .sheet(item: $selectedAlbum) { album in
            AlbumDetailView(album: album)
                .environmentObject(player)
                .environmentObject(theme)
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
                placeholder: beansLocalized("搜索歌曲、歌手、专辑", "Search songs, artists, or albums"),
                textColor: UIColor.beansLabel,
                onSubmit: { text in
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    debounceTask?.cancel()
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
            }
            .frame(width: 20, height: 22)
            Button {
                let text = searchController.commit()
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                debounceTask?.cancel()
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

    // MARK: - 热门搜索与历史

    private let hotRankColors: [[Color]] = [
        [Color(red: 1.0, green: 0.35, blue: 0.30), Color(red: 0.95, green: 0.15, blue: 0.25)],
        [Color(red: 1.0, green: 0.58, blue: 0.20), Color(red: 0.95, green: 0.38, blue: 0.12)],
        [Color(red: 0.98, green: 0.78, blue: 0.22), Color(red: 0.90, green: 0.55, blue: 0.12)],
    ]
    private let hotRankIcons = ["flame.fill", "star.fill", "bolt.fill"]

    private var hotSection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SearchHistorySection { word in
                    searchBy(word)
                }

                if !hotWords.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 6) {
                            Image(systemName: "flame.fill")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Color.beansAmber)
                            Text("热门搜索")
                                .font(BeansFont.appFont(16, .bold))
                                .foregroundStyle(Color.beansLabel)
                        }
                        if #available(iOS 16, *) {
                            FlowLayout(spacing: 10) {
                                ForEach(Array(hotWords.prefix(16).enumerated()), id: \.offset) { index, word in
                                    hotTag(word: word, index: index)
                                }
                            }
                        } else {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 10)], spacing: 10) {
                                ForEach(Array(hotWords.prefix(16).enumerated()), id: \.offset) { index, word in
                                    hotTag(word: word, index: index)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 180)
        }
        .beansScrollIndicatorsHidden()
        .beansScrollDismissesKeyboard()
    }

    private func hotTag(word: String, index: Int) -> some View {
        let top3 = index < 3
        return Button {
            searchBy(word)
        } label: {
            HStack(spacing: 6) {
                if top3 {
                    ZStack {
                        Circle()
                            .fill(LinearGradient(colors: hotRankColors[index], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 24, height: 24)
                            .shadow(color: hotRankColors[index][0].opacity(0.6), radius: 6, y: 2)
                            .overlay {
                                Circle().strokeBorder(.white.opacity(0.6), lineWidth: 1)
                            }
                        Image(systemName: hotRankIcons[index])
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                    }
                } else {
                    Text("\(index + 1)")
                        .font(BeansFont.appFont(11, .bold, .rounded))
                        .foregroundStyle(Color.beansComment)
                        .frame(width: 18, height: 18)
                }
                Text(word)
                    .font(BeansFont.appFont(top3 ? 15 : 14, top3 ? .bold : .medium))
                    .foregroundStyle(top3 ? Color.beansLabel : Color.beansComment)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background { BeansGlass(shape: Capsule()) }
            .overlay {
                if top3 {
                    Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.8)
                }
            }
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.92))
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
                            Text(beansLocalized("已加载 \(songResults.count) 首", "Loaded \(songResults.count) songs"))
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
                            SongCell(song: song, suppressNativeCleanRowGlass: isNativeClean, playbackContext: songResults, playbackIndex: index) {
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
                .beansScrollIndicatorsHidden()
                .beansScrollDismissesKeyboard()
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
                            Text(beansLocalized("已加载 \(artistResults.count) 位歌手", "Loaded \(artistResults.count) artists"))
                                .font(BeansFont.appFont(12))
                                .foregroundStyle(Color.beansComment)
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, 6)

                        ForEach(Array(artistResults.enumerated()), id: \.element.id) { index, artist in
                            Button {
                                BeansHaptics.tap()
                                searchController.dismissKeyboard()
                                selectedArtist = artist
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
                .beansScrollIndicatorsHidden()
                .beansScrollDismissesKeyboard()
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
                            Text(beansLocalized("已加载 \(albumResults.count) 张专辑", "Loaded \(albumResults.count) albums"))
                                .font(BeansFont.appFont(12))
                                .foregroundStyle(Color.beansComment)
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, 6)

                        ForEach(Array(albumResults.enumerated()), id: \.element.id) { index, album in
                            Button {
                                BeansHaptics.tap()
                                searchController.dismissKeyboard()
                                selectedAlbum = album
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
                .beansScrollIndicatorsHidden()
                .beansScrollDismissesKeyboard()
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
        searchTask?.cancel()
        loadMoreTask?.cancel()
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
        keyword = name
        searchController.dismissKeyboard()
        debounceTask?.cancel()
        historyStore.record(name)
        resultType = .song
        Task { await startSearch(name) }
    }

    private func loadHotWords() async {
        if let words = try? await QQMusicAPI.shared.hotKeys() {
            hotWords = words
        }
    }

    private func startSearch(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchTask?.cancel()
        loadMoreTask?.cancel()
        let selectedType = resultType
        let isNewKeyword = activeQuery != trimmed
        searchTask = Task {
            await MainActor.run {
                searching = true
                errorMessage = nil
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
            }
            BeansLogger.shared.log("QQ 搜索：[\(selectedType.rawValue)] \(trimmed)", level: .info)
            defer {
                if !Task.isCancelled {
                    Task { @MainActor in searching = false }
                }
            }
            do {
                switch selectedType {
                case .song:
                    let songs = try await QQMusicAPI.shared.searchSongs(keyword: trimmed, limit: pageSize, offset: 0)
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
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
                        var seen = Set<String>()
                        artistResults = artists.filter { seen.insert($0.id).inserted }
                        artistPage = 1
                        artistHasMore = artists.count >= pageSize
                    }
                case .album:
                    let albums = try await QQMusicAPI.shared.searchAlbums(keyword: trimmed, limit: pageSize, page: 1)
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        var seen = Set<String>()
                        albumResults = albums.filter { seen.insert($0.id).inserted }
                        albumPage = 1
                        albumHasMore = albums.count >= pageSize
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func triggerLoadMoreSongs() {
        guard !searching, !loadingMoreSongs, songHasMore else { return }
        let query = activeQuery
        guard !query.isEmpty else { return }
        let nextPage = songPage + 1
        let offset = (nextPage - 1) * pageSize
        loadingMoreSongs = true
        loadMoreTask = Task {
            defer {
                Task { @MainActor in loadingMoreSongs = false }
            }
            do {
                let batch = try await QQMusicAPI.shared.searchSongs(keyword: query, limit: pageSize, offset: offset)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard activeQuery == query else { return }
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
                await MainActor.run {
                    if activeQuery == query { songHasMore = false }
                }
            }
        }
    }

    private func triggerLoadMoreArtists() {
        guard !searching, !loadingMoreArtists, artistHasMore else { return }
        let query = activeQuery
        guard !query.isEmpty else { return }
        let nextPage = artistPage + 1
        loadingMoreArtists = true
        loadMoreTask = Task {
            defer {
                Task { @MainActor in loadingMoreArtists = false }
            }
            do {
                let batch = try await QQMusicAPI.shared.searchArtists(keyword: query, limit: pageSize, page: nextPage)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard activeQuery == query else { return }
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
                await MainActor.run {
                    if activeQuery == query { artistHasMore = false }
                }
            }
        }
    }

    private func triggerLoadMoreAlbums() {
        guard !searching, !loadingMoreAlbums, albumHasMore else { return }
        let query = activeQuery
        guard !query.isEmpty else { return }
        let nextPage = albumPage + 1
        loadingMoreAlbums = true
        loadMoreTask = Task {
            defer {
                Task { @MainActor in loadingMoreAlbums = false }
            }
            do {
                let batch = try await QQMusicAPI.shared.searchAlbums(keyword: query, limit: pageSize, page: nextPage)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard activeQuery == query else { return }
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
                await MainActor.run {
                    if activeQuery == query { albumHasMore = false }
                }
            }
        }
    }
}

// MARK: - 专辑详情页

struct AlbumDetailView: View {
    let album: Album
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss
    @State private var tracks: [Song] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        BeansNavigationStack {
            ZStack {
                GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
                if isLoading {
                    LoadingStateView()
                } else if let errorMessage {
                    ErrorStateView(message: errorMessage) { Task { await load() } }
                } else {
                    List {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 14) {
                                CoverImage(url: album.coverURL, size: 92, cornerRadius: 16)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(album.name)
                                        .font(BeansFont.appFont(19, .bold))
                                        .foregroundStyle(Color.beansLabel)
                                        .lineLimit(2)
                                    Text(album.artistName.isEmpty ? "未知歌手" : album.artistName)
                                        .font(BeansFont.appFont(13))
                                        .foregroundStyle(Color.beansComment)
                                    Text(beansSongCountText(tracks.count))
                                        .font(BeansFont.appFont(12))
                                        .foregroundStyle(Color.beansComment)
                                }
                                Spacer(minLength: 0)
                            }
                            if !tracks.isEmpty {
                                GlassButton(title: "播放全部", systemName: "play.fill", prominent: true) {
                                    player.play(songs: tracks, startAt: 0)
                                }
                            }
                        }
                        .padding(.vertical, 10)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)

                        ForEach(Array(tracks.enumerated()), id: \.element.identityKey) { index, song in
                            SongCell(song: song, glassRow: true, playbackContext: tracks, playbackIndex: index) {
                                player.play(songs: tracks, startAt: index)
                            }
                            .listRowInsets(EdgeInsets(top: 3, leading: 16, bottom: 3, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                        }
                    }
                    .listStyle(.plain)
                    .beansScrollContentBackgroundHidden()
                }
            }
            .navigationTitle(album.name)
            .navigationBarTitleDisplayMode(.inline)
        }
        .task { await load() }
    }

    private func load() async {
        let cache = DetailSongsCache.shared
        let cacheKey = "album-qq-\(album.id)"
        if let cached = cache.cachedSongs(for: cacheKey) {
            await MainActor.run {
                tracks = cached.songs
                isLoading = false
                errorMessage = nil
            }
            if cache.isFresh(cached) { return }
        }
        await MainActor.run {
            if tracks.isEmpty { isLoading = true }
            errorMessage = nil
        }
        let result = await searchFallbackSongs(
            queries: [albumSearchQuery, album.name],
            search: { query in
                (try? await QQMusicAPI.shared.searchSongs(keyword: query, limit: 100)) ?? []
            }
        )
        if !result.isEmpty {
            cache.save(result, for: cacheKey)
        }
        await MainActor.run {
            tracks = result
            isLoading = false
            if result.isEmpty { errorMessage = "未找到专辑歌曲" }
        }
    }

    private var albumSearchQuery: String {
        let artist = album.artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        return artist.isEmpty ? album.name : "\(artist) \(album.name)"
    }

    private func searchFallbackSongs(queries: [String], search: (String) async -> [Song]) async -> [Song] {
        guard !normalizedArtist(album.artistName).isEmpty else { return [] }
        var tried = Set<String>()
        for query in queries {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, tried.insert(trimmed).inserted else { continue }
            let songs = await search(trimmed)
            let matches = songs.filter(albumSongMatches)
            if !matches.isEmpty {
                var seen = Set<String>()
                return matches.filter { seen.insert($0.identityKey).inserted }
            }
        }
        return []
    }

    private func albumSongMatches(_ song: Song) -> Bool {
        guard albumNamesMatch(song.album, album.name) else { return false }
        return artistsMatch(expected: album.artistName, actual: song.artists)
    }

    private func normalizedArtist(_ value: String) -> String {
        value
            .lowercased()
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .replacingOccurrences(of: #"[（(].*?[）)]"#, with: "", options: .regularExpression)
            .filter { !$0.isWhitespace && !$0.isPunctuation }
    }

    private func artistTokens(_ value: String) -> [String] {
        let separators = CharacterSet(charactersIn: "/／,，、&＆+＋|｜;；")
        return value
            .components(separatedBy: separators)
            .map(normalizedArtist)
            .filter { !$0.isEmpty }
    }

    private func artistsMatch(expected: String, actual: String) -> Bool {
        let expectedTokens = artistTokens(expected)
        let actualTokens = artistTokens(actual)
        guard !expectedTokens.isEmpty, !actualTokens.isEmpty else { return false }
        return expectedTokens.contains { expectedToken in
            actualTokens.contains { actualToken in
                if expectedToken == actualToken { return true }
                guard min(expectedToken.count, actualToken.count) >= 3 else { return false }
                return expectedToken.hasPrefix(actualToken) || actualToken.hasPrefix(expectedToken)
            }
        }
    }

    private func albumNamesMatch(_ lhs: String, _ rhs: String) -> Bool {
        func normalized(_ value: String) -> String {
            value
                .lowercased()
                .replacingOccurrences(of: "（", with: "(")
                .replacingOccurrences(of: "）", with: ")")
                .replacingOccurrences(of: "[（(].*?[）)]", with: "", options: .regularExpression)
                .filter { !$0.isWhitespace && $0 != "-" && $0 != "·" }
        }
        let a = normalized(lhs)
        let b = normalized(rhs)
        guard !a.isEmpty, !b.isEmpty else { return false }
        return a == b || a.contains(b) || b.contains(a)
    }
}

// MARK: - 搜索输入框（UIKit 封装：根治中文输入法提交问题）

final class SearchFieldController {
    weak var textField: UITextField?

    func commit() -> String {
        guard let field = textField else { return "" }
        if field.markedTextRange != nil {
            field.unmarkText()
        }
        let text = field.text ?? ""
        field.resignFirstResponder()
        return text
    }

    func dismissKeyboard() {
        textField?.resignFirstResponder()
    }
}

struct SearchTextField: UIViewRepresentable {
    @Binding var text: String
    let controller: SearchFieldController
    var placeholder: String = ""
    let textColor: UIColor
    let onSubmit: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.placeholder = NSLocalizedString(placeholder, comment: "")
        field.font = BeansFont.appUIFont(15)
        field.textColor = textColor
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.returnKeyType = .search
        field.clearButtonMode = .never
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        field.text = text
        field.addTarget(context.coordinator, action: #selector(Coordinator.textChanged(_:)), for: .editingChanged)
        controller.textField = field
        return field
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        context.coordinator.parent = self
        if uiView.text != text {
            uiView.text = text
        }
        uiView.font = BeansFont.appUIFont(15)
        uiView.textColor = textColor
        uiView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        uiView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: SearchTextField

        init(_ parent: SearchTextField) {
            self.parent = parent
        }

        @objc func textChanged(_ field: UITextField) {
            parent.text = field.text ?? ""
        }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            if field.markedTextRange != nil {
                field.unmarkText()
            }
            let text = field.text ?? ""
            parent.onSubmit(text)
            field.resignFirstResponder()
            return true
        }

        func textFieldDidEndEditing(_ field: UITextField) {
            parent.text = field.text ?? ""
        }
    }
}
