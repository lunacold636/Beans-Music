import Foundation

/// 音频文件与稳定哈希共用工具（供下载管理、播放缓存与歌单解析统一复用）。
enum AudioFileSupport {
    static let knownExtensions: Set<String> = ["flac", "mp3", "m4a", "aac", "ogg", "wav"]

    /// 跨启动稳定的 64 位 FNV-1a 哈希（避免 Swift 随机 Hasher 导致重启后漂移）。
    static func fnv1a64(_ value: String) -> UInt64 {
        var hash: UInt64 = 14695981039346656037
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return hash
    }

    /// 跨启动稳定的正整数哈希 ID（非零）。
    static func stablePositiveHashID(_ value: String) -> Int {
        let positive = Int(bitPattern: UInt(truncatingIfNeeded: fnv1a64(value) & 0x7FFF_FFFF_FFFF_FFFF))
        return positive == 0 ? 1 : positive
    }

    /// 标记目录或文件不参与 iCloud 备份。
    static func excludeFromBackup(_ url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }

    /// 统一规范音频扩展名（白名单校验，否则回落到默认值）。
    static func sanitizedExtension(_ raw: String, fallback: String) -> String {
        let ext = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if knownExtensions.contains(ext) { return ext }
        return fallback
    }

    /// 结合 MIME Type 与 URL 路径后缀推断音频文件扩展名。
    static func inferExtension(url: URL, response: URLResponse, fallback: String = "mp3") -> String {
        if let mimeType = response.mimeType?.lowercased() {
            if mimeType.contains("flac") { return "flac" }
            if mimeType.contains("mpeg") || mimeType.contains("mp3") { return "mp3" }
            if mimeType.contains("mp4") || mimeType.contains("m4a") { return "m4a" }
            if mimeType.contains("aac") { return "aac" }
            if mimeType.contains("ogg") { return "ogg" }
            if mimeType.contains("wav") { return "wav" }
        }
        let pathExt = url.pathExtension.lowercased()
        if knownExtensions.contains(pathExt) { return pathExt }
        return fallback
    }
}
