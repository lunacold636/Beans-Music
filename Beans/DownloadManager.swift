import Foundation

typealias DownloadQuality = BeansAudioQuality

struct DownloadResult {
    let url: URL
    let requestedQuality: DownloadQuality
    let actualQuality: DownloadQuality
    let downgraded: Bool
}

/// 歌曲下载（纯 QQ 音乐官方源）：持久化保存到本机 `Documents/Downloads/`（不受缓存淘汰影响），支持随时离线播放与导出。
@MainActor
final class DownloadManager {
    static let shared = DownloadManager()

    private init() {}

    @discardableResult
    func download(song: Song, quality: DownloadQuality) async -> Result<DownloadResult, Error> {
        // 1) 若已持久化下载同音质或更高音质，直接复用
        if let existing = DownloadedSongsStore.shared.match(song),
           let existingURL = DownloadedSongsStore.shared.fileURL(for: existing),
           existing.quality.qqBR == quality.qqBR {
            BeansLogger.shared.log("下载命中已持久化本地歌曲：\(song.name) [\(quality.qqBR)]", level: .info)
            return .success(DownloadResult(url: existingURL, requestedQuality: quality, actualQuality: existing.quality, downgraded: false))
        }

        // 2) 仅当播放缓存精确命中目标音质档位时直接持久化复制，避免低音质缓存冒充无损
        if let cached = AudioCacheManager.shared.cachedFileURL(for: song, exactBR: quality.qqBR) {
            let ext = cached.pathExtension.isEmpty ? quality.defaultFileExtension : cached.pathExtension
            if let saved = try? DownloadedSongsStore.shared.saveDownloadedFile(
                from: cached,
                song: song,
                quality: quality,
                fileExtension: ext
            ), let persistedURL = DownloadedSongsStore.shared.fileURL(for: saved) {
                BeansLogger.shared.log("下载命中同音质播放缓存并持久化：\(song.name) [\(quality.qqBR)]", level: .info)
                return .success(DownloadResult(url: persistedURL, requestedQuality: quality, actualQuality: quality, downgraded: false))
            }
        }

        guard let mid = song.qqMid, !mid.isEmpty else {
            return .failure(BeansAPIError.unknown("缺少 QQ 音乐歌曲标识"))
        }

        let brChain = Self.brFallbackChain(for: quality)
        var lastError: Error = BeansAPIError.unknown("下载失败")
        BeansLogger.shared.log("下载开始：\(song.name) 请求音质=\(quality.rawValue)", level: .info)

        for (index, br) in brChain.enumerated() {
            guard let urlString = try? await QQMusicAPI.shared.songURL(
                songmid: mid,
                mediaMid: song.qqMediaMid,
                br: br
            ),
            let remoteURL = URL(string: urlString) else {
                lastError = BeansAPIError.unknown("无法解析播放地址（请检查登录态或绿钻权限）")
                continue
            }

            let tempURL: URL
            let response: URLResponse
            do {
                let request = downloadRequest(for: remoteURL)
                let (downloaded, downloadResponse) = try await URLSession.shared.download(for: request)
                response = downloadResponse
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    try? FileManager.default.removeItem(at: downloaded)
                    lastError = BeansAPIError.unknown("下载失败（HTTP \(http.statusCode)）")
                    continue
                }
                guard isUsableAudioFile(at: downloaded, response: response) else {
                    lastError = BeansAPIError.unknown("返回内容不是有效音频")
                    try? FileManager.default.removeItem(at: downloaded)
                    continue
                }
                tempURL = downloaded
            } catch {
                lastError = BeansAPIError.unknown("下载失败：\(error.localizedDescription)")
                continue
            }

            let actualQuality = Self.downloadQuality(forQQBR: br)
            let ext = fileExtension(for: remoteURL, response: response, quality: actualQuality)
            defer { try? FileManager.default.removeItem(at: tempURL) }
            let saved: DownloadedSong
            do {
                saved = try DownloadedSongsStore.shared.saveDownloadedFile(
                    from: tempURL,
                    song: song,
                    quality: actualQuality,
                    fileExtension: ext
                )
            } catch {
                lastError = BeansAPIError.unknown("保存失败：\(error.localizedDescription)")
                continue
            }
            guard let dest = DownloadedSongsStore.shared.fileURL(for: saved) else {
                lastError = BeansAPIError.unknown("保存后的本地文件不可读取")
                continue
            }
            let downgraded = index > 0 || actualQuality != quality
            BeansLogger.shared.log("下载成功：\(song.name) 实际音质=\(actualQuality.rawValue) [\(br)]", level: .info)
            return .success(DownloadResult(url: dest, requestedQuality: quality, actualQuality: actualQuality, downgraded: downgraded))
        }
        return .failure(lastError)
    }

    private func downloadRequest(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:80.0) Gecko/20100101 Firefox/80.0", forHTTPHeaderField: "User-Agent")
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        let cookie = QQMusicAuth.shared.cookieHeader
        if !cookie.isEmpty {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        return request
    }

    private static func brFallbackChain(for quality: DownloadQuality) -> [String] {
        switch quality.qqBR {
        case "F000": return ["F000", "M800", "M500", "C400"]
        case "M800": return ["M800", "M500", "C400"]
        case "M500": return ["M500", "C400"]
        default: return ["C400"]
        }
    }

    private static func downloadQuality(forQQBR br: String) -> DownloadQuality {
        switch br.uppercased() {
        case "M500", "C400": return .standard
        case "M800": return .exhigh
        case "F000": return .lossless
        default: return .standard
        }
    }

    private func fileExtension(for url: URL, response: URLResponse, quality: DownloadQuality) -> String {
        if let mimeType = response.mimeType?.lowercased() {
            if mimeType.contains("flac") { return "flac" }
            if mimeType.contains("mpeg") || mimeType.contains("mp3") { return "mp3" }
            if mimeType.contains("mp4") || mimeType.contains("m4a") { return "m4a" }
            if mimeType.contains("aac") { return "aac" }
            if mimeType.contains("ogg") { return "ogg" }
            if mimeType.contains("wav") { return "wav" }
        }
        let knownExtensions = Set(["mp3", "m4a", "flac", "aac", "ogg", "wav"])
        let urlExtension = url.pathExtension.lowercased()
        if knownExtensions.contains(urlExtension) { return urlExtension }
        return quality.defaultFileExtension
    }

    private func isUsableAudioFile(at url: URL, response: URLResponse) -> Bool {
        if let mimeType = response.mimeType?.lowercased(),
           mimeType.contains("text/") || mimeType.contains("json") || mimeType.contains("html") {
            return false
        }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileSize = attributes[.size] as? NSNumber,
              fileSize.int64Value > 1024 else {
            return false
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return true }
        defer { try? handle.close() }
        let prefix = (try? handle.read(upToCount: 64)) ?? Data()
        guard !prefix.isEmpty else { return false }
        let text = String(data: prefix, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return !text.hasPrefix("{") && !text.hasPrefix("[") && !text.hasPrefix("<html") && !text.hasPrefix("<!doctype")
    }
}
