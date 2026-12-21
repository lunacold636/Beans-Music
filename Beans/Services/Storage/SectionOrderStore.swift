import Foundation

// MARK: - 板块自定义排序（音乐库板块顺序可拖动调整并持久化）

enum SectionOrderStore {
    static let libraryKey = AppSettings.Key.librarySectionOrder

    static let libraryDefaults = ["我的歌单", "最近播放"]

    static func load(_ key: String, defaults: [String]) -> [String] {
        let raw = UserDefaults.standard.stringArray(forKey: key) ?? defaults
        var seen = Set<String>()
        var order: [String] = []
        for item in raw where defaults.contains(item) && seen.insert(item).inserted {
            order.append(item)
        }
        for item in defaults where seen.insert(item).inserted {
            order.append(item)
        }
        return order.isEmpty ? defaults : order
    }

    static func save(_ key: String, _ order: [String]) {
        UserDefaults.standard.set(order, forKey: key)
    }
}
