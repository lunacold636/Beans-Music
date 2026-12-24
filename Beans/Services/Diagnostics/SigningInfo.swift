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
    struct Expiry: Sendable {
        /// 到期的绝对时间
        let date: Date
        /// 计算快照对应的剩余秒数
        let remainingSeconds: TimeInterval
        /// 剩余天数（按真实剩余时长向上取整天数，不足 24 小时但未过期为 0 或可结合 remainingHours 展示；已过期为负数或 0）
        let remainingDays: Int
        /// 剩余小时数（不足 24 小时时用于精准提示）
        let remainingHours: Int
        /// 是否已过期（基于同一次时间采样，避免跨边界抖动）
        let isExpired: Bool

        /// 3 天内到期，值得提醒重新签名
        var isExpiringSoon: Bool { !isExpired && remainingSeconds <= 3 * 86_400 }

        var remainingSummaryText: String {
            if isExpired {
                return "已过期"
            }
            if remainingSeconds < 3600 {
                let mins = max(1, Int(ceil(remainingSeconds / 60)))
                return "剩 \(mins) 分钟"
            }
            if remainingSeconds < 86_400 {
                return "剩 \(max(1, remainingHours)) 小时"
            }
            return "剩 \(remainingDays) 天"
        }
    }

    /// 描述文件到期时间
    static var profileExpiration: Date? { cachedExpirationDate }

    /// 剩余天数等信息；读不到描述文件时返回 nil
    static var expiry: Expiry? {
        guard let date = profileExpiration else { return nil }
        let now = Date()
        let delta = date.timeIntervalSince(now)
        let expired = delta <= 0
        let days = expired ? Int(floor(delta / 86_400)) : Int(floor(delta / 86_400))
        let hours = expired ? 0 : Int(ceil(delta / 3600))
        return Expiry(
            date: date,
            remainingSeconds: delta,
            remainingDays: days,
            remainingHours: hours,
            isExpired: expired
        )
    }

    /// 解析包内 `embedded.mobileprovision` 的 `ExpirationDate` 并缓存为 Sendable 的 `Date?`。
    /// 兼容普通连续 DER 编码与部分侧载签名器生成的 BER 分块 OCTET STRING。
    private static let cachedExpirationDate: Date? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url)
        else { return nil }

        if let plist = extractPlist(from: data) {
            return plist["ExpirationDate"] as? Date
        }
        return nil
    }()

    private static func extractPlist(from data: Data) -> [String: Any]? {
        let xmlStartToken = Data("<?xml".utf8)
        let xmlEndToken = Data("</plist>".utf8)
        guard let start = data.range(of: xmlStartToken),
              let end = data.range(of: xmlEndToken, in: start.lowerBound..<data.endIndex)
        else { return nil }

        let rawSlice = Data(data[start.lowerBound..<end.upperBound])
        if let dict = try? PropertyListSerialization.propertyList(from: rawSlice, format: nil) as? [String: Any] {
            return dict
        }

        // 兜底：部分流式 CMS 工具采用 BER 构造型 OCTET STRING (0x24 0x80)，在 XML 中间夹杂 `0x04 <len>` 分块头。
        // 过滤非 XML 控制字节与 ASN.1 块头后重试解析。
        let cleaned = stripBERChunkFraming(from: rawSlice)
        return try? PropertyListSerialization.propertyList(from: cleaned, format: nil) as? [String: Any]
    }

    private static func stripBERChunkFraming(from slice: Data) -> Data {
        let bytes = [UInt8](slice)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x04, i + 1 < bytes.count {
                let lenByte = bytes[i + 1]
                if lenByte < 0x80 {
                    i += 2
                    continue
                } else {
                    let countOfLenBytes = Int(lenByte & 0x7F)
                    if countOfLenBytes >= 1, countOfLenBytes <= 4, i + 2 + countOfLenBytes <= bytes.count {
                        i += 2 + countOfLenBytes
                        continue
                    }
                }
            }
            if b == 0x00, i + 1 < bytes.count, bytes[i + 1] == 0x00 {
                i += 2
                continue
            }
            if b == 0x09 || b == 0x0A || b == 0x0D || b >= 0x20 {
                out.append(b)
            }
            i += 1
        }
        return Data(out)
    }
}
