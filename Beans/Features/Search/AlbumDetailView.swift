import SwiftUI

// MARK: - 专辑详情页

struct AlbumDetailView: View {
    let album: Album
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss
    @State private var tracks: [Song] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var searchText = ""
    @State private var isSearchExpanded = false
    @State private var activeContextSheet: SongContextSheet?

    private var displayedTracks: [Song] {
        let kw = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !kw.isEmpty else { return tracks }
        return tracks.filter { song in
            song.name.lowercased().contains(kw)
                || song.artists.lowercased().contains(kw)
                || song.album.lowercased().contains(kw)
        }
    }

    var body: some View {
        let songs = displayedTracks
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        NavigationStack {
            ZStack {
                GlassBackdrop()
                if isLoading {
                    LoadingStateView()
                } else if let errorMessage {
                    ErrorStateView(message: errorMessage) { Task { await load() } }
                } else {
                    List {
                        CollectionHeaderCard(
                            title: album.name,
                            subtitle: album.artistName.isEmpty ? "未知歌手" : album.artistName,
                            metaText: trimmed.isEmpty
                                ? beansSongCountText(tracks.count)
                                : "筛选出 \(songs.count) / \(tracks.count) 首",
                            songs: songs,
                            playContextDescription: "专辑中的歌曲",
                            showsPlayButton: !tracks.isEmpty
                        ) {
                            CoverImage(url: album.coverURL, size: 92, cornerRadius: 18)
                        }
                        .beansCollectionHeaderRowInsets()

                        if !tracks.isEmpty && songs.isEmpty {
                            EmptyStateView(icon: "magnifyingglass", text: "未找到匹配的专辑歌曲")
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                        } else {
                            ForEach(Array(songs.enumerated()), id: \.offset) { index, song in
                                SongCell(song: song, glassRow: true, playbackContext: songs, playbackIndex: index) {
                                    player.play(songs: songs, startAt: index)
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
        .task { await load() }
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
