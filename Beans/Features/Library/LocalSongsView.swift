import SwiftUI

private struct LocalSongRowItem: Identifiable {
    let index: Int
    let item: DownloadedSong
    var id: String { item.id }
}

private struct LocalSongsListView: View, Equatable {
    let totalCount: Int
    let formattedTotalSize: String
    let trimmedSearchText: String
    let isSearchBarVisible: Bool
    let rows: [LocalSongRowItem]
    let displayedSongs: [Song]
    let currentSongKey: String?
    let isExporting: Bool
    let accentToken: String
    let listRevision: Int
    let onPlayAt: (Int) -> Void
    let onDelete: (DownloadedSong) -> Void
    let onExport: (DownloadedSong) -> Void
    let onAddToPlaylist: (Song) -> Void
    let onShowInfo: (Song) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.listRevision == rhs.listRevision
            && lhs.totalCount == rhs.totalCount
            && lhs.formattedTotalSize == rhs.formattedTotalSize
            && lhs.trimmedSearchText == rhs.trimmedSearchText
            && lhs.isSearchBarVisible == rhs.isSearchBarVisible
            && lhs.currentSongKey == rhs.currentSongKey
            && lhs.isExporting == rhs.isExporting
            && lhs.accentToken == rhs.accentToken
    }

    var body: some View {
        List {
            headerCard
                .padding(.top, isSearchBarVisible ? 60 : 0)
                .beansCollectionHeaderRowInsets()

            if totalCount == 0 {
                EmptyStateView(
                    icon: "arrow.down.circle",
                    text: "还没有已下载歌曲\n在播放页或歌曲菜单点「下载」即可永久保存到本机离线播放"
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else if rows.isEmpty {
                EmptyStateView(
                    icon: "magnifyingglass",
                    text: "未找到匹配的本地歌曲"
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                Section {
                    ForEach(rows) { row in
                        downloadedRow(row.item, index: row.index)
                            .id(row.id)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    BeansHaptics.tap()
                                    onDelete(row.item)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                            .contextMenu {
                                SongContextMenuContent(
                                    song: row.item.song,
                                    showDownload: false,
                                    onPlayNow: { onPlayAt(row.index) },
                                    onAddToPlaylist: { onAddToPlaylist(row.item.song) },
                                    onShowInfo: { onShowInfo(row.item.song) }
                                )
                                Divider()
                                Button {
                                    onExport(row.item)
                                } label: {
                                    Label("导出到「文件」", systemImage: "square.and.arrow.up")
                                }
                                Button(role: .destructive) {
                                    onDelete(row.item)
                                } label: {
                                    Label("删除本地文件", systemImage: "trash")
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
    }

    private var headerCard: some View {
        let meta: String
        if totalCount == 0 {
            meta = "持久化离线保存，断网也可随时播放"
        } else if trimmedSearchText.isEmpty {
            meta = "\(totalCount) 首已下载 · \(formattedTotalSize)"
        } else {
            meta = "筛选出 \(rows.count) / \(totalCount) 首 · \(formattedTotalSize)"
        }
        return CollectionHeaderCard(
            title: "本地歌曲",
            subtitle: totalCount == 0 ? nil : "离线可用",
            metaText: meta,
            songs: displayedSongs,
            playContextDescription: "本地歌曲",
            showsPlayButton: totalCount > 0
        ) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.beansAmber.opacity(0.16))
                    .frame(width: 92, height: 92)
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundStyle(Color.beansAmber)
            }
        }
    }

    private func downloadedRow(_ item: DownloadedSong, index: Int) -> some View {
        let isCurrent = currentSongKey == item.song.identityKey
        return HStack(spacing: 12) {
            HStack(spacing: 12) {
                CoverImage(url: item.song.coverURL, size: 46, cornerRadius: 9)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(item.song.name)
                            .font(BeansFont.appFont(15, .medium))
                            .foregroundStyle(isCurrent ? Color.beansAmber : Color.beansLabel)
                            .lineLimit(1)
                        Text(item.qualityBadge)
                            .font(BeansFont.appFont(9, .bold))
                            .foregroundStyle(Color.beansAmber)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.beansAmber.opacity(0.14), in: Capsule())
                    }
                    Text("\(item.song.artists) · \(item.formattedSize)")
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                BeansHaptics.tap()
                onPlayAt(index)
            }

            Button {
                onExport(item)
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.beansComment)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isExporting)
            .accessibilityLabel("导出 \(item.song.name)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 16, style: .continuous)) }
    }
}

/// 「本地歌曲」页面：整合持久化已下载歌曲（断网可播、可导出到系统文件）与本机歌单。
struct LocalSongsView: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var theme: ThemeStore
    @ObservedObject private var downloads = DownloadedSongsStore.shared

    @State private var searchText = ""
    @State private var isSearchExpanded = false
    @State private var displayedRows: [LocalSongRowItem] = []
    @State private var displayedSongs: [Song] = []
    @State private var listRevision = 0
    @State private var exportItem: ShareFileItem?
    @State private var exportTempURL: URL?
    @State private var isExporting = false
    @State private var showClearAllConfirm = false
    @State private var activeContextSheet: SongContextSheet?

    private var accentToken: String {
        "\(theme.accent.rawValue)#\(theme.customAccentHex ?? "")"
    }

    private var currentItemInDownloads: DownloadedSong? {
        guard let current = player.currentSong else { return nil }
        return downloads.items.first(where: { $0.song.matches(current) })
    }

    var body: some View {
        let _ = theme.accent
        let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let showsLocateButton = !isSearchExpanded && currentItemInDownloads != nil
        ScrollViewReader { scrollProxy in
            ZStack(alignment: .bottomTrailing) {
                GlassBackdrop()
                LocalSongsListView(
                    totalCount: downloads.items.count,
                    formattedTotalSize: downloads.formattedTotalSize,
                    trimmedSearchText: trimmedSearch,
                    isSearchBarVisible: isSearchExpanded || !trimmedSearch.isEmpty,
                    rows: displayedRows,
                    displayedSongs: displayedSongs,
                    currentSongKey: player.currentSong?.identityKey,
                    isExporting: isExporting,
                    accentToken: accentToken,
                    listRevision: listRevision,
                    onPlayAt: { index in
                        player.play(songs: displayedSongs, startAt: index)
                    },
                    onDelete: { item in
                        downloads.delete(item)
                        ToastCenter.shared.show("已删除本地文件「\(item.song.name)」")
                    },
                    onExport: { item in
                        exportToFiles(item)
                    },
                    onAddToPlaylist: { song in
                        activeContextSheet = .addToPlaylist(song)
                    },
                    onShowInfo: { song in
                        activeContextSheet = .info(song)
                    }
                )
                .equatable()
                .beansSongContextSheet($activeContextSheet)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if showsLocateButton {
                    LocateCurrentSongButton {
                        scrollToCurrentSong(with: scrollProxy)
                    }
                    .padding(.trailing, 18)
                    .padding(.bottom, 128)
                    .ignoresSafeArea(.keyboard, edges: .bottom)
                    .transition(.opacity)
                }
            }
        }
        .navigationTitle("本地歌曲")
        .navigationBarTitleDisplayMode(.inline)
        .beansCollectionSearchBar(
            isPresented: $isSearchExpanded,
            text: $searchText,
            placeholder: "搜索已下载歌曲"
        )
        .beansHideSystemTabBar()
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !downloads.items.isEmpty {
                    CollectionSearchToolbarButton(
                        isPresented: $isSearchExpanded,
                        searchText: $searchText
                    )
                    Menu {
                        Button(role: .destructive) {
                            showClearAllConfirm = true
                        } label: {
                            Label("清空全部已下载", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(Color.beansAmber)
                    }
                    .accessibilityLabel("更多操作")
                }
            }
        }
        .onAppear {
            rebuildDisplayedItems()
        }
        .onChange(of: searchText) { newValue in
            rebuildDisplayedItems(searchText: newValue)
        }
        .onReceive(downloads.$items) { newItems in
            rebuildDisplayedItems(items: newItems)
        }
        .confirmationDialog(
            "确定清空全部 \(downloads.items.count) 首已下载歌曲吗？将删除本机离线文件。",
            isPresented: $showClearAllConfirm,
            titleVisibility: .visible
        ) {
            Button("清空全部", role: .destructive) {
                downloads.deleteAll()
                ToastCenter.shared.show("已清空全部本地歌曲")
            }
            Button("取消", role: .cancel) {}
        }
        .sheet(item: $exportItem, onDismiss: cleanupExportTempFile) { item in
            ShareSheet(items: [item.url])
        }
    }

    private func rebuildDisplayedItems(
        items sourceItems: [DownloadedSong]? = nil,
        searchText query: String? = nil
    ) {
        let base = sourceItems ?? downloads.items
        let trimmed = (query ?? searchText).trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered: [DownloadedSong]
        if trimmed.isEmpty {
            filtered = base
        } else {
            filtered = base.filter { item in
                item.song.name.range(of: trimmed, options: .caseInsensitive) != nil
                    || item.song.artists.range(of: trimmed, options: .caseInsensitive) != nil
                    || item.song.album.range(of: trimmed, options: .caseInsensitive) != nil
            }
        }
        displayedRows = filtered.enumerated().map { LocalSongRowItem(index: $0.offset, item: $0.element) }
        displayedSongs = filtered.map(\.song)
        listRevision &+= 1
    }

    private func scrollToCurrentSong(with proxy: ScrollViewProxy) {
        guard let current = player.currentSong else { return }
        BeansHaptics.tap()
        if let target = displayedRows.first(where: { $0.item.song.matches(current) }) {
            withAnimation(.easeInOut(duration: 0.3)) {
                proxy.scrollTo(target.id, anchor: .center)
            }
            return
        }
        guard let target = downloads.items.first(where: { $0.song.matches(current) }) else { return }
        // 当前播放歌曲被本地搜索过滤时，清空搜索后再定位。
        searchText = ""
        isSearchExpanded = false
        rebuildDisplayedItems(searchText: "")
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.3)) {
                proxy.scrollTo(target.id, anchor: .center)
            }
        }
    }

    private func exportToFiles(_ item: DownloadedSong) {
        guard !isExporting else { return }
        isExporting = true
        BeansHaptics.tap()
        Task {
            let copy = await downloads.makeExportCopyAsync(for: item)
            await MainActor.run {
                isExporting = false
                guard let copy else {
                    ToastCenter.shared.show("导出失败：本地文件读取或复制失败")
                    return
                }
                if let previous = exportTempURL, previous != copy {
                    try? FileManager.default.removeItem(at: previous)
                }
                exportTempURL = copy
                exportItem = ShareFileItem(url: copy)
            }
        }
    }

    private func cleanupExportTempFile() {
        if let url = exportTempURL {
            try? FileManager.default.removeItem(at: url)
        }
        exportTempURL = nil
    }
}
