import SwiftUI

// MARK: - 专辑详情页

private struct AlbumSongRow: Identifiable {
    let id: String
    let index: Int
    let song: Song
}

private struct AlbumSongsListView: View, Equatable {
    let album: Album
    let totalTrackCount: Int
    let trimmedSearchText: String
    let rows: [AlbumSongRow]
    let displayedSongs: [Song]
    let listRevision: Int
    let favoritesRevision: UInt64
    let favoriteInFlightKeys: Set<String>
    let isSongLiked: (Song) -> Bool
    let onToggleFavorite: (Song) -> Void
    let onPlayAt: (Int) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.listRevision == rhs.listRevision
            && lhs.totalTrackCount == rhs.totalTrackCount
            && lhs.trimmedSearchText == rhs.trimmedSearchText
            && lhs.favoritesRevision == rhs.favoritesRevision
            && lhs.favoriteInFlightKeys == rhs.favoriteInFlightKeys
            && lhs.album.id == rhs.album.id
            && lhs.album.name == rhs.album.name
            && lhs.album.coverURL == rhs.album.coverURL
    }

    var body: some View {
        List {
            CollectionHeaderCard(
                title: album.name,
                subtitle: album.artistName.isEmpty ? "未知歌手" : album.artistName,
                metaText: trimmedSearchText.isEmpty
                    ? beansSongCountText(totalTrackCount)
                    : "筛选出 \(rows.count) / \(totalTrackCount) 首",
                songs: displayedSongs,
                playContextDescription: "专辑中的歌曲",
                showsPlayButton: totalTrackCount > 0
            ) {
                CoverImage(url: album.coverURL, size: 92, cornerRadius: 18)
            }
            .beansCollectionHeaderRowInsets()

            if totalTrackCount > 0 && rows.isEmpty {
                EmptyStateView(icon: "magnifyingglass", text: "未找到匹配的专辑歌曲")
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else {
                ForEach(rows) { row in
                    SongCell(
                        song: row.song,
                        glassRow: true,
                        showViewAlbum: false,
                        showFavoriteButton: true,
                        isLiked: isSongLiked(row.song),
                        isFavoriteInFlight: favoriteInFlightKeys.contains(row.song.identityKey),
                        onToggleFavorite: { onToggleFavorite(row.song) },
                        playbackContext: displayedSongs,
                        playbackIndex: row.index
                    ) {
                        onPlayAt(row.index)
                    }
                    .beansCollectionSongRowInsets()
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
    }
}

struct AlbumDetailView: View {
    let album: Album
    @EnvironmentObject private var player: PlayerManager
    @Environment(\.dismiss) private var dismiss
    @State private var tracks: [Song] = []
    @State private var displayedSongs: [Song] = []
    @State private var displayedRows: [AlbumSongRow] = []
    @State private var listRevision = 0
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var searchText = ""
    @State private var isSearchExpanded = false
    @State private var activeContextSheet: SongContextSheet?
    @ObservedObject private var favorites = FavoritesStore.shared

    var body: some View {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        NavigationStack {
            ZStack {
                GlassBackdrop()
                if isLoading {
                    LoadingStateView()
                } else if let errorMessage {
                    ErrorStateView(message: errorMessage) { Task { await load() } }
                } else {
                    AlbumSongsListView(
                        album: album,
                        totalTrackCount: tracks.count,
                        trimmedSearchText: trimmed,
                        rows: displayedRows,
                        displayedSongs: displayedSongs,
                        listRevision: listRevision,
                        favoritesRevision: favorites.likedRevision,
                        favoriteInFlightKeys: favorites.inFlightIdentityKeys,
                        isSongLiked: { favorites.isLiked($0) },
                        onToggleFavorite: { SongContextMenuContent.toggleFavorite($0) },
                        onPlayAt: { index in
                            player.play(songs: displayedSongs, startAt: index)
                        }
                    )
                    .equatable()
                }
            }
            .navigationTitle(album.name)
            .navigationBarTitleDisplayMode(.inline)
            .beansCollectionSearchBar(
                isPresented: $isSearchExpanded,
                text: $searchText,
                placeholder: "搜索专辑内歌曲"
            )
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !tracks.isEmpty {
                        CollectionSearchToolbarButton(
                            isPresented: $isSearchExpanded,
                            searchText: $searchText
                        )
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .beansSongContextSheet($activeContextSheet)
            .beansToastOverlay()
        }
        .onChange(of: searchText) { _, newValue in
            rebuildDisplayedTracks(searchText: newValue)
        }
        .task { await load() }
    }

    private func rebuildDisplayedTracks(
        tracks sourceTracks: [Song]? = nil,
        searchText query: String? = nil
    ) {
        let base = sourceTracks ?? tracks
        let trimmed = (query ?? searchText).trimmingCharacters(in: .whitespacesAndNewlines)
        let list: [Song]
        if trimmed.isEmpty {
            list = base
        } else {
            list = base.filter { song in
                song.name.range(of: trimmed, options: .caseInsensitive) != nil
                    || song.artists.range(of: trimmed, options: .caseInsensitive) != nil
                    || song.album.range(of: trimmed, options: .caseInsensitive) != nil
            }
        }
        var seenCounts: [String: Int] = [:]
        seenCounts.reserveCapacity(list.count)
        var rows: [AlbumSongRow] = []
        rows.reserveCapacity(list.count)
        for (index, song) in list.enumerated() {
            let key = song.identityKey
            let occurrence = seenCounts[key, default: 0]
            seenCounts[key] = occurrence + 1
            rows.append(AlbumSongRow(id: "\(key)#\(occurrence)", index: index, song: song))
        }
        displayedSongs = list
        displayedRows = rows
        listRevision &+= 1
    }

    private var resolvedAlbumMid: String? {
        let raw = album.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !raw.hasPrefix("qq-album-name-") else { return nil }
        if raw.hasPrefix("qq-album-") {
            let rest = String(raw.dropFirst("qq-album-".count))
            let mid = rest.split(separator: "-", maxSplits: 1).first.map(String.init) ?? ""
            return (mid.count >= 8 && Int(mid) == nil) ? mid : nil
        }
        return raw
    }

    private func load() async {
        let cache = DetailSongsCache.shared
        await cache.waitUntilLoaded()
        guard !Task.isCancelled else { return }
        let cacheKey = "album-qq-\(album.id)"
        if let cached = cache.cachedSongs(for: cacheKey) {
            await MainActor.run {
                tracks = cached.songs
                rebuildDisplayedTracks(tracks: cached.songs)
                isLoading = false
                errorMessage = nil
            }
            if cache.isFresh(cached) { return }
        }
        await MainActor.run {
            if tracks.isEmpty { isLoading = true }
            errorMessage = nil
        }
        var result: [Song] = []
        var firstError: String?
        if let mid = resolvedAlbumMid {
            do {
                let official = try await QQMusicAPI.shared.albumSongs(albumMid: mid, limit: 100)
                if !official.isEmpty {
                    result = official
                }
            } catch {
                guard !Task.isCancelled, (error as? URLError)?.code != .cancelled else { return }
                firstError = error.localizedDescription
            }
        }
        if result.isEmpty {
            let fallbackOutcome = await searchFallbackSongs(
                queries: [albumSearchQuery, album.name],
                search: { query in
                    do {
                        return .success(try await QQMusicAPI.shared.searchSongs(keyword: query, limit: 100))
                    } catch {
                        return .failure(error)
                    }
                }
            )
            result = fallbackOutcome.songs
            if firstError == nil {
                firstError = fallbackOutcome.errorMessage
            }
        }
        guard !Task.isCancelled else { return }
        if !result.isEmpty {
            cache.save(result, for: cacheKey)
        }
        await MainActor.run {
            guard !Task.isCancelled else { return }
            if !result.isEmpty {
                tracks = result
                rebuildDisplayedTracks(tracks: result)
                errorMessage = nil
            } else if tracks.isEmpty {
                errorMessage = firstError ?? "未找到专辑歌曲"
            } else if let firstError {
                ToastCenter.shared.show(firstError)
            }
            isLoading = false
        }
    }

    private var albumSearchQuery: String {
        let artist = album.artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        return artist.isEmpty ? album.name : "\(artist) \(album.name)"
    }

    private func searchFallbackSongs(
        queries: [String],
        search: (String) async -> Result<[Song], Error>
    ) async -> (songs: [Song], errorMessage: String?) {
        guard !normalizedArtist(album.artistName).isEmpty else { return ([], nil) }
        var tried = Set<String>()
        var lastError: String?
        for query in queries {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, tried.insert(trimmed).inserted else { continue }
            switch await search(trimmed) {
            case .success(let songs):
                let matches = songs.filter(albumSongMatches)
                if !matches.isEmpty {
                    var seen = Set<String>()
                    return (matches.filter { seen.insert($0.identityKey).inserted }, nil)
                }
            case .failure(let error):
                if (error as? URLError)?.code != .cancelled {
                    lastError = error.localizedDescription
                }
            }
        }
        return ([], lastError)
    }

    private static let parenRegex: NSRegularExpression? = try? NSRegularExpression(pattern: #"[（(].*?[）)]"#)

    private static func stripParenthetical(_ value: String) -> String {
        let base = value
            .lowercased()
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
        guard let regex = parenRegex else { return base }
        let range = NSRange(base.startIndex..., in: base)
        return regex.stringByReplacingMatches(in: base, range: range, withTemplate: "")
    }

    private func albumSongMatches(_ song: Song) -> Bool {
        guard albumNamesMatch(song.album, album.name) else { return false }
        return artistsMatch(expected: album.artistName, actual: song.artists)
    }

    private func normalizedArtist(_ value: String) -> String {
        Self.stripParenthetical(value)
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
            Self.stripParenthetical(value)
                .filter { !$0.isWhitespace && $0 != "-" && $0 != "·" }
        }
        let a = normalized(lhs)
        let b = normalized(rhs)
        guard !a.isEmpty, !b.isEmpty else { return false }
        return a == b || a.contains(b) || b.contains(a)
    }
}
