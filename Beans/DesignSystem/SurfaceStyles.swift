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
    let action: () -> Void

    var body: some View {
        let _ = theme.accent
        Button(action: action) {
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
    var prominent = false
    let action: () -> Void

    var body: some View {
        let _ = theme.accent
        Button(action: action) {
            HStack(spacing: 8) {
                if let systemName {
                    Image(systemName: systemName)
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
