import Foundation

/// 读取当前 App 自身的签名到期时间。
///
/// 适用于侧载、以及 Xcode 直接运行（⌘R）装到设备的开发构建——这类包内一定带有
/// `embedded.mobileprovision`，其中的 `ExpirationDate` 就是"什么时候必须重新签名"。
/// 免费 Apple ID 通常是 7 天，付费开发者团队是 1 年。
///
/// App Store 分发包会被剥离该文件；TrollStore 等 ad-hoc 永久签名通常也没有，
/// 此时 `expiry` 返回 nil，调用方应显示为"无法读取"。
enum SigningInfo {
    struct Expiry {
        /// 到期的绝对时间
        let date: Date
        /// 剩余天数：今天到期为 0，已过期为负数
        let remainingDays: Int

        var isExpired: Bool { remainingDays < 0 }
        /// 3 天内到期，值得提醒重新签名
        var isExpiringSoon: Bool { !isExpired && remainingDays <= 3 }
    }

    /// 描述文件到期时间
    static var profileExpiration: Date? { profile?["ExpirationDate"] as? Date }

    /// 剩余天数等信息；读不到描述文件时返回 nil
    static var expiry: Expiry? {
        guard let date = profileExpiration else { return nil }
        let calendar = Calendar.current
        let remaining = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: Date()),
            to: calendar.startOfDay(for: date)
        ).day ?? 0
        return Expiry(date: date, remainingDays: remaining)
    }

    /// 解析包内 `embedded.mobileprovision`。
    /// 该文件是 CMS 签名信封，但内部包裹的是明文 XML plist，直接截取 `<?xml … </plist>` 解析即可。
    /// 只读取一次并缓存。
    private static let profile: [String: Any]? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex)
        else { return nil }

        let plistData = Data(data[start.lowerBound..<end.upperBound])
        return try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
    }()
}
