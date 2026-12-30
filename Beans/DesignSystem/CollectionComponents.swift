import SwiftUI
import UIKit

/// 歌单/本地歌曲列表右下角悬浮定位按钮（点击滚动至当前正在播放的歌曲）
struct LocateCurrentSongButton: View {
    let action: () -> Void

    var body: some View {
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

// MARK: - 歌单 / 本地歌曲 / 专辑 通用头部与播放/搜索组件

/// 歌单/本地/歌手页复用搜索框。
struct CollectionSearchBar<Trailing: View>: View {
    let placeholder: String
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding
    var onCollapse: (() -> Void)? = nil
    var onSubmit: ((String) -> Void)? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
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
                    .onSubmit {
                        if let onSubmit {
                            onSubmit(text)
                        } else {
                            isFocused.wrappedValue = false
                        }
                    }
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
        onCollapse: (() -> Void)? = nil,
        onSubmit: ((String) -> Void)? = nil
    ) {
        self.init(
            placeholder: placeholder,
            text: text,
            isFocused: isFocused,
            onCollapse: onCollapse,
            onSubmit: onSubmit,
            trailing: { EmptyView() }
        )
    }
}

/// 歌单 / 本地歌曲 / 专辑通用顶部信息卡片：
/// 固定高度布局（左侧封面即「播放全部」按钮并带右下角播放小角标，右侧充分留给标题/副标题/统计）。
struct CollectionHeaderCard<Cover: View, Actions: View>: View {
    @EnvironmentObject private var player: PlayerManager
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
    @Binding var isPresented: Bool
    @Binding var searchText: String

    private var isActive: Bool {
        isPresented || !searchText.isEmpty
    }

    var body: some View {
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
    var collapseOnDismissKeyboard: Bool = false
    var showsDismissBackdrop: Bool = false
    var onSubmitSearch: ((String) -> Void)? = nil
    @FocusState private var isFocused: Bool
    @State private var focusTask: Task<Void, Never>?
    @State private var hasEverFocused = false
    @State private var barHeight: CGFloat = 68

    private var isVisible: Bool {
        isPresented || (!collapseOnDismissKeyboard && !text.isEmpty)
    }

    private func collapseOverlay(clearText: Bool) {
        focusTask?.cancel()
        focusTask = nil
        hasEverFocused = false
        if clearText {
            text = ""
        }
        isFocused = false
        isPresented = false
    }

    var body: some View {
        ZStack(alignment: .top) {
            if showsDismissBackdrop && isVisible {
                Color.black.opacity(colorScheme == .dark ? 0.25 : 0.08)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        collapseOverlay(clearText: true)
                    }
                    .transition(.opacity)
            }

            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    CollectionSearchBar(
                        placeholder: placeholder,
                        text: $text,
                        isFocused: $isFocused,
                        onCollapse: {
                            collapseOverlay(clearText: true)
                        },
                        onSubmit: onSubmitSearch.map { handler in
                            { raw in
                                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                                collapseOverlay(clearText: true)
                                guard !trimmed.isEmpty else { return }
                                handler(trimmed)
                            }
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
                        .onChange(of: proxy.size.height) { _, height in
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
        }
        .animation(.easeOut(duration: 0.2), value: isVisible)
        .onChange(of: isFocused) { _, focused in
            if focused {
                hasEverFocused = true
                return
            }
            guard hasEverFocused, isPresented else { return }
            if collapseOnDismissKeyboard {
                collapseOverlay(clearText: true)
            } else if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                collapseOverlay(clearText: false)
            }
        }
        .onChange(of: isPresented) { _, presented in
            focusTask?.cancel()
            focusTask = nil
            if presented {
                hasEverFocused = false
                // 等 0.2s 滑入动画落地后再拉起系统键盘，避免首次唤醒输入法阻塞主线程卡死弹出动画。
                focusTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 220_000_000)
                    guard !Task.isCancelled, isPresented else { return }
                    isFocused = true
                }
            } else {
                hasEverFocused = false
                isFocused = false
            }
        }
        .onDisappear {
            focusTask?.cancel()
            focusTask = nil
            hasEverFocused = false
        }
    }
}

/// 挂载在 `List` 外部的顶部纯覆盖悬浮搜索条（通过 `overlay` 悬浮于列表之上，不推开列表、不改动任何 cell 高度）。
private struct CollectionSearchBarInsetModifier: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var text: String
    let placeholder: String
    var collapseOnDismissKeyboard: Bool = false
    var showsDismissBackdrop: Bool = false
    var onSubmitSearch: ((String) -> Void)? = nil

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                CollectionSearchBarOverlay(
                    isPresented: $isPresented,
                    text: $text,
                    placeholder: placeholder,
                    collapseOnDismissKeyboard: collapseOnDismissKeyboard,
                    showsDismissBackdrop: showsDismissBackdrop,
                    onSubmitSearch: onSubmitSearch
                )
            }
    }
}

extension View {
    /// 在 `List` 外顶部挂载纯覆盖悬浮搜索条，零列表位移与挤压。
    func beansCollectionSearchBar(
        isPresented: Binding<Bool>,
        text: Binding<String>,
        placeholder: String,
        collapseOnDismissKeyboard: Bool = false,
        showsDismissBackdrop: Bool = false,
        onSubmitSearch: ((String) -> Void)? = nil
    ) -> some View {
        modifier(
            CollectionSearchBarInsetModifier(
                isPresented: isPresented,
                text: text,
                placeholder: placeholder,
                collapseOnDismissKeyboard: collapseOnDismissKeyboard,
                showsDismissBackdrop: showsDismissBackdrop,
                onSubmitSearch: onSubmitSearch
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
