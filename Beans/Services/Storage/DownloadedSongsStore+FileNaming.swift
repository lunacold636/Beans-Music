import Foundation

extension DownloadedSongsStore {
    // MARK: - 可读文件名规范化

    nonisolated static func sanitizedReadableStem(song: Song, albumSuffix: String? = nil) -> String {
        let trimmedName = song.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedArtists = song.artists.trimmingCharacters(in: .whitespacesAndNewlines)
        var raw: String
        if !trimmedName.isEmpty && !trimmedArtists.isEmpty {
            raw = "\(trimmedName) - \(trimmedArtists)"
        } else if !trimmedName.isEmpty {
            raw = trimmedName
        } else if !trimmedArtists.isEmpty {
            raw = trimmedArtists
        } else {
            raw = "song-\(song.id)"
        }
        if let album = albumSuffix?.trimmingCharacters(in: .whitespacesAndNewlines), !album.isEmpty {
            raw += " (\(album))"
        }

        // 多歌手分隔符 `/` 统一转为中文顿号 `、`，其余文件系统保留字符替换为 `-`，避免连续 `..`
        let normalizedSlash = raw
            .replacingOccurrences(of: " / ", with: "、")
            .replacingOccurrences(of: "/", with: "、")
            .replacingOccurrences(of: "..", with: "…")
        let forbidden: Set<UnicodeScalar> = [":", "\\", "*", "?", "\"", "<", ">", "|"]
        let cleanedScalars = normalizedSlash.unicodeScalars.map { scalar -> Character in
            if CharacterSet.controlCharacters.contains(scalar) || forbidden.contains(scalar) {
                return "-"
            }
            return Character(scalar)
        }
        var name = String(cleanedScalars)
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        if name.isEmpty {
            name = "song-\(song.id)"
        }
        // APFS 单段文件名上限 255 字节，预留冲突序号与扩展名空间，截断在 180 UTF-8 字节内
        var result = ""
        var byteCount = 0
        for ch in name {
            let chBytes = String(ch).utf8.count
            if byteCount + chBytes > 180 { break }
            result.append(ch)
            byteCount += chBytes
        }
        let finalStem = result.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return finalStem.isEmpty ? "song-\(song.id)" : finalStem
    }

    nonisolated static func resolveUniqueFileName(
        for song: Song,
        extension ext: String,
        excludingFileName: String?,
        occupiedLower: Set<String>
    ) -> String {
        let excluded = excludingFileName?.lowercased()
        func isAvailable(_ candidate: String) -> Bool {
            let lower = candidate.lowercased()
            if let excluded, lower == excluded {
                return true
            }
            return !occupiedLower.contains(lower)
        }

        let baseStem = sanitizedReadableStem(song: song)
        let primary = "\(baseStem).\(ext)"
        if isAvailable(primary) {
            return primary
        }

        let album = song.album.trimmingCharacters(in: .whitespacesAndNewlines)
        if !album.isEmpty {
            let withAlbum = "\(sanitizedReadableStem(song: song, albumSuffix: album)).\(ext)"
            if isAvailable(withAlbum) {
                return withAlbum
            }
        }

        for suffix in 2...999 {
            let candidate = "\(baseStem) (\(suffix)).\(ext)"
            if isAvailable(candidate) {
                return candidate
            }
        }

        let hashHex = String(fnv1a64("\(song.identityKey)|\(song.name)|\(song.artists)|\(song.album)"), radix: 16)
        return "\(baseStem)-\(hashHex).\(ext)"
    }

    nonisolated static func isLegacyFileName(_ fileName: String) -> Bool {
        let stem = URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
        guard stem.hasPrefix("qq_") || stem.hasPrefix("song_") else { return false }
        let upper = stem.uppercased()
        return upper.hasSuffix("_F000") || upper.hasSuffix("_M800") || upper.hasSuffix("_M500") || upper.hasSuffix("_C400")
    }

    nonisolated static func sanitizedExtension(_ raw: String, fallback: String) -> String {
        let safeFallback = AudioFileSupport.sanitizedExtension(fallback, fallback: "mp3")
        return AudioFileSupport.sanitizedExtension(raw, fallback: safeFallback)
    }

    /// 跨启动稳定的 64 位 FNV-1a 哈希，作为极端重名冲突时的兜底后缀。
    nonisolated static func fnv1a64(_ string: String) -> UInt64 {
        AudioFileSupport.fnv1a64(string)
    }

    nonisolated static func excludeFromBackup(_ url: URL) {
        AudioFileSupport.excludeFromBackup(url)
    }
}
