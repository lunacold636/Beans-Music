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
    @State private var showDownloadPicker = false
    @State private var shareFile: ShareFileItem?
    @State private var sharedFileURL: URL?
    @State private var showAddToLocalPlaylist = false
    @State private var showPlayerSettings = false
    @State private var showArtistHome = false
    @State private var pickedArtistName = ""
    @State private var showArtistPicker = false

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

    private var downloadQualityOptions: [DownloadQuality] {
        DownloadQuality.allCases
    }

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
                            guard let song else { return }
                            Task {
                                let ok = await favorites.toggle(song)
                                if ok { BeansHaptics.select() }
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
                        onDownload: {
                            showDownloadPicker = true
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
        .confirmationDialog("选择歌手", isPresented: $showArtistPicker, titleVisibility: .visible) {
            ForEach(Array(artistNames.enumerated()), id: \.offset) { _, name in
                Button(name) {
                    pickedArtistName = name
                    BeansHaptics.tap()
                    showArtistHome = true
                }
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("下载《\(song?.name ?? "当前歌曲")》", isPresented: $showDownloadPicker, titleVisibility: .visible) {
            ForEach(downloadQualityOptions) { quality in
                Button(quality.displayName) {
                    Task { await downloadCurrent(quality) }
                }
            }
            Button("取消", role: .cancel) {}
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
        UserDefaults.standard.set(quality.rawValue, forKey: BeansAudioQuality.downloadStorageKey)
        BeansHaptics.medium()
        ToastCenter.shared.show("开始下载：\(song.name)（\(quality.displayName)）")
        let result = await DownloadManager.shared.download(song: song, quality: quality)
        switch result {
        case .success(let downloadResult):
            if downloadResult.downgraded {
                ToastCenter.shared.show("目标音质不可用，已降级为 \(downloadResult.actualQuality.displayName)", duration: 3)
            } else {
                ToastCenter.shared.show("下载完成：\(downloadResult.actualQuality.displayName)", duration: 2)
            }
            BeansLogger.shared.log(
                "下载完成，弹出分享：\(song.name)（请求=\(downloadResult.requestedQuality.rawValue) 实际=\(downloadResult.actualQuality.rawValue)\(downloadResult.downgraded ? "，已自动降级" : "")）",
                level: .info
            )
            sharedFileURL = downloadResult.url
            shareFile = ShareFileItem(url: downloadResult.url)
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
        return artists
            .replacingOccurrences(of: " / ", with: "/")
            .split(separator: "/")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).description }
            .filter { !$0.isEmpty }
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

// MARK: - 歌词渐变预设（一键组合：渐变起止色 + 发光强度）

struct LyricPreset {
    let name: String
    let start: String
    let end: String
    let glow: Int

    static let all: [LyricPreset] = [
        LyricPreset(name: "晨曦金", start: "#FFD08A", end: "#FF7A3D", glow: 2),
        LyricPreset(name: "冰蓝极光", start: "#8FD8FF", end: "#5B6BFF", glow: 2),
        LyricPreset(name: "霓虹紫", start: "#E8A2FF", end: "#8A2BE2", glow: 3),
        LyricPreset(name: "草莓奶昔", start: "#FF9AB5", end: "#FF5E8A", glow: 1),
        LyricPreset(name: "鎏金夜曲", start: "#F5D98B", end: "#C9A227", glow: 2),
        LyricPreset(name: "薄荷气泡", start: "#A8F0D4", end: "#2BC48D", glow: 2),
    ]
}

// MARK: - 播放器设置（更多菜单 → 播放器设置：进度条样式 / 背景光晕 / 歌词字号 / 颜色色盘）

struct PlayerSettingsSheet: View {
    @EnvironmentObject private var theme: ThemeStore
    private let onDismiss: (() -> Void)?
    @AppStorage("beans.playerBreath") private var breath = 0.6
    @AppStorage("beans.playerDustMode") private var playerDustModeRaw = BeansPlayerDustMode.off.rawValue
    @AppStorage("beans.playerDustDensity") private var playerDustDensity = 1.0
    @AppStorage("beans.playerDustSize") private var playerDustSize = 1.0
    @AppStorage("beans.playerControlsUseCoverColor") private var controlsUseCoverColor = true
    @AppStorage("beans.playerMainIconColorHex") private var playerMainIconColorHex = ""
    @AppStorage("beans.playerSecondaryIconColorHex") private var playerSecondaryIconColorHex = ""
    @AppStorage("beans.playerPrimaryButtonColorHex") private var playerPrimaryButtonColorHex = ""
    @AppStorage("beans.progressBarStyle") private var progressBarStyle = 0
    @AppStorage("beans.progressAccentHex") private var progressAccentHex = ""
    @AppStorage("beans.playback.autoSkipOnFailure") private var autoSkipOnFailure = true
    @AppStorage("beans.lyricFontSize") private var fontSize = 17
    @AppStorage("beans.lyricSpacing") private var lineSpacing = 24
    @AppStorage("beans.lyricGlow") private var glowLevel = 1
    @AppStorage("beans.lyricColor") private var currentColorRaw = "accent"
    @AppStorage("beans.lyricDimColor") private var dimColorRaw = "dim"
    @AppStorage("beans.lyricGradStart") private var gradStartRaw = ""
    @AppStorage("beans.lyricGradEnd") private var gradEndRaw = ""
    @AppStorage("beans.lyricGradMode") private var gradMode = 0
    @AppStorage("beans.lyricTranslation") private var lyricTranslation = true
    @AppStorage("beans.playerLayoutMode") private var layoutMode = false
    @AppStorage("beans.playerLayoutSelectedPart") private var layoutPartRaw = PlayerLayoutPart.progress.rawValue
    @AppStorage("beans.lyricAlignRaw") private var lyricAlignRaw = "center"
    @AppStorage("beans.lyricOffsetX") private var lyricOffsetX = 0.0
    @AppStorage("beans.lyricAnchorY") private var lyricAnchorY = 0.0
    @AppStorage("beans.deckGrabberEnabled") private var deckGrabberEnabled = true
    @AppStorage("beans.circularCover") private var circularCover = true
    @AppStorage("beans.circularCoverSpin") private var circularCoverSpin = true
    @AppStorage("beans.djVisual") private var djVisualEnabled = false
    @AppStorage("beans.djVisualIntensity") private var djVisualIntensity = 0.8
    @AppStorage("beans.lyricGlowColorRaw") private var glowColorRaw = ""
    @AppStorage("beans.swipeSwitchSong") private var swipeSwitchSong = true
    @AppStorage("beans.lyricBlurStart") private var lyricBlurStart = 1
    @AppStorage("beans.lyricBlurAmount") private var lyricBlurAmount = 1.1
    @AppStorage("beans.lyricTilt") private var lyricTilt = 0
    @AppStorage("beans.lyricTiltY") private var lyricTiltY = 0
    @AppStorage("beans.lyricOffset") private var lyricOffset = 0.0
    @AppStorage("beans.lyricBackground.image") private var lyricBackgroundImagePath = ""
    @AppStorage("beans.lyricBackground.blur") private var lyricBackgroundBlur = 12.0
    @AppStorage("beans.lyricBackground.syncCover") private var lyricBackgroundSyncCover = false
    @AppStorage("beans.audio.mixothers.v1") private var mixesWithOthers = false
    @AppStorage("beans.playerButtonStyle") private var playerButtonStyleRaw = BeansPlayerButtonStyle.glass.rawValue
    @AppStorage("beans.albumTitleColorHex") private var albumTitleColorHex = ""
    @AppStorage("beans.albumArtistColorHex") private var albumArtistColorHex = ""
    @AppStorage("beans.albumPreviewLyricColorHex") private var albumPreviewLyricColorHex = ""
    @AppStorage("beans.albumPreviewDimColorHex") private var albumPreviewDimColorHex = ""
    @AppStorage("beans.albumTextGradient") private var albumTextGradient = false
    @AppStorage("beans.albumTextGlow") private var albumTextGlow = false
    @AppStorage("beans.albumTextGlowIntensity") private var albumTextGlowIntensity = 1.0
    @AppStorage("beans.coverPlayerStyle") private var coverPlayerStyleRaw = BeansCoverPlayerStyle.appleMusic.rawValue
    @AppStorage("beans.appleMusic.showLyricPreview") private var appleShowLyricPreview = true
    @Environment(\.dismiss) private var dismiss
    @AppStorage("beans.playerSettings.playbackExpanded") private var playbackExpanded = false
    @AppStorage("beans.playerSettings.lyricDisplayExpanded") private var lyricDisplayExpanded = false
    @AppStorage("beans.playerSettings.lyricEffectExpanded") private var lyricEffectExpanded = false
    @AppStorage("beans.playerSettings.layoutExpanded") private var layoutExpanded = false
    @AppStorage("beans.playerSettings.coverExpanded") private var coverExpanded = false
    @AppStorage("beans.playerSettings.appleMusicExpanded") private var appleMusicExpanded = false
    @State private var showLyricBackgroundPicker = false

    init(onDismiss: (() -> Void)? = nil) {
        self.onDismiss = onDismiss
    }

    private var tiltYText: String {
        if lyricTiltY == 0 { return "关闭" }
        return lyricTiltY > 0 ? "右倾 \(lyricTiltY)°" : "左倾 \(-lyricTiltY)°"
    }

    /// 预设按钮：点击应用渐变起止色 + 发光强度
    private func presetButton(_ preset: LyricPreset) -> some View {
        Button {
            gradStartRaw = preset.start
            gradEndRaw = preset.end
            glowLevel = preset.glow
            gradMode = 1
            BeansHaptics.select()
        } label: {
            VStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(LinearGradient(
                        colors: [(Color(hex: preset.start) ?? Color.beansAmber), (Color(hex: preset.end) ?? Color.beansComment)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ))
                    .frame(height: 26)
                Text(preset.name)
                    .font(BeansFont.appFont(10, .medium))
                    .foregroundStyle(Color.beansLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(6)
            .frame(maxWidth: .infinity)
            .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 12, style: .continuous)) }
        }
        .buttonStyle(.plain)
    }

    /// 当前行高亮色：色盘选色写入 hex，关闭面板后依然生效
    private var currentColor: Binding<Color> {
        Binding(
            get: {
                if currentColorRaw.hasPrefix("#"), let c = Color(hex: currentColorRaw) { return c }
                return Color.beansAmber
            },
            set: { newValue in
                currentColorRaw = "#" + UIColor(newValue).hexString
                gradMode = 1
            }
        )
    }

    /// 未播放歌词颜色：同上
    private var dimColor: Binding<Color> {
        Binding(
            get: {
                if dimColorRaw.hasPrefix("#"), let c = Color(hex: dimColorRaw) { return c }
                return Color.beansComment
            },
            set: { newValue in
                dimColorRaw = "#" + UIColor(newValue).hexString
                gradMode = 1
            }
        )
    }

    /// 歌词发光颜色：留空时跟随当前行颜色 / 封面取色
    private var glowColor: Binding<Color> {
        Binding(
            get: {
                if glowColorRaw.hasPrefix("#"), let c = Color(hex: glowColorRaw) { return c }
                return Color.beansAmber
            },
            set: { newValue in
                glowColorRaw = "#" + UIColor(newValue).hexString
            }
        )
    }

    /// 进度条单独颜色：留空时跟随播放控件颜色
    private var progressAccentColor: Binding<Color> {
        Binding(
            get: {
                if progressAccentHex.hasPrefix("#"), let c = Color(hex: progressAccentHex) { return c }
                return Color.beansAmber
            },
            set: { newValue in
                progressAccentHex = "#" + UIColor(newValue).hexString
            }
        )
    }

    private var playerMainIconColor: Binding<Color> {
        Binding(
            get: {
                if playerMainIconColorHex.hasPrefix("#"), let c = Color(hex: playerMainIconColorHex) { return c }
                return Color.beansLabel
            },
            set: { playerMainIconColorHex = "#" + UIColor($0).hexString }
        )
    }

    private var playerSecondaryIconColor: Binding<Color> {
        Binding(
            get: {
                if playerSecondaryIconColorHex.hasPrefix("#"), let c = Color(hex: playerSecondaryIconColorHex) { return c }
                return Color.beansComment
            },
            set: { playerSecondaryIconColorHex = "#" + UIColor($0).hexString }
        )
    }

    private var playerPrimaryButtonColor: Binding<Color> {
        Binding(
            get: {
                if playerPrimaryButtonColorHex.hasPrefix("#"), let c = Color(hex: playerPrimaryButtonColorHex) { return c }
                return Color.beansAmber
            },
            set: { playerPrimaryButtonColorHex = "#" + UIColor($0).hexString }
        )
    }

    private var albumTitleColor: Binding<Color> {
        Binding(
            get: {
                if albumTitleColorHex.hasPrefix("#"), let c = Color(hex: albumTitleColorHex) { return c }
                return Color.beansLabel
            },
            set: { albumTitleColorHex = "#" + UIColor($0).hexString }
        )
    }

    private var albumArtistColor: Binding<Color> {
        Binding(
            get: {
                if albumArtistColorHex.hasPrefix("#"), let c = Color(hex: albumArtistColorHex) { return c }
                return Color.beansComment
            },
            set: { albumArtistColorHex = "#" + UIColor($0).hexString }
        )
    }

    private var albumPreviewLyricColor: Binding<Color> {
        Binding(
            get: {
                if albumPreviewLyricColorHex.hasPrefix("#"), let c = Color(hex: albumPreviewLyricColorHex) { return c }
                return Color.beansLabel
            },
            set: { albumPreviewLyricColorHex = "#" + UIColor($0).hexString }
        )
    }

    private var albumPreviewDimColor: Binding<Color> {
        Binding(
            get: {
                if albumPreviewDimColorHex.hasPrefix("#"), let c = Color(hex: albumPreviewDimColorHex) { return c }
                return Color.beansComment
            },
            set: { albumPreviewDimColorHex = "#" + UIColor($0).hexString }
        )
    }

    private var coverPlayerStyleSelector: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("播放器风格")
                .font(BeansFont.appFont(13, .semibold))
                .foregroundStyle(Color.beansLabel)
            ForEach(BeansCoverPlayerStyle.allCases) { style in
                let selected = coverPlayerStyleRaw == style.rawValue
                Button {
                    coverPlayerStyleRaw = style.rawValue
                    BeansHaptics.select()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: style.icon)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(selected ? .white : Color.beansAmber)
                            .frame(width: 32, height: 32)
                            .background(selected ? Color.beansAmber : Color.beansAmber.opacity(0.12), in: Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(LocalizedStringKey(style.title))
                                .font(BeansFont.appFont(13, .semibold))
                                .foregroundStyle(Color.beansLabel)
                            Text(LocalizedStringKey(style.subtitle))
                                .font(BeansFont.appFont(11))
                                .foregroundStyle(Color.beansComment)
                                .lineLimit(1)
                        }
                        Spacer()
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color.beansAmber)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity)
                    .background(
                        selected ? Color.beansAmber.opacity(0.12) : Color.primary.opacity(0.035),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(selected ? Color.beansAmber.opacity(0.42) : Color.beansComment.opacity(0.10), lineWidth: 0.8)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// 渐变起始色：空值时自动用主题强调色
    private var gradStart: Binding<Color> {
        Binding(
            get: {
                if gradStartRaw.hasPrefix("#"), let c = Color(hex: gradStartRaw) { return c }
                return Color.beansAmber
            },
            set: { newValue in
                gradStartRaw = "#" + UIColor(newValue).hexString
                gradMode = 1
            }
        )
    }

    /// 渐变结束色：空值时自动用主题次色
    private var gradEnd: Binding<Color> {
        Binding(
            get: {
                if gradEndRaw.hasPrefix("#"), let c = Color(hex: gradEndRaw) { return c }
                return Color.beansComment
            },
            set: { newValue in
                gradEndRaw = "#" + UIColor(newValue).hexString
                gradMode = 1
            }
        )
    }

    var body: some View {
        let _ = theme.accent
        BeansNavigationStack {
            ScrollView {
                LazyVStack(spacing: 12) {
                    playingCard
                    appleMusicCard
                    lyricDisplayCard
                    lyricEffectCard
                    layoutCard
                    coverCard
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .background {
                GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
            }
            .navigationTitle("播放器设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        if let onDismiss {
                            onDismiss()
                        } else {
                            dismiss()
                        }
                    }
                }
            }
        }
        .fullScreenCover(isPresented: $showLyricBackgroundPicker) {
            WallpaperPhotoPicker { data in
                if let path = LyricBackgroundStore.save(data) {
                    lyricBackgroundImagePath = path
                    BeansHaptics.success()
                    ToastCenter.shared.show("歌词背景已应用")
                } else {
                    ToastCenter.shared.show("歌词背景保存失败")
                }
            }
            .ignoresSafeArea()
        }
        .onAppear {
            if let path = LyricBackgroundStore.restoreFromBackup(), lyricBackgroundImagePath != path {
                lyricBackgroundImagePath = path
            }
        }
    }

    // MARK: - 设置卡片（液态玻璃圆角分组，紧凑排版）

    /// 设置卡片容器：液态玻璃圆角卡片
    private func settingCard<Content: View>(_ title: String, isExpanded: Binding<Bool>? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if let isExpanded {
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        isExpanded.wrappedValue.toggle()
                    }
                    BeansHaptics.select()
                } label: {
                    HStack(spacing: 10) {
                        Text(LocalizedStringKey(title))
                            .font(BeansFont.appFont(13, .bold))
                            .foregroundStyle(Color.beansLabel)
                        Spacer()
                        Image(systemName: "chevron.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.beansComment)
                            .rotationEffect(.degrees(isExpanded.wrappedValue ? 0 : -90))
                            .frame(width: 24, height: 24)
                    }
                    .frame(minHeight: 38)
                    .contentShape(Rectangle())
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.98))

                if isExpanded.wrappedValue {
                    content()
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            } else {
                Text(LocalizedStringKey(title))
                    .font(BeansFont.appFont(14, .bold))
                    .foregroundStyle(Color.beansLabel)
                content()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                PlayerSettingsLiquidGlass(shape: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
    }

    /// 开关行（标题 + 可选的短说明）
    private func settingToggle(_ title: String, isOn: Binding<Bool>, caption: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle(LocalizedStringKey(title), isOn: isOn)
                .tint(Color.beansAmber)
                .font(BeansFont.appFont(14))
            if let caption {
                Text(LocalizedStringKey(caption))
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
            }
        }
    }

    /// 滑块行（标题 + 数值内联显示）
    private func settingSlider<L: View>(_ title: String, valueText: String, @ViewBuilder slider: () -> L) -> some View {
        VStack(spacing: 5) {
            HStack {
                Text(LocalizedStringKey(title))
                    .font(BeansFont.appFont(13))
                    .foregroundStyle(Color.beansLabel)
                Spacer()
                Text(beansLocalizedSettingValue(valueText))
                    .font(BeansFont.appFont(12, .semibold))
                    .foregroundStyle(Color.beansAmber)
            }
            slider()
        }
    }

    /// 播放卡片：切歌 / 进度条样式 / 背景光晕 / DJ 视觉
    private var playingCard: some View {
        settingCard("播放", isExpanded: $playbackExpanded) {
            playerButtonStyleSelector
            Divider().opacity(0.5)
            CompactSettingGroup {
                settingToggle("控件跟随封面取色", isOn: $controlsUseCoverColor,
                              caption: "关闭后使用全局主题色")
                Divider().opacity(0.35)
                ColorPicker("顶部/底部主图标颜色", selection: playerMainIconColor, supportsOpacity: false)
                    .font(BeansFont.appFont(13))
                ColorPicker("顶部/底部次级图标颜色", selection: playerSecondaryIconColor, supportsOpacity: false)
                    .font(BeansFont.appFont(13))
                ColorPicker("播放按钮强调色", selection: playerPrimaryButtonColor, supportsOpacity: false)
                    .font(BeansFont.appFont(13))
                Button {
                    playerMainIconColorHex = ""
                    playerSecondaryIconColorHex = ""
                    playerPrimaryButtonColorHex = ""
                    BeansHaptics.select()
                } label: {
                    Text("恢复播放页控件颜色默认")
                        .font(BeansFont.appFont(12, .semibold))
                        .foregroundStyle(Color.beansAmber)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color.beansAmber.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                Divider().opacity(0.35)
                settingToggle("左右滑动切歌", isOn: $swipeSwitchSong,
                              caption: "左滑下一首，右滑上一首")
                Divider().opacity(0.35)
                settingToggle("播放失败自动下一首", isOn: $autoSkipOnFailure,
                              caption: "当前歌曲解析失败或播放地址失效时，自动跳到下一首")
                Divider().opacity(0.35)
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("进度条颜色")
                            .font(BeansFont.appFont(13))
                            .foregroundStyle(Color.beansLabel)
                        Text(LocalizedStringKey(progressAccentHex.isEmpty ? "跟随播放控件" : "自定义"))
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(Color.beansComment)
                    }
                    Spacer()
                    ColorPicker("", selection: progressAccentColor)
                        .labelsHidden()
                    Button {
                        progressAccentHex = ""
                        BeansHaptics.select()
                    } label: {
                        Text("跟随")
                            .font(BeansFont.appFont(12, .semibold))
                            .foregroundStyle(Color.beansAmber)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.beansAmber.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            Divider().opacity(0.5)
            Text("进度条样式")
                .font(BeansFont.appFont(13, .semibold))
                .foregroundStyle(Color.beansLabel)
            progressStyleGrid
            Divider().opacity(0.5)
            settingSlider("背景光晕强度", valueText: "\(Int((breath * 100).rounded()))%") {
                Slider(value: $breath, in: 0...1, step: 0.05)
                    .tint(Color.beansAmber)
            }
            Divider().opacity(0.5)
            dustModeSelector
            if playerDustModeRaw == BeansPlayerDustMode.snow.rawValue {
                settingSlider("浮尘密度", valueText: String(format: "%.1fx", playerDustDensity)) {
                    Slider(value: $playerDustDensity, in: 0.4...2.6, step: 0.1)
                        .tint(Color.beansAmber)
                }
                settingSlider("浮尘大小", valueText: String(format: "%.1fx", playerDustSize)) {
                    Slider(value: $playerDustSize, in: 0.8...2.8, step: 0.1)
                        .tint(Color.beansAmber)
                }
            }
            Divider().opacity(0.5)
            CompactSettingGroup {
                settingToggle("DJ 节奏脉冲光效", isOn: $djVisualEnabled,
                              caption: "封面背后随节拍扩散光环")
                if djVisualEnabled {
                    Divider().opacity(0.35)
                    settingSlider("光效强度", valueText: "\(Int((djVisualIntensity * 100).rounded()))%") {
                        Slider(value: $djVisualIntensity, in: 0...1, step: 0.05)
                            .tint(Color.beansAmber)
                    }
                }
                Divider().opacity(0.35)
                settingToggle("与其他音频同时播放", isOn: $mixesWithOthers,
                              caption: "默认关闭以显示锁屏/灵动岛")
                    .onChange(of: mixesWithOthers) { value in
                        PlayerManager.applyAudioMixPreference(value)
                    }
            }
        }
    }

    /// 播放器按钮样式选择
    private var playerButtonStyleSelector: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("播放器按钮样式")
                        .font(BeansFont.appFont(13, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    Text("只换按钮外观，不改变播放逻辑")
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer()
                Image(systemName: "circle.grid.2x2")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.beansAmber)
                    .frame(width: 30, height: 30)
                    .background(Color.beansAmber.opacity(0.12), in: Circle())
            }
            ForEach(BeansPlayerButtonStyle.allCases) { style in
                let selected = playerButtonStyleRaw == style.rawValue
                Button {
                    playerButtonStyleRaw = style.rawValue
                    BeansHaptics.select()
                } label: {
                    HStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(selected ? Color.beansAmber : Color.primary.opacity(0.06))
                                .frame(width: 32, height: 32)
                            Image(systemName: style.previewIcon)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(selected ? Color.white : Color.beansLabel)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(LocalizedStringKey(style.title))
                                .font(BeansFont.appFont(13, .semibold))
                                .foregroundStyle(Color.beansLabel)
                            Text(LocalizedStringKey(style.subtitle))
                                .font(BeansFont.appFont(11))
                                .foregroundStyle(Color.beansComment)
                                .lineLimit(1)
                        }
                        Spacer()
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color.beansAmber)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .background(
                        selected ? Color.beansAmber.opacity(0.12) : Color.primary.opacity(0.035),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(selected ? Color.beansAmber.opacity(0.42) : Color.beansComment.opacity(0.10), lineWidth: 0.8)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var appleMusicCard: some View {
        settingCard("Apple Music 样式", isExpanded: $appleMusicExpanded) {
            Toggle("显示封面页歌词预览", isOn: $appleShowLyricPreview)
                .font(BeansFont.appFont(13, .medium))
                .tint(Color.beansAmber)
            Button {
                coverPlayerStyleRaw = BeansCoverPlayerStyle.appleMusic.rawValue
                playerButtonStyleRaw = BeansPlayerButtonStyle.appleMusic.rawValue
                layoutMode = true
                BeansHaptics.select()
                if let onDismiss {
                    onDismiss()
                } else {
                    dismiss()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "play.rectangle.on.rectangle")
                    Text("进入 Apple Music 悬浮调试")
                }
                .font(BeansFont.appFont(13, .semibold))
                .foregroundStyle(Color.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(Color.black, in: Capsule())
            }
            .buttonStyle(GlassPressButtonStyle(scale: 0.97))
            Text("Apple Music 的显示、颜色、背景和每个组件的 X / Y / 大小，请在播放页顶部的悬浮调试中调整。")
                .font(BeansFont.appFont(12))
                .foregroundStyle(Color.beansComment)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 进度条样式四宫格图标选择
    private var progressStyleGrid: some View {
        let styles: [(Int, String, String)] = [
            (0, "流光", "rays"),
            (1, "辉光", "sun.max"),
            (2, "极光", "sparkles"),
            (3, "波浪", "waveform"),
        ]
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
            ForEach(styles, id: \.0) { idx, name, icon in
                Button {
                    progressBarStyle = idx
                    BeansHaptics.select()
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: icon)
                            .font(.system(size: 15, weight: .medium))
                        Text(name)
                            .font(BeansFont.appFont(11, .medium))
                    }
                    .foregroundStyle(progressBarStyle == idx ? Color.beansAmber : Color.beansLabel)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        (progressBarStyle == idx ? Color.beansAmber.opacity(0.16) : Color.primary.opacity(0.05)),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(progressBarStyle == idx ? Color.beansAmber.opacity(0.5) : .clear, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// 歌词显示卡片：字号 / 行距 / 翻译
    private var lyricOffsetText: String {
        if lyricOffset == 0 { return "同步" }
        return lyricOffset > 0
            ? "提前 " + String(format: "%.1f", lyricOffset) + "s"
            : "延后 " + String(format: "%.1f", -lyricOffset) + "s"
    }

    private var lyricDisplayCard: some View {
        settingCard("歌词显示", isExpanded: $lyricDisplayExpanded) {
            settingSlider("歌词字号", valueText: "\(fontSize) pt") {
                Slider(
                    value: Binding(get: { Double(fontSize) }, set: { fontSize = Int($0) }),
                    in: 12...28,
                    step: 1
                )
                .tint(Color.beansAmber)
            }
            Divider().opacity(0.5)
            settingSlider("歌词行距", valueText: "\(lineSpacing) pt") {
                Slider(
                    value: Binding(get: { Double(lineSpacing) }, set: { lineSpacing = Int($0) }),
                    in: 14...40,
                    step: 1
                )
                .tint(Color.beansAmber)
            }
            Divider().opacity(0.5)
            settingSlider("歌词进度偏移", valueText: lyricOffsetText) {
                Slider(value: Binding(get: { lyricOffset }, set: { lyricOffset = Double($0) }), in: -10...10, step: 0.1)
                    .tint(Color.beansAmber)
            }
            HStack {
                Text("歌词与音频不同步时手动校正（正数提前、负数延后）")
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(Color.beansComment)
                Spacer()
                Button("重置") { lyricOffset = 0 }
                    .font(BeansFont.appFont(12, .semibold))
                    .foregroundStyle(Color.beansAmber)
                    .buttonStyle(.plain)
            }
            Divider().opacity(0.5)
            settingToggle("显示歌词翻译", isOn: $lyricTranslation,
                          caption: "当前播放歌词下方显示译文")
        }
    }

    /// 歌词效果卡片：模糊 / 发光 / 渐变预设 / 配色
    private var lyricEffectCard: some View {
        settingCard("歌词效果", isExpanded: $lyricEffectExpanded) {
            settingSlider("模糊起始距离", valueText: "\(lyricBlurStart) 行") {
                Slider(value: Binding(get: { Double(lyricBlurStart) }, set: { lyricBlurStart = Int($0) }), in: 0...4, step: 1)
                    .tint(Color.beansAmber)
            }
            settingSlider("模糊强度", valueText: lyricBlurAmount < 0.05 ? "关闭" : String(format: "%.1f", lyricBlurAmount)) {
                Slider(value: $lyricBlurAmount, in: 0...6, step: 0.1)
                    .tint(Color.beansAmber)
            }
            Divider().opacity(0.5)
            settingSlider("3D 倾斜", valueText: lyricTilt == 0 ? "关闭" : "\(lyricTilt)°") {
                Slider(value: Binding(get: { Double(lyricTilt) }, set: { lyricTilt = Int($0) }), in: 0...45, step: 1)
                    .tint(Color.beansAmber)
            }
            Divider().opacity(0.5)
            settingSlider("左右倾斜", valueText: tiltYText) {
                Slider(value: Binding(get: { Double(lyricTiltY) }, set: { lyricTiltY = Int($0) }), in: -45...45, step: 1)
                    .tint(Color.beansAmber)
            }
            Divider().opacity(0.5)
            settingSlider("歌词发光", valueText: glowName(glowLevel)) {
                Slider(
                    value: Binding(get: { Double(glowLevel) }, set: { glowLevel = Int($0) }),
                    in: 0...5,
                    step: 1
                )
                .tint(Color.beansAmber)
            }
            Divider().opacity(0.5)
            settingToggle("保持自定义配色", isOn: Binding(get: { gradMode == 1 }, set: { gradMode = $0 ? 1 : 0 }),
                          caption: "关闭时自动跟随歌曲封面取色调整")
            ColorPicker("当前行颜色", selection: currentColor, supportsOpacity: false)
                .font(BeansFont.appFont(14))
            ColorPicker("未播放行颜色", selection: dimColor, supportsOpacity: false)
                .font(BeansFont.appFont(14))
            ColorPicker("歌词发光颜色", selection: glowColor, supportsOpacity: false)
                .font(BeansFont.appFont(14))
            Divider().opacity(0.5)
            ColorPicker("渐变起始色", selection: gradStart, supportsOpacity: false)
                .font(BeansFont.appFont(14))
            ColorPicker("渐变结束色", selection: gradEnd, supportsOpacity: false)
                .font(BeansFont.appFont(14))
            Divider().opacity(0.5)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("歌词界面背景")
                        .font(BeansFont.appFont(13))
                        .foregroundStyle(Color.beansLabel)
                    Text(LocalizedStringKey(lyricBackgroundImagePath.isEmpty ? "未设置" : "已使用自定义图片"))
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer()
                Button {
                    showLyricBackgroundPicker = true
                    BeansHaptics.tap()
                } label: {
                    Text("上传")
                        .font(BeansFont.appFont(12, .semibold))
                        .foregroundStyle(Color.beansAmber)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background { BeansSurface(shape: Capsule()) }
                }
                .buttonStyle(.plain)
                if !lyricBackgroundImagePath.isEmpty {
                    Button {
                        LyricBackgroundStore.clear()
                        lyricBackgroundImagePath = ""
                        BeansHaptics.select()
                    } label: {
                        Text("清除")
                            .font(BeansFont.appFont(12, .semibold))
                            .foregroundStyle(Color.red)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background { BeansSurface(shape: Capsule()) }
                    }
                    .buttonStyle(.plain)
                }
            }
            if !lyricBackgroundImagePath.isEmpty {
                settingSlider("背景模糊", valueText: "\(Int(lyricBackgroundBlur))") {
                    Slider(value: $lyricBackgroundBlur, in: 0...30, step: 1)
                        .tint(Color.beansAmber)
                }
                settingToggle("同步到封面页背景", isOn: $lyricBackgroundSyncCover,
                              caption: "开启后播放器封面界面也使用这张自定义背景")
            }
            HStack {
                Button("恢复默认颜色") {
                    currentColorRaw = ""
                    dimColorRaw = ""
                    glowColorRaw = ""
                    gradMode = 0
                    BeansHaptics.select()
                }
                .font(BeansFont.appFont(13))
                .foregroundStyle(Color.beansAmber)
                Spacer()
                Button("恢复默认渐变") {
                    gradStartRaw = ""
                    gradEndRaw = ""
                    gradMode = 0
                    BeansHaptics.select()
                }
                .font(BeansFont.appFont(13))
                .foregroundStyle(Color.beansAmber)
            }
        }
    }

    /// 布局卡片：播放器自定义布局 / 指示线 / 歌词对齐
    private var layoutCard: some View {
        settingCard("布局", isExpanded: $layoutExpanded) {
            settingToggle("播放器自定义布局", isOn: Binding(
                get: { layoutMode },
                set: { newValue in
                    layoutMode = newValue
                    // This view is an overlay inside the player. Close only the
                    // settings overlay so vinyl and Apple Music stay on the player.
                    if newValue {
                        if let onDismiss {
                            onDismiss()
                        } else {
                            dismiss()
                        }
                    }
                }
            ), caption: "开启后回到播放页，可拖动顶部栏、经典封面、歌词和底部控件")
            Divider().opacity(0.5)
            settingToggle("显示底部指示线", isOn: $deckGrabberEnabled,
                          caption: "关闭后隐藏指示线，仍可上滑呼出评论区")
            Divider().opacity(0.5)
            HStack {
                Text("歌词对齐样式")
                    .font(BeansFont.appFont(13))
                    .foregroundStyle(Color.beansLabel)
                Spacer()
                Picker("歌词对齐样式", selection: $lyricAlignRaw) {
                    Text("居中").tag("center")
                    Text("全部居左").tag("left")
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 190)
            }
            Button("恢复歌词默认") {
                lyricAlignRaw = "center"
                lyricOffsetX = 0
                lyricAnchorY = 0
                BeansHaptics.select()
            }
            .font(BeansFont.appFont(13))
            .foregroundStyle(Color.beansAmber)
        }
    }

    /// 封面卡片：圆形封面 / 旋转
    private var coverCard: some View {
        settingCard("封面", isExpanded: $coverExpanded) {
            coverPlayerStyleSelector
            Divider().opacity(0.5)
            settingToggle("圆形封面模式", isOn: $circularCover,
                          caption: "播放器封面与歌词页左上角封面显示为圆形")
            Divider().opacity(0.5)
            settingToggle("圆形封面旋转", isOn: $circularCoverSpin,
                          caption: "开启后播放时封面自动匀速旋转")
            Divider().opacity(0.5)
            CompactSettingGroup {
                Text("封面页文字颜色")
                    .font(BeansFont.appFont(13, .semibold))
                    .foregroundStyle(Color.beansLabel)
                Toggle("文字渐变", isOn: $albumTextGradient)
                    .tint(Color.beansAmber)
                    .font(BeansFont.appFont(13))
                Toggle("文字高光", isOn: $albumTextGlow)
                    .tint(Color.beansAmber)
                    .font(BeansFont.appFont(13))
                if albumTextGlow {
                    settingSlider("高光强度", valueText: "\(Int((albumTextGlowIntensity * 100).rounded()))%") {
                        Slider(value: $albumTextGlowIntensity, in: 0.2...2.0, step: 0.05)
                            .tint(Color.beansAmber)
                    }
                }
                Divider().opacity(0.35)
                ColorPicker("歌名颜色", selection: albumTitleColor, supportsOpacity: false)
                    .font(BeansFont.appFont(13))
                ColorPicker("歌手颜色", selection: albumArtistColor, supportsOpacity: false)
                    .font(BeansFont.appFont(13))
                ColorPicker("预览歌词颜色", selection: albumPreviewLyricColor, supportsOpacity: false)
                    .font(BeansFont.appFont(13))
                ColorPicker("预览未播放颜色", selection: albumPreviewDimColor, supportsOpacity: false)
                    .font(BeansFont.appFont(13))
                Button {
                    albumTitleColorHex = ""
                    albumArtistColorHex = ""
                    albumPreviewLyricColorHex = ""
                    albumPreviewDimColorHex = ""
                    albumTextGradient = false
                    albumTextGlow = false
                    albumTextGlowIntensity = 1.0
                    BeansHaptics.select()
                } label: {
                    Text("恢复封面页文字默认")
                        .font(BeansFont.appFont(12, .semibold))
                        .foregroundStyle(Color.beansAmber)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color.beansAmber.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var dustModeSelector: some View {
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 2) {
                Text("背景浮尘")
                    .font(BeansFont.appFont(13, .semibold))
                    .foregroundStyle(Color.beansLabel)
                Text("关闭可隐藏播放页小白点，动态轻雪只在播放时运动")
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
            }
            HStack(spacing: 8) {
                ForEach(BeansPlayerDustMode.allCases) { mode in
                    let selected = playerDustModeRaw == mode.rawValue
                    Button {
                        playerDustModeRaw = mode.rawValue
                        BeansHaptics.select()
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: mode.icon)
                                .font(.system(size: 14, weight: .semibold))
                            Text(LocalizedStringKey(mode.title))
                                .font(BeansFont.appFont(11, .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.78)
                        }
                        .foregroundStyle(selected ? Color.white : Color.beansLabel)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(
                            selected ? Color.beansAmber : Color.primary.opacity(0.045),
                            in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func glowName(_ level: Int) -> String {
        switch level {
        case 0: return "关闭"
        case 1: return "柔和"
        case 2: return "标准"
        case 3: return "强烈"
        case 4: return "明亮"
        default: return "极亮"
        }
    }
}

private struct CompactSettingGroup<Content: View>: View {
    @AppStorage("beans.uiStyle") private var uiStyleRaw = BeansUIStyle.nativeClean.rawValue
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            content
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(uiStyleRaw == BeansUIStyle.nativeClean.rawValue ? 0.025 : 0.035))
        }
    }
}

private struct PlayerSettingsLiquidGlass<S: Shape>: View {
    @AppStorage("beans.uiStyle") private var uiStyleRaw = BeansUIStyle.nativeClean.rawValue
    let shape: S

    private var uiStyle: BeansUIStyle {
        uiStyleRaw == "outline" ? .clear : (BeansUIStyle(rawValue: uiStyleRaw) ?? .liquid)
    }

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *), uiStyle == .liquid {
            GlassEffectContainer {
                shape
                    .fill(.clear)
                    .glassEffect(.clear, in: shape)
            }
        } else {
            switch uiStyle {
            case .clear, .liquid:
                shape.fill(.ultraThinMaterial)
            case .compact:
                shape.fill(Color.beansGlassFill.opacity(0.74))
            case .nativeClean:
                shape.fill(Color.primary.opacity(0.038))
            }
        }
        #else
        switch uiStyle {
        case .clear, .liquid:
            shape.fill(.ultraThinMaterial)
        case .compact:
            shape.fill(Color.beansGlassFill.opacity(0.74))
        case .nativeClean:
            shape.fill(Color.primary.opacity(0.038))
        }
        #endif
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

