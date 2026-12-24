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

    static let beansBackground = beansDynamic(
        light: UIColor(red: 0.949, green: 0.949, blue: 0.961, alpha: 1),  // #F2F2F7
        dark: UIColor(red: 0.039, green: 0.039, blue: 0.047, alpha: 1)    // #0A0A0C
    )
    static let beansCard = beansDynamic(
        light: UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1),
        dark: UIColor(red: 0.110, green: 0.110, blue: 0.118, alpha: 1)    // #1C1C1E
    )
    static let beansLabel = beansDynamic(
        light: UIColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1),
        dark: UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1)
    )
    static let beansSecondary = beansDynamic(
        light: UIColor(red: 0.424, green: 0.424, blue: 0.439, alpha: 1),  // #6C6C70
        dark: UIColor(red: 0.596, green: 0.596, blue: 0.624, alpha: 1)    // #98989F
    )
    /// 全局着色（跟随配色主题：浅色用深色调保证对比度，深色用亮色调保证可读性）
    static var beansAmber: UIColor {
        ThemeStore.shared.cachedAmberUIColor
    }
    static let beansSage = beansDynamic(
        light: UIColor(red: 0.384, green: 0.482, blue: 0.310, alpha: 1),
        dark: UIColor(red: 0.560, green: 0.650, blue: 0.480, alpha: 1)
    )
    /// 喜欢 / 收藏红心语义色（独立于品牌强调色与系统危险红）
    static let beansFavorite = beansDynamic(
        light: UIColor(red: 0.93, green: 0.25, blue: 0.30, alpha: 1),    // #ED404C
        dark: UIColor(red: 1.00, green: 0.28, blue: 0.36, alpha: 1)     // #FF475C
    )
    /// 液态玻璃基底填充：修复 `.glassEffect` 配 `Color.clear` 时玻璃无内容可采样、
    /// 渲染成灰糊块/模糊失效的问题（玻璃效果需要一个非透明基底色）。
    static let beansGlassFill = beansDynamic(
        light: UIColor(white: 0.96, alpha: 0.55),
        dark: UIColor(white: 0.07, alpha: 0.55)
    )
}

extension Color {
    static let beansBackground = Color(uiColor: .beansBackground)
    static let beansCard = Color(uiColor: .beansCard)
    static let beansLabel = Color(uiColor: .beansLabel)
    static let beansSecondary = Color(uiColor: .beansSecondary)

    /// 全局说明文字（注释）颜色，跟随次要文字色
    static let beansComment = Color(uiColor: .beansSecondary)
    /// 全局着色：跟随当前配色主题即时变化（所有页面统一生效）
    static var beansAmber: Color { ThemeStore.shared.cachedAmberColor }
    static let beansSage = Color(uiColor: .beansSage)
    static let beansGlassFill = Color(uiColor: .beansGlassFill)
    /// 喜欢 / 收藏红心语义色（独立于品牌强调色与系统危险红）
    static let beansFavorite = Color(uiColor: .beansFavorite)
    /// 播放页等深色背景上的喜欢红心高对比度色
    static let beansFavoriteOnDark = Color(red: 1.00, green: 0.28, blue: 0.36)
    /// 当前配色主题的高亮色（播放器进度点 / 光斑 / 歌词高亮等）
    static var beansHighlight: Color {
        ThemeStore.shared.cachedHighlightColor
    }
}

// MARK: - 配色主题（多套配色，全局统一生效）

enum BeansAccent: String, CaseIterable, Identifiable {
    case amber = "琥珀暖金"
    case mint = "青碧湖绿"
    case pink = "樱粉"
    case sky = "星蓝"
    case violet = "罗兰紫"
    case cyber = "赛博青"
    case peach = "蜜桃粉"
    case gold = "鎏金黑"
    case emerald = "翡翠绿"

    var id: String { rawValue }

    /// 渐变强调色（播放键 / 进度条 / 玻璃光晕）
    var gradientColors: [Color] {
        switch self {
        case .amber:
            return [Color(red: 0.949, green: 0.639, blue: 0.235), Color(red: 0.753, green: 0.478, blue: 0.039)]
        case .mint:
            return [Color(red: 0.42, green: 0.78, blue: 0.62), Color(red: 0.16, green: 0.55, blue: 0.42)]
        case .pink:
            return [Color(red: 0.96, green: 0.56, blue: 0.70), Color(red: 0.82, green: 0.37, blue: 0.56)]
        case .sky:
            return [Color(red: 0.39, green: 0.71, blue: 0.96), Color(red: 0.23, green: 0.48, blue: 0.84)]
        case .violet:
            return [Color(red: 0.70, green: 0.62, blue: 0.86), Color(red: 0.49, green: 0.34, blue: 0.76)]
        case .cyber:
            return [Color(red: 0.25, green: 0.90, blue: 0.85), Color(red: 0.05, green: 0.55, blue: 0.65)]
        case .peach:
            return [Color(red: 1.00, green: 0.62, blue: 0.52), Color(red: 0.95, green: 0.38, blue: 0.55)]
        case .gold:
            return [Color(red: 0.92, green: 0.75, blue: 0.35), Color(red: 0.45, green: 0.33, blue: 0.10)]
        case .emerald:
            return [Color(red: 0.196, green: 0.843, blue: 0.427), Color(red: 0.153, green: 0.658, blue: 0.333)]
        }
    }

    /// 高亮色（渐变首色，用于光斑 / 进度点 / 歌词高亮）
    var highlight: Color {
        gradientColors[0]
    }

    /// 常规着色（图标 / 文字）浅色模式版本：深色调保证浅色背景对比度
    var tintLight: UIColor {
        switch self {
        case .amber: return UIColor(red: 0.72, green: 0.44, blue: 0.03, alpha: 1)   // 深琥珀
        case .mint: return UIColor(red: 0.15, green: 0.53, blue: 0.39, alpha: 1)    // 深湖绿
        case .pink: return UIColor(red: 0.78, green: 0.33, blue: 0.53, alpha: 1)    // 深樱粉
        case .sky: return UIColor(red: 0.20, green: 0.48, blue: 0.84, alpha: 1)     // 深星蓝
        case .violet: return UIColor(red: 0.46, green: 0.34, blue: 0.77, alpha: 1)  // 深罗兰
        case .cyber: return UIColor(red: 0.05, green: 0.48, blue: 0.55, alpha: 1)     // 深赛博青
        case .peach: return UIColor(red: 0.82, green: 0.32, blue: 0.45, alpha: 1)     // 深蜜桃
        case .gold: return UIColor(red: 0.55, green: 0.40, blue: 0.08, alpha: 1)      // 深鎏金
        case .emerald: return UIColor(red: 0.147, green: 0.632, blue: 0.320, alpha: 1)   // 深翡翠 (#32D76D shaded 25%)
        }
    }

    /// 常规着色（图标 / 文字）深色模式版本：亮色调保证深色背景对比度
    var tintDark: UIColor {
        switch self {
        case .amber: return UIColor(red: 0.96, green: 0.70, blue: 0.35, alpha: 1)
        case .mint: return UIColor(red: 0.45, green: 0.80, blue: 0.64, alpha: 1)
        case .pink: return UIColor(red: 0.97, green: 0.60, blue: 0.74, alpha: 1)
        case .sky: return UIColor(red: 0.45, green: 0.72, blue: 0.98, alpha: 1)
        case .violet: return UIColor(red: 0.71, green: 0.62, blue: 0.92, alpha: 1)
        case .cyber: return UIColor(red: 0.35, green: 0.95, blue: 0.88, alpha: 1)
        case .peach: return UIColor(red: 1.00, green: 0.68, blue: 0.58, alpha: 1)
        case .gold: return UIColor(red: 0.94, green: 0.80, blue: 0.45, alpha: 1)
        case .emerald: return UIColor(red: 0.196, green: 0.843, blue: 0.427, alpha: 1)  // #32D76D
        }
    }
}

// MARK: - 全局主题（ObservableObject：一处修改，全 App 即时联动）

final class ThemeStore: ObservableObject {
    static let shared = ThemeStore()

    /// 当前配色主题（@Published：切换后所有观察视图立即重绘）
    @Published var accent: BeansAccent
    /// 自定义全局强调色（色盘任选，nil 表示使用预设主题）
    @Published var customAccentHex: String?

    /// 内存缓存解析后的主题颜色，避免每次渲染同步读取 UserDefaults 或解析 Hex。
    private(set) var cachedAmberUIColor: UIColor = UIColor.beansDynamic(
        light: BeansAccent.emerald.tintLight,
        dark: BeansAccent.emerald.tintDark
    )
    private(set) var cachedAmberColor: Color = Color(uiColor: UIColor.beansDynamic(
        light: BeansAccent.emerald.tintLight,
        dark: BeansAccent.emerald.tintDark
    ))
    private(set) var cachedHighlightColor: Color = BeansAccent.emerald.highlight
    private(set) var cachedAccentGradient: LinearGradient = LinearGradient(
        colors: BeansAccent.emerald.gradientColors,
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    private let customAccentKey = AppSettings.Key.customAccent

    private init() {
        accent = BeansAccent(rawValue: UserDefaults.standard.string(forKey: AccentTheme.key) ?? "") ?? .emerald
        let savedAccent = UserDefaults.standard.string(forKey: customAccentKey)
        // 迁移早先作为默认值的 "#32D76D" 到内置 .emerald 预设，避免锁死预设主题切换
        if savedAccent == nil || savedAccent?.isEmpty == true || (savedAccent?.uppercased() == "#32D76D" && accent == .emerald) {
            customAccentHex = nil
        } else {
            customAccentHex = savedAccent
        }
        rebuildAccentCache()
    }

    func set(_ newAccent: BeansAccent) {
        guard accent != newAccent || customAccentHex != nil else { return }
        accent = newAccent
        customAccentHex = nil
        UserDefaults.standard.set(newAccent.rawValue, forKey: AccentTheme.key)
        UserDefaults.standard.removeObject(forKey: customAccentKey)
        rebuildAccentCache()
    }

    /// 自定义强调色（色盘选色）
    func setCustomAccent(_ hex: String?) {
        let normalized = hex?.isEmpty == true ? nil : hex
        customAccentHex = normalized
        if let normalized {
            UserDefaults.standard.set(normalized, forKey: customAccentKey)
        } else {
            UserDefaults.standard.removeObject(forKey: customAccentKey)
        }
        rebuildAccentCache()
    }

    func clearCustomAccent() {
        setCustomAccent(nil)
    }

    /// 备份恢复后从 UserDefaults 重新加载主题属性并刷新内存颜色缓存。
    func reloadFromDefaults() {
        accent = BeansAccent(rawValue: UserDefaults.standard.string(forKey: AccentTheme.key) ?? "") ?? .emerald
        let savedAccent = UserDefaults.standard.string(forKey: customAccentKey)
        if savedAccent == nil || savedAccent?.isEmpty == true || (savedAccent?.uppercased() == "#32D76D" && accent == .emerald) {
            customAccentHex = nil
        } else {
            customAccentHex = savedAccent
        }
        rebuildAccentCache()
        objectWillChange.send()
    }

    var customAccent: Color? {
        guard let customAccentHex else { return nil }
        return Color(hex: customAccentHex)
    }

    private func rebuildAccentCache() {
        if let customHex = customAccentHex, let uiCustom = UIColor(hex: customHex) {
            let amber = UIColor.beansDynamic(light: uiCustom.shaded(0.25), dark: uiCustom)
            let customColor = Color(uiColor: uiCustom)
            cachedAmberUIColor = amber
            cachedAmberColor = Color(uiColor: amber)
            cachedHighlightColor = customColor
            cachedAccentGradient = LinearGradient(
                colors: [customColor, Color(uiColor: uiCustom.shaded(0.22))],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        } else {
            let amber = UIColor.beansDynamic(light: accent.tintLight, dark: accent.tintDark)
            cachedAmberUIColor = amber
            cachedAmberColor = Color(uiColor: amber)
            cachedHighlightColor = accent.highlight
            cachedAccentGradient = LinearGradient(
                colors: accent.gradientColors,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }
}

/// 当前配色读取 / 写入（持久化到 UserDefaults，统一走 ThemeStore）
enum AccentTheme {
    static let key = AppSettings.Key.accent

    static var current: BeansAccent {
        ThemeStore.shared.accent
    }

    static func set(_ accent: BeansAccent) {
        ThemeStore.shared.set(accent)
    }
}

// MARK: - 强调色渐变

extension LinearGradient {
    /// 强调色渐变（优先遵循自定义强调色，其次跟随配色主题）
    static var beansAccent: LinearGradient {
        ThemeStore.shared.cachedAccentGradient
    }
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

// MARK: - 颜色工具（hex 解析 / 明暗调整，供色盘自定义使用）

extension UIColor {
    convenience init?(hex: String) {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6 || value.count == 8, let raw = UInt64(value, radix: 16) else { return nil }
        let r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat
        if value.count == 8 {
            a = CGFloat((raw >> 24) & 0xFF) / 255
            r = CGFloat((raw >> 16) & 0xFF) / 255
            g = CGFloat((raw >> 8) & 0xFF) / 255
            b = CGFloat(raw & 0xFF) / 255
        } else {
            a = 1
            r = CGFloat((raw >> 16) & 0xFF) / 255
            g = CGFloat((raw >> 8) & 0xFF) / 255
            b = CGFloat(raw & 0xFF) / 255
        }
        self.init(red: r, green: g, blue: b, alpha: a)
    }

    var hexString: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if !getRed(&r, green: &g, blue: &b, alpha: &a) {
            var w: CGFloat = 0
            getWhite(&w, alpha: &a)
            r = w; g = w; b = w
        }
        let cr = Int((min(max(r, 0), 1) * 255).rounded())
        let cg = Int((min(max(g, 0), 1) * 255).rounded())
        let cb = Int((min(max(b, 0), 1) * 255).rounded())
        return String(format: "%02X%02X%02X", cr, cg, cb)
    }

    func shaded(_ amount: CGFloat) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if !getRed(&r, green: &g, blue: &b, alpha: &a) {
            var w: CGFloat = 0
            getWhite(&w, alpha: &a)
            r = w; g = w; b = w
        }
        let k = max(0, 1 - amount)
        return UIColor(red: r * k, green: g * k, blue: b * k, alpha: a)
    }
}

extension Color {
    init?(hex: String) {
        guard let ui = UIColor(hex: hex) else { return nil }
        self.init(uiColor: ui)
    }

    var hexString: String {
        UIColor(self).hexString
    }
}
