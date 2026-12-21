import Foundation

extension QQMusicAPI {
    // MARK: - 播放 / 歌词

    /// 指定音质获取播放地址（br: M800=320kbps 高质量 / M500=128kbps 低质量），下载用
    func songURL(songmid: String, mediaMid: String? = nil, br: String) async throws -> String? {
        let qqAuth = QQMusicAuth.shared
        let uin = qqAuth.hasCredentials ? qqAuth.uin : "0"
        let loginKey = qqAuth.hasCredentials ? qqAuth.loginKey : ""
        let guid = Self.deviceGuid
        let resolvedMediaMid = await resolveMediaMid(songmid: songmid, provided: mediaMid, qqAuth: qqAuth)
        return try await vkeyURL(songmid: songmid, mediaMid: resolvedMediaMid, br: br, uin: uin, loginKey: loginKey, guid: guid, qqAuth: qqAuth)
    }

    struct SongURLResult {
        let url: String
        let br: String
        let attemptedBRs: [String]
    }

    /// 通过 vkey 获取 QQ 音乐播放地址（对齐 wp_MusicApi：POST JSON body + filename + CDN 分发）。
    /// 优先请求当前官方音质；会员歌曲在目标档位不可用时，继续尝试兼容档位。
    func songURL(
        songmid: String,
        mediaMid: String? = nil,
        quality: BeansAudioQuality = .current
    ) async throws -> String? {
        try await songURLResult(songmid: songmid, mediaMid: mediaMid, quality: quality)?.url
    }

    /// 返回 QQ 实际命中的 BR，供播放器在 AVPlayer 真正失败时继续向下切换。
    func songURLResult(
        songmid: String,
        mediaMid: String? = nil,
        quality: BeansAudioQuality = .current
    ) async throws -> SongURLResult? {
        let qqAuth = QQMusicAuth.shared
        let uin = qqAuth.hasCredentials ? qqAuth.uin : "0"
        let loginKey = qqAuth.hasCredentials ? qqAuth.loginKey : ""
        let guid = Self.deviceGuid
        let resolvedMediaMid = await resolveMediaMid(songmid: songmid, provided: mediaMid, qqAuth: qqAuth)
        try Task.checkCancellation()
        let preferredBR = Self.qqBR(for: quality)
        let fallbackBRs = Self.downwardBRChain(startingAt: preferredBR)
        var attemptedBRs: [String] = []
        for br in fallbackBRs {
            try Task.checkCancellation()
            attemptedBRs.append(br)
            if let url = try await vkeyURL(
                songmid: songmid,
                mediaMid: resolvedMediaMid,
                br: br,
                uin: uin,
                loginKey: loginKey,
                guid: guid,
                qqAuth: qqAuth
            ) {
                return SongURLResult(url: url, br: br, attemptedBRs: attemptedBRs)
            }
        }
        return nil
    }

    static func downwardBRChain(startingAt br: String) -> [String] {
        switch br.uppercased() {
        case "F000": return ["F000", "M800", "M500", "C400"]
        case "M800": return ["M800", "M500", "C400"]
        case "M500": return ["M500", "C400"]
        case "C400": return ["C400"]
        default: return [br, "M800", "M500", "C400"]
        }
    }

    /// 兼容旧调用方：使用当前官方播放音质。
    func songURL(songmid: String, mediaMid: String? = nil) async throws -> String? {
        try await songURL(songmid: songmid, mediaMid: mediaMid, quality: .current)
    }

    /// 搜索接口经常不返回 file.media_mid；独家 VIP 歌曲的 media_mid 又常与 songmid 不同，必须补拉详情。
    func resolveMediaMid(songmid: String, provided: String?, qqAuth: QQMusicAuth) async -> String {
        if let provided, !provided.isEmpty { return provided }
        let payload: [String: Any] = [
            "comm": ["ct": 24, "cv": 0, "uin": qqAuth.hasCredentials ? qqAuth.uin : "0"],
            "songinfo": [
                "module": "music.pf_song_detail_svr",
                "method": "get_song_detail_yqq",
                "param": ["song_mid": songmid],
            ],
        ]
        let json: [String: Any]
        do {
            json = try await musicu(payload, cookie: qqAuth.hasCredentials ? qqAuth.cookieHeader : "")
        } catch {
            if Self.isCancellationError(error) || Task.isCancelled {
                return songmid
            }
            BeansLogger.shared.log("QQ 歌曲详情拉取失败，回退 songmid：\(error.localizedDescription)", level: .debug)
            return songmid
        }
        guard let block = json["songinfo"] as? [String: Any],
              let data = block["data"] as? [String: Any],
              let track = data["track_info"] as? [String: Any],
              let file = track["file"] as? [String: Any],
              let mediaMid = file["media_mid"] as? String,
              !mediaMid.isEmpty else {
            BeansLogger.shared.log("QQ 歌曲详情未返回 media_mid，回退 songmid", level: .debug)
            return songmid
        }
        BeansLogger.shared.log("QQ 歌曲详情：media_mid=已获取 是否不同=\(mediaMid == songmid ? "否" : "是")", level: .debug)
        return mediaMid
    }

    /// 单次 vkey 请求（GET musicu.fcg，data 参数格式与 wp_MusicApi 完全一致）
    func vkeyURL(songmid: String, mediaMid: String?, br: String, uin: String, loginKey: String, guid: String, qqAuth: QQMusicAuth) async throws -> String? {
        // 音质与扩展名：M500/M800 为 mp3，F000（无损）为 flac
        let ext: String
        if br.hasPrefix("F") {
            ext = "flac"
        } else if br.hasPrefix("C") {
            ext = "m4a"
        } else {
            ext = "mp3"
        }
        let preferredMid = (mediaMid?.isEmpty == false ? mediaMid : nil) ?? songmid
        // QQ 官方 Web 格式为 prefix + songmid + media_mid；其余格式用于兼容不同年代接口。
        var filenames = [
            "\(br)\(songmid)\(preferredMid).\(ext)",
            "\(br)\(preferredMid).\(ext)",
            "\(br)\(songmid)\(songmid).\(ext)",
            "\(br)\(songmid).\(ext)",
        ]
        var seenFilenames = Set<String>()
        filenames = filenames.filter { seenFilenames.insert($0).inserted }

        // 优先走 Android `music.vkey.GetVkey.UrlGetVkey`（与登录/续期/搜索保持同一 Android 协议栈，降低跨端风控）
        do {
            if let androidURL = try await androidVkeyURL(
                songmid: songmid,
                filenames: filenames,
                br: br,
                uin: uin,
                guid: guid,
                qqAuth: qqAuth
            ) {
                return androidURL
            }
        } catch {
            if Self.isCancellationError(error) || Task.isCancelled { throw error }
        }

        try Task.checkCancellation()
        let param: [String: Any] = [
            "filename": filenames,
            "guid": guid,
            "songmid": Array(repeating: songmid, count: filenames.count),
            "songtype": Array(repeating: 0, count: filenames.count),
            "uin": uin,
            "loginflag": qqAuth.hasCredentials ? 1 : 0,
            "platform": "20",
        ]
        var comm: [String: Any] = [
            "uin": Int(uin) ?? 0,
            "format": "json",
            "ct": loginKey.isEmpty ? 24 : 19,
            "cv": 0,
            "g_tk": qqAuth.gtk,
        ]
        if !loginKey.isEmpty { comm["authst"] = loginKey }
        let payload: [String: Any] = [
            "comm": comm,
            "req": [
                "module": "CDN.SrfCdnDispatchServer",
                "method": "GetCdnDispatch",
                "param": ["guid": guid, "calltype": 0, "userip": ""],
            ],
            "req_0": [
                "module": "vkey.GetVkeyServer",
                "method": "CgiGetVkey",
                "param": param,
            ],
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload),
              let url = URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg?format=json") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:80.0) Gecko/20100101 Firefox/80.0", forHTTPHeaderField: "User-Agent")
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://y.qq.com", forHTTPHeaderField: "Origin")
        request.setValue(qqAuth.hasCredentials ? qqAuth.cookieHeader : "uin=0; qqmusic_fromtag=66", forHTTPHeaderField: "Cookie")
        request.httpBody = body
        let (responseData, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let json = parseJSON(responseData),
              let req = json["req_0"] as? [String: Any],
              let reqData = req["data"] as? [String: Any] else { return nil }
        return try await resolvePlayableVkeyURL(from: reqData, br: br, qqAuth: qqAuth)
    }

    func androidVkeyURL(
        songmid: String,
        filenames: [String],
        br: String,
        uin: String,
        guid: String,
        qqAuth: QQMusicAuth
    ) async throws -> String? {
        let param: [String: Any] = [
            "uin": uin,
            "filename": filenames,
            "guid": guid,
            "songmid": Array(repeating: songmid, count: filenames.count),
            "songtype": Array(repeating: 0, count: filenames.count),
            "ctx": 0,
        ]
        let reqData = try await mobileMusicu(
            module: "music.vkey.GetVkey",
            method: "UrlGetVkey",
            param: param,
            timeout: 12,
            throwOnBusinessError: true
        )
        return try await resolvePlayableVkeyURL(from: reqData, br: br, qqAuth: qqAuth)
    }

    func resolvePlayableVkeyURL(from reqData: [String: Any], br: String, qqAuth: QQMusicAuth) async throws -> String? {
        guard let infos = reqData["midurlinfo"] as? [[String: Any]] else { return nil }
        let playableInfos = infos.filter { ($0["purl"] as? String)?.isEmpty == false }
        guard !playableInfos.isEmpty else {
            let result = infos.first?["result"] ?? "unknown"
            BeansLogger.shared.log("QQ vkey 无可播地址：音质=\(br) result=\(result) 已登录=\(qqAuth.hasCredentials ? "是" : "否")", level: .debug)
            return nil
        }
        let sips = reqData["sip"] as? [String] ?? []
        let cdnBases = Array(Self.qqCDNBases(from: sips).prefix(3))
        let probeDeadline = Date().addingTimeInterval(8.0)
        var indeterminateCandidate: String?
        outerLoop: for info in playableInfos.prefix(2) {
            guard let purl = info["purl"] as? String, !purl.isEmpty else { continue }
            let candidateURLs: [String]
            let lowerPurl = purl.lowercased()
            if lowerPurl.hasPrefix("https://") {
                candidateURLs = [purl]
            } else if lowerPurl.hasPrefix("http://") {
                candidateURLs = ["https://" + String(purl.dropFirst(7))]
            } else if purl.hasPrefix("//") {
                candidateURLs = ["https:" + purl]
            } else {
                candidateURLs = cdnBases.map { base in
                    let secureBase = base.lowercased().hasPrefix("http://")
                        ? "https://" + String(base.dropFirst("http://".count))
                        : base
                    let suffix = purl.hasPrefix("/") ? String(purl.dropFirst()) : purl
                    return secureBase + suffix
                }
            }
            for candidate in candidateURLs {
                try Task.checkCancellation()
                if Date() >= probeDeadline {
                    BeansLogger.shared.log("QQ CDN 预探测超出总时间预算，停止继续探测：音质=\(br)", level: .debug)
                    indeterminateCandidate = indeterminateCandidate ?? candidate
                    break outerLoop
                }
                guard let url = URL(string: candidate) else { continue }
                switch try await probeAudioURL(url, cookie: qqAuth.hasCredentials ? qqAuth.cookieHeader : "") {
                case .playable:
                    let filename = info["filename"] as? String ?? "unknown"
                    BeansLogger.shared.log("QQ 音频地址验证成功：音质=\(br) 文件=\(filename)", level: .debug)
                    return candidate
                case .forbidden:
                    // 明确 403/404/HTML 的候选绝不兜底保留，继续检查下一候选或降级 BR。
                    continue
                case .indeterminate:
                    indeterminateCandidate = indeterminateCandidate ?? candidate
                }
            }
        }
        // 仅在网络波动或节点不支持 Range 探测（非明确 403/404）时保留地址交给 AVPlayer 验证。
        if let indeterminateCandidate {
            BeansLogger.shared.log("QQ CDN 预探测超时或不支持 Range，保留地址交给 AVPlayer：音质=\(br)", level: .debug)
            return indeterminateCandidate
        }
        BeansLogger.shared.log("QQ vkey 返回地址但 CDN 验证失败：音质=\(br) 候选=\(playableInfos.count)", level: .debug)
        return nil
    }

    enum AudioProbeResult {
        case playable
        case forbidden
        case indeterminate
    }

    static func isTrustedQQAudioURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return false
        }
        let allowedDomains = ["qq.com", "ptqqmusic.com", "y.gtimg.cn"]
        return allowedDomains.contains { domain in
            host == domain || host.hasSuffix(".\(domain)")
        }
    }

    /// 在交给 AVPlayer 前验证 CDN，避免 purl 非空但实际 404 的假成功地址。
    func probeAudioURL(_ url: URL, cookie: String) async throws -> AudioProbeResult {
        try Task.checkCancellation()
        var request = URLRequest(url: url)
        request.timeoutInterval = 3.5
        request.setValue("bytes=0-2047", forHTTPHeaderField: "Range")
        request.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:80.0) Gecko/20100101 Firefox/80.0", forHTTPHeaderField: "User-Agent")
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://y.qq.com", forHTTPHeaderField: "Origin")
        if !cookie.isEmpty, Self.isTrustedQQAudioURL(url) {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        let asyncBytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (asyncBytes, response) = try await session.bytes(for: request)
        } catch {
            if Self.isCancellationError(error) || Task.isCancelled {
                throw error
            }
            // 超时、TLS/CDN 节点暂时不支持 Range 等情况不能证明会员地址失效，
            // 交给 AVPlayer 继续尝试，避免把有效地址错误降级到最低音质。
            return .indeterminate
        }
        defer { asyncBytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else {
            return .indeterminate
        }
        if [403, 404, 410, 451].contains(http.statusCode) {
            return .forbidden
        }
        guard http.statusCode == 200 || http.statusCode == 206 else {
            return .indeterminate
        }
        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if contentType.contains("text/html") || contentType.contains("application/json") {
            return .forbidden
        }
        do {
            var iterator = asyncBytes.makeAsyncIterator()
            guard (try await iterator.next()) != nil else {
                return .forbidden
            }
        } catch {
            if Self.isCancellationError(error) || Task.isCancelled {
                throw error
            }
            return .indeterminate
        }
        return .playable
    }

    /// 固定 9 位数字设备 GUID（Keychain 持久化，旧版 UserDefaults 自动迁移）。
    /// 与 `BeansDeviceIdentity.guid`（32 位 hex，用于 Android comm 设备指纹）职责分离：
    /// Web `vkey.GetVkeyServer` 及既有服务端会话绑定依赖 9 位纯数字格式，不可直接替换为 32 位 hex。
    static var deviceGuid: String {
        if let cached = vkeyGuidLock.withLock({ cachedVkeyGuid }) {
            return cached
        }
        let service = "com.beans.qqmusic.device"
        let account = "vkey.guid.v1"
        let legacyKey = "beans.qqmusic.guid.v1"
        let resolved: String
        if let stored = BeansDeviceIdentity.readKeychainString(service: service, account: account),
           !stored.isEmpty {
            resolved = stored
        } else if let legacy = UserDefaults.standard.string(forKey: legacyKey), !legacy.isEmpty {
            if BeansDeviceIdentity.writeKeychainString(legacy, service: service, account: account) {
                UserDefaults.standard.removeObject(forKey: legacyKey)
            }
            resolved = legacy
        } else {
            let generated = String(format: "%09d", Int.random(in: 100000000...999999999))
            _ = BeansDeviceIdentity.writeKeychainString(generated, service: service, account: account)
            resolved = generated
        }
        return vkeyGuidLock.withLock {
            if let existing = cachedVkeyGuid { return existing }
            cachedVkeyGuid = resolved
            return resolved
        }
    }

    static func qqBR(for quality: BeansAudioQuality) -> String {
        switch quality {
        case .standard: return "M500"
        case .higher, .exhigh: return "M800"
        case .lossless, .hires: return "F000"
        }
    }

    /// 常见官方音频 CDN 域名列表，供 AVPlayer 单节点连接失败时同音质切节点重试。
    static let qqAudioFallbackHosts: [String] = [
        "isure.stream.qqmusic.qq.com",
        "dl.stream.qqmusic.qq.com",
        "ws.stream.qqmusic.qq.com",
        "streamoc.music.tc.qq.com",
    ]

    /// 保留相同 vkey 与路径，切换到下一个未尝试的官方 CDN 域名（避免因单节点 -1004 直接降级音质）。
    static func alternateCDNURL(for url: URL, excludingHosts: Set<String>) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let excluded = Set(excludingHosts.map { $0.lowercased() })
        for host in qqAudioFallbackHosts where !excluded.contains(host.lowercased()) {
            components.scheme = "https"
            components.host = host
            if let candidate = components.url {
                return candidate
            }
        }
        return nil
    }

    /// QQ 返回的 SIP 可能只包含当前分配到的节点。保留官方节点的同时补充
    /// 常见备用 CDN，避免会员地址只落到一个临时失效节点。
    static func qqCDNBases(from sips: [String]) -> [String] {
        let fallbacks = qqAudioFallbackHosts.map { "https://\($0)/" }
        var result: [String] = []
        var seen = Set<String>()
        for raw in sips + fallbacks {
            var base = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !base.isEmpty else { continue }
            let lower = base.lowercased()
            if lower.hasPrefix("http://") {
                base = "https://" + String(base.dropFirst("http://".count))
            } else if !lower.hasPrefix("https://") {
                base = "https://" + base
            }
            if !base.hasSuffix("/") {
                base += "/"
            }
            let key = base.lowercased()
            if seen.insert(key).inserted {
                result.append(base)
            }
        }
        return result
    }

    /// QQ 音乐歌词与翻译（LRC 文本，带内存缓存避免视图重绘重复拉取）
    /// 优先走 `music.musichallSong.PlayLyricInfo.GetPlayLyricInfo`（返回完整 `trans` 翻译），失败回退旧 `fcg_query_lyric_new.fcg`。
    func lyricWithTranslation(songmid: String) async throws -> (lyric: String, translation: String?)? {
        let cacheKey = songmid as NSString
        if let cached = lyricCache.object(forKey: cacheKey) {
            return (cached.lyric, cached.translation)
        }

        let payload: [String: Any] = [
            "comm": ["ct": 24, "cv": 0],
            "req": [
                "module": "music.musichallSong.PlayLyricInfo",
                "method": "GetPlayLyricInfo",
                "param": [
                    "songMID": songmid,
                    "trans": 1,
                    "roma": 1,
                    "qrc": 0,
                    "crypt": 0,
                    "trans_t": 0,
                    "roma_t": 0,
                ],
            ],
        ]
        do {
            let json = try await musicu(payload, cookie: QQMusicAuth.shared.cookieHeader)
            if let req = json["req"] as? [String: Any],
               let data = req["data"] as? [String: Any],
               let rawLyric = Self.decodeLyricPayload(data["lyric"] as? String),
               !rawLyric.isEmpty {
                let decodedTrans = Self.decodeLyricPayload(data["trans"] as? String)
                let trans = (decodedTrans?.isEmpty == false) ? decodedTrans : nil
                lyricCache.setObject(CachedLyricEntry(lyric: rawLyric, translation: trans), forKey: cacheKey)
                return (rawLyric, trans)
            }
        } catch {
            if Self.isCancellationError(error) || Task.isCancelled { throw error }
        }

        try Task.checkCancellation()
        var lyricComponents = URLComponents(string: "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg")
        lyricComponents?.queryItems = [
            URLQueryItem(name: "songmid", value: songmid),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "nobase64", value: "1"),
            URLQueryItem(name: "g_tk", value: "5381"),
        ]
        guard let url = lyricComponents?.url?.absoluteString else { return nil }
        let json = try await get(url, referer: "https://y.qq.com/portal/player.html")
        guard let rawLyric = json["lyric"] as? String, !rawLyric.isEmpty else { return nil }
        let lyric = Self.decodeHTMLEntities(rawLyric)
        let rawTrans = (json["trans"] as? String).map(Self.decodeHTMLEntities)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let trans = (rawTrans?.isEmpty == false) ? rawTrans : nil
        lyricCache.setObject(CachedLyricEntry(lyric: lyric, translation: trans), forKey: cacheKey)
        return (lyric, trans)
    }

    static let htmlEntityRegex = try? NSRegularExpression(pattern: #"&(?:#(x?[0-9a-fA-F]+)|(apos|quot|lt|gt|nbsp|amp));"#)

    static func decodeLyricPayload(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let decoded: String
        let compactBase64 = trimmed.filter { !$0.isWhitespace && !$0.isNewline }
        if !trimmed.contains("["),
           let data = Data(base64Encoded: compactBase64),
           let text = String(data: data, encoding: .utf8),
           !text.isEmpty {
            decoded = text
        } else {
            decoded = trimmed
        }
        return decodeHTMLEntities(decoded).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 单遍解码数字与命名 HTML 实体，避免 `&amp;lt;` 等双重反转义。
    static func decodeHTMLEntities(_ text: String) -> String {
        guard let regex = htmlEntityRegex, text.contains("&") else { return text }
        let nsRange = NSRange(text.startIndex..., in: text)
        let matches = regex.matches(in: text, range: nsRange)
        guard !matches.isEmpty else { return text }
        var output = ""
        output.reserveCapacity(text.count)
        var cursor = text.startIndex
        for match in matches {
            guard let fullRange = Range(match.range, in: text) else { continue }
            output.append(contentsOf: text[cursor..<fullRange.lowerBound])
            if let numRange = Range(match.range(at: 1), in: text) {
                let token = String(text[numRange])
                let scalarValue: UInt32? = (token.hasPrefix("x") || token.hasPrefix("X"))
                    ? UInt32(token.dropFirst(), radix: 16)
                    : UInt32(token, radix: 10)
                if let scalarValue, let scalar = UnicodeScalar(scalarValue) {
                    output.append(Character(scalar))
                } else {
                    output.append(contentsOf: text[fullRange])
                }
            } else if let nameRange = Range(match.range(at: 2), in: text) {
                switch text[nameRange] {
                case "apos": output.append("'")
                case "quot": output.append("\"")
                case "lt": output.append("<")
                case "gt": output.append(">")
                case "nbsp": output.append(" ")
                case "amp": output.append("&")
                default: output.append(contentsOf: text[fullRange])
                }
            } else {
                output.append(contentsOf: text[fullRange])
            }
            cursor = fullRange.upperBound
        }
        output.append(contentsOf: text[cursor...])
        return output
    }

    /// QQ 音乐歌词（LRC 文本，兼容旧调用）
    func lyric(songmid: String) async throws -> String? {
        try await lyricWithTranslation(songmid: songmid)?.lyric
    }
}
