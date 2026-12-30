import Foundation

extension QQMusicAPI {
    // MARK: - 搜索

    /// 搜索歌曲（优先移动端 DoSearchForQQMusicMobile + QIMEI36，稳定可用）
    func searchSongs(keyword: String, limit: Int = 30, offset: Int = 0) async throws -> [Song] {
        let pageSize = max(limit, 1)
        let safeOffset = max(offset, 0)
        let startPage = safeOffset / pageSize + 1
        let innerOffset = safeOffset % pageSize
        var hadSuccess = false
        var lastError: Error?

        do {
            var collected: [Song] = []
            var seen = Set<String>()
            let maxPages = innerOffset > 0 ? 2 : 1
            for pageDelta in 0..<maxPages {
                try Task.checkCancellation()
                let data = try await mobileMusicu(
                    module: "music.search.SearchCgiService",
                    method: "DoSearchForQQMusicMobile",
                    param: [
                        "searchid": "\(Int(Date().timeIntervalSince1970 * 1000))",
                        "query": keyword,
                        "search_type": 0,
                        "num_per_page": pageSize,
                        "page_num": startPage + pageDelta,
                        "highlight": 0,
                        "grp": 1,
                    ],
                    throwOnBusinessError: true
                )
                hadSuccess = true
                let body = data["body"] as? [String: Any] ?? [:]
                let list = body["item_song"] as? [[String: Any]] ?? []
                let parsed = list.compactMap { song(from: $0) }
                for item in parsed where seen.insert(item.identityKey).inserted {
                    collected.append(item)
                }
                if list.count < pageSize || collected.count >= innerOffset + pageSize {
                    break
                }
            }
            if !collected.isEmpty {
                let start = min(innerOffset, collected.count)
                let end = min(start + pageSize, collected.count)
                return Array(collected[start..<end])
            }
        } catch {
            if Self.isCancellationError(error) || Task.isCancelled { throw error }
            lastError = error
        }

        // 兜底：旧版 client_search_cp
        try Task.checkCancellation()
        if let url = clientSearchURL(keyword: keyword, limit: pageSize, type: 0, page: startPage) {
            do {
                let json = try await get(url.absoluteString, referer: "https://y.qq.com/portal/player.html")
                hadSuccess = true
                let legacyList = ((json["data"] as? [String: Any])?["song"] as? [String: Any])?["list"] as? [[String: Any]] ?? []
                var parsed = legacyList.compactMap { song(from: $0) }
                if innerOffset > 0, innerOffset < parsed.count {
                    parsed = Array(parsed.dropFirst(innerOffset).prefix(pageSize))
                } else if innerOffset >= parsed.count {
                    parsed = []
                }
                return parsed
            } catch {
                if Self.isCancellationError(error) || Task.isCancelled { throw error }
                lastError = error
            }
        }
        if !hadSuccess, let lastError { throw lastError }
        return []
    }

    /// 搜索歌手（移动端 DoSearchForQQMusicMobile search_type=1 为主，支持 page 翻页）
    func searchArtists(keyword: String, limit: Int = 30, page: Int = 1) async throws -> [Artist] {
        let safePage = max(page, 1)
        var hadSuccess = false
        var lastError: Error?
        do {
            let data = try await mobileMusicu(
                module: "music.search.SearchCgiService",
                method: "DoSearchForQQMusicMobile",
                param: [
                    "searchid": "\(Int(Date().timeIntervalSince1970 * 1000))",
                    "query": keyword,
                    "search_type": 1,
                    "num_per_page": limit,
                    "page_num": safePage,
                    "highlight": 0,
                    "grp": 1,
                ],
                throwOnBusinessError: true
            )
            hadSuccess = true
            let body = data["body"] as? [String: Any] ?? [:]
            let list = body["singer"] as? [[String: Any]] ?? []
            var artists: [Artist] = []
            for item in list {
                let rawName = item["singerName"] as? String ?? (item["name"] as? String ?? (item["title"] as? String ?? ""))
                let name = Self.stripHighlightTags(rawName)
                guard !name.isEmpty else { continue }
                let mid = [item["singerMID"] as? String, item["mid"] as? String]
                    .compactMap { $0 }
                    .first { !$0.isEmpty }
                let numericID = Self.optionalInt(item["singerID"]) ?? Self.optionalInt(item["id"]) ?? 0
                artists.append(Artist(
                    id: mid ?? "qq-\(numericID)-\(name)",
                    name: name,
                    coverURL: Self.normalizedQQImageURL(item["singerPic"]) ?? Self.singerPhotoURL(mid),
                    source: .qq
                ))
            }
            if !artists.isEmpty || safePage > 1 { return artists }
        } catch {
            if Self.isCancellationError(error) || Task.isCancelled { throw error }
            lastError = error
        }
        if safePage > 1 {
            if !hadSuccess, let lastError { throw lastError }
            return []
        }
        // 兜底：smartbox_new.fcg 联想接口
        try Task.checkCancellation()
        var smartboxComponents = URLComponents(string: "https://c.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg")
        smartboxComponents?.queryItems = [
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "s_from", value: "pc_header"),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "key", value: keyword),
        ]
        if let url = smartboxComponents?.url {
            do {
                let json = try await get(url.absoluteString)
                hadSuccess = true
                let singer = (json["data"] as? [String: Any])?["singer"] as? [String: Any] ?? [:]
                let list = singer["itemlist"] as? [[String: Any]] ?? []
                var artists: [Artist] = []
                for item in list.prefix(limit) {
                    let name = Self.stripHighlightTags(item["name"] as? String ?? "")
                    guard !name.isEmpty else { continue }
                    let mid = (item["mid"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    let numericID = item["id"] as? String ?? ""
                    artists.append(Artist(
                        id: mid ?? "qq-\(numericID)-\(name)",
                        name: name,
                        coverURL: Self.normalizedQQImageURL(item["pic"]) ?? Self.singerPhotoURL(mid),
                        source: .qq
                    ))
                }
                if !artists.isEmpty { return artists }
            } catch {
                if Self.isCancellationError(error) || Task.isCancelled { throw error }
                lastError = error
            }
        }
        // 兜底 2：歌曲搜索结果里的歌手名去重
        try Task.checkCancellation()
        do {
            let songs = try await searchSongs(keyword: keyword, limit: 40)
            hadSuccess = true
            var seen = Set<String>()
            var artists: [Artist] = []
            for song in songs {
                for part in song.artists.components(separatedBy: " / ") {
                    let name = part.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty, !seen.contains(name) else { continue }
                    seen.insert(name)
                    artists.append(Artist(id: "qq-name-\(name)", name: name, coverURL: nil, source: .qq))
                    if artists.count >= limit { break }
                }
                if artists.count >= limit { break }
            }
            if !artists.isEmpty { return artists }
        } catch {
            if Self.isCancellationError(error) || Task.isCancelled { throw error }
            lastError = error
        }
        if !hadSuccess, let lastError { throw lastError }
        return []
    }

    /// 搜索专辑（移动端 DoSearchForQQMusicMobile search_type=2 为主，支持 page 翻页）
    func searchAlbums(keyword: String, limit: Int = 30, page: Int = 1) async throws -> [Album] {
        let safePage = max(page, 1)
        var hadSuccess = false
        var lastError: Error?
        do {
            let data = try await mobileMusicu(
                module: "music.search.SearchCgiService",
                method: "DoSearchForQQMusicMobile",
                param: [
                    "searchid": "\(Int(Date().timeIntervalSince1970 * 1000))",
                    "query": keyword,
                    "search_type": 2,
                    "num_per_page": limit,
                    "page_num": safePage,
                    "highlight": 0,
                    "grp": 1,
                ],
                throwOnBusinessError: true
            )
            hadSuccess = true
            let body = data["body"] as? [String: Any] ?? [:]
            let list = body["item_album"] as? [[String: Any]] ?? []
            if !list.isEmpty || safePage > 1 {
                return parseAlbumItems(list)
            }
        } catch {
            if Self.isCancellationError(error) || Task.isCancelled { throw error }
            lastError = error
        }
        try Task.checkCancellation()
        if let url = clientSearchURL(keyword: keyword, limit: limit, type: 8, page: safePage) {
            do {
                let json = try await get(url.absoluteString, referer: "https://y.qq.com/portal/player.html")
                hadSuccess = true
                let list = ((json["data"] as? [String: Any])?["album"] as? [String: Any])?["list"] as? [[String: Any]] ?? []
                if !list.isEmpty {
                    return parseAlbumItems(list)
                }
            } catch {
                if Self.isCancellationError(error) || Task.isCancelled { throw error }
                lastError = error
            }
        }
        if !hadSuccess, let lastError { throw lastError }
        return []
    }

    func parseAlbumItems(_ items: [[String: Any]]) -> [Album] {
        var albums: [Album] = []
        for item in items {
            let rawName = item["name"] as? String ?? (item["albumname"] as? String ?? item["albumName"] as? String ?? "")
            let name = Self.stripHighlightTags(rawName)
            guard !name.isEmpty else { continue }
            let mid = [item["albummid"] as? String, item["mid"] as? String, item["albumMID"] as? String]
                .compactMap { $0 }
                .first { !$0.isEmpty }
            let rawPmid = (item["pmid"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let pmid = rawPmid ?? mid
            let singer = (item["singer"] as? [[String: Any]]) ?? (item["singer_list"] as? [[String: Any]]) ?? []
            var artistName = singer.compactMap { $0["name"] as? String }.joined(separator: " / ")
            if artistName.isEmpty {
                artistName = Self.stripHighlightTags(item["singer"] as? String ?? (item["singerName"] as? String ?? ""))
            }
            let numericID = Self.optionalInt(item["id"]) ?? 0
            albums.append(Album(
                id: mid ?? "qq-album-\(numericID)-\(name)",
                name: name,
                artistName: artistName,
                coverURL: Self.photoURL(pmid) ?? Self.normalizedQQImageURL(item["pic"]),
                source: .qq,
                trackCount: Self.optionalInt(item["song_num"]) ?? Self.optionalInt(item["total"])
            ))
        }
        return albums
    }

    /// QQ 音乐热搜词：优先走新版简洁版（1.2.2）`music.musicsearch.HotkeyService.GetHotkeyAllBusinessForQQMusicMobile`，
    /// 失败或为空时回退老接口 `gethotkey.fcg`。
    func hotKeys(limit: Int = 10) async throws -> [String] {
        let safeLimit = max(1, limit)
        let payload: [String: Any] = [
            "comm": mobileComm(),
            "req_0": [
                "module": "music.musicsearch.HotkeyService",
                "method": "GetHotkeyAllBusinessForQQMusicMobile",
                "param": [:] as [String: Any]
            ]
        ]
        if let json = try? await musicu(
            payload,
            cookie: QQMusicAuth.shared.cookieHeader,
            timeout: 8,
            userAgent: QQMusicConstants.UserAgent.androidWrite
        ) {
            let items = nestedArray(json, path: ["req_0", "data", "map_business_hotkey", "hotkey", "vec_hotkey"])
            var seen = Set<String>()
            var keys: [String] = []
            for item in items {
                let raw = (item["query"] as? String) ?? (item["title"] as? String) ?? ""
                let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty, seen.insert(cleaned).inserted else { continue }
                keys.append(cleaned)
                if keys.count >= safeLimit { break }
            }
            if !keys.isEmpty { return keys }
        }

        try Task.checkCancellation()
        let url = "https://c.y.qq.com/splcloud/fcgi-bin/gethotkey.fcg?format=json&inCharset=utf8&outCharset=utf-8"
        let json = try await get(url)
        let data = json["data"] as? [String: Any] ?? [:]
        let hots = data["hotkey"] as? [[String: Any]] ?? []
        return hots.compactMap { ($0["k"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(safeLimit)
            .map { $0 }
    }
}
