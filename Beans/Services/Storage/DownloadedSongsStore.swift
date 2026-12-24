import Foundation

/// 持久化保存到本机 `Documents/Downloads/` 的单首已下载歌曲记录。
struct DownloadedSong: Identifiable, Codable, Hashable {
    let song: Song
    /// 相对 `Documents/Downloads/` 的文件名（避免容器路径变化失效）
    let fileName: String
    let quality: BeansAudioQuality
    let fileSize: Int64
    let downloadedAt: Date

    var id: String { song.identityKey }

    private enum CodingKeys: String, CodingKey {
        case song, fileName, quality, fileSize, downloadedAt
    }

    init(song: Song, fileName: String, quality: BeansAudioQuality, fileSize: Int64, downloadedAt: Date) {
        self.song = song
        self.fileName = fileName
        self.quality = quality
        self.fileSize = fileSize
        self.downloadedAt = downloadedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        song = try c.decode(Song.self, forKey: .song)
        fileName = try c.decode(String.self, forKey: .fileName)
        quality = (try? c.decodeIfPresent(BeansAudioQuality.self, forKey: .quality)) ?? .standard
        fileSize = (try? c.decodeIfPresent(Int64.self, forKey: .fileSize)) ?? 0
        downloadedAt = (try? c.decodeIfPresent(Date.self, forKey: .downloadedAt)) ?? Date()
    }

    var qualityBadge: String {
        switch quality {
        case .hires:
            return "Hi-Res"
        case .lossless:
            return "SQ"
        case .exhigh, .higher:
            return "HQ"
        case .standard:
            return "标准"
        }
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }
}

/// 持久化离线下载库：文件保存在 `Documents/Downloads/`（不受 30GB 播放缓存 LRU 淘汰，也不易被系统清理）。
@MainActor
final class DownloadedSongsStore: ObservableObject {
    static let shared = DownloadedSongsStore()

    @Published private(set) var items: [DownloadedSong] = []

    private let ioQueue = DispatchQueue(label: "Beans.DownloadedSongsStore.io", qos: .utility)
    private let exportQueue = DispatchQueue(label: "Beans.DownloadedSongsStore.export", qos: .userInitiated)
    private var storeGeneration: UInt64 = 0
    private var isIndexLoaded = false
    private var indexLoadContinuations: [CheckedContinuation<Void, Never>] = []
    private var pendingSavedRecords: [DownloadedSong] = []
    private var pendingDeletedIDs: Set<String> = []
    private let downloadsDirectory: URL
    private let indexDirectory: URL
    private let indexFileURL: URL
    private let legacyIndexFileURL: URL

    private nonisolated static let allowedExtensions: Set<String> = ["flac", "mp3", "m4a", "aac", "ogg", "wav"]
    private nonisolated static let exportRetentionSeconds: TimeInterval = 3600

    var songs: [Song] {
        items.map(\.song)
    }

    var totalBytes: Int64 {
        items.reduce(0) { $0 + $1.fileSize }
    }

    var formattedTotalSize: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }

    private init() {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        downloadsDirectory = docs.appendingPathComponent("Downloads", isDirectory: true)
        legacyIndexFileURL = downloadsDirectory.appendingPathComponent("index.json")

        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? docs
        indexDirectory = appSupport.appendingPathComponent("BeansDownloads", isDirectory: true)
        indexFileURL = indexDirectory.appendingPathComponent("index.json")

        try? fm.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: indexDirectory, withIntermediateDirectories: true)
        Self.excludeFromBackup(downloadsDirectory)
        Self.excludeFromBackup(indexDirectory)
        loadIndexAsync()
    }

    /// 校验并解析 `Documents/Downloads/` 内的安全文件 URL，防止用户篡改索引造成路径穿越。
    func resolvedFileURL(for fileName: String) -> URL? {
        Self.resolvedFileURL(for: fileName, in: downloadsDirectory)
    }

    private nonisolated static func resolvedFileURL(for fileName: String, in directory: URL) -> URL? {
        guard !fileName.isEmpty,
              !fileName.contains("/"),
              !fileName.contains("\\"),
              !fileName.contains("\0"),
              !fileName.contains(".."),
              fileName != "." else {
            return nil
        }
        let basePath = directory.standardizedFileURL.path
        let prefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
        let candidate = directory.appendingPathComponent(fileName)
        let candidatePath = candidate.standardizedFileURL.path
        guard candidatePath.hasPrefix(prefix),
              candidate.lastPathComponent == fileName else {
            return nil
        }
        return candidate
    }

    func waitUntilLoaded() async {
        if isIndexLoaded { return }
        await withCheckedContinuation { continuation in
            if isIndexLoaded {
                continuation.resume()
            } else {
                indexLoadContinuations.append(continuation)
            }
        }
    }

    private func resumeIndexLoadWaiters() {
        guard !indexLoadContinuations.isEmpty else { return }
        let waiters = indexLoadContinuations
        indexLoadContinuations.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    func fileURL(for item: DownloadedSong) -> URL? {
        guard let url = resolvedFileURL(for: item.fileName) else { return nil }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func fileURL(for song: Song) -> URL? {
        guard let item = match(song) else { return nil }
        return fileURL(for: item)
    }

    func isDownloaded(_ song: Song) -> Bool {
        fileURL(for: song) != nil
    }

    func match(_ song: Song) -> DownloadedSong? {
        if let mid = song.qqMid, !mid.isEmpty,
           let byMid = items.first(where: { $0.song.qqMid == mid }) {
            return byMid
        }
        return items.first(where: { $0.song.identityKey == song.identityKey })
    }

    /// 将临时下载完成的音频在后台串行队列中原子持久化到 `Documents/Downloads/` 并更新索引（不阻塞主线程，且与 delete 串行避免竞态）。
    @discardableResult
    func saveDownloadedFileAsync(
        from sourceURL: URL,
        song: Song,
        quality: BeansAudioQuality,
        fileExtension: String
    ) async throws -> DownloadedSong {
        let ext = Self.sanitizedExtension(fileExtension, fallback: quality.defaultFileExtension)
        let stem = Self.sanitizedFileStem(song: song, quality: quality)
        let fileName = "\(stem).\(ext)"
        guard let destURL = resolvedFileURL(for: fileName) else {
            throw BeansAPIError.unknown("无效的下载文件名")
        }
        let previous = match(song)
        let previousFileName = previous?.fileName
        let dir = downloadsDirectory
        let expectedGeneration = storeGeneration

        let size: Int64 = try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                let fm = FileManager.default
                do {
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    let stagingURL = dir.appendingPathComponent(".\(stem).\(UUID().uuidString).tmp")
                    defer { try? fm.removeItem(at: stagingURL) }
                    try fm.copyItem(at: sourceURL, to: stagingURL)
                    if fm.fileExists(atPath: destURL.path) {
                        _ = try fm.replaceItemAt(destURL, withItemAt: stagingURL)
                    } else {
                        try fm.moveItem(at: stagingURL, to: destURL)
                    }
                    Self.excludeFromBackup(destURL)
                    let attrs = try? fm.attributesOfItem(atPath: destURL.path)
                    let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                    continuation.resume(returning: bytes)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        // 若拷贝期间执行了 deleteAll()，放弃写入索引并清理残留文件，避免产生幽灵条目
        guard storeGeneration == expectedGeneration else {
            ioQueue.async {
                try? FileManager.default.removeItem(at: destURL)
            }
            throw CancellationError()
        }

        let record = DownloadedSong(
            song: song,
            fileName: fileName,
            quality: quality,
            fileSize: size,
            downloadedAt: Date()
        )
        items.removeAll { existing in
            existing.song.identityKey == song.identityKey
                || (!(existing.song.qqMid ?? "").isEmpty && existing.song.qqMid == song.qqMid)
        }
        items.insert(record, at: 0)
        if !isIndexLoaded {
            pendingDeletedIDs.remove(record.id)
            pendingSavedRecords.removeAll { existing in
                existing.song.identityKey == song.identityKey
                    || (!(existing.song.qqMid ?? "").isEmpty && existing.song.qqMid == song.qqMid)
            }
            pendingSavedRecords.insert(record, at: 0)
        }
        // 仅在索引更新落盘后再清理旧文件名，防止 deleteAll 或写入失败时丢失唯一有效文件
        let obsoleteURL: URL? = {
            guard let previousFileName, previousFileName != fileName else { return nil }
            return Self.resolvedFileURL(for: previousFileName, in: dir)
        }()
        persistIndex(items, removingAfterPersist: obsoleteURL)
        return record
    }

    func delete(_ item: DownloadedSong) {
        let url = resolvedFileURL(for: item.fileName)
        items.removeAll { $0.id == item.id }
        if !isIndexLoaded {
            pendingSavedRecords.removeAll { $0.id == item.id }
            pendingDeletedIDs.insert(item.id)
        }
        let snapshot = items
        let shouldPersist = isIndexLoaded
        let targetIndexDir = indexDirectory
        let targetIndexURL = indexFileURL
        ioQueue.async {
            if let url {
                try? FileManager.default.removeItem(at: url)
            }
            if shouldPersist, let data = try? JSONEncoder().encode(snapshot) {
                try? FileManager.default.createDirectory(at: targetIndexDir, withIntermediateDirectories: true)
                try? data.write(to: targetIndexURL, options: .atomic)
            }
        }
    }

    func deleteAll() {
        storeGeneration &+= 1
        isIndexLoaded = true
        resumeIndexLoadWaiters()
        pendingSavedRecords.removeAll()
        pendingDeletedIDs.removeAll()
        items = []
        let targetDownloadsDir = downloadsDirectory
        let targetIndexDir = indexDirectory
        let targetIndexURL = indexFileURL
        let targetLegacyIndexURL = legacyIndexFileURL
        ioQueue.async {
            let fm = FileManager.default
            if let files = try? fm.contentsOfDirectory(at: targetDownloadsDir, includingPropertiesForKeys: nil) {
                for file in files {
                    try? fm.removeItem(at: file)
                }
            }
            try? fm.removeItem(at: targetLegacyIndexURL)
            if let data = try? JSONEncoder().encode([DownloadedSong]()) {
                try? fm.createDirectory(at: targetIndexDir, withIntermediateDirectories: true)
                try? data.write(to: targetIndexURL, options: .atomic)
            }
        }
    }

    /// 异步生成一份适合导出到 iOS「文件」App 的可读临时副本（独立队列 + 独立子目录，支持并发导出不互相覆盖）。
    func makeExportCopyAsync(for item: DownloadedSong) async -> URL? {
        guard let source = fileURL(for: item) else { return nil }
        let ext = Self.sanitizedExtension(source.pathExtension, fallback: item.quality.defaultFileExtension)
        let safeBase = Self.sanitizedExportName(song: item.song)
        return await withCheckedContinuation { continuation in
            exportQueue.async {
                let fm = FileManager.default
                let rootDir = fm.temporaryDirectory.appendingPathComponent("BeansExport", isDirectory: true)
                try? fm.createDirectory(at: rootDir, withIntermediateDirectories: true)
                // 仅清理超过 1 小时的过期导出子目录/文件，避免并发导出相互误删
                let cutoff = Date().addingTimeInterval(-Self.exportRetentionSeconds)
                if let entries = try? fm.contentsOfDirectory(
                    at: rootDir,
                    includingPropertiesForKeys: [.contentModificationDateKey],
                    options: [.skipsHiddenFiles]
                ) {
                    for entry in entries {
                        let vals = try? entry.resourceValues(forKeys: [.contentModificationDateKey])
                        let modified = vals?.contentModificationDate ?? .distantPast
                        if modified < cutoff {
                            try? fm.removeItem(at: entry)
                        }
                    }
                }
                let runDir = rootDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
                do {
                    try fm.createDirectory(at: runDir, withIntermediateDirectories: true)
                    let dest = runDir.appendingPathComponent("\(safeBase).\(ext)")
                    try fm.copyItem(at: source, to: dest)
                    continuation.resume(returning: dest)
                } catch {
                    try? fm.removeItem(at: runDir)
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func sanitizedExportName(song: Song) -> String {
        let raw = "\(song.name) - \(song.artists)"
        let cleanedScalars = raw.unicodeScalars.map { scalar -> Character in
            if CharacterSet.controlCharacters.contains(scalar) || scalar == "/" || scalar == ":" || scalar == "\\" {
                return "-"
            }
            return Character(scalar)
        }
        var name = String(cleanedScalars)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        if name.isEmpty {
            name = "song-\(song.id)"
        }
        // APFS 单段文件名上限 255 字节，预留扩展名空间截断到 180 UTF-8 字节内
        var result = ""
        var byteCount = 0
        for ch in name {
            let chBytes = String(ch).utf8.count
            if byteCount + chBytes > 180 { break }
            result.append(ch)
            byteCount += chBytes
        }
        return result.isEmpty ? "song" : result
    }

    private func loadIndexAsync() {
        let expectedGeneration = storeGeneration
        let targetDownloadsDir = downloadsDirectory
        let targetIndexDir = indexDirectory
        let targetIndexURL = indexFileURL
        let targetLegacyIndexURL = legacyIndexFileURL

        ioQueue.async { [weak self] in
            let fm = FileManager.default
            let sourceURL: URL?
            let migratingFromLegacy: Bool
            if fm.fileExists(atPath: targetIndexURL.path) {
                sourceURL = targetIndexURL
                migratingFromLegacy = false
            } else if fm.fileExists(atPath: targetLegacyIndexURL.path) {
                sourceURL = targetLegacyIndexURL
                migratingFromLegacy = true
            } else {
                sourceURL = nil
                migratingFromLegacy = false
            }

            guard let sourceURL else {
                Task { @MainActor [weak self] in
                    self?.finishIndexLoad(
                        loaded: [],
                        needsPersist: false,
                        expectedGeneration: expectedGeneration
                    )
                }
                return
            }

            guard let data = try? Data(contentsOf: sourceURL) else {
                Task { @MainActor [weak self] in
                    BeansLogger.shared.log("读取下载索引失败：\(sourceURL.lastPathComponent)", level: .warn)
                    self?.finishIndexLoad(
                        loaded: [],
                        needsPersist: false,
                        expectedGeneration: expectedGeneration
                    )
                }
                return
            }

            let saved: [DownloadedSong]
            do {
                saved = try JSONDecoder().decode([DownloadedSong].self, from: data)
            } catch {
                // 保留损坏索引的备份，避免静默清空丢失记录
                let backupURL = targetIndexDir.appendingPathComponent("index.corrupt.json")
                try? fm.createDirectory(at: targetIndexDir, withIntermediateDirectories: true)
                try? data.write(to: backupURL, options: .atomic)
                let message = error.localizedDescription
                Task { @MainActor [weak self] in
                    BeansLogger.shared.log("下载索引解析失败，已备份到 index.corrupt.json：\(message)", level: .error)
                    self?.finishIndexLoad(
                        loaded: [],
                        needsPersist: false,
                        expectedGeneration: expectedGeneration
                    )
                }
                return
            }

            let valid = saved.filter { entry in
                guard let url = Self.resolvedFileURL(for: entry.fileName, in: targetDownloadsDir) else {
                    return false
                }
                return fm.fileExists(atPath: url.path)
            }

            var migratedSuccessfully = false
            if migratingFromLegacy {
                do {
                    try fm.createDirectory(at: targetIndexDir, withIntermediateDirectories: true)
                    let encoded = try JSONEncoder().encode(valid)
                    try encoded.write(to: targetIndexURL, options: .atomic)
                    try? fm.removeItem(at: targetLegacyIndexURL)
                    migratedSuccessfully = true
                } catch {
                    // 迁移失败时保留旧文件供下次启动重试
                }
            }

            let needsPersist = valid.count != saved.count && (!migratingFromLegacy || !migratedSuccessfully)
            Task { @MainActor [weak self] in
                self?.finishIndexLoad(
                    loaded: valid,
                    needsPersist: needsPersist,
                    expectedGeneration: expectedGeneration
                )
            }
        }
    }

    private func finishIndexLoad(
        loaded: [DownloadedSong],
        needsPersist: Bool,
        expectedGeneration: UInt64
    ) {
        guard storeGeneration == expectedGeneration else {
            resumeIndexLoadWaiters()
            return
        }
        isIndexLoaded = true
        resumeIndexLoadWaiters()
        let hadPending = !pendingSavedRecords.isEmpty || !pendingDeletedIDs.isEmpty
        var merged = loaded
        if !pendingDeletedIDs.isEmpty {
            merged.removeAll { pendingDeletedIDs.contains($0.id) }
        }
        if !pendingSavedRecords.isEmpty {
            let pendingIDs = Set(pendingSavedRecords.map(\.id))
            let pendingMids = Set(pendingSavedRecords.compactMap { entry in
                let mid = entry.song.qqMid ?? ""
                return mid.isEmpty ? nil : mid
            })
            merged.removeAll { existing in
                pendingIDs.contains(existing.id)
                    || (!(existing.song.qqMid ?? "").isEmpty && pendingMids.contains(existing.song.qqMid ?? ""))
            }
            merged.insert(contentsOf: pendingSavedRecords, at: 0)
        }
        pendingSavedRecords.removeAll()
        pendingDeletedIDs.removeAll()
        items = merged
        if needsPersist || hadPending {
            persistIndex(merged)
        }
    }

    private func persistIndex(_ snapshot: [DownloadedSong], removingAfterPersist obsoleteURL: URL? = nil) {
        let shouldPersist = isIndexLoaded
        let targetIndexDir = indexDirectory
        let targetIndexURL = indexFileURL
        ioQueue.async {
            if shouldPersist, let data = try? JSONEncoder().encode(snapshot) {
                try? FileManager.default.createDirectory(at: targetIndexDir, withIntermediateDirectories: true)
                do {
                    try data.write(to: targetIndexURL, options: .atomic)
                    if let obsoleteURL {
                        try? FileManager.default.removeItem(at: obsoleteURL)
                    }
                } catch {
                    // 索引落盘失败时保留旧文件，避免下次启动丢失记录
                }
            }
        }
    }

    private nonisolated static func sanitizedExtension(_ raw: String, fallback: String) -> String {
        let cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
        if allowedExtensions.contains(cleaned) {
            return cleaned
        }
        let cleanedFallback = fallback.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
        return allowedExtensions.contains(cleanedFallback) ? cleanedFallback : "mp3"
    }

    private static func sanitizedFileStem(song: Song, quality: BeansAudioQuality) -> String {
        let key: String
        if let mid = song.qqMid, !mid.isEmpty {
            key = "qq_\(mid)_\(quality.qqBR)"
        } else {
            let hashSource = "\(song.identityKey)|\(song.name)|\(song.artists)|\(song.album)"
            let hashHex = String(fnv1a64(hashSource), radix: 16)
            key = "song_\(song.id)_\(hashHex)_\(quality.qqBR)"
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        return key.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }.map(String.init).joined()
    }

    /// 跨启动稳定的 64 位 FNV-1a 哈希，避免无 `qqMid` 且 `id == 0` 的不同歌曲文件名冲突。
    private static func fnv1a64(_ string: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return hash
    }

    private nonisolated static func excludeFromBackup(_ url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }
}
