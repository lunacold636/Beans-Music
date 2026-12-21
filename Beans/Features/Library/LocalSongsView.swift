import SwiftUI

/// 「本地歌曲」页面：整合持久化已下载歌曲（断网可播、可导出到系统文件）与本机歌单。
struct LocalSongsView: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var theme: ThemeStore
    @ObservedObject private var downloads = DownloadedSongsStore.shared

    @State private var searchText = ""
    @FocusState private var searchFocused: Bool
    @State private var exportItem: ShareFileItem?
    @State private var exportTempURL: URL?
    @State private var showClearAllConfirm = false
    @State private var activeContextSheet: SongContextSheet?

    private var filteredItems: [DownloadedSong] {
        let kw = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !kw.isEmpty else { return downloads.items }
        return downloads.items.filter { item in
            item.song.name.lowercased().contains(kw)
                || item.song.artists.lowercased().contains(kw)
                || item.song.album.lowercased().contains(kw)
        }
    }

    private var displayedSongs: [Song] {
        filteredItems.map(\.song)
    }

    private var currentItemInDownloads: DownloadedSong? {
        guard let current = player.currentSong else { return nil }
        return downloads.items.first(where: { $0.song.matches(current) })
    }

    var body: some View {
        let _ = theme.accent
        ScrollViewReader { scrollProxy in
            ZStack(alignment: .bottomTrailing) {
                GlassBackdrop()
                List {
                    headerCard
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)

                    if downloads.items.isEmpty {
                        EmptyStateView(
                            icon: "arrow.down.circle",
                            text: "还没有已下载歌曲\n在播放页或歌曲菜单点「下载」即可永久保存到本机离线播放"
                        )
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    } else {
                        Section {
                            ForEach(Array(filteredItems.enumerated()), id: \.element.id) { index, item in
                                downloadedRow(item, index: index)
                                    .id(item.id)
                                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                        Button(role: .destructive) {
                                            BeansHaptics.tap()
                                            downloads.delete(item)
                                            ToastCenter.shared.show("已删除本地文件「\(item.song.name)」")
                                        } label: {
                                            Label("删除", systemImage: "trash")
                                        }
                                    }
                                    .contextMenu {
                                        SongContextMenuContent(
                                            song: item.song,
                                            showDownload: false,
                                            onPlayNow: { player.play(songs: displayedSongs, startAt: index) },
                                            onAddToPlaylist: { activeContextSheet = .addToPlaylist(item.song) },
                                            onShowInfo: { activeContextSheet = .info(item.song) }
                                        )
                                        Divider()
                                        Button {
                                            exportToFiles(item)
                                        } label: {
                                            Label("导出到「文件」", systemImage: "square.and.arrow.up")
                                        }
                                        Button(role: .destructive) {
                                            downloads.delete(item)
                                            ToastCenter.shared.show("已删除本地文件「\(item.song.name)」")
                                        } label: {
                                            Label("删除本地文件", systemImage: "trash")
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
                        } header: {
                            HStack {
                                Text("已下载歌曲 · \(filteredItems.count) 首")
                                    .font(BeansFont.appFont(13, .semibold))
                                    .foregroundStyle(Color.beansComment)
                                Spacer()
                                if !downloads.items.isEmpty {
                                    Text(downloads.formattedTotalSize)
                                        .font(BeansFont.appFont(12))
                                        .foregroundStyle(Color.beansComment)
                                }
                            }
                            .textCase(nil)
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .listStyle(.plain)
                .beansSongContextSheet($activeContextSheet)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if currentItemInDownloads != nil, !searchFocused {
                    LocateCurrentSongButton {
                        scrollToCurrentSong(with: scrollProxy)
                    }
                    .padding(.trailing, 18)
                    .padding(.bottom, 128)
                    .ignoresSafeArea(.keyboard, edges: .bottom)
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: currentItemInDownloads?.id)
        }
        .navigationTitle("本地歌曲")
        .navigationBarTitleDisplayMode(.inline)
        .beansHideSystemTabBar()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if !downloads.items.isEmpty {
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
                }
            }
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

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color.beansAmber.opacity(0.16))
                        .frame(width: 72, height: 72)
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 32, weight: .semibold))
                        .foregroundStyle(Color.beansAmber)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("本地歌曲")
                        .font(BeansFont.appFont(19, .bold))
                        .foregroundStyle(Color.beansLabel)
                    Text(downloads.items.isEmpty
                         ? "持久化离线保存，断网也可随时播放"
                         : "\(downloads.items.count) 首已下载 · \(downloads.formattedTotalSize)")
                        .font(BeansFont.appFont(12.5))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer(minLength: 0)
            }

            if !displayedSongs.isEmpty {
                HStack(spacing: 10) {
                    GlassButton(title: "播放全部", systemName: "play.fill", prominent: true) {
                        player.play(songs: displayedSongs, startAt: 0)
                    }
                    GlassButton(title: "随机播放", systemName: "shuffle") {
                        player.play(songs: displayedSongs.shuffled(), startAt: 0)
                    }
                }
            }

            if !downloads.items.isEmpty {
                HStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.beansComment)
                        TextField("搜索已下载歌曲", text: $searchText)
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
            }
        }
        .padding(14)
        .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 24, style: .continuous)) }
    }

    private func downloadedRow(_ item: DownloadedSong, index: Int) -> some View {
        let isCurrent = player.currentSong.map { item.song.matches($0) } ?? false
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
                player.play(songs: displayedSongs, startAt: index)
            }

            Button {
                exportToFiles(item)
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.beansComment)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 16, style: .continuous)) }
    }

    private func scrollToCurrentSong(with proxy: ScrollViewProxy) {
        guard let current = player.currentSong else { return }
        BeansHaptics.tap()
        if let target = filteredItems.first(where: { $0.song.matches(current) }) {
            withAnimation(.easeInOut(duration: 0.3)) {
                proxy.scrollTo(target.id, anchor: .center)
            }
            return
        }
        guard let target = downloads.items.first(where: { $0.song.matches(current) }) else { return }
        // 当前播放歌曲被本地搜索过滤时，清空搜索后再定位。
        searchText = ""
        searchFocused = false
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.3)) {
                proxy.scrollTo(target.id, anchor: .center)
            }
        }
    }

    private func exportToFiles(_ item: DownloadedSong) {
        BeansHaptics.tap()
        Task {
            let copy = await downloads.makeExportCopyAsync(for: item)
            await MainActor.run {
                guard let copy else {
                    ToastCenter.shared.show("导出失败：本地文件读取或复制失败")
                    return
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
