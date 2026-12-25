import Combine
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
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()

    @Published private(set) var inFlightKeys: Set<String> = []

    private static let downloadSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        return URLSession(configuration: config, delegate: QQRedirectCookieGuardDelegate.shared, delegateQueue: nil)
    }()

    private init() {}

    func isDownloading(_ song: Song) -> Bool {
        inFlightKeys.contains(song.identityKey)
    }

    struct BatchDownloadSummary {
        let succeeded: Int
        let skipped: Int
        let failed: Int
    }

    /// 限并发批量下载（默认最多 3 并发），已持久化同音质或更高音质的曲目自动跳过。
    func downloadBatch(
        songs: [Song],
        quality: DownloadQuality,
        maxConcurrency: Int = 3
    ) async -> BatchDownloadSummary {
        var seen = Set<String>()
        let uniqueSongs = songs.filter { seen.insert($0.identityKey).inserted }
        guard !uniqueSongs.isEmpty else {
            return BatchDownloadSummary(succeeded: 0, skipped: 0, failed: 0)
        }

        await DownloadedSongsStore.shared.waitUntilLoaded()
        var pending: [Song] = []
        var skipped = 0
        for song in uniqueSongs {
            if let existing = DownloadedSongsStore.shared.match(song),
               DownloadedSongsStore.shared.fileURL(for: existing) != nil,
               (existing.quality.qualityRank >= quality.qualityRank || existing.quality.qqBR == quality.qqBR) {
                skipped += 1
            } else {
                pending.append(song)
            }
        }
        guard !pending.isEmpty else {
            return BatchDownloadSummary(succeeded: 0, skipped: skipped, failed: 0)
        }

        let limit = max(1, min(maxConcurrency, pending.count))
        var succeeded = 0
        var failed = 0
        var nextIndex = 0

        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<limit {
                let song = pending[nextIndex]
                nextIndex += 1
                group.addTask {
                    let result = await DownloadManager.shared.download(song: song, quality: quality)
                    if case .success = result { return true }
                    return false
                }
            }
            for await ok in group {
                if ok {
                    succeeded += 1
                } else {
                    failed += 1
                }
                if nextIndex < pending.count, !Task.isCancelled {
                    let song = pending[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        let result = await DownloadManager.shared.download(song: song, quality: quality)
                        if case .success = result { return true }
                        return false
                    }
                }
            }
        }
        return BatchDownloadSummary(succeeded: succeeded, skipped: skipped, failed: failed)
    }

    @discardableResult
    func download(song: Song, quality: DownloadQuality) async -> Result<DownloadResult, Error> {
        let key = song.identityKey
        guard inFlightKeys.insert(key).inserted else {
            BeansLogger.shared.log("下载已在进行中，忽略重复请求：\(song.name)", level: .debug)
            return .failure(BeansAPIError.unknown("正在下载中，请稍候"))
        }
        defer { inFlightKeys.remove(key) }
        // 1) 若已持久化下载同音质或更高音质（或对应同一 QQ 最高档位如 F000），直接复用
        let existing = DownloadedSongsStore.shared.match(song)
        let existingURL = existing.flatMap { DownloadedSongsStore.shared.fileURL(for: $0) }
        if let existing, let existingURL,
           existing.quality.qualityRank >= quality.qualityRank || existing.quality.qqBR == quality.qqBR {
            let downgraded = existing.quality.qualityRank < quality.qualityRank
            BeansLogger.shared.log("下载命中已持久化本地歌曲：\(song.name) [\(existing.quality.qqBR)]", level: .info)
            return .success(DownloadResult(url: existingURL, requestedQuality: quality, actualQuality: existing.quality, downgraded: downgraded))
        }

        // 2) 仅当播放缓存精确命中目标音质档位时直接持久化复制，避免低音质缓存冒充无损
        if let cached = AudioCacheManager.shared.cachedFileURL(for: song, exactBR: quality.qqBR) {
            let ext = cached.pathExtension.isEmpty ? quality.defaultFileExtension : cached.pathExtension
            let actualQuality = Self.downloadQuality(forQQBR: quality.qqBR)
            let downgraded = actualQuality.qualityRank < quality.qualityRank
            if let saved = try? await DownloadedSongsStore.shared.saveDownloadedFileAsync(
                from: cached,
                song: song,
                quality: actualQuality,
                fileExtension: ext
            ), let persistedURL = DownloadedSongsStore.shared.fileURL(for: saved) {
                BeansLogger.shared.log("下载命中同音质播放缓存并持久化：\(song.name) [\(quality.qqBR)]", level: .info)
                return .success(DownloadResult(url: persistedURL, requestedQuality: quality, actualQuality: actualQuality, downgraded: downgraded))
            }
        }

        guard let mid = song.qqMid, !mid.isEmpty else {
            return .failure(BeansAPIError.unknown("缺少 QQ 音乐歌曲标识"))
        }

        let brChain = Self.brFallbackChain(for: quality)
        var lastError: Error = BeansAPIError.unknown("下载失败")
        BeansLogger.shared.log("下载开始：\(song.name) 请求音质=\(quality.rawValue)", level: .info)

        for (index, br) in brChain.enumerated() {
            if Task.isCancelled {
                return .failure(CancellationError())
            }
            let actualQuality = Self.downloadQuality(forQQBR: br)
            // 严禁降级覆盖本机已存在的同等或更高音质离线文件
            if let existing, let existingURL,
               actualQuality.qualityRank <= existing.quality.qualityRank {
                BeansLogger.shared.log("目标高音质暂不可用，保留本地已有音质：\(song.name) [\(existing.quality.qqBR)]", level: .info)
                return .success(DownloadResult(
                    url: existingURL,
                    requestedQuality: quality,
                    actualQuality: existing.quality,
                    downgraded: existing.quality.qualityRank < quality.qualityRank
                ))
            }
            let urlString: String?
            do {
                urlString = try await QQMusicAPI.shared.songURL(
                    songmid: mid,
                    mediaMid: song.qqMediaMid,
                    br: br
                )
            } catch {
                if error is CancellationError || Task.isCancelled {
                    return .failure(CancellationError())
                }
                lastError = error
                continue
            }
            guard let urlString, let remoteURL = URL(string: urlString) else {
                lastError = BeansAPIError.unknown("无法解析播放地址（请检查登录态或绿钻权限）")
                continue
            }

            let tempURL: URL
            let response: URLResponse
            do {
                let request = downloadRequest(for: remoteURL)
                let (downloaded, downloadResponse) = try await Self.downloadSession.download(for: request)
                response = downloadResponse
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    try? FileManager.default.removeItem(at: downloaded)
                    lastError = BeansAPIError.unknown("下载失败（HTTP \(http.statusCode)）")
                    continue
                }
                guard AudioFileValidator.isUsableAudioFile(at: downloaded, response: response, minBytes: 32 * 1024) else {
                    lastError = BeansAPIError.unknown("返回内容不是有效音频")
                    try? FileManager.default.removeItem(at: downloaded)
                    continue
                }
                tempURL = downloaded
            } catch {
                if error is CancellationError || Task.isCancelled {
                    return .failure(CancellationError())
                }
                lastError = BeansAPIError.unknown("下载失败：\(error.localizedDescription)")
                continue
            }

            let ext = fileExtension(for: remoteURL, response: response, quality: actualQuality)
            defer { try? FileManager.default.removeItem(at: tempURL) }
            let saved: DownloadedSong
            do {
                saved = try await DownloadedSongsStore.shared.saveDownloadedFileAsync(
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
            let downgraded = index > 0 || actualQuality.qualityRank < quality.qualityRank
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
        if !cookie.isEmpty, QQMusicAPI.isTrustedQQAudioURL(url) {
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
}
