import SwiftUI

struct DiscoverView: View {
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var player: PlayerManager

    @State private var dailySongs: [Song] = []

    @State private var loading = true
    @State private var errorMessage: String?

    @AppStorage("beans.showSongVIPBadge") private var showSongVIPBadge = true

    @State private var isLoadingRequest = false
    @State private var lastLoadedAt = Date.distantPast
    @State private var activeContextSheet: SongContextSheet?

    var body: some View {
        let _ = theme.accent
        NavigationStack {
            ZStack {
                GlassBackdrop()
                GeometryReader { proxy in
                    let horizontalPadding: CGFloat = 20
                    let contentWidth = min(proxy.size.width, 860)
                    let gridSpacing: CGFloat = 14
                    let cardSize = max(120, floor((contentWidth - horizontalPadding * 2 - gridSpacing) / 2))

                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            header
                            if let errorMessage {
                                ErrorStateView(message: errorMessage) {
                                    Task { await load(force: true) }
                                }
                            } else if loading {
                                LoadingStateView()
                            } else if dailySongs.isEmpty {
                                EmptyStateView(icon: "sparkles", text: "今日推荐加载中，下拉刷新试试")
                            } else {
                                dailySongCards(cardSize: cardSize, spacing: gridSpacing)
                                    .sectionEntrance(delay: 0)
                            }
                        }
                        .padding(.horizontal, horizontalPadding)
                        .padding(.top, 24)
                        .padding(.bottom, 190)
                        .frame(maxWidth: 860)
                        .frame(maxWidth: .infinity)
                    }
                    .scrollIndicators(.hidden)
                    .refreshable {
                        await load(force: true)
                    }
                }
                .beansSongContextSheet($activeContextSheet)
                .task {
                    await load(force: false)
                }
                .onReceive(NotificationCenter.default.publisher(for: .beansQQLoginDidUpdate)) { _ in
                    Task { await load(force: true) }
                }
            }
            .beansHideSystemTabBar()
        }
    }

    // MARK: - 顶部问候区

    private var header: some View {
        Text(greeting)
            .font(BeansFont.appFont(42, .bold))
            .foregroundStyle(Color.beansLabel)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 4)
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

    // MARK: - 为你推荐（两列方块滚动流）

    private func dailySongCards(cardSize: CGFloat, spacing: CGFloat) -> some View {
        let columns = [
            GridItem(.fixed(cardSize), spacing: spacing),
            GridItem(.fixed(cardSize), spacing: spacing),
        ]
        return VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: "为你推荐", trailing: "播放全部") {
                BeansHaptics.tap()
                player.play(songs: dailySongs, startAt: 0)
            }
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(Array(dailySongs.enumerated()), id: \.element.identityKey) { index, song in
                    let isCurrent = player.currentSong?.identityKey == song.identityKey
                    Button {
                        BeansHaptics.tap()
                        player.play(songs: dailySongs, startAt: index)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            CoverImage(url: song.coverURL, size: cardSize, cornerRadius: 16)
                                .overlay(alignment: .topLeading) {
                                    if showSongVIPBadge, song.isVIP {
                                        Text("VIP")
                                            .font(BeansFont.appFont(9, .bold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1.5)
                                            .background(Capsule().fill(Color(red: 0.93, green: 0.25, blue: 0.22)))
                                            .padding(7)
                                    }
                                }
                                .overlay(alignment: .bottomTrailing) {
                                    dailyPlayStateBadge(for: song)
                                }
                            Text(song.name)
                                .font(BeansFont.appFont(14, .semibold))
                                .foregroundStyle(isCurrent ? Color.beansAmber : Color.beansLabel)
                                .lineLimit(1)
                                .frame(width: cardSize, alignment: .leading)
                            Text(song.artists.isEmpty ? song.album : song.artists)
                                .font(BeansFont.appFont(11.5))
                                .foregroundStyle(Color.beansComment)
                                .lineLimit(1)
                                .frame(width: cardSize, alignment: .leading)
                        }
                    }
                    .buttonStyle(GlassPressButtonStyle(scale: 0.96))
                    .contextMenu {
                        SongContextMenuContent(
                            song: song,
                            showPlayNow: !isCurrent,
                            onPlayNow: { player.play(songs: dailySongs, startAt: index) },
                            onAddToPlaylist: { activeContextSheet = .addToPlaylist(song) },
                            onShowInfo: { activeContextSheet = .info(song) }
                        )
                    }
                }
            }
        }
    }

    // MARK: - 数据加载

    @MainActor
    private func load(force: Bool = false) async {
        if !force, isLoadingRequest { return }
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

        let dr: [Song] = (try? await QQMusicAPI.shared.recommendSongs(limit: 30)) ?? []
        guard !Task.isCancelled else { return }

        var snapshot = DiscoverCache.Snapshot()
        snapshot.savedAt = Date()
        snapshot.dailySongs = dr

        if !snapshot.dailySongs.isEmpty {
            apply(snapshot)
            cache.save(snapshot)
            errorMessage = nil
            lastLoadedAt = Date()
        } else if !hasAnyData {
            errorMessage = "主页加载失败，请下拉刷新重试"
        }
        loading = false
    }

    @MainActor
    private func apply(_ snapshot: DiscoverCache.Snapshot) {
        dailySongs = snapshot.dailySongs
    }

    private var hasAnyData: Bool {
        !dailySongs.isEmpty
    }
}
