import SwiftUI

/// 「本地歌曲」页面：整合持久化已下载歌曲（断网可播、可导出到系统文件）与本机歌单。
struct LocalSongsView: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var theme: ThemeStore
    @ObservedObject private var downloads = DownloadedSongsStore.shared
    @ObservedObject private var localStore = LocalLibraryStore.shared

    @State private var searchText = ""
    @State private var exportItem: ShareFileItem?
    @State private var exportTempURL: URL?
    @State private var showCreatePlaylist = false
    @State private var newPlaylistName = ""
    @State private var selectedLocalPlaylist: LocalPlaylist?
    @State private var showClearAllConfirm = false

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

    var body: some View {
        let _ = theme.accent
        ZStack {
            GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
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
                                    Button {
                                        player.play(songs: displayedSongs, startAt: index)
                                    } label: {
                                        Label("立即播放", systemImage: "play.fill")
                                    }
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

                if !localStore.playlists.isEmpty {
                    Section {
                        ForEach(localStore.playlists) { playlist in
                            Button {
                                selectedLocalPlaylist = playlist
                            } label: {
                                HStack(spacing: 12) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(Color.beansAmber.opacity(0.16))
                                            .frame(width: 46, height: 46)
                                        Image(systemName: "music.note.list")
                                            .font(.system(size: 18, weight: .semibold))
                                            .foregroundStyle(Color.beansAmber)
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(playlist.name)
                                            .font(BeansFont.appFont(15, .medium))
                                            .foregroundStyle(Color.beansLabel)
                                            .lineLimit(1)
                                        Text(beansLocalSongCountText(playlist.songs.count))
                                            .font(BeansFont.appFont(12))
                                            .foregroundStyle(Color.beansComment)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(Color.beansComment.opacity(0.6))
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 16, style: .continuous)) }
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    localStore.deletePlaylist(id: playlist.id)
                                    ToastCenter.shared.show("已删除本地歌单")
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                            .listRowInsets(EdgeInsets(top: 3, leading: 16, bottom: 3, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                        }
                    } header: {
                        HStack {
                            Text("本地歌单 · \(localStore.playlists.count) 个")
                                .font(BeansFont.appFont(13, .semibold))
                                .foregroundStyle(Color.beansComment)
                            Spacer()
                            Button {
                                newPlaylistName = ""
                                showCreatePlaylist = true
                            } label: {
                                Label("新建", systemImage: "plus")
                                    .font(BeansFont.appFont(12, .semibold))
                                    .foregroundStyle(Color.beansAmber)
                            }
                            .buttonStyle(.plain)
                        }
                        .textCase(nil)
                    }
                }
            }
            .beansScrollContentBackgroundHidden()
            .listStyle(.plain)
        }
        .navigationTitle("本地歌曲")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        newPlaylistName = ""
                        showCreatePlaylist = true
                    } label: {
                        Label("新建本地歌单", systemImage: "folder.badge.plus")
                    }
                    if !downloads.items.isEmpty {
                        Button(role: .destructive) {
                            showClearAllConfirm = true
                        } label: {
                            Label("清空全部已下载", systemImage: "trash")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(Color.beansAmber)
                }
            }
        }
        .alert("新建本地歌单", isPresented: $showCreatePlaylist) {
            TextField("歌单名称", text: $newPlaylistName)
            Button("创建") {
                let trimmed = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                localStore.createPlaylist(name: trimmed)
                ToastCenter.shared.show("已创建本地歌单「\(trimmed)」")
            }
            Button("取消", role: .cancel) {}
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
        .sheet(item: $selectedLocalPlaylist) { playlist in
            LocalPlaylistDetailSheet(playlistID: playlist.id)
                .environmentObject(player)
                .environmentObject(theme)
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
                        player.play(songs: displayedSongs, startAt: Int.random(in: 0..<displayedSongs.count))
                    }
                }
            }

            if !downloads.items.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.beansComment)
                    TextField("搜索已下载歌曲", text: $searchText)
                        .font(BeansFont.appFont(14))
                        .autocorrectionDisabled()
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
            }
        }
        .padding(14)
        .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 24, style: .continuous)) }
    }

    private func downloadedRow(_ item: DownloadedSong, index: Int) -> some View {
        let isCurrent = player.currentSong?.identityKey == item.song.identityKey
        return Button {
            BeansHaptics.tap()
            player.play(songs: displayedSongs, startAt: index)
        } label: {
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
                Button {
                    exportToFiles(item)
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.beansComment)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 16, style: .continuous)) }
        }
        .buttonStyle(.plain)
    }

    private func exportToFiles(_ item: DownloadedSong) {
        BeansHaptics.tap()
        guard let copy = downloads.makeExportCopy(for: item) else {
            ToastCenter.shared.show("导出失败：本地文件不存在")
            return
        }
        exportTempURL = copy
        exportItem = ShareFileItem(url: copy)
    }

    private func cleanupExportTempFile() {
        if let url = exportTempURL {
            try? FileManager.default.removeItem(at: url)
        }
        exportTempURL = nil
    }
}
