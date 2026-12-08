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
final class DownloadedSongsStore: ObservableObject {
    static let shared = DownloadedSongsStore()

    @Published private(set) var items: [DownloadedSong] = []

    private let ioQueue = DispatchQueue(label: "Beans.DownloadedSongsStore.io", qos: .utility)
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

    /// 将临时下载完成的音频持久化到 `Documents/Downloads/` 并更新索引。
    @MainActor
    @discardableResult
    func saveDownloadedFile(
        from sourceURL: URL,
        song: Song,
        quality: BeansAudioQuality,
        fileExtension: String
    ) throws -> DownloadedSong {
        let fm = FileManager.default
        try fm.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)

        let ext = fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).isEmpty
            ? quality.defaultFileExtension
            : fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let stem = Self.sanitizedFileStem(song: song, quality: quality)
        let fileName = "\(stem).\(ext)"
        let destURL = downloadsDirectory.appendingPathComponent(fileName)

        // 若同一首歌已有旧文件且文件名不同，先记下旧路径以便替换成功后清理。
        let previous = match(song)
        if fm.fileExists(atPath: destURL.path) {
            try fm.removeItem(at: destURL)
        }
        try fm.copyItem(at: sourceURL, to: destURL)
        Self.excludeFromBackup(destURL)

        let attrs = try? fm.attributesOfItem(atPath: destURL.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

        if let previous, previous.fileName != fileName {
            let oldURL = downloadsDirectory.appendingPathComponent(previous.fileName)
            try? fm.removeItem(at: oldURL)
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
                || (existing.song.qqMid != nil && song.qqMid != nil && existing.song.qqMid == song.qqMid)
        }
        items.insert(record, at: 0)
        persistIndex(items)
        return record
    }

    @MainActor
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

    @MainActor
    func deleteAll() {
        let fileNames = items.map(\.fileName)
        items = []
        ioQueue.async { [downloadsDirectory, indexFileURL] in
            let fm = FileManager.default
            for name in fileNames {
                try? fm.removeItem(at: downloadsDirectory.appendingPathComponent(name))
            }
            if let data = try? JSONEncoder().encode([DownloadedSong]()) {
                try? data.write(to: indexFileURL, options: .atomic)
            }
        }
    }

    /// 生成一份适合导出到 iOS「文件」App 的可读临时副本（歌名 - 歌手.ext）。
    func makeExportCopy(for item: DownloadedSong) -> URL? {
        guard let source = fileURL(for: item) else { return nil }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("BeansExport", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeName = "\(item.song.name) - \(item.song.artists)"
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let ext = source.pathExtension.isEmpty ? item.quality.defaultFileExtension : source.pathExtension
        let dest = dir.appendingPathComponent("\(safeName.isEmpty ? item.song.name : safeName).\(ext)")
        try? FileManager.default.removeItem(at: dest)
        guard (try? FileManager.default.copyItem(at: source, to: dest)) != nil else { return nil }
        return dest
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

    private static func excludeFromBackup(_ url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }
}
