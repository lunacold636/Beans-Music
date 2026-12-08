import SwiftUI
import UIKit

private enum DiscoverRoute: Hashable {
    case playlist(Playlist)
    case qqTopList(QQTopInfo)
    case dailySongs([Song])
}

struct DiscoverView: View {
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var player: PlayerManager
    @ObservedObject private var qqAuth = QQMusicAuth.shared

    @State private var dailySongs: [Song] = []
    @State private var personalized: [Playlist] = []
    @State private var qqTopLists: [QQTopInfo] = []

    @State private var loading = true
    @State private var errorMessage: String?
    @State private var navigationPath: [DiscoverRoute] = []
    @State private var legacyRoute: DiscoverRoute?
    @State private var showSectionSort = false
    @State private var showSettings = false
    @State private var homeOrder = SectionOrderStore.load(SectionOrderStore.homeKey, defaults: SectionOrderStore.homeDefaults)

    private var availableSections: [String] { SectionOrderStore.homeDefaults }

    @AppStorage("beans.homeGreetingText") private var homeGreetingText = ""
    @AppStorage("beans.homeGreetingSize") private var homeGreetingSize = 30.0
    @AppStorage("beans.homeGreetingHeight") private var homeGreetingHeight = 0.0
    @AppStorage("beans.homeGreetingColorHex") private var homeGreetingColorHex = ""
    @AppStorage("beans.homeGreetingLine1Size") private var homeGreetingLine1Size = 0.0
    @AppStorage("beans.homeGreetingLine2Size") private var homeGreetingLine2Size = 0.0
    @AppStorage("beans.homeGreetingLine3Size") private var homeGreetingLine3Size = 0.0
    @AppStorage("beans.homeGreetingLine1ColorHex") private var homeGreetingLine1ColorHex = ""
    @AppStorage("beans.homeGreetingLine2ColorHex") private var homeGreetingLine2ColorHex = ""
    @AppStorage("beans.homeGreetingLine3ColorHex") private var homeGreetingLine3ColorHex = ""
    @AppStorage("beans.homeGreetingLine1OffsetY") private var homeGreetingLine1OffsetY = 0.0
    @AppStorage("beans.homeGreetingLine2OffsetY") private var homeGreetingLine2OffsetY = 0.0
    @AppStorage("beans.homeGreetingLine3OffsetY") private var homeGreetingLine3OffsetY = 0.0
    @AppStorage("beans.homeGreetingLine1GradientStartHex") private var homeGreetingLine1GradientStartHex = ""
    @AppStorage("beans.homeGreetingLine2GradientStartHex") private var homeGreetingLine2GradientStartHex = ""
    @AppStorage("beans.homeGreetingLine3GradientStartHex") private var homeGreetingLine3GradientStartHex = ""
    @AppStorage("beans.homeGreetingLine1GradientEndHex") private var homeGreetingLine1GradientEndHex = ""
    @AppStorage("beans.homeGreetingLine2GradientEndHex") private var homeGreetingLine2GradientEndHex = ""
    @AppStorage("beans.homeGreetingLine3GradientEndHex") private var homeGreetingLine3GradientEndHex = ""
    @AppStorage("beans.homeGreetingGlowEnabled") private var homeGreetingGlowEnabled = false
    @AppStorage("beans.homeGreetingGlowIntensity") private var homeGreetingGlowIntensity = 0.45
    @AppStorage("beans.homeGreetingUnderline") private var homeGreetingUnderline = false
    @AppStorage("beans.homeGreetingGradient") private var homeGreetingGradient = false
    @AppStorage("beans.homeGreetingGradientStartHex") private var homeGreetingGradientStartHex = ""
    @AppStorage("beans.homeGreetingGradientEndHex") private var homeGreetingGradientEndHex = ""
    @AppStorage("beans.homeGreetingFont") private var homeGreetingFontName = ""
    @AppStorage("beans.homeHideUsername") private var homeHideUsername = true
    @AppStorage("beans.pauseHomeRendering") private var homeRenderingPaused = false
    @AppStorage("beans.homeHeaderHideSort") private var homeHeaderHideSort = true
    @AppStorage("beans.homeHeaderHideRefresh") private var homeHeaderHideRefresh = true
    @AppStorage("beans.homeWallpaperBlur") private var homeWallpaperBlur = 0.0
    @AppStorage("beans.uiStyle") private var uiStyleRaw = BeansUIStyle.nativeClean.rawValue
    @AppStorage("beans.showSongVIPBadge") private var showSongVIPBadge = true
    @AppStorage("beans.disclaimerAccepted") private var disclaimerAccepted = false

    @State private var ranksExpanded = false
    @State private var playlistsExpanded = false
    @State private var isLoadingRequest = false
    @State private var lastLoadedAt = Date.distantPast

    private var isNativeClean: Bool { BeansUIStyle(rawValue: uiStyleRaw) == .nativeClean }

    var body: some View {
        let _ = theme.accent
        BeansNavigationStackWithPath(path: $navigationPath) {
            ZStack {
                GlassBackdrop(customColor: theme.customBackground, homeMode: true, wallpaperBlur: CGFloat(homeWallpaperBlur))
                TabBarAppearanceConfigurator()
                if #unavailable(iOS 16.0) {
                    NavigationLink(
                        destination: discoverDestination(legacyRoute ?? .dailySongs([])),
                        isActive: Binding(
                            get: { legacyRoute != nil },
                            set: { if !$0 { legacyRoute = nil } }
                        )
                    ) {
                        EmptyView()
                    }
                    .hidden()
                }
                ScrollView {
                    if !homeRenderingPaused {
                        VStack(alignment: .leading, spacing: isNativeClean ? 34 : 26) {
                            header
                            if let errorMessage {
                                ErrorStateView(message: errorMessage) {
                                    Task { await load(force: true) }
                                }
                            } else if loading {
                                LoadingStateView()
                            } else {
                                ForEach(homeOrder.filter { availableSections.contains($0) }, id: \.self) { key in
                                    switch key {
                                    case "每日推荐":
                                        if !dailySongs.isEmpty {
                                            dailySongCards
                                                .sectionEntrance(delay: 0)
                                        }
                                    case "排行榜":
                                        if !qqTopLists.isEmpty {
                                            topListsSection
                                                .sectionEntrance(delay: 0.08)
                                        }
                                    case "歌单广场":
                                        personalizedSection
                                            .sectionEntrance(delay: 0.16)
                                    default:
                                        EmptyView()
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, isNativeClean ? 24 : 16)
                        .padding(.top, isNativeClean ? 32 : 8)
                        .padding(.bottom, 190)
                        .frame(maxWidth: 860)
                        .frame(maxWidth: .infinity)
                    }
                }
                .beansScrollIndicatorsHidden()
                .refreshable {
                    guard !homeRenderingPaused else { return }
                    await load(force: true)
                }
                .task(id: homeRenderingPaused) {
                    guard !homeRenderingPaused else { return }
                    await load(force: false)
                }
                .onChange(of: disclaimerAccepted) { accepted in
                    guard !homeRenderingPaused else { return }
                    if accepted, errorMessage != nil {
                        Task { await load(force: true) }
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .beansQQLoginDidUpdate)) { _ in
                    guard !homeRenderingPaused else { return }
                    Task { await load(force: true) }
                }
                .sheet(isPresented: $showSectionSort) {
                    SectionOrderSheet(
                        title: "主页板块排序",
                        sections: availableSections,
                        order: $homeOrder
                    )
                    .onDisappear { SectionOrderStore.save(SectionOrderStore.homeKey, homeOrder) }
                }
                .sheet(isPresented: $showSettings) {
                    SettingsView()
                        .environmentObject(theme)
                }
            }
            .beansNavigationDestination(for: DiscoverRoute.self) { route in
                discoverDestination(route)
            }
        }
    }

    @ViewBuilder
    private func discoverDestination(_ route: DiscoverRoute) -> some View {
        switch route {
        case .playlist(let playlist):
            PlaylistView(playlist: playlist)
                .environmentObject(player)
                .environmentObject(theme)
        case .qqTopList(let info):
            QQTopListDetailView(topID: info.id, name: info.name)
                .environmentObject(player)
                .environmentObject(theme)
        case .dailySongs(let songs):
            DailySongsSheet(songs: songs)
                .environmentObject(player)
                .environmentObject(theme)
        }
    }

    private func openRoute(_ route: DiscoverRoute) {
        if #available(iOS 16.0, *) {
            navigationPath.append(route)
        } else {
            legacyRoute = route
        }
    }

    // MARK: - 顶部问候区

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(greetingLines.enumerated()), id: \.offset) { index, line in
                            Group {
                                if homeGreetingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    Text(LocalizedStringKey(line))
                                } else {
                                    Text(verbatim: line)
                                }
                            }
                            .font(BeansFont.greetingFont(isNativeClean ? max(42, greetingLineSize(index)) : greetingLineSize(index), .bold))
                            .foregroundStyle(greetingLineStyle(index))
                            .overlay(alignment: .bottomLeading) {
                                if homeGreetingUnderline {
                                    Rectangle()
                                        .fill(greetingLineColor(index))
                                        .frame(height: 1.5)
                                        .offset(y: 2)
                                }
                            }
                            .shadow(
                                color: homeGreetingGlowEnabled
                                    ? greetingLineColor(index).opacity(min(1, 0.75 * homeGreetingGlowIntensity))
                                    : .clear,
                                radius: homeGreetingGlowEnabled ? 8 + 28 * homeGreetingGlowIntensity : 0
                            )
                            .shadow(
                                color: homeGreetingGlowEnabled
                                    ? greetingLineColor(index).opacity(min(1, 0.95 * homeGreetingGlowIntensity))
                                    : .clear,
                                radius: homeGreetingGlowEnabled ? 2 + 10 * homeGreetingGlowIntensity : 0
                            )
                            .fixedSize(horizontal: false, vertical: true)
                            .offset(y: greetingLineOffsetY(index))
                        }
                    }
                    if !homeHideUsername {
                        Text(qqAuth.isLoggedIn && !qqAuth.nickname.isEmpty ? qqAuth.nickname : "发现好音乐")
                            .font(BeansFont.appFont(13))
                            .foregroundStyle(Color.beansComment)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                HStack(spacing: 10) {
                    if !homeHeaderHideSort {
                        GlassIconButton(systemName: "arrow.up.arrow.down") {
                            BeansHaptics.tap()
                            showSectionSort = true
                        }
                    }
                    if !homeHeaderHideRefresh {
                        GlassIconButton(systemName: "arrow.clockwise") {
                            BeansHaptics.tap()
                            Task { await load(force: true) }
                        }
                    }
                    GlassIconButton(systemName: "gearshape") {
                        BeansHaptics.tap()
                        showSettings = true
                    }
                }
            }
        }
        .padding(.top, isNativeClean ? 4 : 8)
        .frame(minHeight: homeGreetingHeight > 0 ? homeGreetingHeight : nil, alignment: .top)
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<12: return "早上好"
        case 12..<18: return "下午好"
        case 18..<23: return "晚上好"
        default: return "夜深了"
        }
    }

    private func dailyPlayStateBadge(for song: Song) -> some View {
        let isCurrent = player.currentSong?.identityKey == song.identityKey
        let isActivePlaying = isCurrent && player.isPlaying
        return ZStack {
            Circle()
                .fill(isCurrent ? Color.beansAmber.opacity(0.92) : Color.black.opacity(0.54))
                .frame(width: 24, height: 24)
            Image(systemName: isActivePlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .offset(x: isActivePlaying ? 0 : 0.5)
        }
        .padding(7)
    }

    // MARK: - 为你推荐

    private var dailySongCards: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: "为你推荐", trailing: "全部") {
                BeansHaptics.tap()
                openRoute(DiscoverRoute.dailySongs(dailySongs))
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(Array(dailySongs.prefix(12).enumerated()), id: \.element.identityKey) { index, song in
                        Button {
                            BeansHaptics.tap()
                            player.play(songs: dailySongs, startAt: index)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                CoverImage(url: song.coverURL, size: isNativeClean ? 156 : 108, cornerRadius: isNativeClean ? 14 : 16)
                                    .overlay(alignment: .topLeading) {
                                        if showSongVIPBadge, song.isVIP {
                                            Text("VIP")
                                                .font(BeansFont.appFont(9, .bold))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1.5)
                                                .background(Capsule().fill(Color(red: 0.93, green: 0.25, blue: 0.22)))
                                                .padding(6)
                                        }
                                    }
                                    .overlay(alignment: .bottomTrailing) {
                                        dailyPlayStateBadge(for: song)
                                    }
                                Text(song.name)
                                    .font(BeansFont.appFont(isNativeClean ? 15 : 12, isNativeClean ? .bold : .medium))
                                    .foregroundStyle(Color.beansLabel)
                                    .lineLimit(1)
                                    .frame(width: isNativeClean ? 156 : 108, alignment: .leading)
                                Text(song.artists.isEmpty ? song.album : song.artists)
                                    .font(BeansFont.appFont(10))
                                    .foregroundStyle(Color.beansComment)
                                    .lineLimit(1)
                                    .frame(width: isNativeClean ? 156 : 108, alignment: .leading)
                            }
                        }
                        .buttonStyle(GlassPressButtonStyle(scale: 0.94))
                    }
                    Button {
                        BeansHaptics.tap()
                        openRoute(DiscoverRoute.dailySongs(dailySongs))
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 15, weight: .semibold))
                            Text("查看更多")
                                .font(BeansFont.appFont(11, .semibold))
                        }
                        .foregroundStyle(Color.beansLabel)
                        .frame(width: isNativeClean ? 58 : 56, height: isNativeClean ? 96 : 84)
                        .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }
                    }
                    .buttonStyle(GlassPressButtonStyle(scale: 0.94))
                }
                .padding(.vertical, 2)
            }
            .padding(.trailing, isNativeClean ? -24 : 0)
        }
    }

    // MARK: - 排行榜

    private var visibleRankCount: Int { qqTopLists.count }
    private var displayedRankCount: Int { ranksExpanded ? min(visibleRankCount, 10) : min(visibleRankCount, 3) }

    @ViewBuilder
    private var topListsSection: some View {
        if isNativeClean {
            nativeCleanTopListsSection
        } else {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "排行榜")
                VStack(spacing: 0) {
                    if ranksExpanded {
                        rankToggleButton(label: "收起", icon: "chevron.up")
                        Divider().overlay(Color.beansComment.opacity(0.12))
                    }
                    ForEach(Array(qqTopLists.prefix(displayedRankCount).enumerated()), id: \.element.id) { index, info in
                        rankRow(index: index, name: beansChartName(info.name), subtitle: beansChartSubtitle(info.subTitle), coverURL: info.coverURL) {
                            BeansHaptics.tap()
                            openRoute(DiscoverRoute.qqTopList(info))
                        }
                        Divider().overlay(Color.beansComment.opacity(0.12))
                    }
                    if !ranksExpanded, visibleRankCount > 3 {
                        rankToggleButton(label: "展开全部（\(min(visibleRankCount, 10))）", icon: "chevron.down")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(Color.black.opacity(0.06))
                        .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 22, style: .continuous)) }
                        .overlay {
                            RoundedRectangle(cornerRadius: 22, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
                        }
                }
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .beansCardShadow(radius: 9, y: 3)
            }
        }
    }

    private var nativeCleanTopListsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: "排行榜")
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 16) {
                    ForEach(Array(qqTopLists.prefix(min(visibleRankCount, 10)).enumerated()), id: \.element.id) { index, info in
                        nativeRankCard(index: index, name: beansChartName(info.name), subtitle: beansChartSubtitle(info.subTitle), coverURL: info.coverURL) {
                            openRoute(DiscoverRoute.qqTopList(info))
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .padding(.trailing, isNativeClean ? -24 : 0)
        }
    }

    private func nativeRankCard(index: Int, name: String, subtitle: String, coverURL: URL?, action: @escaping () -> Void) -> some View {
        Button {
            BeansHaptics.tap()
            action()
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                ZStack {
                    CoverImage(url: coverURL, size: 148, cornerRadius: 10)
                    LinearGradient(
                        colors: [.black.opacity(0.08), .black.opacity(0.68)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    Image(systemName: "waveform")
                        .font(.system(size: 58, weight: .bold))
                        .foregroundStyle(.white.opacity(0.18))
                        .offset(x: 24, y: -16)
                }
                .frame(width: 148, height: 148)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text(name)
                    .font(BeansFont.appFont(15, .bold))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                    .frame(width: 148, alignment: .leading)
                Text(subtitle)
                    .font(BeansFont.appFont(12, .medium))
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)
            }
            .frame(width: 148, alignment: .leading)
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.96))
    }

    private func rankToggleButton(label: String, icon: String) -> some View {
        Button {
            BeansHaptics.select()
            withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) { ranksExpanded.toggle() }
        } label: {
            HStack(spacing: 6) {
                Text(label)
                    .font(BeansFont.appFont(13, .medium))
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(Color.beansAmber)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func rankRow(index: Int, name: String, subtitle: String, coverURL: URL?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text("\(index + 1)")
                    .font(BeansFont.appFont(16, .bold, .rounded))
                    .foregroundStyle(index < 3 ? Color.beansAmber : Color.beansComment)
                    .frame(width: 24)
                CoverImage(url: coverURL, size: 52, cornerRadius: 12)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name)
                        .font(BeansFont.appFont(15, .semibold))
                        .foregroundStyle(Color.beansLabel)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.beansComment.opacity(0.6))
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 热门歌单

    private var collapsedPlaylistCount: Int { 6 }

    private var visiblePersonalizedPlaylists: [Playlist] {
        playlistsExpanded ? personalized : Array(personalized.prefix(collapsedPlaylistCount))
    }

    private var personalizedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "热门歌单")
            if visiblePersonalizedPlaylists.isEmpty {
                EmptyStateView(icon: "music.note.list", text: "热门歌单暂未加载成功\n下拉刷新可重新获取")
            } else if isNativeClean && !playlistsExpanded {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 16) {
                        ForEach(visiblePersonalizedPlaylists, id: \.id) { playlist in
                            Button {
                                BeansHaptics.tap()
                                openRoute(DiscoverRoute.playlist(playlist))
                            } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    CoverImage(url: playlist.coverURL, size: 166, cornerRadius: 16)
                                    Text(playlist.name)
                                        .font(BeansFont.appFont(15, .bold))
                                        .foregroundStyle(Color.primary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                        .frame(width: 166, alignment: .leading)
                                    if playlist.trackCount > 0 {
                                        Text(beansSongCountText(playlist.trackCount))
                                            .font(BeansFont.appFont(12, .medium))
                                            .foregroundStyle(Color.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .frame(width: 166, alignment: .leading)
                            }
                            .buttonStyle(GlassPressButtonStyle(scale: 0.96))
                        }
                    }
                    .padding(.vertical, 2)
                }
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(visiblePersonalizedPlaylists) { playlist in
                        Button {
                            openRoute(DiscoverRoute.playlist(playlist))
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                CoverImage(url: playlist.coverURL, size: 144, cornerRadius: 18)
                                    .frame(maxWidth: .infinity)
                                Text(playlist.name)
                                    .font(BeansFont.appFont(12, .medium))
                                    .foregroundStyle(Color.beansLabel)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background {
                                if isNativeClean {
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .fill(Color.primary.opacity(0.04))
                                } else {
                                    BeansGlass(shape: RoundedRectangle(cornerRadius: 22, style: .continuous))
                                }
                            }
                        }
                        .buttonStyle(GlassPressButtonStyle(scale: 0.96))
                    }
                }
            }
            if personalized.count > collapsedPlaylistCount {
                Button {
                    BeansHaptics.select()
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                        playlistsExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(playlistsExpanded
                             ? beansLocalized("收起歌单广场", "Collapse")
                             : beansLocalized("展开全部（\(personalized.count)）", "Show all (\(personalized.count))"))
                            .font(BeansFont.appFont(13, .semibold))
                        Image(systemName: playlistsExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(Color.beansAmber)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background {
                        if isNativeClean {
                            Capsule().fill(Color.primary.opacity(0.045))
                        } else {
                            BeansGlass(shape: Capsule())
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.97))
            }
        }
    }

    // MARK: - 数据加载

    @MainActor
    private func load(force: Bool = false) async {
        guard !homeRenderingPaused, !isLoadingRequest else { return }
        let cache = DiscoverCache.shared
        if !force, Date().timeIntervalSince(lastLoadedAt) < 20, hasAnyData {
            loading = false
            errorMessage = nil
            return
        }
        isLoadingRequest = true
        defer { isLoadingRequest = false }

        if let cached = cache.cached(), !force {
            apply(cached)
            loading = false
            errorMessage = nil
            lastLoadedAt = Date()
            if cache.isFresh(cached) { return }
        } else {
            loading = !hasAnyData
            errorMessage = nil
        }

        async let a: [Song] = (try? await QQMusicAPI.shared.recommendSongs(limit: 30)) ?? []
        async let b: [QQTopInfo] = (try? await QQMusicAPI.shared.topLists()) ?? []
        async let c: [Playlist] = (try? await QQMusicAPI.shared.hotPlaylists(limit: 18)) ?? []
        let (dr, tl, pp) = await (a, b, c)

        var snapshot = DiscoverCache.Snapshot()
        snapshot.savedAt = Date()
        snapshot.dailySongs = dr
        snapshot.qqTopLists = tl
        snapshot.personalized = pp

        if !snapshot.isEmpty {
            apply(snapshot)
            cache.save(snapshot)
            errorMessage = nil
        } else if !hasAnyData {
            errorMessage = "主页加载失败，请下拉刷新重试"
        }
        loading = false
        lastLoadedAt = Date()
    }

    @MainActor
    private func apply(_ snapshot: DiscoverCache.Snapshot) {
        dailySongs = snapshot.dailySongs
        personalized = snapshot.personalized
        qqTopLists = snapshot.qqTopLists
    }

    private var hasAnyData: Bool {
        !dailySongs.isEmpty || !personalized.isEmpty || !qqTopLists.isEmpty
    }

    // MARK: - 问候语样式辅助

    private var greetingLines: [String] {
        let custom = homeGreetingText.trimmingCharacters(in: .whitespacesAndNewlines)
        if custom.isEmpty { return [greeting] }
        return custom.components(separatedBy: .newlines)
    }

    private func greetingLineSize(_ index: Int) -> CGFloat {
        guard index < 3 else { return CGFloat(homeGreetingSize) }
        let value: Double
        switch index {
        case 0: value = homeGreetingLine1Size
        case 1: value = homeGreetingLine2Size
        default: value = homeGreetingLine3Size
        }
        return CGFloat(value > 0 ? value : homeGreetingSize)
    }

    private func greetingLineColor(_ index: Int) -> Color {
        guard index < 3 else { return homeGreetingColor }
        let raw: String
        switch index {
        case 0: raw = homeGreetingLine1ColorHex
        case 1: raw = homeGreetingLine2ColorHex
        default: raw = homeGreetingLine3ColorHex
        }
        return Color(hex: raw) ?? homeGreetingColor
    }

    private func greetingLineStyle(_ index: Int) -> AnyShapeStyle {
        let color = greetingLineColor(index)
        if homeGreetingGradient {
            let startHex: String
            let endHex: String
            switch index {
            case 0:
                startHex = homeGreetingLine1GradientStartHex
                endHex = homeGreetingLine1GradientEndHex
            case 1:
                startHex = homeGreetingLine2GradientStartHex
                endHex = homeGreetingLine2GradientEndHex
            case 2:
                startHex = homeGreetingLine3GradientStartHex
                endHex = homeGreetingLine3GradientEndHex
            default:
                startHex = ""
                endHex = ""
            }
            let start = Color(hex: startHex) ?? Color(hex: homeGreetingGradientStartHex) ?? color
            let end = Color(hex: endHex) ?? Color(hex: homeGreetingGradientEndHex) ?? color.opacity(0.42)
            return AnyShapeStyle(LinearGradient(colors: [start, end], startPoint: .top, endPoint: .bottom))
        }
        return AnyShapeStyle(color)
    }

    private func greetingLineOffsetY(_ index: Int) -> CGFloat {
        guard index < 3 else { return 0 }
        switch index {
        case 0: return CGFloat(homeGreetingLine1OffsetY)
        case 1: return CGFloat(homeGreetingLine2OffsetY)
        default: return CGFloat(homeGreetingLine3OffsetY)
        }
    }

    private var homeGreetingColor: Color {
        if let color = Color(hex: homeGreetingColorHex) { return color }
        return Color.beansLabel
    }
}

// MARK: - QQ 巅峰榜详情

struct QQTopListDetailView: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var theme: ThemeStore

    let topID: Int
    let name: String
    @State private var tracks: [Song] = []
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var searchText = ""

    var body: some View {
        let _ = theme.accent
        ZStack {
            GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
            Group {
                if loading {
                    LoadingStateView()
                } else if let errorMessage {
                    ErrorStateView(message: errorMessage) {
                        Task { await load() }
                    }
                } else {
                    List {
                        Section {
                            HStack(spacing: 12) {
                                GlassButton(title: "播放全部", systemName: "play.fill", prominent: true) {
                                    guard !filteredTracks.isEmpty else { return }
                                    BeansHaptics.tap()
                                    player.play(songs: filteredTracks, startAt: 0)
                                }
                                GlassButton(title: "随机播放", systemName: "shuffle") {
                                    guard !filteredTracks.isEmpty else { return }
                                    BeansHaptics.tap()
                                    player.play(songs: filteredTracks, startAt: Int.random(in: 0..<filteredTracks.count))
                                }
                            }
                            .listRowBackground(Color.clear)
                            .padding(.vertical, 8)
                        }
                        Section {
                            ForEach(Array(filteredTracks.enumerated()), id: \.element.identityKey) { index, song in
                                SongCell(song: song, glassRow: true, playbackContext: filteredTracks, playbackIndex: index) {
                                    player.play(songs: filteredTracks, startAt: index)
                                }
                                .listRowInsets(EdgeInsets(top: 3, leading: 16, bottom: 3, trailing: 16))
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                            }
                        }
                    }
                    .beansScrollContentBackgroundHidden()
                    .listStyle(.plain)
                }
            }
        }
        .navigationTitle(beansChartName(name))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: beansLocalized("搜索榜单歌曲", "Search chart songs"))
        .task { await load() }
    }

    private var filteredTracks: [Song] {
        let kw = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !kw.isEmpty else { return tracks }
        return tracks.filter { song in
            song.name.lowercased().contains(kw)
                || song.artists.lowercased().contains(kw)
                || song.album.lowercased().contains(kw)
        }
    }

    @MainActor
    private func load() async {
        let cache = DetailSongsCache.shared
        let cacheKey = "qq-top-\(topID)"
        if let cached = cache.cachedSongs(for: cacheKey) {
            tracks = cached.songs
            loading = false
            errorMessage = nil
            if cache.isFresh(cached) { return }
        } else {
            loading = true
            errorMessage = nil
        }
        do {
            let songs = try await QQMusicAPI.shared.topListSongs(topid: topID)
            if !songs.isEmpty {
                tracks = songs
                cache.save(songs, for: cacheKey)
            }
            loading = false
        } catch {
            if tracks.isEmpty {
                errorMessage = error.localizedDescription
            }
            loading = false
        }
    }
}

// MARK: - 每日推荐全部歌曲

struct DailySongsSheet: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var theme: ThemeStore

    let songs: [Song]
    @State private var searchText = ""

    var body: some View {
        let _ = theme.accent
        ZStack {
            GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
            Group {
                if songs.isEmpty {
                    EmptyStateView(icon: "sparkles", text: "今日推荐加载中，下拉刷新试试")
                } else {
                    List {
                        Section {
                            HStack(spacing: 12) {
                                GlassButton(title: "播放全部", systemName: "play.fill", prominent: true) {
                                    guard !filteredSongs.isEmpty else { return }
                                    BeansHaptics.tap()
                                    player.play(songs: filteredSongs, startAt: 0)
                                }
                                GlassButton(title: "随机播放", systemName: "shuffle") {
                                    guard !filteredSongs.isEmpty else { return }
                                    BeansHaptics.tap()
                                    player.play(songs: filteredSongs, startAt: Int.random(in: 0..<filteredSongs.count))
                                }
                            }
                            .listRowBackground(Color.clear)
                            .padding(.vertical, 8)
                        }
                        Section {
                            ForEach(Array(filteredSongs.enumerated()), id: \.element.identityKey) { index, song in
                                SongCell(song: song, glassRow: true, playbackContext: filteredSongs, playbackIndex: index) {
                                    BeansHaptics.tap()
                                    player.play(songs: filteredSongs, startAt: index)
                                }
                                .listRowInsets(EdgeInsets(top: 3, leading: 16, bottom: 3, trailing: 16))
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                            }
                        }
                    }
                    .beansScrollContentBackgroundHidden()
                    .listStyle(.plain)
                }
            }
        }
        .navigationTitle("为你推荐")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: beansLocalized("搜索推荐歌曲", "Search recommended songs"))
    }

    private var filteredSongs: [Song] {
        let kw = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !kw.isEmpty else { return songs }
        return songs.filter { song in
            song.name.lowercased().contains(kw)
                || song.artists.lowercased().contains(kw)
                || song.album.lowercased().contains(kw)
        }
    }
}
