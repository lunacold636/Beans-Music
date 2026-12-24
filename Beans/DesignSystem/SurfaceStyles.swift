import SwiftUI
import UIKit

// MARK: - 按压动效

struct GlassPressButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.94

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .brightness(configuration.isPressed ? 0.025 : 0)
            .animation(.spring(response: 0.24, dampingFraction: 0.82), value: configuration.isPressed)
    }
}

// MARK: - 页面背景（Apple 简洁风格，跟随系统浅/深色）

struct GlassBackdrop: View {
    var body: some View {
        Color(UIColor.systemBackground)
            .ignoresSafeArea()
    }
}


// MARK: - 全局容器（Apple 简洁平面底色 / 局部磨砂）

struct BeansGlass<S: Shape>: View {
    let shape: S
    var forceLiquid = false

    var body: some View {
        if forceLiquid {
            shape.fill(.ultraThinMaterial)
        } else {
            // Apple 简洁风格：不透明平面底色，避免长列表大量实时模糊离屏合成掉帧。
            shape.fill(Color(UIColor.secondarySystemBackground))
        }
    }
}

/// 统一表面容器：使用 Apple 简洁低存在感平面底色。
struct BeansSurface<S: Shape>: View {
    let shape: S

    var body: some View {
        BeansGlass(shape: shape)
    }
}

/// 播放/暂停 morph 图标：三角播放态与双竖线暂停态共享一个固定画布，避免按钮尺寸跳动。
struct PlayPauseMorphIcon: View {
    let isPlaying: Bool
    var size: CGFloat = 22

    private var progress: CGFloat { isPlaying ? 1 : 0 }

    var body: some View {
        ZStack {
            Image(systemName: "play.fill")
                .font(.system(size: size, weight: .semibold))
                .opacity(1 - progress)
                .scaleEffect(1 - progress * 0.18)
                .offset(x: progress * 5)
            HStack(spacing: max(3, size * 0.18)) {
                RoundedRectangle(cornerRadius: max(1.5, size * 0.08), style: .continuous)
                    .frame(width: max(4, size * 0.24), height: size * 0.86)
                RoundedRectangle(cornerRadius: max(1.5, size * 0.08), style: .continuous)
                    .frame(width: max(4, size * 0.24), height: size * 0.86)
            }
            .opacity(progress)
            .scaleEffect(0.82 + progress * 0.18)
            .offset(x: (1 - progress) * -5)
        }
        .frame(width: size + 6, height: size + 6)
        .animation(.spring(response: 0.28, dampingFraction: 0.78), value: isPlaying)
    }
}

// MARK: - 玻璃图标按钮（清透 + 按压动效）

struct GlassIconButton: View {
    @EnvironmentObject private var theme: ThemeStore
    let systemName: String
    var size: CGFloat = 44
    var active = false
    var forceLiquid = false
    var accessibilityLabel: String? = nil
    let action: () -> Void

    var body: some View {
        let _ = theme.accent
        let button = Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(active ? Color.beansAmber : Color.primary)
                .frame(width: size, height: size)
                .background {
                    if forceLiquid {
                        BeansGlass(shape: Circle())
                    } else {
                        Circle().fill(active ? Color.beansAmber.opacity(0.12) : .clear)
                    }
                }
                .clipShape(Circle())
                .contentShape(Circle())
        }
        .buttonStyle(GlassPressButtonStyle())

        if let accessibilityLabel {
            button.accessibilityLabel(accessibilityLabel)
        } else {
            button
        }
    }
}

/// 歌单/本地歌曲列表右下角悬浮定位按钮（点击滚动至当前正在播放的歌曲）
struct LocateCurrentSongButton: View {
    @EnvironmentObject private var theme: ThemeStore
    let action: () -> Void

    var body: some View {
        let _ = theme.accent
        Button(action: action) {
            Image(systemName: "scope")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(Color.beansAmber)
                .frame(width: 46, height: 46)
                .background {
                    BeansGlass(shape: Circle(), forceLiquid: true)
                        .overlay {
                            Circle()
                                .strokeBorder(Color.beansAmber.opacity(0.28), lineWidth: 1)
                        }
                }
                .clipShape(Circle())
                .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
                .contentShape(Circle())
        }
        .buttonStyle(GlassPressButtonStyle())
        .accessibilityLabel("定位当前播放歌曲")
    }
}

// MARK: - 玻璃按钮（清透 + 按压动效）

struct GlassButton: View {
    @EnvironmentObject private var theme: ThemeStore
    let title: String
    var systemName: String?
    var iconTint: Color? = nil
    var prominent = false
    let action: () -> Void

    var body: some View {
        let _ = theme.accent
        Button(action: action) {
            HStack(spacing: 8) {
                if let systemName {
                    Image(systemName: systemName)
                        .foregroundStyle(iconTint ?? (prominent ? Color.white : Color.beansLabel))
                }
                Text(title)
            }
            .font(BeansFont.appFont(15, .semibold))
            .foregroundStyle(prominent ? Color.white : Color.beansLabel)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background {
                if prominent {
                    ZStack {
                        BeansGlass(shape: Capsule(), forceLiquid: true)
                        Capsule().fill(Color.beansAmber.opacity(0.78))
                    }
                } else {
                    Capsule().fill(Color.primary.opacity(0.055))
                }
            }
            .overlay {
                if !prominent {
                    Capsule().strokeBorder(Color.primary.opacity(0.075), lineWidth: 0.7)
                }
            }
            .clipShape(Capsule())
        }
        .buttonStyle(GlassPressButtonStyle())
    }
}

// MARK: - 歌单 / 本地歌曲 / 专辑 通用头部与播放/搜索组件

/// 歌单/本地/歌手页复用搜索框。
struct CollectionSearchBar<Trailing: View>: View {
    @EnvironmentObject private var theme: ThemeStore
    let placeholder: String
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding
    var onCollapse: (() -> Void)? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        let _ = theme.accent
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.beansComment)
                TextField(placeholder, text: $text)
                    .font(BeansFont.appFont(14))
                    .autocorrectionDisabled()
                    .focused(isFocused)
                    .submitLabel(.search)
                    .onSubmit { isFocused.wrappedValue = false }
                if !text.isEmpty {
                    Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.beansComment)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空搜索词")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }

            if let onCollapse {
                Button {
                    text = ""
                    isFocused.wrappedValue = false
                    onCollapse()
                } label: {
                    Text("取消")
                        .font(BeansFont.appFont(14, .semibold))
                        .foregroundStyle(Color.beansAmber)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if isFocused.wrappedValue {
                Button {
                    isFocused.wrappedValue = false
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

            trailing()
        }
        .animation(onCollapse == nil ? .easeInOut(duration: 0.18) : nil, value: isFocused.wrappedValue)
    }
}

extension CollectionSearchBar where Trailing == EmptyView {
    init(
        placeholder: String,
        text: Binding<String>,
        isFocused: FocusState<Bool>.Binding,
        onCollapse: (() -> Void)? = nil
    ) {
        self.init(
            placeholder: placeholder,
            text: text,
            isFocused: isFocused,
            onCollapse: onCollapse,
            trailing: { EmptyView() }
        )
    }
}

/// 歌单 / 本地歌曲 / 专辑通用顶部信息卡片：
/// 固定高度布局（左侧封面即「播放全部」按钮并带右下角播放小角标，右侧充分留给标题/副标题/统计）。
struct CollectionHeaderCard<Cover: View, Actions: View>: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var theme: ThemeStore
    let title: String
    var subtitle: String? = nil
    let metaText: String
    let songs: [Song]
    var playContextDescription: String = "歌单中的歌曲"
    var showsPlayButton: Bool = true
    @ViewBuilder var cover: () -> Cover
    @ViewBuilder var actions: () -> Actions

    private var canPlayAll: Bool {
        showsPlayButton && !songs.isEmpty
    }

    var body: some View {
        let _ = theme.accent
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 14) {
                Button {
                    guard canPlayAll else { return }
                    BeansHaptics.tap()
                    if player.playMode == .shuffle {
                        player.play(songs: songs.shuffled(), startAt: 0)
                    } else {
                        player.play(songs: songs, startAt: 0)
                    }
                } label: {
                    cover()
                        .overlay(alignment: .bottomTrailing) {
                            if canPlayAll {
                                ZStack {
                                    Circle()
                                        .fill(Color.black.opacity(0.58))
                                        .overlay {
                                            Circle()
                                                .strokeBorder(.white.opacity(0.22), lineWidth: 0.7)
                                        }
                                        .frame(width: 28, height: 28)
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(.white)
                                        .offset(x: 0.5)
                                }
                                .shadow(color: .black.opacity(0.26), radius: 4, y: 2)
                                .padding(6)
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.95))
                .disabled(!canPlayAll)
                .accessibilityLabel(canPlayAll ? "播放全部" : title)
                .accessibilityHint(
                    canPlayAll
                        ? (player.playMode == .shuffle
                            ? "当前为随机播放模式，将随机播放\(playContextDescription)"
                            : "按当前播放模式从头播放\(playContextDescription)")
                        : ""
                )

                VStack(alignment: .leading, spacing: 5) {
                    Text(title)
                        .font(BeansFont.appFont(18, .bold))
                        .foregroundStyle(Color.beansLabel)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(Color.beansComment)
                            .lineLimit(1)
                    }
                    Text(metaText)
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(1)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }

            actions()
        }
        .padding(14)
        .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 24, style: .continuous)) }
    }
}

extension CollectionHeaderCard where Actions == EmptyView {
    init(
        title: String,
        subtitle: String? = nil,
        metaText: String,
        songs: [Song],
        playContextDescription: String = "歌单中的歌曲",
        showsPlayButton: Bool = true,
        @ViewBuilder cover: @escaping () -> Cover
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            metaText: metaText,
            songs: songs,
            playContextDescription: playContextDescription,
            showsPlayButton: showsPlayButton,
            cover: cover,
            actions: { EmptyView() }
        )
    }
}

/// 导航栏右上角搜索开关按钮（供歌单 / 本地歌曲 / 专辑页共用）。
struct CollectionSearchToolbarButton: View {
    @EnvironmentObject private var theme: ThemeStore
    @Binding var isPresented: Bool
    @Binding var searchText: String

    private var isActive: Bool {
        isPresented || !searchText.isEmpty
    }

    var body: some View {
        let _ = theme.accent
        Button {
            BeansHaptics.tap()
            if isActive {
                // 搜索已激活（展开或存在过滤词）时点击右上角按钮统一收起并清空搜索，与无障碍文案「收起搜索」保持一致
                searchText = ""
                isPresented = false
            } else {
                // 不在外层套 withAnimation，避免动画事务泄漏到整个歌单 List 触发全量 diff 掉帧；
                // 滑入/滑出动画由独立的 CollectionSearchBarOverlay 内部承接。
                isPresented = true
            }
        } label: {
            Image(systemName: isActive ? "magnifyingglass.circle.fill" : "magnifyingglass")
                .foregroundStyle(Color.beansAmber)
        }
        .accessibilityLabel(isActive ? "收起搜索" : "搜索歌曲")
    }
}

/// 独立悬浮搜索条视图：将 @FocusState / 动画状态与底层 List 彻底隔离，
/// 采用预挂载 + 不透明底色 + 纯 GPU 位移/透明度动画，避免点击搜索瞬间重建视图、
/// 实时毛玻璃模糊、动态阴影离屏渲染以及键盘拉起打断弹出动画造成的掉帧卡顿。
private struct CollectionSearchBarOverlay: View {
    @Environment(\.colorScheme) private var colorScheme
    @Binding var isPresented: Bool
    @Binding var text: String
    let placeholder: String
    @FocusState private var isFocused: Bool
    @State private var focusTask: Task<Void, Never>?
    @State private var barHeight: CGFloat = 68

    private var isVisible: Bool {
        isPresented || !text.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                CollectionSearchBar(
                    placeholder: placeholder,
                    text: $text,
                    isFocused: $isFocused,
                    onCollapse: {
                        focusTask?.cancel()
                        focusTask = nil
                        isFocused = false
                        isPresented = false
                    }
                )
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                Divider().opacity(0.45)
            }
            .background(Color(UIColor.systemBackground))

            LinearGradient(
                colors: [Color.black.opacity(colorScheme == .dark ? 0.24 : 0.06), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 6)
            .allowsHitTesting(false)
        }
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear {
                        let height = proxy.size.height
                        if height > 1, abs(height - barHeight) > 0.5 {
                            barHeight = height
                        }
                    }
                    .onChange(of: proxy.size.height) { height in
                        if height > 1, abs(height - barHeight) > 0.5 {
                            barHeight = height
                        }
                    }
            }
        }
        .disabled(!isVisible)
        .offset(y: isVisible ? 0 : -barHeight)
        .opacity(isVisible ? 1 : 0)
        .clipped()
        .allowsHitTesting(isVisible)
        .accessibilityHidden(!isVisible)
        .animation(.easeOut(duration: 0.2), value: isVisible)
        .onChange(of: isPresented) { presented in
            focusTask?.cancel()
            focusTask = nil
            if presented {
                // 等 0.2s 滑入动画落地后再拉起系统键盘，避免首次唤醒输入法阻塞主线程卡死弹出动画。
                focusTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 220_000_000)
                    guard !Task.isCancelled, isPresented else { return }
                    isFocused = true
                }
            } else {
                isFocused = false
            }
        }
        .onDisappear {
            focusTask?.cancel()
            focusTask = nil
        }
    }
}

/// 挂载在 `List` 外部的顶部纯覆盖悬浮搜索条（通过 `overlay` 悬浮于列表之上，不推开列表、不改动任何 cell 高度）。
private struct CollectionSearchBarInsetModifier: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var text: String
    let placeholder: String

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                CollectionSearchBarOverlay(
                    isPresented: $isPresented,
                    text: $text,
                    placeholder: placeholder
                )
            }
    }
}

extension View {
    /// 在 `List` 外顶部挂载纯覆盖悬浮搜索条，零列表位移与挤压。
    func beansCollectionSearchBar(
        isPresented: Binding<Bool>,
        text: Binding<String>,
        placeholder: String
    ) -> some View {
        modifier(
            CollectionSearchBarInsetModifier(
                isPresented: isPresented,
                text: text,
                placeholder: placeholder
            )
        )
    }

    /// 统一歌单/本地歌曲/专辑头部卡片在 `List` 中的行内边距，消除顶部/底部多余留空。
    func beansCollectionHeaderRowInsets() -> some View {
        listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 8, trailing: 16))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    /// 统一歌单/本地歌曲/专辑歌曲行在 `List` 中的行内边距。
    func beansCollectionSongRowInsets() -> some View {
        listRowInsets(EdgeInsets(top: 3, leading: 16, bottom: 3, trailing: 16))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}
