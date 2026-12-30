import Foundation

extension QQMusicAPI {

    static func hotRecommendArray(from json: [String: Any]) -> [[String: Any]] {
        if let list = json["hotRecommend"] as? [[String: Any]], !list.isEmpty { return list }
        var result: [[String: Any]] = []
        func walk(_ value: Any) {
            guard result.isEmpty else { return }
            if let dict = value as? [String: Any] {
                for (key, child) in dict {
                    if key == "hotRecommend", let list = child as? [[String: Any]], !list.isEmpty {
                        result = list
                        return
                    }
                    walk(child)
                }
            } else if let array = value as? [Any] {
                array.forEach(walk)
            }
        }
        walk(json)
        return result
    }

    static func hotRecommendPlaylist(_ item: [String: Any]) -> Playlist? {
        let id = integerValue(item["dissid"] ?? item["diss_id"] ?? item["tid"] ?? item["id"])
        let name = (item["dissname"] as? String) ?? (item["title"] as? String) ?? (item["name"] as? String) ?? ""
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id > 0, !trimmedName.isEmpty else { return nil }
        let cover = normalizedQQImageURL(item["imgurl"] ?? item["picurl"] ?? item["pic_url"] ?? item["cover"])
        let songCount = integerValue(item["songnum"] ?? item["song_cnt"])
        return Playlist(id: id, name: trimmedName, coverURL: cover, trackCount: songCount, source: .qq)
    }


    /// 优先走新版官方简洁版（1.2.2）`playlist.HotRecommendServer.get_new_hot_recommend` RPC，
    /// 失败或为空时回退抓取 QQ 音乐官网 SSR HTML。
    func hotPlaylists(limit: Int = 18) async throws -> [Playlist] {
        let safeLimit = max(1, limit)
        if let rpcPlaylists = try? await hotRecommendPlaylistsRPC(limit: safeLimit), !rpcPlaylists.isEmpty {
            return rpcPlaylists
        }
        try Task.checkCancellation()
        return try await hotPlaylistsFromWebHTML(limit: safeLimit)
    }

    /// 官网 SSR HTML 兜底解析（旧主路径保留作回退）
    private func hotPlaylistsFromWebHTML(limit: Int) async throws -> [Playlist] {
        guard let url = URL(string: "https://y.qq.com/") else {
            throw BeansAPIError.unknown("QQ 音乐官网地址无效")
        }
        var request = URLRequest(url: url)
        request.setValue(QQMusicConstants.UserAgent.iosWeb, forHTTPHeaderField: "User-Agent")
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        let startedAt = Date()
        BeansLogger.shared.log("QQ 官网热门歌单 HTML 兜底加载开始 limit=\(limit)", level: .info)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard status == 200, let html = String(data: data, encoding: .utf8) else {
            BeansLogger.shared.log("QQ 官网热门歌单加载失败 status=\(status) bytes=\(data.count)", level: .error)
            throw BeansAPIError.network
        }

        if let initialData = Self.initialData(from: html) {
            var seen = Set<Int>()
            let playlists = Self.hotRecommendArray(from: initialData)
                .compactMap(Self.hotRecommendPlaylist)
                .filter { playlist in
                    guard !seen.contains(playlist.id) else { return false }
                    seen.insert(playlist.id)
                    return true
                }
                .prefix(max(1, limit))
            if !playlists.isEmpty {
                BeansLogger.shared.log("QQ 官网热门歌单 SSR 解析完成 count=\(playlists.count) elapsed=\(Self.elapsed(startedAt))", level: .info)
                return await enrichHotPlaylistCovers(Array(playlists))
            }
            BeansLogger.shared.log("QQ 官网热门歌单 SSR 存在但 hotRecommend 为空，尝试正则兜底", level: .warn)
        } else {
            BeansLogger.shared.log("QQ 官网热门歌单未找到 INITIAL_DATA，尝试正则兜底", level: .warn)
        }

        let pattern = #""imgurl"\s*:\s*"([^"]+)"[^{}]*?"dissname"\s*:\s*"([^"]*)"[^{}]*?"listennum"\s*:\s*([0-9]+)[^{}]*?"dissid"\s*:\s*([0-9]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            throw BeansAPIError.decoding("QQ 官网热门歌单解析器初始化失败")
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        var playlists: [Playlist] = []
        var seen = Set<Int>()
        for match in regex.matches(in: html, range: range) {
            guard match.numberOfRanges == 5,
                  let imageRange = Range(match.range(at: 1), in: html),
                  let nameRange = Range(match.range(at: 2), in: html),
                  let countRange = Range(match.range(at: 3), in: html),
                  let idRange = Range(match.range(at: 4), in: html),
                  let id = Int(html[idRange]),
                  !seen.contains(id) else { continue }
            let image = Self.decodeJSONStringValue(String(html[imageRange]))
            let name = Self.decodeJSONStringValue(String(html[nameRange]))
            _ = countRange
            guard !name.isEmpty else { continue }
            seen.insert(id)
            playlists.append(Playlist(id: id, name: name, coverURL: Self.normalizedQQImageURL(image), trackCount: 0, source: .qq))
            if playlists.count >= max(1, limit) { break }
        }
        BeansLogger.shared.log("QQ 官网热门歌单加载完成 count=\(playlists.count) elapsed=\(Self.elapsed(startedAt))", level: playlists.isEmpty ? .warn : .info)
        if !playlists.isEmpty { return await enrichHotPlaylistCovers(playlists) }
        return []
    }

    /// 官网 SSR 为了懒加载通常只返回占位 data URI，使用歌单详情接口一次性补齐真实 logo。
    func enrichHotPlaylistCovers(_ playlists: [Playlist]) async -> [Playlist] {
        let ids = playlists.map(\.id).map(String.init).joined(separator: ",")
        guard !ids.isEmpty else { return playlists }
        let url = "https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg?type=1&json=1&utf8=1&onlysong=0&new_format=1&disstid=\(ids)&loginUin=0&hostUin=0&format=json&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0"
        let json: [String: Any]
        do {
            json = try await get(url, referer: "https://y.qq.com/")
        } catch {
            if Self.isCancellationError(error) || Task.isCancelled { return playlists }
            BeansLogger.shared.log("QQ 热门歌单封面补全请求失败，保留 SSR 封面", level: .warn)
            return playlists
        }
        let cdlist = json["cdlist"] as? [[String: Any]] ?? []
        var covers: [Int: URL] = [:]
        for item in cdlist {
            let id = Self.integerValue(item["disstid"] ?? item["dissid"])
            if let cover = Self.normalizedQQImageURL(item["logo"]) ?? Self.normalizedQQImageURL(item["coveradurl"]) {
                covers[id] = cover
            }
        }
        let result = playlists.map { playlist -> Playlist in
            var updated = playlist
            if let cover = covers[playlist.id] {
                updated.coverURL = cover
            }
            return updated
        }
        BeansLogger.shared.log("QQ 热门歌单封面补全完成 requested=\(playlists.count) resolved=\(covers.count)", level: .info)
        return result
    }

    /// 新版官方简洁版（1.2.2）热门推荐歌单 RPC：`playlist.HotRecommendServer.get_new_hot_recommend`
    /// 单次批量请求 `cmd=0` + `cmd=1` 可直接拿到 12 个带封面的精选歌单，无需抓官网 HTML 或二次补封面。
    func hotRecommendPlaylistsRPC(limit: Int = 18) async throws -> [Playlist] {
        let safeLimit = max(1, limit)
        let startedAt = Date()
        let payload: [String: Any] = [
            "comm": mobileComm(),
            "req_0": [
                "module": "playlist.HotRecommendServer",
                "method": "get_new_hot_recommend",
                "param": ["cmd": 0, "page": 0, "daily_page": 0, "size": safeLimit]
            ],
            "req_1": [
                "module": "playlist.HotRecommendServer",
                "method": "get_new_hot_recommend",
                "param": ["cmd": 1, "page": 0, "daily_page": 0, "size": safeLimit]
            ]
        ]
        let json = try await musicu(
            payload,
            cookie: QQMusicAuth.shared.cookieHeader,
            timeout: 10,
            userAgent: QQMusicConstants.UserAgent.androidWrite
        )
        var seen = Set<Int>()
        var playlists: [Playlist] = []
        for reqKey in ["req_0", "req_1"] {
            let data = ((json[reqKey] as? [String: Any])?["data"] as? [String: Any]) ?? [:]
            var grids = (data["grids"] as? [[String: Any]]) ?? []
            if let modules = data["modules"] as? [[String: Any]] {
                for mod in modules {
                    if let modGrids = mod["grids"] as? [[String: Any]] {
                        grids.append(contentsOf: modGrids)
                    }
                }
            }
            for item in grids {
                guard let id = Self.optionalInt(item["id"]), id > 0, seen.insert(id).inserted else { continue }
                let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !title.isEmpty else { continue }
                let cover = Self.normalizedQQImageURL(item["picurl"])
                playlists.append(Playlist(
                    id: id,
                    name: title,
                    coverURL: cover,
                    trackCount: 0,
                    source: .qq
                ))
                if playlists.count >= safeLimit { break }
            }
            if playlists.count >= safeLimit { break }
        }
        BeansLogger.shared.log("QQ 热门推荐歌单 RPC 加载完成 count=\(playlists.count) elapsed=\(Self.elapsed(startedAt))", level: playlists.isEmpty ? .warn : .info)
        return playlists
    }

}
