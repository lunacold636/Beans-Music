import Foundation

extension QQMusicAPI {
    // MARK: - 歌单管理（双向同步：创建 / 删除 / 收藏 / 增删歌曲 / 我喜欢）

    static let androidWriteUserAgent = "QQMusic 20090008(android 13)"

    /// Android 客户端风格写接口 comm（与登录/搜索共用同一套设备身份与会话）。
    static func writeComm(qqAuth: QQMusicAuth) -> [String: Any] {
        androidCommFields(qqAuth: qqAuth)
    }

    /// Web Cookie 风格写接口兜底 comm（适配纯网页 Cookie 登录态）。
    static func webWriteComm(qqAuth: QQMusicAuth) -> [String: Any] {
        let uinStr = qqAuth.playlistUin
        var comm: [String: Any] = [
            "ct": 24,
            "cv": 4747474,
            "g_tk": qqAuth.gtk,
            "platform": "yqq.json",
            "format": "json",
            "inCharset": "utf-8",
            "outCharset": "utf-8",
            "notice": 0,
            "need_new_code": 1,
        ]
        if let num = Int(uinStr), num > 0 {
            comm["uin"] = num
        }
        return comm
    }

    func resolveNumericSongID(for song: Song, qqAuth: QQMusicAuth) async -> Int {
        if song.id > 0 { return song.id }
        guard let mid = song.qqMid, !mid.isEmpty else { return 0 }
        let payload: [String: Any] = [
            "comm": ["ct": 24, "cv": 0, "uin": qqAuth.hasCredentials ? qqAuth.uin : "0"],
            "songinfo": [
                "module": "music.pf_song_detail_svr",
                "method": "get_song_detail_yqq",
                "param": ["song_mid": mid],
            ],
        ]
        let json: [String: Any]
        do {
            json = try await musicu(payload, cookie: qqAuth.hasCredentials ? qqAuth.cookieHeader : "")
        } catch {
            if Self.isCancellationError(error) || Task.isCancelled { return 0 }
            return 0
        }
        guard let block = json["songinfo"] as? [String: Any],
              let data = block["data"] as? [String: Any],
              let track = data["track_info"] as? [String: Any] else { return 0 }
        return Self.integerValue(track["id"])
    }

    /// 创建 QQ 云端自建歌单（优先官方 musicu PlaylistBaseWrite.AddPlaylist，失败回退 create_playlist.fcg）
    func createPlaylist(name: String) async throws -> Bool {
        let qqAuth = QQMusicAuth.shared
        guard qqAuth.hasCredentials else { return false }
        try Task.checkCancellation()
        let payload: [String: Any] = [
            "comm": Self.writeComm(qqAuth: qqAuth),
            "req_1": [
                "module": "music.musicasset.PlaylistBaseWrite",
                "method": "AddPlaylist",
                "param": ["dirName": name],
            ],
        ]
        do {
            let json = try await musicu(payload, cookie: qqAuth.playlistCookieHeader, timeout: 15, userAgent: Self.androidWriteUserAgent)
            if let req = json["req_1"] as? [String: Any],
               Self.optionalInt(req["code"]) == 0,
               let data = req["data"] as? [String: Any] {
                let dirID = Self.optionalInt(data["dirId"]) ?? 0
                let retCode = Self.optionalInt(data["retCode"])
                if retCode == 0 || (retCode == nil && dirID > 0) {
                    BeansLogger.shared.log("QQ 云端新建歌单成功（musicu）：dirId=\(dirID)", level: .info)
                    return true
                }
            }
        } catch {
            if Self.isCancellationError(error) || Task.isCancelled { throw error }
            BeansLogger.shared.log("QQ 云端新建歌单 musicu 失败，尝试回退：\(error.localizedDescription)", level: .warn)
        }

        try Task.checkCancellation()
        let gtk = qqAuth.gtk
        let json = try await postForm("https://c.y.qq.com/splcloud/fcgi-bin/create_playlist.fcg?g_tk=\(gtk)&format=json&inCharset=utf8&outCharset=utf-8", body: [
            "loginUin": qqAuth.rawUin,
            "hostUin": 0,
            "format": "json",
            "inCharset": "utf8",
            "outCharset": "utf-8",
            "notice": 0,
            "platform": "yqq",
            "needNewCode": 0,
            "g_tk": gtk,
            "uin": qqAuth.rawUin,
            "name": name,
            "show": 1,
            "formsender": 1,
            "utf8": 1,
            "qzreferrer": "https://y.qq.com/portal/profile.html#sub=other&tab=create&",
        ], cookie: qqAuth.cookieHeader)
        let code = Self.extractCode(json) ?? -1
        return code == 0
    }

    /// 宽松提取接口 code（兼容 Int / NSNumber / String，过滤 CFBoolean）
    static func extractCode(_ json: [String: Any]) -> Int? {
        optionalInt(json["code"]) ?? optionalInt(json["ret"])
    }

    static func isDefinitiveAuthError(code: Int?) -> Bool {
        guard let code else { return false }
        return code == 1000 || code == 1001 || code == 1004 || code == 20001 || code == 20002
    }

    /// 删除 QQ 云端自建歌单（需要真实 dirid；优先官方 musicu PlaylistBaseWrite.DelPlaylist，失败回退 JSON 版 fcg_fav_modsongdir）
    func deletePlaylist(dirid: Int) async throws -> Bool {
        let qqAuth = QQMusicAuth.shared
        guard qqAuth.hasCredentials, dirid > 0, dirid != 201 else { return false }
        try Task.checkCancellation()
        let payload: [String: Any] = [
            "comm": Self.writeComm(qqAuth: qqAuth),
            "req_1": [
                "module": "music.musicasset.PlaylistBaseWrite",
                "method": "DelPlaylist",
                "param": ["dirId": dirid],
            ],
        ]
        do {
            let json = try await musicu(payload, cookie: qqAuth.playlistCookieHeader, timeout: 15, userAgent: Self.androidWriteUserAgent)
            if let req = json["req_1"] as? [String: Any],
               Self.optionalInt(req["code"]) == 0,
               let data = req["data"] as? [String: Any] {
                let deletedDirID = Self.optionalInt(data["dirId"]) ?? 0
                let retCode = Self.optionalInt(data["retCode"])
                if retCode == 0 || (retCode == nil && deletedDirID > 0) {
                    BeansLogger.shared.log("QQ 云端删除歌单成功（musicu）：dirid=\(dirid)", level: .info)
                    return true
                }
            }
        } catch {
            if Self.isCancellationError(error) || Task.isCancelled { throw error }
            BeansLogger.shared.log("QQ 云端删除歌单 musicu 失败，尝试回退：dirid=\(dirid) error=\(error.localizedDescription)", level: .warn)
        }

        try Task.checkCancellation()
        let gtk = qqAuth.gtk
        let json = try await postForm("https://c.y.qq.com/splcloud/fcgi-bin/fcg_fav_modsongdir.fcg?g_tk=\(gtk)&format=json&inCharset=utf8&outCharset=utf-8", body: [
            "loginUin": qqAuth.rawUin,
            "hostUin": 0,
            "format": "json",
            "inCharset": "utf8",
            "outCharset": "utf-8",
            "notice": 0,
            "platform": "yqq",
            "needNewCode": 0,
            "g_tk": gtk,
            "uin": qqAuth.rawUin,
            "delnum": 1,
            "deldirids": dirid,
            "forcedel": 1,
            "formsender": 1,
            "utf8": 1,
            "source": 103,
        ], cookie: qqAuth.cookieHeader)
        let code = Self.extractCode(json) ?? -1
        return code == 0
    }

    /// 收藏 / 取消收藏他人歌单（musicu PlaylistFavWrite.FavPlaylist / CancelFavPlaylist）
    func setPlaylistCollected(dissid: Int, collected: Bool) async throws -> Bool {
        let qqAuth = QQMusicAuth.shared
        guard qqAuth.hasCredentials, dissid > 0 else { return false }
        try Task.checkCancellation()
        var euin = qqAuth.encryptUin
        if euin.isEmpty {
            do {
                _ = try await favoriteSongs(limit: 1)
            } catch {
                if Self.isCancellationError(error) || Task.isCancelled { throw error }
            }
            euin = qqAuth.encryptUin
        }
        try Task.checkCancellation()
        let targetUin = !euin.isEmpty ? euin : qqAuth.playlistUin
        let payload: [String: Any] = [
            "comm": Self.writeComm(qqAuth: qqAuth),
            "req_1": [
                "module": "music.musicasset.PlaylistFavWrite",
                "method": collected ? "FavPlaylist" : "CancelFavPlaylist",
                "param": [
                    "uin": targetUin,
                    "v_playlistId": [dissid],
                ],
            ],
        ]
        let json = try await musicu(payload, cookie: qqAuth.playlistCookieHeader, timeout: 15, userAgent: Self.androidWriteUserAgent)
        guard let req = json["req_1"] as? [String: Any],
              Self.optionalInt(req["code"]) == 0,
              let data = req["data"] as? [String: Any],
              Self.optionalInt(data["result"]) == 0 else {
            return false
        }
        let failedIDs = (data["v_failedPlaylistId"] as? [Any] ?? []).compactMap { Self.optionalInt($0) }
        let ok = !failedIDs.contains(dissid)
        BeansLogger.shared.log("QQ 云端\(collected ? "收藏" : "取消收藏")歌单 dissid=\(dissid) ok=\(ok)", level: .info)
        return ok
    }

    /// 往 QQ 云端自建歌单（或 dirid=201 我喜欢）添加歌曲
    func addSongsToPlaylist(dirid: Int, tid: Int = 0, songs: [Song]) async throws -> Bool {
        try await modifyPlaylistSongs(dirid: dirid, tid: tid, songs: songs, add: true)
    }

    /// 从 QQ 云端自建歌单（或 dirid=201 我喜欢）移除歌曲
    func removeSongsFromPlaylist(dirid: Int, tid: Int = 0, songs: [Song]) async throws -> Bool {
        try await modifyPlaylistSongs(dirid: dirid, tid: tid, songs: songs, add: false)
    }

    func modifyPlaylistSongs(dirid: Int, tid: Int, songs: [Song], add: Bool) async throws -> Bool {
        let qqAuth = QQMusicAuth.shared
        guard qqAuth.hasCredentials, dirid > 0, !songs.isEmpty else { return false }
        var songInfos: [[String: Any]] = []
        songInfos.reserveCapacity(songs.count)
        for song in songs {
            try Task.checkCancellation()
            let sid = await resolveNumericSongID(for: song, qqAuth: qqAuth)
            if sid > 0 {
                songInfos.append(["songId": sid, "songType": 0])
            }
        }
        try Task.checkCancellation()
        guard !songInfos.isEmpty else {
            BeansLogger.shared.log("QQ 云端歌单\(add ? "添加" : "移除")歌曲失败：未能解析歌曲数字 ID dirid=\(dirid)", level: .warn)
            return false
        }

        // 单次请求按 50 首分片，避免多选大批量曲目超出 QQ musicu 写接口单次上限
        let chunkSize = 50
        var offset = 0
        while offset < songInfos.count {
            let end = min(offset + chunkSize, songInfos.count)
            let chunk = Array(songInfos[offset..<end])
            let ok = try await submitPlaylistSongChunk(
                dirid: dirid,
                tid: tid,
                songInfos: chunk,
                add: add,
                qqAuth: qqAuth
            )
            guard ok else { return false }
            offset = end
        }
        return true
    }

    private func submitPlaylistSongChunk(
        dirid: Int,
        tid: Int,
        songInfos: [[String: Any]],
        add: Bool,
        qqAuth: QQMusicAuth
    ) async throws -> Bool {
        let reqBody: [String: Any] = [
            "module": "music.musicasset.PlaylistDetailWrite",
            "method": add ? "AddSonglist" : "DelSonglist",
            "param": [
                "dirId": dirid,
                "tid": tid,
                "bFmtUtf8": true,
                "v_songInfo": songInfos,
            ],
        ]
        let attempts: [(label: String, comm: [String: Any], cookie: String, ua: String)] = [
            ("android", Self.writeComm(qqAuth: qqAuth), qqAuth.playlistCookieHeader, Self.androidWriteUserAgent),
            ("web", Self.webWriteComm(qqAuth: qqAuth), qqAuth.cookieHeader, "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"),
        ]
        var lastError: Error?
        for attempt in attempts {
            try Task.checkCancellation()
            let payload: [String: Any] = [
                "comm": attempt.comm,
                "req_1": reqBody,
            ]
            do {
                let json = try await musicu(payload, cookie: attempt.cookie, timeout: 15, userAgent: attempt.ua)
                let req = json["req_1"] as? [String: Any]
                let reqCode = Self.optionalInt(req?["code"])
                let data = req?["data"] as? [String: Any]
                let retCode = Self.optionalInt(data?["retCode"])
                if reqCode == 0, retCode == 0 {
                    BeansLogger.shared.log("QQ 云端歌单\(add ? "添加" : "移除")歌曲成功（\(attempt.label)）dirid=\(dirid) count=\(songInfos.count)", level: .info)
                    return true
                }
                let msg = data?["msg"] as? String ?? ""
                BeansLogger.shared.log("QQ 云端歌单\(add ? "添加" : "移除")歌曲失败（\(attempt.label)）dirid=\(dirid) code=\(reqCode.map(String.init) ?? "nil") retCode=\(retCode.map(String.init) ?? "nil") msg=\(msg)", level: .warn)
            } catch {
                if Self.isCancellationError(error) || Task.isCancelled { throw error }
                lastError = error
                BeansLogger.shared.log("QQ 云端歌单\(add ? "添加" : "移除")歌曲异常（\(attempt.label)）dirid=\(dirid) error=\(error.localizedDescription)", level: .warn)
            }
        }
        if let lastError { throw lastError }
        return false
    }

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

    // MARK: - 红心收藏

    /// 红心 / 取消红心：直接写入 QQ 音乐云端「我的喜欢」歌单（PlaylistDetailWrite dirId=201），兼容微信与 QQ 登录态。
    func like(song: Song, liked: Bool) async throws -> Bool {
        try await modifyPlaylistSongs(dirid: 201, tid: 0, songs: [song], add: liked)
    }

    /// 用户歌单（创建 + 收藏合并）。
    /// 微信网页登录可能没有 QQ uin，优先使用带微信 Cookie 的官方 GetUserPlaylist 接口，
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

    /// 判断 URL 是否为 QQ 音乐歌单默认占位封面（排除「我的喜欢」专用红心封面）。
    /// 当接口返回默认占位图时应视为无自定义封面，回退到歌单首曲专辑封面。
    static func isDefaultPlaylistCoverURL(_ url: URL) -> Bool {
        let lower = url.absoluteString.lowercased()
        if lower.contains("cover_like") { return false }
        let defaultMarkers = [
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
        return defaultMarkers.contains { lower.contains($0) }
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
            return Playlist(
                id: Self.qqLikedPlaylistID,
                name: "我的喜欢",
                coverURL: URL(string: "https://y.gtimg.cn/mediastyle/global/img/cover_like.png"),
                trackCount: integerValue(item["song_cnt"] ?? item["songnum"] ?? item["total_song_num"]),
                creatorName: creator,
                source: .qq,
                qqDirID: 201,
                qqKind: .liked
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

    static func optionalInt(_ value: Any?) -> Int? {
        // Darwin Swift 中 CFBoolean 做 `as? Int` 会桥接为 0/1，必须在 `as? Int` 之前拦截。
        if let num = value as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() { return nil }
            return num.intValue
        }
        if let value = value as? Int { return value }
        if let value = value as? Double { return Int(value) }
        if let value = value as? String { return Int(value.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    static func integerValue(_ value: Any?) -> Int {
        optionalInt(value) ?? 0
    }

    static func decodeJSONStringValue(_ value: String) -> String {
        let quoted = "\"\(value)\""
        guard let data = quoted.data(using: .utf8),
              let decoded = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) as? String else {
            return value
        }
        return decoded
    }

    /// 跨启动稳定的 64 位 FNV-1a 哈希 ID（避免 Swift 随机 Hasher 导致重启后 ID 漂移）
    static func stableHashID(_ value: String) -> Int {
        var hash: UInt64 = 14695981039346656037
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        let positive = Int(bitPattern: UInt(truncatingIfNeeded: hash & 0x7FFF_FFFF_FFFF_FFFF))
        return positive == 0 ? 1 : positive
    }

    static func initialData(from html: String) -> [String: Any]? {
        guard let marker = html.range(of: "window.__INITIAL_DATA__") ?? html.range(of: "__INITIAL_DATA__"),
              let start = html[marker.upperBound...].firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var index = start
        while index < html.endIndex {
            let ch = html[index]
            if escaped {
                escaped = false
            } else if ch == "\\" {
                escaped = inString
            } else if ch == "\"" {
                inString.toggle()
            } else if !inString {
                if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        let jsonText = String(html[start...index])
                        return try? JSONSerialization.jsonObject(with: Data(jsonText.utf8)) as? [String: Any]
                    }
                }
            }
            index = html.index(after: index)
        }
        return nil
    }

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

    /// 兼容 GetUserPlaylist 在不同客户端版本中的嵌套位置。
    static func playlistArray(from json: [String: Any]) -> [[String: Any]] {
        let paths = [
            ["req_1", "data", "v_playlist"],
            ["req_1", "data", "playlist"],
            ["req_1", "data", "list"],
            ["req_1", "data", "data", "v_playlist"],
            ["req_1", "data", "body", "v_playlist"],
        ]
        for path in paths {
            var current: Any = json
            for key in path {
                guard let dict = current as? [String: Any], let next = dict[key] else {
                    current = NSNull()
                    break
                }
                current = next
            }
            if let list = current as? [[String: Any]], !list.isEmpty {
                return list
            }
        }

        var result: [[String: Any]] = []
        func walk(_ value: Any) {
            guard result.isEmpty else { return }
            if let dict = value as? [String: Any] {
                for (key, child) in dict {
                    if key == "v_playlist", let list = child as? [[String: Any]], !list.isEmpty {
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

    /// QQ 官网首页热门歌单。
    /// 官网首页会把这组数据放在 SSR 的 __INITIAL_DATA__.hotRecommend 中，
    /// 比旧的 RecommendPlaylist musicu 接口更接近官网实际展示内容。
    func hotPlaylists(limit: Int = 18) async throws -> [Playlist] {
        guard let url = URL(string: "https://y.qq.com/") else {
            throw BeansAPIError.unknown("QQ 音乐官网地址无效")
        }
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 16_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 QQMusic/9.0.5", forHTTPHeaderField: "User-Agent")
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        let startedAt = Date()
        BeansLogger.shared.log("QQ 官网热门歌单加载开始 limit=\(limit)", level: .info)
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
        try Task.checkCancellation()
        return try await recommendPlaylistsFallback(limit: limit)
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

    /// QQ 推荐歌单 musicu 兜底接口
    func recommendPlaylistsFallback(limit: Int = 12) async throws -> [Playlist] {
        let safeLimit = max(1, limit)
        let payload: [String: Any] = [
            "comm": ["ct": 24, "cv": 0],
            "req_1": [
                "module": "music.srfDissInfo.RecommendPlaylist",
                "method": "GetRecommendPlaylist",
                "param": ["uin": 0, "lastDissid": 0, "songtype": 1, "scene": 0]
            ]
        ]
        let json = try await musicu(payload)
        let list = nestedArray(json, path: ["req_1", "data", "v_playlist"])
        var playlists: [Playlist] = []
        for item in list {
            guard let id = Self.optionalInt(item["tid"]) ?? Self.optionalInt(item["id"]), id > 0 else { continue }
            let name = item["title"] as? String ?? ""
            let pic = Self.normalizedQQImageURL(item["cover"]) ?? Self.normalizedQQImageURL(item["pic_url"])
            let songNum = Self.optionalInt(item["songnum"]) ?? 0
            playlists.append(Playlist(id: id, name: name, coverURL: pic, trackCount: songNum, source: .qq))
            if playlists.count >= safeLimit { break }
        }
        return playlists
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
