import Foundation

extension QQMusicAPI {
    /// 我喜欢（红心）歌单歌曲列表（dirid=201 解析真实歌单 ID，再拉歌单详情）
    /// QQ“我的喜欢”歌曲列表。limit <= 0 表示持续分页直到接口没有更多歌曲。
    func favoriteSongs(limit: Int = 0) async throws -> [Song] {
        let qqAuth = QQMusicAuth.shared
        let pageSize = limit > 0 ? min(limit, 300) : 300
        let targetLimit = limit > 0 ? limit : Int.max
        let identities = qqAuth.playlistIdentityCandidates.map(Self.maskedIdentity).joined(separator: ",")
        BeansLogger.shared.log("QQ 我的喜欢加载开始 limit=\(limit <= 0 ? "无上限" : String(limit)) loggedIn=\(qqAuth.hasCredentials) identities=[\(identities)] playlistUin=\(Self.maskedIdentity(qqAuth.playlistUin)) gtk=已计算", level: .info)
        guard qqAuth.hasCredentials else {
            BeansLogger.shared.log("QQ 我的喜欢终止：当前未登录", level: .error)
            return []
        }
        let cookieCandidates = [qqAuth.playlistCookieHeader, qqAuth.cookieHeader]
            .filter { !$0.isEmpty }
            .reduce(into: [String]()) { result, value in
                if !result.contains(value) { result.append(value) }
            }
        let identityCandidates = qqAuth.playlistIdentityCandidates

        // 优先走官方“我的喜欢”详情接口（dirid=201），避免旧接口返回 map[songID]=1 被误当成 disstid=1 导致 404。
        let officialPayload: [String: Any] = [
            "comm": [
                "ct": 24,
                "cv": 0,
                "uin": qqAuth.playlistUin,
                "g_tk": qqAuth.gtk,
                "platform": "yqq",
            ],
            "req_1": [
                "module": "music.srfDissInfo.DissInfo",
                "method": "CgiGetDiss",
                "param": [
                    "new_format": 1,
                    "disstid": 201,
                    "dirid": 201,
                    "song_begin": 0,
                    "song_num": pageSize,
                    "enc_host_uin": qqAuth.playlistUin,
                    "onlysonglist": 0,
                    "userinfo": 1,
                ],
            ],
        ]
        var hadSuccessfulResponse = false
        var lastError: Error?

        for cookie in cookieCandidates {
            try Task.checkCancellation()
            var allSongs: [Song] = []
            var seen = Set<String>()
            var begin = 0
            while allSongs.count < targetLimit {
                try Task.checkCancellation()
                var pagePayload = officialPayload
                if var req = pagePayload["req_1"] as? [String: Any],
                   var param = req["param"] as? [String: Any] {
                    param["song_begin"] = begin
                    req["param"] = param
                    pagePayload["req_1"] = req
                }
                let json: [String: Any]
                do {
                    json = try await musicu(pagePayload, cookie: cookie, timeout: 20)
                } catch {
                    if Self.isCancellationError(error) || Task.isCancelled {
                        throw error
                    }
                    lastError = error
                    if begin > 0 {
                        throw error
                    }
                    break
                }
                let topCode = Self.optionalInt(json["code"])
                let req = json["req_1"] as? [String: Any]
                let reqCode = Self.optionalInt(req?["code"])
                if begin > 0, (topCode != nil && topCode != 0) || (reqCode != nil && reqCode != 0) {
                    throw BeansAPIError.unknown("我的喜欢分页加载失败（code=\(reqCode ?? topCode ?? -1)）")
                }
                if topCode == 0, reqCode == nil || reqCode == 0, req?["data"] is [String: Any] {
                    hadSuccessfulResponse = true
                }
                if let data = req?["data"] as? [String: Any] {
                    qqAuth.updateEncryptUin((data["encrypt_login"] as? String) ?? ((data["dirinfo"] as? [String: Any])?["encrypt_uin"] as? String))
                }
                let rawPage = Self.favoriteSongArray(from: json)
                let pageSongs = rawPage.compactMap { song(from: Self.unwrapQQSong($0)) }
                let newSongs = pageSongs.filter { seen.insert($0.identityKey).inserted }
                allSongs.append(contentsOf: newSongs)
                BeansLogger.shared.log("QQ 我的喜欢 CgiGetDiss 分页 begin=\(begin) raw=\(rawPage.count) parsed=\(pageSongs.count) new=\(newSongs.count) total=\(allSongs.count)", level: pageSongs.isEmpty ? .warn : .debug)
                if rawPage.count < pageSize || newSongs.isEmpty { break }
                begin += rawPage.count
            }
            if !allSongs.isEmpty {
                return limit > 0 ? Array(allSongs.prefix(limit)) : allSongs
            }
        }

        // 兜底旧接口：仅当 CgiGetDiss 未拿到结果且当前任务未被取消时尝试。
        try Task.checkCancellation()
        let legacyFavURL = "https://c.y.qq.com/splcloud/fcgi-bin/fcg_musiclist_getmyfav.fcg?dirid=201&dirinfo=1&g_tk=\(qqAuth.gtk)&format=json&utf8=1"
        do {
            let favJson = try await get(legacyFavURL, referer: "https://y.qq.com/n/yqq/playlist", cookie: qqAuth.cookieHeader)
            if let mapid = Self.likedMapID(favJson), mapid > 1000 {
                try Task.checkCancellation()
                BeansLogger.shared.log("QQ 我的喜欢旧接口成功 mapid=\(mapid)", level: .info)
                let detailURL = "https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg?type=1&json=1&utf8=1&onlysong=0&new_format=1&disstid=\(mapid)&loginUin=0&hostUin=0&format=json&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0"
                let detailJson = try await get(detailURL, referer: "https://y.qq.com/", cookie: qqAuth.cookieHeader)
                if let cdlist = detailJson["cdlist"] as? [[String: Any]],
                   let rawSongs = cdlist.first?["songlist"] as? [[String: Any]] {
                    hadSuccessfulResponse = true
                    let songs = rawSongs.prefix(targetLimit).compactMap { song(from: Self.unwrapQQSong($0)) }
                    BeansLogger.shared.log("QQ 我的喜欢旧详情 mapid=\(mapid) cdlist=\(cdlist.count) rawSongs=\(rawSongs.count) parsedSongs=\(songs.count)", level: songs.isEmpty ? .warn : .info)
                    if !songs.isEmpty { return songs }
                }
            }
        } catch {
            if Self.isCancellationError(error) || Task.isCancelled {
                throw error
            }
            lastError = error
        }

        for identity in identityCandidates {
            try Task.checkCancellation()
            guard let favURL = Self.buildURL(
                "https://c.y.qq.com/splcloud/fcgi-bin/fcg_musiclist_getmyfav.fcg",
                queryItems: [
                    ("dirid", "201"), ("dirinfo", "1"),
                    ("uin", identity), ("loginUin", identity), ("hostUin", "0"),
                    ("g_tk", String(qqAuth.gtk)), ("format", "json"), ("utf8", "1"),
                ]
            ) else { continue }
            for cookie in cookieCandidates {
                try Task.checkCancellation()
                let favJson: [String: Any]
                do {
                    favJson = try await get(favURL, referer: "https://y.qq.com/n/ryqq_v2/profile/create", cookie: cookie)
                } catch {
                    if Self.isCancellationError(error) || Task.isCancelled {
                        throw error
                    }
                    lastError = error
                    continue
                }
                if Self.optionalInt(favJson["code"]) == 0,
                   (favJson["data"] != nil || favJson["songlist"] != nil || favJson["cdlist"] != nil) {
                    hadSuccessfulResponse = true
                }
                let songs = Self.favoriteSongArray(from: favJson)
                    .prefix(targetLimit)
                    .compactMap { song(from: ($0["track_info"] as? [String: Any]) ?? $0) }
                BeansLogger.shared.log("QQ 我的喜欢带身份接口 identity=\(Self.maskedIdentity(identity)) raw=\(Self.favoriteSongArray(from: favJson).count) parsed=\(songs.count)", level: songs.isEmpty ? .warn : .info)
                if !songs.isEmpty { return songs }
            }
        }

        try Task.checkCancellation()
        guard let mapid = try await likedPlaylistID(qqAuth: qqAuth, cookies: cookieCandidates), mapid > 1000 else {
            try Task.checkCancellation()
            if !hadSuccessfulResponse {
                BeansLogger.shared.log("QQ 我的喜欢加载失败：全部接口均不可用", level: .error)
                throw lastError ?? BeansAPIError.network
            }
            BeansLogger.shared.log("QQ 我的喜欢歌单为空：云端确认无歌曲", level: .info)
            return []
        }
        if limit <= 0 {
            let songs = try await playlistSongsUnlimited(listID: mapid)
            BeansLogger.shared.log("QQ 我的喜欢无上限详情 mapid=\(mapid) songs=\(songs.count)", level: songs.isEmpty ? .error : .info)
            return songs
        }
        let fallbackLimit = limit
        for cookie in cookieCandidates {
            try Task.checkCancellation()
            let songs = try await playlistSongs(listID: mapid, preferredCookie: cookie, limit: fallbackLimit)
            BeansLogger.shared.log("QQ 我的喜欢最终详情 mapid=\(mapid) songs=\(songs.count)", level: songs.isEmpty ? .warn : .info)
            if !songs.isEmpty { return songs }
        }
        let songs = try await playlistSongs(listID: mapid, preferredCookie: nil, limit: fallbackLimit)
        BeansLogger.shared.log("QQ 我的喜欢加载结束 mapid=\(mapid) songs=\(songs.count)", level: songs.isEmpty ? .error : .info)
        return songs
    }

    /// 解析「我的喜欢」的真实歌单 ID。该歌单通常不会出现在 profile/create 的创建歌单列表中，
    /// 需要通过 dirid=201 专用接口或 GetUserPlaylist order=3 单独获取。
    func likedPlaylistID(qqAuth: QQMusicAuth, cookies: [String]) async throws -> Int? {
        let favURL = "https://c.y.qq.com/splcloud/fcgi-bin/fcg_musiclist_getmyfav.fcg?dirid=201&dirinfo=1&g_tk=\(qqAuth.gtk)&format=json&utf8=1"
        for cookie in cookies {
            try Task.checkCancellation()
            let favJson: [String: Any]
            do {
                favJson = try await get(favURL, referer: "https://y.qq.com/n/yqq/playlist", cookie: cookie)
            } catch {
                if Self.isCancellationError(error) || Task.isCancelled { throw error }
                continue
            }
            if let id = Self.likedMapID(favJson), id > 1000 { return id }

            let data = favJson["data"] as? [String: Any] ?? favJson
            if let first = (data["cdlist"] as? [[String: Any]])?.first {
                let id = Self.integerValue(first["dissid"] ?? first["diss_id"])
                if id > 1000 { return id }
            }
        }

        let identities = qqAuth.playlistIdentityCandidates
        for identity in identities {
            try Task.checkCancellation()
            let numericUin = Int(identity) ?? 0
            let payload: [String: Any] = [
                "comm": [
                    "ct": 24,
                    "cv": 0,
                    "uin": numericUin,
                    "g_tk": qqAuth.gtk,
                    "platform": "yqq",
                ],
                "req_1": [
                    "module": "music.musichallSong.PlayListDataServer",
                    "method": "GetUserPlaylist",
                    "param": [
                        "uin": numericUin,
                        "sin": 0,
                        "size": 100,
                        "order": 3,
                    ],
                ],
            ]
            for cookie in cookies {
                try Task.checkCancellation()
                let json: [String: Any]
                do {
                    json = try await musicu(payload, cookie: cookie, timeout: 15)
                } catch {
                    if Self.isCancellationError(error) || Task.isCancelled { throw error }
                    continue
                }
                for item in Self.playlistArray(from: json) {
                    let id = Self.integerValue(item["dissid"] ?? item["diss_id"] ?? item["tid"])
                    if id > 1000 { return id }
                }
            }
        }
        return nil
    }

    /// fcg_musiclist_getmyfav 的 map 可能是标量、嵌套在 data 中，或是 {"201": 真实歌单 ID}；
    /// 需过滤 {"songID": 1} 这种仅表示“已喜欢”的布尔值，真实歌单 disstid 均远大于 1000。
    static func likedMapID(_ json: [String: Any]) -> Int? {
        let data = json["data"] as? [String: Any] ?? [:]
        for value in [json["map"], json["mapid"], json["id"], data["map"], data["mapid"], data["id"]] {
            if let dict = value as? [String: Any] {
                let preferredID = integerValue(dict["201"])
                if preferredID > 1000 { return preferredID }
                if let id = dict.values.lazy.map({ integerValue($0) }).first(where: { $0 > 1000 }) { return id }
            } else {
                let id = integerValue(value)
                if id > 1000 { return id }
            }
        }
        return nil
    }

    /// 递归提取 fcg_musiclist_getmyfav 可能返回的 songlist/songList 数组。
    static func favoriteSongArray(from json: [String: Any]) -> [[String: Any]] {
        var result: [[String: Any]] = []
        func walk(_ value: Any) {
            guard result.isEmpty else { return }
            if let dict = value as? [String: Any] {
                for key in ["songlist", "songList", "song_list", "tracks", "tracklist"] {
                    if let list = dict[key] as? [[String: Any]], !list.isEmpty {
                        result = list
                        return
                    }
                }
                for child in dict.values { walk(child) }
            } else if let array = value as? [Any] {
                for child in array { walk(child) }
            }
        }
        walk(json)
        return result
    }

    /// 收藏接口的曲目有时会包在 songInfo/data/track_info 内，统一解包到歌曲字段层。
    static func unwrapQQSong(_ item: [String: Any]) -> [String: Any] {
        if item["songmid"] != nil || item["mid"] != nil || item["songname"] != nil {
            return item
        }
        for key in ["songInfo", "songinfo", "track_info", "trackInfo", "data", "song"] {
            if let nested = item[key] as? [String: Any] {
                let unwrapped = unwrapQQSong(nested)
                if unwrapped["songmid"] != nil || unwrapped["mid"] != nil || unwrapped["songname"] != nil {
                    return unwrapped
                }
            }
        }
        return item
    }


    /// 同时保留旧版 fcg 接口作为 QQ 登录和部分旧账号的快速通道。
    func userPlaylists(uin: String) async throws -> [Playlist] {
        let qqAuth = QQMusicAuth.shared
        BeansLogger.shared.log("QQ 歌单列表加载开始 requestedUin=\(Self.maskedIdentity(uin)) playlistUin=\(Self.maskedIdentity(qqAuth.playlistUin)) identities=\(qqAuth.playlistIdentityCandidates.map(Self.maskedIdentity).joined(separator: ",")) cookies=\(cookieCandidatesSummary(qqAuth))", level: .info)
        guard qqAuth.hasCredentials else { return [] }

        let requestUin = qqAuth.playlistUin
        let cookieCandidates = [qqAuth.playlistCookieHeader, qqAuth.cookieHeader]
            .filter { !$0.isEmpty }
            .reduce(into: [String]()) { result, value in
                if !result.contains(value) { result.append(value) }
            }
        let legacyUins = (qqAuth.playlistIdentityCandidates + [requestUin, uin])
            .filter { !$0.isEmpty && $0 != "0" }
            .reduce(into: [String]()) { result, value in
                if !result.contains(value) { result.append(value) }
            }

        var playlists: [Playlist] = []
        var seen = Set<Int>()

        func append(_ item: [String: Any], kind: QQPlaylistKind, defaultCreator: String = "") {
            guard let playlist = Self.playlist(fromQQDiss: item, kind: kind, defaultCreator: defaultCreator),
                  !seen.contains(playlist.id) else { return }
            let text = playlist.name + " " + (item["hostname"] as? String ?? "")
            if text.lowercased().contains("qzone") || text.contains("空间") || text.contains("背景音乐") { return }
            seen.insert(playlist.id)
            playlists.append(playlist)
        }

        var createdLoaded = false
        var collectedLoaded = false
        var hadSuccessfulResponse = false
        var lastError: Error?

        // QQ/微信登录都尝试旧接口；部分微信态账号必须显式带 wxuin 才会返回歌单。
        var createdAuthFailures = 0
        createdLoop: for legacyUin in legacyUins {
            try Task.checkCancellation()
            guard let createdURL = Self.buildURL(
                "https://c.y.qq.com/rsc/fcgi-bin/fcg_user_created_diss",
                queryItems: [
                    ("hostUin", "0"), ("hostuin", legacyUin), ("sin", "0"), ("size", "200"),
                    ("g_tk", String(qqAuth.gtk)), ("loginUin", legacyUin), ("format", "json"),
                    ("inCharset", "utf8"), ("outCharset", "utf-8"), ("notice", "0"),
                    ("platform", "yqq.json"), ("needNewCode", "0"),
                ]
            ) else { continue }
            for cookie in cookieCandidates {
                try Task.checkCancellation()
                let created: [String: Any]
                do {
                    created = try await get(createdURL, referer: "https://y.qq.com/portal/profile.html", cookie: cookie)
                } catch {
                    if Self.isCancellationError(error) || Task.isCancelled { throw error }
                    lastError = error
                    continue
                }
                let code = Self.optionalInt(created["code"])
                if Self.isDefinitiveAuthError(code: code) {
                    createdAuthFailures += 1
                    if createdAuthFailures >= max(2, cookieCandidates.count) {
                        BeansLogger.shared.log("QQ 创建歌单接口返回鉴权错误（code=\(code ?? -1)），终止后续重试", level: .warn)
                        break createdLoop
                    }
                    continue
                }
                let data = created["data"] as? [String: Any] ?? created
                if code == 0,
                   (data["disslist"] != nil || created["disslist"] != nil) {
                    hadSuccessfulResponse = true
                }
                qqAuth.updateEncryptUin(data["encrypt_uin"] as? String)
                let hostName = data["hostname"] as? String ?? ""
                let disslist = (data["disslist"] as? [[String: Any]]) ?? (created["disslist"] as? [[String: Any]]) ?? []
                if !disslist.isEmpty {
                    createdLoaded = true
                    disslist.forEach { append($0, kind: .created, defaultCreator: hostName) }
                    break
                }
            }
            if createdLoaded { break }
        }

        var collectedAuthFailures = 0
        collectedLoop: for legacyUin in legacyUins {
            try Task.checkCancellation()
            guard let collectURL = Self.buildURL(
                "https://c.y.qq.com/fav/fcgi-bin/fcg_get_profile_order_asset.fcg",
                queryItems: [
                    ("ct", "20"), ("cid", "205360956"), ("userid", legacyUin),
                    ("reqtype", "3"), ("sin", "0"), ("ein", "80"), ("g_tk", String(qqAuth.gtk)),
                ]
            ) else { continue }
            for cookie in cookieCandidates {
                try Task.checkCancellation()
                let collected: [String: Any]
                do {
                    collected = try await get(collectURL, referer: "https://y.qq.com/portal/profile.html", cookie: cookie)
                } catch {
                    if Self.isCancellationError(error) || Task.isCancelled { throw error }
                    lastError = error
                    continue
                }
                let code = Self.optionalInt(collected["code"])
                if Self.isDefinitiveAuthError(code: code) {
                    collectedAuthFailures += 1
                    if collectedAuthFailures >= max(2, cookieCandidates.count) {
                        BeansLogger.shared.log("QQ 收藏歌单接口返回鉴权错误（code=\(code ?? -1)），终止后续重试", level: .warn)
                        break collectedLoop
                    }
                    continue
                }
                let data = collected["data"] as? [String: Any] ?? collected
                if code == 0,
                   (data["cdlist"] != nil || collected["cdlist"] != nil) {
                    hadSuccessfulResponse = true
                }
                let cdlist = (data["cdlist"] as? [[String: Any]]) ?? (collected["cdlist"] as? [[String: Any]]) ?? []
                if !cdlist.isEmpty {
                    collectedLoaded = true
                    cdlist.forEach { append($0, kind: .collected) }
                    break
                }
            }
            if collectedLoaded { break }
        }

        // 官方 App 接口按多个身份候选依次尝试，兼容 QQ 登录和微信网页登录。
        // order：1=创建，2=收藏，3=我喜欢。已拿到“我的喜欢”或创建/收藏均成功时跳过 order=3 避免无意义 500003 重试。
        let officialUins = (qqAuth.playlistIdentityCandidates + [requestUin, "0"]).reduce(into: [String]()) { result, value in
            if !result.contains(value) { result.append(value) }
        }
        let likedLoaded = seen.contains(Self.qqLikedPlaylistID) ||
            playlists.contains(where: { $0.name == "我的喜欢" || $0.name == "我喜欢" })
        for (order, loaded) in [(1, createdLoaded), (2, collectedLoaded), (3, likedLoaded || (createdLoaded && collectedLoaded))] {
            if loaded { continue }
            let kindForOrder: QQPlaylistKind = order == 2 ? .collected : (order == 3 ? .liked : .created)
            var foundForOrder = false
            var orderAuthFailures = 0
            orderLoop: for officialUin in officialUins {
                try Task.checkCancellation()
                let numericUin = Int(officialUin) ?? 0
                let payload: [String: Any] = [
                    "comm": [
                        "ct": 24,
                        "cv": 0,
                        "uin": numericUin,
                        "g_tk": qqAuth.gtk,
                        "platform": "yqq",
                    ],
                    "req_1": [
                        "module": "music.musichallSong.PlayListDataServer",
                        "method": "GetUserPlaylist",
                        "param": [
                            "uin": numericUin,
                            "sin": 0,
                            "size": 200,
                            "order": order,
                        ],
                    ],
                ]
                for cookie in cookieCandidates {
                    try Task.checkCancellation()
                    let json: [String: Any]
                    do {
                        json = try await musicu(payload, cookie: cookie, timeout: 15)
                    } catch {
                        if Self.isCancellationError(error) || Task.isCancelled { throw error }
                        lastError = error
                        continue
                    }
                    let topCode = Self.optionalInt(json["code"]) ?? 0
                    let req = json["req_1"] as? [String: Any]
                    let reqCode = Self.optionalInt(req?["code"])
                    let effectiveCode = (topCode != 0) ? topCode : reqCode
                    if Self.isDefinitiveAuthError(code: effectiveCode) {
                        orderAuthFailures += 1
                        if orderAuthFailures >= max(2, cookieCandidates.count) {
                            BeansLogger.shared.log("QQ GetUserPlaylist 返回鉴权错误（order=\(order) code=\(effectiveCode ?? -1)），终止后续重试", level: .warn)
                            break orderLoop
                        }
                        continue
                    }
                    if topCode == 0, reqCode == nil || reqCode == 0, req?["data"] is [String: Any] {
                        hadSuccessfulResponse = true
                    }
                    let list = Self.playlistArray(from: json)
                    if !list.isEmpty {
                        list.forEach { append($0, kind: kindForOrder) }
                        foundForOrder = true
                        break
                    }
                }
                if order == 3 {
                    let hasLiked = seen.contains(Self.qqLikedPlaylistID) ||
                        playlists.contains(where: { $0.name == "我的喜欢" || $0.name == "我喜欢" })
                    if hasLiked { break }
                } else if foundForOrder {
                    break
                }
            }
        }

        try Task.checkCancellation()
        if !hadSuccessfulResponse {
            BeansLogger.shared.log("QQ 歌单列表加载失败（uin=\(Self.maskedIdentity(uin))，playlistUin=\(Self.maskedIdentity(requestUin))）：所有网络通道均失败", level: .error)
            throw lastError ?? BeansAPIError.network
        }
        if playlists.isEmpty {
            BeansLogger.shared.log("QQ 歌单列表为空（uin=\(Self.maskedIdentity(uin))，playlistUin=\(Self.maskedIdentity(requestUin))），可能是微信 Cookie 未包含完整登录态或接口返回空", level: .error)
        }

        // QQ 网页的 profile/create 只展示创建歌单，“我的喜欢”由 dirid=201 单独维护。
        // 即使各歌单列表接口没有把它返回，也要显式放回音乐库列表。
        if !seen.contains(Self.qqLikedPlaylistID) &&
           !playlists.contains(where: { $0.name == "我的喜欢" }) {
            playlists.insert(
                Playlist(
                    id: Self.qqLikedPlaylistID,
                    name: "我的喜欢",
                    coverURL: Self.qqLikedCoverURL,
                    source: .qq,
                    qqDirID: 201,
                    qqKind: .liked
                ),
                at: 0
            )
        }
        BeansLogger.shared.log("QQ 歌单列表加载结束 count=\(playlists.count) likedPresent=\(playlists.contains { $0.id == Self.qqLikedPlaylistID })", level: playlists.isEmpty ? .error : .info)

        playlists.sort { lhs, rhs in
            if lhs.qqKind.sortRank != rhs.qqKind.sortRank {
                return lhs.qqKind.sortRank < rhs.qqKind.sortRank
            }
            return lhs.name < rhs.name
        }
        return playlists
    }

    private static let defaultPlaylistCoverMarkers = [
        "cover_playlist",
        "cover_qzone",
        "playlist_300",
        "album_300",
        "default_cover",
        "default_pic",
        "default_300",
        "default_song",
        "default_album",
        "albumpic_0_0",
        "00000000000000",
        "t002r300x300m000.jpg",
        "t002r500x500m000.jpg",
    ]

    /// 判断 URL 是否为 QQ 音乐歌单默认占位封面（排除「我的喜欢」专用红心封面）。
    /// 当接口返回默认占位图时应视为无自定义封面，回退到歌单首曲专辑封面。
    static func isDefaultPlaylistCoverURL(_ url: URL) -> Bool {
        let lower = url.absoluteString.lowercased()
        if lower.contains("cover_like") { return false }
        return defaultPlaylistCoverMarkers.contains { lower.contains($0) }
    }

    /// 判断 URL 是否为 QQ 歌曲专辑图（而非用户上传的自定义歌单封面）。
    static func isAutoAlbumCoverURL(_ url: URL) -> Bool {
        let lower = url.absoluteString.lowercased()
        return lower.contains("/music/photo_new/t002") || lower.contains("/music/photo/mid_album_")
    }

    /// QQ 歌单项解析，兼容旧 fcg 和 musicu GetUserPlaylist 的字段命名，同时保留 dirid 与自建/收藏归属。
    static func playlist(fromQQDiss item: [String: Any], kind: QQPlaylistKind, defaultCreator: String = "") -> Playlist? {
        let rawName = item["diss_name"] as? String
            ?? (item["dissname"] as? String
                ?? (item["name"] as? String ?? (item["title"] as? String ?? "")))
        let dirid = integerValue(item["dirid"])
        let dissid = integerValue(item["dissid"] ?? item["diss_id"])
        let tid = integerValue(item["tid"])
        let creator = (item["nickname"] as? String)
            ?? (item["hostname"] as? String)
            ?? defaultCreator

        let trimmedName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if dirid == 201 || trimmedName == "我喜欢" || trimmedName == "我的喜欢" || trimmedName == "喜欢的音乐" {
            return Playlist.defaultQQLiked(
                trackCount: integerValue(item["song_cnt"] ?? item["songnum"] ?? item["total_song_num"]),
                creatorName: creator
            )
        }

        // 目录项没有真实歌单 ID，不能展示成可打开但永远为空的歌单。
        if dissid == 0 && tid == 0 && dirid > 0 { return nil }
        let id = dissid > 0 ? dissid : (tid > 0 ? tid : (dirid > 0 ? dirid : integerValue(item["id"])))
        guard id > 0, !trimmedName.isEmpty else { return nil }

        let coverURL = [
            "diss_cover", "dir_pic_url", "logo", "picurl", "pic_url",
            "cover", "cover_url", "headurl", "imgurl",
        ].lazy
            .compactMap { normalizedQQImageURL(item[$0]) }
            .first { !isDefaultPlaylistCoverURL($0) }
        let count = integerValue(item["song_cnt"] ?? item["songnum"] ?? item["total_song_num"] ?? item["song_count"])
        return Playlist(
            id: id,
            name: trimmedName,
            coverURL: coverURL,
            trackCount: count,
            creatorName: creator,
            source: .qq,
            qqDirID: dirid > 0 ? dirid : nil,
            qqKind: kind
        )
    }


    /// QQ 歌单内歌曲（主通道 fcg_ucc_getcdinfo_byids_cp，Mineradio 逆向；兜底 musicu GetPlaylistDetail）
    func playlistSongs(listID: Int) async throws -> [Song] {
        try await playlistSongsUnlimited(listID: listID)
    }

    func playlistSongs(listID: Int, preferredCookie: String?, limit: Int) async throws -> [Song] {
        try await fetchPlaylistSongs(listID: listID, preferredCookie: preferredCookie, limit: limit, paginate: false)
    }

    /// 加载 QQ 普通歌单的全部歌曲。单次优先不截断返回完整列表；若接口按 300 首分页，
    /// 则沿用第一页命中的通道与身份按 song_begin 持续翻页，直到不足一页或无新歌曲。
    func playlistSongsUnlimited(listID: Int) async throws -> [Song] {
        try await fetchPlaylistSongs(listID: listID, preferredCookie: nil, limit: 0, paginate: true)
    }

    private func fetchPlaylistSongs(listID: Int, preferredCookie: String?, limit: Int, paginate: Bool) async throws -> [Song] {
        if listID == Self.qqLikedPlaylistID {
            return try await favoriteSongs(limit: paginate ? 0 : limit)
        }
        let targetLimit = (!paginate && limit > 0) ? limit : Int.max
        let pageSize = 300
        let requestNum = (!paginate && limit > 0) ? min(limit, pageSize) : pageSize
        if !paginate {
            BeansLogger.shared.log("QQ 歌单歌曲加载开始 listID=\(listID) limit=\(limit > 0 ? String(limit) : "无上限") preferredCookie=\(preferredCookie == nil ? "无" : "有")", level: .info)
        }
        let qqAuth = QQMusicAuth.shared
        let cookie = preferredCookie ?? (qqAuth.hasCredentials ? qqAuth.playlistCookieHeader : "")
        let loginUins = (qqAuth.hasCredentials ? qqAuth.playlistIdentityCandidates : ["0"])
            .reduce(into: [String]()) { result, value in
                if !result.contains(value) { result.append(value) }
            }

        var songs: [Song] = []
        var seen = Set<String>()
        var matchedUin = loginUins.first ?? "0"
        var usedMusicu = false
        var firstRawCount = 0
        var hadSuccessfulResponse = false
        var lastError: Error?

        for loginUin in loginUins {
            try Task.checkCancellation()
            guard let detailURL = Self.buildURL(
                "https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg",
                queryItems: [
                    ("type", "1"), ("json", "1"), ("utf8", "1"), ("onlysong", "0"), ("new_format", "1"),
                    ("disstid", String(listID)), ("loginUin", loginUin), ("hostUin", "0"), ("format", "json"),
                    ("inCharset", "utf8"), ("outCharset", "utf-8"), ("notice", "0"),
                    ("platform", "yqq.json"), ("needNewCode", "0"),
                ]
            ) else { continue }
            let detailJson: [String: Any]
            do {
                detailJson = try await get(detailURL, referer: "https://y.qq.com/n/yqq/playlist", cookie: cookie)
            } catch {
                if Self.isCancellationError(error) || Task.isCancelled { throw error }
                lastError = error
                continue
            }
            if Self.optionalInt(detailJson["code"]) == 0,
               let cdlist = detailJson["cdlist"] as? [[String: Any]],
               let songlist = cdlist.first?["songlist"] as? [[String: Any]] {
                hadSuccessfulResponse = true
                if !songlist.isEmpty {
                    firstRawCount = songlist.count
                    matchedUin = loginUin
                    let parsed = songlist.prefix(targetLimit).compactMap { item -> Song? in
                        let raw = (item["track_info"] as? [String: Any]) ?? item
                        return song(from: raw)
                    }
                    for item in parsed where seen.insert(item.identityKey).inserted {
                        songs.append(item)
                    }
                    if !songs.isEmpty { break }
                }
            }
        }

        // 兜底：musicu GetPlaylistDetail
        if songs.isEmpty {
            for loginUin in loginUins {
                try Task.checkCancellation()
                let payload: [String: Any] = [
                    "comm": ["ct": 24, "cv": 0, "uin": Int(loginUin) ?? 0, "g_tk": qqAuth.gtk, "platform": "yqq"],
                    "req_1": [
                        "module": "music.playlist.PlayListDataServer",
                        "method": "GetPlaylistDetail",
                        "param": ["id": listID, "uin": Int(loginUin) ?? 0, "song_begin": 0, "song_num": requestNum]
                    ]
                ]
                let json: [String: Any]
                do {
                    json = try await musicu(payload, cookie: cookie)
                } catch {
                    if Self.isCancellationError(error) || Task.isCancelled { throw error }
                    lastError = error
                    continue
                }
                let req = json["req_1"] as? [String: Any]
                let topCode = Self.optionalInt(json["code"])
                let reqCode = Self.optionalInt(req?["code"])
                guard (topCode == nil || topCode == 0), reqCode == 0, req?["data"] is [String: Any] else {
                    continue
                }
                hadSuccessfulResponse = true
                let list = nestedArray(json, path: ["req_1", "data", "songlist"])
                guard !list.isEmpty else { continue }
                firstRawCount = list.count
                matchedUin = loginUin
                usedMusicu = true
                let parsed = list.prefix(targetLimit).compactMap { item -> Song? in
                    let raw = (item["track_info"] as? [String: Any]) ?? item
                    return song(from: raw)
                }
                for item in parsed where seen.insert(item.identityKey).inserted {
                    songs.append(item)
                }
                if !songs.isEmpty { break }
            }
        }

        try Task.checkCancellation()
        if songs.isEmpty && !hadSuccessfulResponse {
            throw lastError ?? BeansAPIError.network
        }

        // 若不需要分页，或单次已返回超过 pageSize / 不足一页，则无需翻页；
        // 仅当刚好返回一整页（firstRawCount == pageSize）时继续按 raw 偏移分页。
        guard paginate, firstRawCount == pageSize else { return songs }

        var begin = firstRawCount
        while true {
            try Task.checkCancellation()
            let songlist: [[String: Any]]
            if usedMusicu {
                let payload: [String: Any] = [
                    "comm": ["ct": 24, "cv": 0, "uin": Int(matchedUin) ?? 0, "g_tk": qqAuth.gtk, "platform": "yqq"],
                    "req_1": [
                        "module": "music.playlist.PlayListDataServer",
                        "method": "GetPlaylistDetail",
                        "param": ["id": listID, "uin": Int(matchedUin) ?? 0, "song_begin": begin, "song_num": pageSize]
                    ]
                ]
                let json = try await musicu(payload, cookie: cookie)
                let topCode = Self.optionalInt(json["code"])
                let reqCode = Self.optionalInt((json["req_1"] as? [String: Any])?["code"])
                if (topCode != nil && topCode != 0) || (reqCode != nil && reqCode != 0) {
                    throw BeansAPIError.unknown("歌单分页加载失败（code=\(reqCode ?? topCode ?? -1)）")
                }
                songlist = nestedArray(json, path: ["req_1", "data", "songlist"])
            } else {
                guard let detailURL = Self.buildURL(
                    "https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg",
                    queryItems: [
                        ("type", "1"), ("json", "1"), ("utf8", "1"), ("onlysong", "0"), ("new_format", "1"),
                        ("disstid", String(listID)), ("loginUin", matchedUin), ("hostUin", "0"),
                        ("song_begin", String(begin)), ("song_num", String(pageSize)),
                        ("format", "json"), ("inCharset", "utf8"), ("outCharset", "utf-8"),
                        ("notice", "0"), ("platform", "yqq.json"), ("needNewCode", "0"),
                    ]
                ) else { break }
                let detailJson = try await get(detailURL, referer: "https://y.qq.com/n/yqq/playlist", cookie: cookie)
                if let code = Self.optionalInt(detailJson["code"]), code != 0 {
                    throw BeansAPIError.unknown("歌单分页加载失败（code=\(code)）")
                }
                let cdlist = detailJson["cdlist"] as? [[String: Any]]
                songlist = cdlist?.first?["songlist"] as? [[String: Any]] ?? []
            }
            guard !songlist.isEmpty else { break }

            let pageSongs = songlist.compactMap { item -> Song? in
                let raw = (item["track_info"] as? [String: Any]) ?? item
                return song(from: raw)
            }
            let newSongs = pageSongs.filter { seen.insert($0.identityKey).inserted }
            songs.append(contentsOf: newSongs)
            BeansLogger.shared.log("QQ 歌单无上限分页 listID=\(listID) begin=\(begin) raw=\(songlist.count) new=\(newSongs.count) total=\(songs.count)", level: .debug)
            if songlist.count < pageSize || newSongs.isEmpty { break }
            begin += songlist.count
        }
        return songs
    }

    func cookieCandidatesSummary(_ auth: QQMusicAuth) -> String {
        let values = [auth.playlistCookieHeader, auth.cookieHeader].filter { !$0.isEmpty }
        return values.enumerated().map { "#\($0.offset):\(Self.cookieSummary($0.element))" }.joined(separator: " ")
    }

    /// 歌单第一首有效歌曲封面（歌单封面缺失或为默认占位图时的兜底；失败返回 nil）
    func firstSongCover(listID: Int) async throws -> URL? {
        let songs = try await playlistSongs(listID: listID, preferredCookie: nil, limit: 5)
        return songs.compactMap(\.coverURL).first { !Self.isDefaultPlaylistCoverURL($0) }
    }
}
