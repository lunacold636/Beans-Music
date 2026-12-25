import Foundation

/// 通用线程安全磁盘 JSON 缓存：统一收口 NSLock、后台串行落盘、未就绪前脏键合并、LRU 淘汰与旧 UserDefaults 迁移。
final class DiskJSONCache<Value: Codable> {
    private let fileURL: URL
    private let directoryURL: URL
    private let legacyDefaultsKey: String?
    private let maxEntries: Int?
    private let timestamp: ((Value) -> Date)?

    private let lock = NSLock()
    private let queue: DispatchQueue
    private var entries: [String: Value] = [:]
    private var isLoaded = false
    private var dirtyKeys: Set<String> = []
    private var clearedKeys: Set<String> = []
    private var clearedPrefixes: Set<String> = []

    init(
        directory: URL,
        fileName: String,
        legacyDefaultsKey: String? = nil,
        maxEntries: Int? = nil,
        timestamp: ((Value) -> Date)? = nil,
        queueLabel: String
    ) {
        self.directoryURL = directory
        self.fileURL = directory.appendingPathComponent(fileName)
        self.legacyDefaultsKey = legacyDefaultsKey
        self.maxEntries = maxEntries
        self.timestamp = timestamp
        self.queue = DispatchQueue(label: queueLabel, qos: .utility)

        queue.async { [self] in
            loadFromDisk()
        }
    }

    func waitUntilLoaded() async {
        let alreadyLoaded = lock.withLock { isLoaded }
        if alreadyLoaded { return }
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume()
            }
        }
    }

    func value(forKey key: String) -> Value? {
        lock.withLock { entries[key] }
    }

    func set(_ value: Value, forKey key: String) {
        lock.withLock {
            entries[key] = value
            if !isLoaded {
                dirtyKeys.insert(key)
                clearedKeys.remove(key)
            }
            trimLocked()
        }
        persistAsync()
    }

    func remove(forKey key: String) {
        lock.withLock {
            entries.removeValue(forKey: key)
            if !isLoaded {
                dirtyKeys.insert(key)
                clearedKeys.insert(key)
            }
        }
        persistAsync()
    }

    func removeAll(matchingPrefix prefix: String) {
        lock.withLock {
            entries = entries.filter { !$0.key.hasPrefix(prefix) }
            if !isLoaded {
                clearedPrefixes.insert(prefix)
                dirtyKeys = dirtyKeys.filter { !$0.hasPrefix(prefix) }
            }
        }
        persistAsync()
    }

    private func trimLocked() {
        guard let maxEntries, let timestamp, entries.count > maxEntries else { return }
        let sortedKeys = entries.sorted { timestamp($0.value) > timestamp($1.value) }.map(\.key)
        for staleKey in sortedKeys.dropFirst(maxEntries) {
            entries.removeValue(forKey: staleKey)
        }
    }

    private func loadFromDisk() {
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        var loaded: [String: Value] = [:]
        var migrated = false
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([String: Value].self, from: data) {
            loaded = decoded
        } else if let legacyKey = legacyDefaultsKey,
                  let legacy = UserDefaults.standard.data(forKey: legacyKey),
                  let decoded = try? JSONDecoder().decode([String: Value].self, from: legacy) {
            loaded = decoded
            migrated = true
            try? legacy.write(to: fileURL, options: .atomic)
            UserDefaults.standard.removeObject(forKey: legacyKey)
        }

        let snapshotToPersist: [String: Value]? = lock.withLock {
            let hadMutations = !dirtyKeys.isEmpty || !clearedKeys.isEmpty || !clearedPrefixes.isEmpty
            if !clearedPrefixes.isEmpty {
                loaded = loaded.filter { pair in
                    !clearedPrefixes.contains(where: { pair.key.hasPrefix($0) })
                }
            }
            for key in clearedKeys {
                loaded.removeValue(forKey: key)
            }
            for key in dirtyKeys {
                if let current = entries[key] {
                    loaded[key] = current
                } else {
                    loaded.removeValue(forKey: key)
                }
            }
            entries = loaded
            trimLocked()
            dirtyKeys.removeAll()
            clearedKeys.removeAll()
            clearedPrefixes.removeAll()
            isLoaded = true
            return (hadMutations || migrated) ? entries : nil
        }

        if let snapshotToPersist, let data = try? JSONEncoder().encode(snapshotToPersist) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    private func persistAsync() {
        queue.async { [self] in
            let snapshot: [String: Value]? = lock.withLock { isLoaded ? entries : nil }
            guard let snapshot, let data = try? JSONEncoder().encode(snapshot) else { return }
            try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
