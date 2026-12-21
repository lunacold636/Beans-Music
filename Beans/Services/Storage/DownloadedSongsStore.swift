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
    private var storeGeneration: UInt64 = 0
    private let downloadsDirectory: URL
    private let indexFileURL: URL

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
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        downloadsDirectory = docs.appendingPathComponent("Downloads", isDirectory: true)
        indexFileURL = downloadsDirectory.appendingPathComponent("index.json")
        try? FileManager.default.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
        Self.excludeFromBackup(downloadsDirectory)
        loadIndex()
    }

    func fileURL(for item: DownloadedSong) -> URL? {
        let url = downloadsDirectory.appendingPathComponent(item.fileName)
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
        let ext = fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).isEmpty
            ? quality.defaultFileExtension
            : fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let stem = Self.sanitizedFileStem(song: song, quality: quality)
        let fileName = "\(stem).\(ext)"
        let previous = match(song)
        let previousFileName = previous?.fileName
        let dir = downloadsDirectory
        let expectedGeneration = storeGeneration

        let size: Int64 = try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                let fm = FileManager.default
                do {
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    let destURL = dir.appendingPathComponent(fileName)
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
                    if let previousFileName, previousFileName != fileName {
                        let oldURL = dir.appendingPathComponent(previousFileName)
                        try? fm.removeItem(at: oldURL)
                    }
                    continuation.resume(returning: bytes)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        // 若拷贝期间执行了 deleteAll()，放弃写入索引并清理残留文件，避免产生幽灵条目
        guard storeGeneration == expectedGeneration else {
            let staleURL = dir.appendingPathComponent(fileName)
            ioQueue.async {
                try? FileManager.default.removeItem(at: staleURL)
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
        persistIndex(items)
        return record
    }

    func delete(_ item: DownloadedSong) {
        let url = downloadsDirectory.appendingPathComponent(item.fileName)
        items.removeAll { $0.id == item.id }
        let snapshot = items
        ioQueue.async { [indexFileURL] in
            try? FileManager.default.removeItem(at: url)
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: indexFileURL, options: .atomic)
            }
        }
    }

    func deleteAll() {
        storeGeneration &+= 1
        items = []
        ioQueue.async { [downloadsDirectory, indexFileURL] in
            let fm = FileManager.default
            if let files = try? fm.contentsOfDirectory(at: downloadsDirectory, includingPropertiesForKeys: nil) {
                for file in files where file.lastPathComponent != "index.json" {
                    try? fm.removeItem(at: file)
                }
            }
            if let data = try? JSONEncoder().encode([DownloadedSong]()) {
                try? data.write(to: indexFileURL, options: .atomic)
            }
        }
    }

    /// 异步生成一份适合导出到 iOS「文件」App 的可读临时副本（歌名 - 歌手.ext），避免主线程拷贝大 FLAC 卡顿。
    func makeExportCopyAsync(for item: DownloadedSong) async -> URL? {
        guard let source = fileURL(for: item) else { return nil }
        let ext = source.pathExtension.isEmpty ? item.quality.defaultFileExtension : source.pathExtension
        let safeBase = Self.sanitizedExportName(song: item.song)
        return await withCheckedContinuation { continuation in
            ioQueue.async {
                let fm = FileManager.default
                let dir = fm.temporaryDirectory.appendingPathComponent("BeansExport", isDirectory: true)
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
                // 清理上一次残留的临时导出副本，避免 tmp 持续堆积
                if let staleFiles = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                    for stale in staleFiles {
                        try? fm.removeItem(at: stale)
                    }
                }
                let dest = dir.appendingPathComponent("\(safeBase).\(ext)")
                try? fm.removeItem(at: dest)
                do {
                    try fm.copyItem(at: source, to: dest)
                    continuation.resume(returning: dest)
                } catch {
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

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexFileURL),
              let saved = try? JSONDecoder().decode([DownloadedSong].self, from: data) else {
            items = []
            return
        }
        let fm = FileManager.default
        let valid = saved.filter { fm.fileExists(atPath: downloadsDirectory.appendingPathComponent($0.fileName).path) }
        items = valid
        if valid.count != saved.count {
            persistIndex(valid)
        }
    }

    private func persistIndex(_ snapshot: [DownloadedSong]) {
        ioQueue.async { [indexFileURL] in
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: indexFileURL, options: .atomic)
        }
    }

    private static func sanitizedFileStem(song: Song, quality: BeansAudioQuality) -> String {
        let key: String
        if let mid = song.qqMid, !mid.isEmpty {
            key = "qq_\(mid)_\(quality.qqBR)"
        } else {
            key = "song_\(song.id)_\(quality.qqBR)"
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        return key.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }.map(String.init).joined()
    }

    private nonisolated static func excludeFromBackup(_ url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }
}
