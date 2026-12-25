import Foundation

extension QQMusicAPI {
    // MARK: - 歌单管理（双向同步：创建 / 删除 / 收藏 / 增删歌曲 / 我喜欢）

    static let androidWriteUserAgent = QQMusicConstants.UserAgent.androidWrite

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

        // 单次请求按分片上限提交，避免多选大批量曲目超出 QQ musicu 写接口单次上限
        let chunkSize = QQMusicConstants.playlistWriteChunkSize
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


    // MARK: - 红心收藏

    /// 红心 / 取消红心：直接写入 QQ 音乐云端「我的喜欢」歌单（PlaylistDetailWrite dirId=201），兼容微信与 QQ 登录态。
    func like(song: Song, liked: Bool) async throws -> Bool {
        try await modifyPlaylistSongs(dirid: 201, tid: 0, songs: [song], add: liked)
    }

    /// 用户歌单（创建 + 收藏合并）。
    /// 微信网页登录可能没有 QQ uin，优先使用带微信 Cookie 的官方 GetUserPlaylist 接口，
}
