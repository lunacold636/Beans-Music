import SwiftUI
import UIKit

struct PlayerView: View {
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var favorites: FavoritesStore
    @Environment(\.colorScheme) private var colorScheme
    @Binding var isPresented: Bool

    @State private var lyrics: [LyricLine] = []
    @State private var showLyrics = false
    @AppStorage("beans.player.lastLyricsPage") private var lastLyricsPage = false
    @State private var showQueue = false
    @State private var showSleepTimer = false
    @State private var showComments = false
    @State private var shareFile: ShareFileItem?
    @State private var sharedFileURL: URL?
    @State private var showAddToLocalPlaylist = false
    @State private var showPlayerSettings = false
    @State private var showArtistHome = false
    @State private var pickedArtistName = ""
    @State private var showArtistPicker = false
    @State private var selectedAlbum: Album?
    @State private var favoriteInFlight = false

    @AppStorage("beans.playerLayoutMode") private var layoutMode = false
    @ObservedObject private var appleLayout = AppleMusicLayoutStore.shared
    @State private var appleLayoutPart: AppleMusicLayoutPart = .cover
    @AppStorage("beans.appleMusic.showVolume") private var appleShowVolume = false
    @AppStorage("beans.appleMusic.primaryHex") private var applePrimaryHex = ""
    @AppStorage("beans.appleMusic.secondaryHex") private var appleSecondaryHex = ""
    @AppStorage("beans.appleMusic.accentHex") private var appleAccentHex = ""
    @AppStorage("beans.appleMusic.volumeHex") private var appleVolumeHex = ""
    @AppStorage("beans.appleMusic.syncWallpaper") private var appleSyncWallpaper = false
    @AppStorage("beans.appleMusic.wallpaperBlur") private var appleWallpaperBlur = 14.0
    @AppStorage("beans.appleMusic.showLyricPreview") private var appleShowLyricPreview = true

    private var song: Song? { player.currentSong }

    private var palette: CoverPalette {
        CoverPalette.fallback(colorScheme: colorScheme)
    }

    private func openPlayerSettings() {
        withAnimation(.spring(response: 0.42, dampingFraction: 0.86, blendDuration: 0.08)) {
            showPlayerSettings = true
        }
    }

    private func closePlayerSettings() {
        withAnimation(.easeOut(duration: 0.24)) {
            showPlayerSettings = false
        }
    }

    var body: some View {
        let _ = theme.accent
        Group {
            if showPlayerSettings {
                Color.clear.ignoresSafeArea()
            } else {
                ZStack {
                    ReferencePlaybackView(
                        song: song,
                        lyrics: lyrics,
                        showLyrics: $showLyrics,
                        onClose: {
                            closePlayer()
                        },
                        onFavorite: {
                            guard let song, !favoriteInFlight else { return }
                            let targetLiked = !favorites.isLiked(song)
                            favoriteInFlight = true
                            Task {
                                defer { favoriteInFlight = false }
                                let ok = await favorites.setLiked(song, liked: targetLiked)
                                if ok {
                                    BeansHaptics.select()
                                    if QQMusicAuth.shared.isLoggedIn {
                                        ToastCenter.shared.show(targetLiked ? "已添加到 QQ 音乐「我的喜欢」" : "已从「我的喜欢」取消喜欢")
                                    } else {
                                        ToastCenter.shared.show(targetLiked ? "已添加到本地「我的喜欢」" : "已取消喜欢")
                                    }
                                } else {
                                    ToastCenter.shared.show("同步到 QQ 音乐「我的喜欢」失败，请检查登录状态")
                                }
                            }
                        },
                        onQueue: {
                            showQueue = true
                        },
                        onComments: {
                            if song != nil { showComments = true }
                        },
                        onSleepTimer: {
                            showSleepTimer = true
                        },
                        onAddToLocalPlaylist: {
                            showAddToLocalPlaylist = true
                        },
                        onDownloadQuality: { quality in
                            Task { await downloadCurrent(quality) }
                        },
                        onDeleteDownloaded: { record in
                            DownloadedSongsStore.shared.delete(record)
                            BeansHaptics.tap()
                            ToastCenter.shared.show("已删除本地文件")
                        },
                        onViewArtist: {
                            openArtistAction()
                        },
                        onViewAlbum: {
                            openAlbumAction()
                        },
                        onPlayerSettings: {
                            openPlayerSettings()
                        }
                    )

                    if layoutMode {
                        appleMusicLayoutToolbar
                            .contentShape(Rectangle())
                            .frame(maxWidth: .infinity)
                            .frame(maxHeight: .infinity, alignment: .top)
                            .padding(.top, 54)
                            .transition(.opacity)
                            .zIndex(60)
                    }
                }
            }
        }
        .task(id: song?.identityKey) {
            await loadLyrics()
        }
        .onAppear {
            showLyrics = lastLyricsPage
        }
        .onChange(of: showLyrics) { newValue in
            lastLyricsPage = newValue
        }
        .sheet(isPresented: $showQueue) {
            QueueView()
                .environmentObject(player)
                .environmentObject(theme)
        }
        .sheet(isPresented: $showSleepTimer) { SleepTimerSheet().environmentObject(player) }
        .sheet(isPresented: $showComments) {
            if let song {
                CommentsSheet(song: song)
            }
        }
        .overlay {
            if showPlayerSettings {
                PlayerSettingsSheet(onDismiss: closePlayerSettings)
                    .environmentObject(theme)
                    .environmentObject(player)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea()
                    .transition(
                        .asymmetric(
                            insertion: .move(edge: .bottom).combined(with: .opacity),
                            removal: .move(edge: .bottom).combined(with: .opacity)
                        )
                    )
                    .zIndex(100)
            }
        }
        .sheet(item: $shareFile, onDismiss: cleanupSharedFile) { item in
            ShareSheet(items: [item.url])
        }
        .sheet(isPresented: $showAddToLocalPlaylist) {
            if let song {
                AddToLocalPlaylistSheet(song: song)
            }
        }
        .sheet(isPresented: $showArtistHome) {
            if !pickedArtistName.isEmpty {
                ArtistHomeSheet(artistName: pickedArtistName, artistSource: .qq)
                    .environmentObject(player)
            }
        }
        .sheet(isPresented: $showArtistPicker) {
            ArtistPickerSheet(artists: artistNames) { name in
                pickedArtistName = name
                showArtistPicker = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    showArtistHome = true
                }
            }
            .environmentObject(theme)
        }
        .sheet(item: $selectedAlbum) { album in
            AlbumDetailView(album: album)
                .environmentObject(player)
                .environmentObject(theme)
        }
        .overlay(alignment: .bottom) {
            ToastView(center: ToastCenter.shared)
        }
    }

    // MARK: - 实时布局工具栏

    private var appleMusicLayoutToolbar: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Apple Music 实时布局")
                    .font(BeansFont.appFont(15, .bold))
                Spacer()
                Button {
                    BeansHaptics.select()
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { layoutMode = false }
                } label: {
                    Text("完成")
                        .font(BeansFont.appFont(13, .semibold))
                        .foregroundStyle(Color.beansAmber)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background { BeansSurface(shape: Capsule()) }
                }
                .buttonStyle(.plain)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(AppleMusicLayoutPart.allCases) { part in
                        appleLayoutChip(part.rawValue, isSelected: appleLayoutPart == part) {
                            appleLayoutPart = part
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 10) {
                    appleMusicLayoutSliders
                    appleMusicAppearanceControls
                    HStack(spacing: 10) {
                        Button {
                            resetAppleMusicCurrentLayoutPart()
                            BeansHaptics.success()
                        } label: {
                            Label("恢复当前", systemImage: "arrow.counterclockwise")
                                .font(BeansFont.appFont(13, .medium))
                                .foregroundStyle(Color.beansAmber)
                        }
                        .buttonStyle(.plain)
                        Spacer()
                        Button {
                            resetAppleMusicSettings()
                            BeansHaptics.success()
                        } label: {
                            Label("恢复全部", systemImage: "arrow.counterclockwise.circle")
                                .font(BeansFont.appFont(13, .medium))
                                .foregroundStyle(Color.beansAmber)
                        }
                        .buttonStyle(.plain)
                    }
                    Text("X / Y / 大小和外观会立即同步到当前播放页")
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(palette.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxHeight: 430)
        }
        .padding(14)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .padding(.horizontal, 12)
    }

    private func appleLayoutChip(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            BeansHaptics.select()
            action()
        } label: {
            Text(LocalizedStringKey(title))
                .font(BeansFont.appFont(12, .semibold))
                .foregroundStyle(isSelected ? Color.white : palette.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background {
                    Capsule().fill(isSelected ? Color.beansAmber : Color.beansGlassFill)
                }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var appleMusicLayoutSliders: some View {
        VStack(spacing: 6) {
            layoutSlider("X", value: appleMusicEntryBinding.x, range: -180...180)
            layoutSlider("Y", value: appleMusicEntryBinding.y, range: -240...240)
            layoutSlider("大小", value: appleMusicEntryBinding.scale, range: 0.3...1.5, step: 0.05, format: "%.2f")
        }
    }

    private var appleMusicEntryBinding: Binding<PlayerLayoutEntry> {
        Binding(
            get: { appleLayout.entry(for: appleLayoutPart) },
            set: { appleLayout.set($0, for: appleLayoutPart) }
        )
    }

    private func resetAppleMusicCurrentLayoutPart() {
        appleLayout.reset(appleLayoutPart)
    }

    private var applePrimaryColorBinding: Binding<Color> {
        Binding(
            get: {
                if applePrimaryHex.hasPrefix("#"), let color = Color(hex: applePrimaryHex) { return color }
                return .white
            },
            set: { applePrimaryHex = "#" + UIColor($0).hexString }
        )
    }

    private var appleSecondaryColorBinding: Binding<Color> {
        Binding(
            get: {
                if appleSecondaryHex.hasPrefix("#"), let color = Color(hex: appleSecondaryHex) { return color }
                return Color.beansComment
            },
            set: { appleSecondaryHex = "#" + UIColor($0).hexString }
        )
    }

    private var appleAccentColorBinding: Binding<Color> {
        Binding(
            get: {
                if appleAccentHex.hasPrefix("#"), let color = Color(hex: appleAccentHex) { return color }
                return Color(red: 1.0, green: 0.28, blue: 0.36)
            },
            set: { appleAccentHex = "#" + UIColor($0).hexString }
        )
    }

    private var appleVolumeColorBinding: Binding<Color> {
        Binding(
            get: {
                if appleVolumeHex.hasPrefix("#"), let color = Color(hex: appleVolumeHex) { return color }
                return applePrimaryColorBinding.wrappedValue
            },
            set: { appleVolumeHex = "#" + UIColor($0).hexString }
        )
    }

    private var appleMusicAppearanceControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("播放页外观")
                .font(BeansFont.appFont(12, .semibold))
                .foregroundStyle(Color.beansLabel)
                .frame(maxWidth: .infinity, alignment: .leading)

            Toggle("显示音量条", isOn: $appleShowVolume)
                .font(BeansFont.appFont(12))
                .tint(Color.beansAmber)
            Toggle("同步主页壁纸", isOn: $appleSyncWallpaper)
                .font(BeansFont.appFont(12))
                .tint(Color.beansAmber)
            if appleSyncWallpaper {
                HStack(spacing: 8) {
                    Text("壁纸模糊")
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(palette.secondary)
                        .frame(width: 58, alignment: .leading)
                    Slider(value: $appleWallpaperBlur, in: 0...32, step: 1)
                        .tint(Color.beansAmber)
                    Text("\(Int(appleWallpaperBlur))")
                        .font(BeansFont.appFont(11, .semibold, .monospaced))
                        .foregroundStyle(Color.beansAmber)
                        .frame(width: 28, alignment: .trailing)
                }
            }
            ColorPicker("主图标与当前歌词", selection: applePrimaryColorBinding, supportsOpacity: false)
                .font(BeansFont.appFont(12))
            ColorPicker("次级文字与时间", selection: appleSecondaryColorBinding, supportsOpacity: false)
                .font(BeansFont.appFont(12))
            ColorPicker("高亮颜色", selection: appleAccentColorBinding, supportsOpacity: false)
                .font(BeansFont.appFont(12))
            ColorPicker("音量条颜色", selection: appleVolumeColorBinding, supportsOpacity: false)
                .font(BeansFont.appFont(12))
        }
        .padding(10)
        .background(Color.black.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func resetAppleMusicSettings() {
        appleLayout.resetAll()
        applePrimaryHex = ""
        appleSecondaryHex = ""
        appleAccentHex = ""
        appleVolumeHex = ""
        appleShowVolume = false
        appleShowLyricPreview = true
        appleSyncWallpaper = false
        appleWallpaperBlur = 14
    }

    private func layoutSlider(_ title: String, value: Binding<CGFloat>, range: ClosedRange<CGFloat>, step: CGFloat = 1, format: String = "%.0f") -> some View {
        HStack(spacing: 10) {
            Text(LocalizedStringKey(title))
                .font(BeansFont.appFont(12, .medium))
                .foregroundStyle(palette.secondary)
                .frame(width: 56, alignment: .leading)
            Slider(value: value, in: range, step: step)
                .tint(Color.beansAmber)
                .transaction { transaction in transaction.animation = nil }
            Text(String(format: format, value.wrappedValue))
                .font(BeansFont.appFont(11, .regular, .monospaced))
                .foregroundStyle(palette.secondary)
                .frame(width: 34, alignment: .trailing)
        }
    }

    // MARK: - 下载

    private func downloadCurrent(_ quality: DownloadQuality) async {
        guard let song else { return }
        guard !DownloadManager.shared.isDownloading(song) else {
            ToastCenter.shared.show("正在下载：\(song.name)")
            return
        }
        UserDefaults.standard.set(quality.rawValue, forKey: BeansAudioQuality.downloadStorageKey)
        BeansHaptics.medium()
        ToastCenter.shared.show("开始下载：\(song.name)（\(quality.displayName)）")
        let result = await DownloadManager.shared.download(song: song, quality: quality)
        switch result {
        case .success(let downloadResult):
            BeansHaptics.success()
            if downloadResult.downgraded {
                ToastCenter.shared.show("已保存到「本地歌曲」（降级为 \(downloadResult.actualQuality.displayName)）", duration: 3)
            } else {
                ToastCenter.shared.show("已保存到「本地歌曲」（\(downloadResult.actualQuality.displayName)）", duration: 2.5)
            }
            BeansLogger.shared.log(
                "下载完成并持久化到本地歌曲：\(song.name)（请求=\(downloadResult.requestedQuality.rawValue) 实际=\(downloadResult.actualQuality.rawValue)\(downloadResult.downgraded ? "，已自动降级" : "")）",
                level: .info
            )
        case .failure(let error):
            BeansLogger.shared.log("下载失败：\(song.name) - \(error.localizedDescription)", level: .error)
            ToastCenter.shared.show("下载失败：\(error.localizedDescription)", duration: 3)
        }
    }

    private func cleanupSharedFile() {
        if let url = sharedFileURL {
            try? FileManager.default.removeItem(at: url)
        }
        sharedFileURL = nil
        shareFile = nil
    }

    // MARK: - 动作 & 歌词

    private var artistNames: [String] {
        guard let artists = song?.artists else { return [] }
        let normalized = artists
            .replacingOccurrences(of: " / ", with: "/")
            .replacingOccurrences(of: "、", with: "/")
            .replacingOccurrences(of: "，", with: "/")
            .replacingOccurrences(of: ", ", with: "/")
        var seen = Set<String>()
        return normalized
            .split(separator: "/")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private func openArtistAction() {
        let names = artistNames
        guard !names.isEmpty else {
            ToastCenter.shared.show("当前歌曲暂无歌手信息")
            return
        }
        if names.count == 1 {
            pickedArtistName = names[0]
            showArtistHome = true
        } else {
            showArtistPicker = true
        }
    }

    private func openAlbumAction() {
        guard let song else { return }
        if let mid = song.qqAlbumMid, !mid.isEmpty {
            let albumName = song.album.trimmingCharacters(in: .whitespacesAndNewlines)
            selectedAlbum = Album(
                id: mid,
                name: albumName.isEmpty ? song.name : albumName,
                artistName: song.artists,
                coverURL: song.coverURL,
                source: .qq
            )
            return
        }
        Task {
            if let resolved = await QQMusicAPI.shared.resolveAlbum(for: song) {
                await MainActor.run {
                    selectedAlbum = resolved
                }
            } else {
                await MainActor.run {
                    ToastCenter.shared.show("当前歌曲暂无专辑信息")
                }
            }
        }
    }

    private func closePlayer() {
        isPresented = false
    }

    private func loadLyrics() async {
        lyrics = []
        guard let song else { return }
        let identity = song.identityKey
        func apply(_ parsed: [LyricLine]) {
            guard self.song?.identityKey == identity else { return }
            self.lyrics = parsed
        }
        if let mid = song.qqMid,
           let result = try? await QQMusicAPI.shared.lyricWithTranslation(songmid: mid) {
            apply(LyricParser.parse(result.lyric, translationRaw: result.translation))
        }
    }
}

private struct ArtistPickerSheet: View {
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss
    let artists: [String]
    let onSelect: (String) -> Void

    var body: some View {
        BeansNavigationStack {
            ZStack {
                GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(artists, id: \.self) { name in
                            Button {
                                BeansHaptics.tap()
                                onSelect(name)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "person.circle.fill")
                                        .font(.system(size: 22))
                                        .foregroundStyle(Color.beansAmber)
                                    Text(name)
                                        .font(BeansFont.appFont(16, .medium))
                                        .foregroundStyle(Color.beansLabel)
                                        .lineLimit(1)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(Color.beansComment.opacity(0.6))
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 14)
                                .background {
                                    BeansGlass(shape: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(GlassPressButtonStyle(scale: 0.98))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
            .navigationTitle("选择歌手")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .modifier(BeansSheetModifier(detents: [.height(min(CGFloat(120 + artists.count * 64), 380))], dragIndicator: true))
    }
}

// MARK: - 播放器设置（仅保留对当前播放页生效的真实设置项）

struct PlayerSettingsSheet: View {
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var player: PlayerManager
    @Environment(\.dismiss) private var dismiss
    private let onDismiss: (() -> Void)?

    @AppStorage("beans.playback.autoSkipOnFailure") private var autoSkipOnFailure = true
    @AppStorage("beans.audio.mixothers.v1") private var mixesWithOthers = false
    @AppStorage("beans.lyricTranslation") private var lyricTranslation = true
    @AppStorage("beans.appleMusic.showLyricPreview") private var showLyricPreview = true
    @AppStorage("beans.lyricOffset") private var lyricOffset = 0.0
    @AppStorage("beans.appleMusic.showVolume") private var showVolume = false
    @AppStorage("beans.appleMusic.syncWallpaper") private var syncWallpaper = false
    @AppStorage("beans.appleMusic.wallpaperBlur") private var wallpaperBlur = 14.0
    @AppStorage("beans.playerLayoutMode") private var layoutMode = false

    private let rateOptions: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    init(onDismiss: (() -> Void)? = nil) {
        self.onDismiss = onDismiss
    }

    private func closeSheet() {
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }

    private var lyricOffsetText: String {
        if abs(lyricOffset) < 0.05 { return "0.0s" }
        return String(format: "%+.1fs", lyricOffset)
    }

    var body: some View {
        let _ = theme.accent
        BeansNavigationStack {
            ZStack {
                GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
                ScrollView {
                    VStack(spacing: 16) {
                        playbackCard
                        lyricsCard
                        appearanceCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 36)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
                .beansScrollIndicatorsHidden()
            }
            .navigationTitle("播放器设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        BeansHaptics.tap()
                        closeSheet()
                    }
                }
            }
        }
    }

    private var playbackCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("播放控制")
                .font(BeansFont.appFont(13, .semibold))
                .foregroundStyle(Color.beansComment)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("播放倍速")
                        .font(BeansFont.appFont(15))
                        .foregroundStyle(Color.beansLabel)
                    Spacer()
                    Text(String(format: "%.2gx", player.rate))
                        .font(BeansFont.appFont(13, .semibold, .monospaced))
                        .foregroundStyle(Color.beansAmber)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(rateOptions, id: \.self) { option in
                            let selected = abs(player.rate - option) < 0.01
                            Button {
                                player.setRate(option)
                                BeansHaptics.select()
                            } label: {
                                Text(String(format: "%.2gx", option))
                                    .font(BeansFont.appFont(12, selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? Color.beansAmber : Color.beansLabel)
                                    .padding(.horizontal, 12)
                                    .frame(height: 30)
                                    .background {
                                        Capsule()
                                            .fill(selected ? Color.beansAmber.opacity(0.14) : Color.beansLabel.opacity(0.055))
                                    }
                                    .overlay {
                                        Capsule()
                                            .strokeBorder(selected ? Color.beansAmber.opacity(0.42) : Color.beansLabel.opacity(0.08), lineWidth: 0.8)
                                    }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Divider().overlay(Color.beansComment.opacity(0.15))

            Toggle("播放失败自动切下一首", isOn: $autoSkipOnFailure)
                .font(BeansFont.appFont(15))
                .tint(Color.beansAmber)

            Toggle("与其他音频同时播放", isOn: $mixesWithOthers)
                .font(BeansFont.appFont(15))
                .tint(Color.beansAmber)
                .onChange(of: mixesWithOthers) { value in
                    PlayerManager.applyAudioMixPreference(value)
                }
        }
        .padding(16)
        .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous)) }
    }

    private var lyricsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("歌词")
                .font(BeansFont.appFont(13, .semibold))
                .foregroundStyle(Color.beansComment)

            Toggle("显示歌词翻译", isOn: $lyricTranslation)
                .font(BeansFont.appFont(15))
                .tint(Color.beansAmber)

            Toggle("封面页显示歌词预览", isOn: $showLyricPreview)
                .font(BeansFont.appFont(15))
                .tint(Color.beansAmber)

            Divider().overlay(Color.beansComment.opacity(0.15))

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("歌词时间偏移")
                        .font(BeansFont.appFont(15))
                        .foregroundStyle(Color.beansLabel)
                    Spacer()
                    Text(lyricOffsetText)
                        .font(BeansFont.appFont(13, .semibold, .monospaced))
                        .foregroundStyle(Color.beansAmber)
                    if abs(lyricOffset) >= 0.05 {
                        Button("重置") {
                            lyricOffset = 0
                            BeansHaptics.select()
                        }
                        .font(BeansFont.appFont(12, .medium))
                        .foregroundStyle(Color.beansAmber)
                        .buttonStyle(.plain)
                    }
                }
                Slider(value: $lyricOffset, in: -5.0...5.0, step: 0.1)
                    .tint(Color.beansAmber)
                Text("正数提前，负数延后，用于微调不同步歌词")
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(Color.beansComment)
            }
        }
        .padding(16)
        .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous)) }
    }

    private var appearanceCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("播放页外观")
                .font(BeansFont.appFont(13, .semibold))
                .foregroundStyle(Color.beansComment)

            Toggle("显示音量条", isOn: $showVolume)
                .font(BeansFont.appFont(15))
                .tint(Color.beansAmber)

            Toggle("同步主页壁纸背景", isOn: $syncWallpaper)
                .font(BeansFont.appFont(15))
                .tint(Color.beansAmber)

            if syncWallpaper {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("背景模糊度")
                            .font(BeansFont.appFont(14))
                            .foregroundStyle(Color.beansLabel)
                        Spacer()
                        Text("\(Int(wallpaperBlur))")
                            .font(BeansFont.appFont(12, .semibold, .monospaced))
                            .foregroundStyle(Color.beansAmber)
                    }
                    Slider(value: $wallpaperBlur, in: 0...32, step: 1)
                        .tint(Color.beansAmber)
                }
            }

            Divider().overlay(Color.beansComment.opacity(0.15))

            Button {
                BeansHaptics.select()
                layoutMode = true
                closeSheet()
            } label: {
                HStack {
                    Label("实时调整播放页布局与配色", systemImage: "slider.horizontal.below.rectangle")
                        .font(BeansFont.appFont(15, .medium))
                        .foregroundStyle(Color.beansAmber)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.beansComment.opacity(0.6))
                }
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous)) }
    }
}

// MARK: - 下载文件分享（Identifiable 包装，供 sheet(item:) 使用）

struct ShareFileItem: Identifiable {
    let id = UUID()
    let url: URL
}

// MARK: - 原生系统分享面板（UIActivityViewController 封装，直接调系统自带分享）

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        // iPad 弹出需要 popover 锚点，否则会崩溃
        if let popover = controller.popoverPresentationController {
            popover.sourceView = controller.view
            popover.permittedArrowDirections = []
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

