import SwiftUI
import UIKit

// MARK: - 系统字体统一入口

enum BeansFont {
    static func appFont(
        _ size: CGFloat,
        _ weight: Font.Weight = .regular,
        _ design: Font.Design = .default
    ) -> Font {
        .system(size: size, weight: weight, design: design)
    }

    static func appUIFont(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UIFont {
        .systemFont(ofSize: size, weight: weight)
    }
}

// MARK: - 动态主题色（跟随系统浅/深色外观）

extension UIColor {
    static func beansDynamic(light: UIColor, dark: UIColor) -> UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        }
    }

    static let beansLabel = beansDynamic(
        light: UIColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1),
        dark: UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1)
    )

    static let beansSecondary = beansDynamic(
        light: UIColor(red: 0.424, green: 0.424, blue: 0.439, alpha: 1),  // #6C6C70
        dark: UIColor(red: 0.596, green: 0.596, blue: 0.624, alpha: 1)    // #98989F
    )

    /// 全局品牌强调色（翡翠绿：浅色模式加深 25% 保证对比度，深色模式高亮 #32D76D）
    static let beansAmber = beansDynamic(
        light: UIColor(red: 0.147, green: 0.632, blue: 0.320, alpha: 1),
        dark: UIColor(red: 0.196, green: 0.843, blue: 0.427, alpha: 1)
    )

    static let beansSage = beansDynamic(
        light: UIColor(red: 0.384, green: 0.482, blue: 0.310, alpha: 1),
        dark: UIColor(red: 0.560, green: 0.650, blue: 0.480, alpha: 1)
    )

    /// 喜欢 / 收藏红心语义色（独立于品牌强调色与系统危险红）
    static let beansFavorite = beansDynamic(
        light: UIColor(red: 0.93, green: 0.25, blue: 0.30, alpha: 1),    // #ED404C
        dark: UIColor(red: 1.00, green: 0.28, blue: 0.36, alpha: 1)     // #FF475C
    )

    /// 液态玻璃基底填充：避免 `.glassEffect` 配 `Color.clear` 时模糊采样失效。
    static let beansGlassFill = beansDynamic(
        light: UIColor(white: 0.96, alpha: 0.55),
        dark: UIColor(white: 0.07, alpha: 0.55)
    )
}

extension Color {
    static let beansLabel = Color(uiColor: .beansLabel)
    /// 全局说明文字（注释）颜色，跟随次要文字色
    static let beansComment = Color(uiColor: .beansSecondary)
    /// 全局品牌强调色（所有页面统一生效）
    static let beansAmber = Color(uiColor: .beansAmber)
    static let beansSage = Color(uiColor: .beansSage)
    static let beansGlassFill = Color(uiColor: .beansGlassFill)
    /// 喜欢 / 收藏红心语义色（独立于品牌强调色与系统危险红）
    static let beansFavorite = Color(uiColor: .beansFavorite)
    /// 播放页等深色背景上的喜欢红心高对比度色
    static let beansFavoriteOnDark = Color(red: 1.00, green: 0.28, blue: 0.36)
    /// 强调高亮色（播放器进度点 / 光斑 / 歌词高亮等）
    static let beansHighlight = Color(red: 0.196, green: 0.843, blue: 0.427)
}

// MARK: - 强调色渐变

extension LinearGradient {
    static let beansAccent = LinearGradient(
        colors: [
            Color(red: 0.196, green: 0.843, blue: 0.427),
            Color(red: 0.153, green: 0.658, blue: 0.333)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

// MARK: - 浅色立体阴影（卡片分层质感）

struct BeansCardShadowModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var radius: CGFloat
    var y: CGFloat

    func body(content: Content) -> some View {
        content.shadow(
            color: colorScheme == .dark ? .black.opacity(0.35) : .black.opacity(0.08),
            radius: radius,
            y: y
        )
    }
}

extension View {
    /// 卡片阴影：浅色模式柔和阴影提升层次，深色模式轻微阴影保持立体
    func beansCardShadow(radius: CGFloat = 9, y: CGFloat = 3) -> some View {
        modifier(BeansCardShadowModifier(radius: radius, y: y))
    }
}
