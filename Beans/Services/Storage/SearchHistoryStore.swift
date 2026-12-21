import Foundation

/// 搜索历史：最近搜索记录，UserDefaults 持久化，最多保留 20 条（按最近优先去重）
@MainActor
final class SearchHistoryStore: ObservableObject {
    static let shared = SearchHistoryStore()

    @Published private(set) var history: [String] = []

    private let defaults = UserDefaults.standard
    private let key = AppSettings.Key.searchHistory
    private let maxCount = 20

    private static let invisibleCharacters = CharacterSet(charactersIn: "\u{200B}\u{200C}\u{200D}\u{2060}\u{FEFF}\u{2006}")

    private init() {
        let raw = defaults.stringArray(forKey: key) ?? []
        let cleaned = Self.deduplicated(raw, limit: maxCount)
        history = cleaned
        if cleaned != raw {
            defaults.set(cleaned, forKey: key)
        }
    }

    /// 清理输入法残留的零宽字符/特殊空格，并将连续空白折叠为单个空格
    private static func cleanedKeyword(_ raw: String) -> String {
        let stripped = raw
            .precomposedStringWithCanonicalMapping
            .unicodeScalars
            .filter { !invisibleCharacters.contains($0) && !CharacterSet.controlCharacters.contains($0) }
        let joined = String(String.UnicodeScalarView(stripped))
        let parts = joined.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        return parts.joined(separator: " ")
    }

    /// 归一化比较键：忽略大小写与全角/半角差异
    private static func normalizedKey(_ raw: String) -> String {
        let cleaned = cleanedKeyword(raw)
        let halfWidth = cleaned.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? cleaned
        return halfWidth.lowercased()
    }

    private static func deduplicated(_ items: [String], limit: Int) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in items {
            let cleaned = cleanedKeyword(item)
            guard !cleaned.isEmpty else { continue }
            let normKey = normalizedKey(cleaned)
            if seen.insert(normKey).inserted {
                result.append(cleaned)
                if result.count >= limit { break }
            }
        }
        return result
    }

    /// 记录一次搜索（规范化并去重后置顶）
    func record(_ keyword: String) {
        let cleaned = Self.cleanedKeyword(keyword)
        guard !cleaned.isEmpty else { return }
        let targetKey = Self.normalizedKey(cleaned)
        history.removeAll { Self.normalizedKey($0) == targetKey }
        history.insert(cleaned, at: 0)
        if history.count > maxCount {
            history.removeLast(history.count - maxCount)
        }
        defaults.set(history, forKey: key)
    }

    /// 删除单条历史
    func remove(_ keyword: String) {
        let targetKey = Self.normalizedKey(keyword)
        history.removeAll { $0 == keyword || Self.normalizedKey($0) == targetKey }
        defaults.set(history, forKey: key)
    }

    /// 清空全部历史
    func clear() {
        history = []
        defaults.removeObject(forKey: key)
    }
}
