import SwiftUI
import UIKit

enum RootTab: String, CaseIterable, Identifiable {
    case discover
    case library

    var id: String { rawValue }

    var title: String {
        switch self {
        case .discover: return "主页"
        case .library: return "音乐库"
        }
    }

    var icon: String {
        switch self {
        case .discover: return "house.fill"
        case .library: return "music.note.list"
        }
    }
}
struct RootView: View {
    @EnvironmentObject private var player: PlayerManager

    @State private var selection: RootTab = .discover
    @State private var isLibraryPushed = false
    @State private var showPlayer = false
    @State private var isMultiSelectBarActive = false
    @Namespace private var nowPlayingTransition
    /// 底栏是否显示文字（关闭后只显示图标）
    @AppStorage(AppSettings.Key.tabLabelsVisible) private var tabLabelsVisible = true

    private let tabBarHeight: CGFloat = 44
    private let tabBarBottomTuck: CGFloat = 8
    private var tabBarVisibleHeight: CGFloat { tabBarHeight - tabBarBottomTuck }
    private var isTabBarHidden: Bool { selection == .library && isLibraryPushed }

    private var usesSystemPlayerDismissal: Bool {
        if #available(iOS 18.0, *) { return true }
        return false
    }

    var body: some View {
        let rootTabs = TabView(selection: $selection) {
            DiscoverView()
                .tabItem { Label(tabLabelsVisible ? "主页" : "", systemImage: "house.fill") }
                .tag(RootTab.discover)
            LibraryView(isPushed: $isLibraryPushed)
                .tabItem { Label(tabLabelsVisible ? "音乐库" : "", systemImage: "music.note.list") }
                .tag(RootTab.library)
        }
        .tint(Color.beansAmber)

        ZStack(alignment: .bottom) {
            // 统一使用 iOS 18 传统贴底磨砂底栏 + 紧贴其上的迷你播放器。
            // 底栏区域忽略键盘安全区（与系统 UITabBar 一致），避免弹出输入法时把底栏和迷你播放器顶起遮挡搜索结果。
            rootTabs
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                dockedBottomArea
                    .offset(y: isMultiSelectBarActive ? 160 : 0)
                    .opacity(isMultiSelectBarActive ? 0 : 1)
                    .allowsHitTesting(!isMultiSelectBarActive)
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .animation(.easeInOut(duration: 0.22), value: isMultiSelectBarActive)
        }
        .onReceive(NotificationCenter.default.publisher(for: .beansMultiSelectActiveDidChange)) { note in
            let active = (note.userInfo?["active"] as? Bool) ?? false
            if isMultiSelectBarActive != active {
                isMultiSelectBarActive = active
            }
        }
        .fullScreenCover(isPresented: $showPlayer) {
            if #available(iOS 18.0, *) {
                playerPresentation
                    .navigationTransition(
                        .zoom(
                            sourceID: BeansNowPlayingTransitionID.surface,
                            in: nowPlayingTransition
                        )
                    )
            } else {
                playerPresentation
            }
        }
        .overlay(alignment: .bottom) {
            ToastView(
                center: ToastCenter.shared,
                bottomPadding: isMultiSelectBarActive
                    ? 86
                    : (player.currentSong != nil
                        ? (isTabBarHidden ? 76 : 112)
                        : (isTabBarHidden ? 24 : 56))
            )
        }
        .onAppear {
            // 启动已完成：标记本次启动正常（供下次启动检测闪退）
            CrashReporter.shared.markLaunchCompleted()
        }
    }

    private var dockedBottomArea: some View {
        ZStack(alignment: .bottom) {
            DockedBottomTabBar(
                items: RootTab.allCases.map {
                    DockedBottomTabBar.Item(tab: $0, title: $0.title, icon: $0.icon)
                },
                selection: $selection,
                labelsVisible: tabLabelsVisible,
                barHeight: tabBarHeight
            ) { tab in
                guard selection != tab else { return }
                BeansHaptics.select()
                withAnimation(.easeInOut(duration: 0.2)) {
                    selection = tab
                }
            }
            .padding(.bottom, -tabBarBottomTuck)
            .offset(y: isTabBarHidden ? 96 : 0)
            .opacity(isTabBarHidden ? 0 : 1)
            .allowsHitTesting(!isTabBarHidden)
            .accessibilityHidden(isTabBarHidden)

            if player.currentSong != nil {
                MiniPlayerView(
                    showPlayer: $showPlayer,
                    presentation: .dock,
                    transitionNamespace: nowPlayingTransition
                )
                .padding(.horizontal, 12)
                .padding(.bottom, tabBarVisibleHeight + 4)
                .offset(y: isTabBarHidden ? tabBarVisibleHeight : 0)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.26), value: isTabBarHidden)
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: player.currentSong?.identityKey)
        .animation(.easeInOut(duration: 0.22), value: selection)
    }

    @ViewBuilder
    private var playerPresentation: some View {
        BeansNowPlayingPresentation(
            isPresented: $showPlayer,
            usesSystemInteractiveDismissal: usesSystemPlayerDismissal
        ) {
            PlayerView(isPresented: $showPlayer)
                .environmentObject(FavoritesStore.shared)
                .environmentObject(player)
                .environmentObject(player.highlightState)
                .environmentObject(player.clock)
        }
    }
}
private enum BeansNowPlayingPresentationMetrics {
    static let indicatorTopSpacing: CGFloat = 6
    static let indicatorWidth: CGFloat = 52
    static let indicatorHeight: CGFloat = 5
    static let indicatorHitWidth: CGFloat = 100
    static let indicatorHitHeight: CGFloat = 28
    static let dismissDistance: CGFloat = 110
    static let dismissPrediction: CGFloat = 190
    static let dismissAnimation = Animation.spring(
        response: 0.52,
        dampingFraction: 0.90,
        blendDuration: 0.10
    )
}

struct BeansNowPlayingPresentation<Content: View>: View {
    @Binding var isPresented: Bool
    let usesSystemInteractiveDismissal: Bool
    let content: Content
    @State private var dragOffset: CGFloat = 0

    init(
        isPresented: Binding<Bool>,
        usesSystemInteractiveDismissal: Bool,
        @ViewBuilder content: () -> Content
    ) {
        _isPresented = isPresented
        self.usesSystemInteractiveDismissal = usesSystemInteractiveDismissal
        self.content = content()
    }

    var body: some View {
        GeometryReader { proxy in
            let isPhone = proxy.size.width < 720
            ZStack(alignment: .top) {
                content

                if isPhone && !usesSystemInteractiveDismissal {
                    dragIndicator(safeAreaTop: proxy.safeAreaInsets.top)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .offset(y: usesSystemInteractiveDismissal ? 0 : dragOffset)
        }
        .onAppear { dragOffset = 0 }
    }

    private func dragIndicator(safeAreaTop: CGFloat) -> some View {
        ZStack(alignment: .top) {
            Color.clear
            Capsule()
                // Keep the indicator's hit area and gesture, but hide the visual
                // handle so the player uses a clean full-screen surface.
                .fill(.clear)
                .frame(
                    width: BeansNowPlayingPresentationMetrics.indicatorWidth,
                    height: BeansNowPlayingPresentationMetrics.indicatorHeight
                )
                .padding(.top, BeansNowPlayingPresentationMetrics.indicatorTopSpacing)
        }
        .frame(
            width: BeansNowPlayingPresentationMetrics.indicatorHitWidth,
            height: BeansNowPlayingPresentationMetrics.indicatorHitHeight
        )
        .contentShape(Rectangle())
        .accessibilityLabel("下拉关闭播放页")
        .padding(.top, safeAreaTop)
        .gesture(dismissGesture)
    }

    private var dismissGesture: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { value in
                dragOffset = max(value.translation.height, 0)
            }
            .onEnded { value in
                let translation = max(value.translation.height, 0)
                let prediction = max(value.predictedEndTranslation.height, 0)
                if translation > BeansNowPlayingPresentationMetrics.dismissDistance
                    || prediction > BeansNowPlayingPresentationMetrics.dismissPrediction {
                    BeansHaptics.medium()
                    withAnimation(BeansNowPlayingPresentationMetrics.dismissAnimation) {
                        isPresented = false
                    }
                } else {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                        dragOffset = 0
                    }
                }
            }
    }
}

/// 贴底固定式底栏（Docked Tab Bar）：横向通栏铺满、紧贴屏幕底部安全区并延伸背景至 Home Indicator 下方，
/// 彻底消除悬浮胶囊四周缝隙导致的误触穿透，同时让上方迷你播放条整体下移到更顺手的拇指热区。
private struct DockedBottomTabBar: View {
    struct Item: Identifiable {
        let tab: RootTab
        let title: String
        let icon: String
        var id: RootTab { tab }
    }

    let items: [Item]
    @Binding var selection: RootTab
    var labelsVisible: Bool
    var barHeight: CGFloat = 44
    var onSelect: (RootTab) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items) { item in
                let isSelected = selection == item.tab
                Button {
                    onSelect(item.tab)
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: item.icon)
                            .font(.system(size: 20, weight: isSelected ? .semibold : .regular))
                            .symbolVariant(.fill)
                        if labelsVisible {
                            Text(item.title)
                                .font(BeansFont.appFont(10, isSelected ? .semibold : .medium))
                                .lineLimit(1)
                        }
                    }
                    .foregroundStyle(isSelected ? Color.beansAmber : Color.beansComment)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 8)
        .frame(maxWidth: .infinity)
        .frame(height: barHeight)
        .contentShape(Rectangle())
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08))
                .frame(height: 0.5)
        }
        .background(.bar, ignoresSafeAreaEdges: .bottom)
    }
}

// MARK: - 系统 TabBar 隐藏器
// 隐藏系统 UITabBar，统一使用自定义贴底 DockedBottomTabBar。

extension View {
    func beansHideSystemTabBar() -> some View {
        toolbar(.hidden, for: .tabBar)
    }
}

