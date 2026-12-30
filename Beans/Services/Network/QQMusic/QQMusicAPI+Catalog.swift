import Foundation

extension QQMusicAPI {
    // MARK: - 评论区 / 排行榜 / 推荐 / 歌单

    enum QQCommentSort: String, CaseIterable, Identifiable {
        case hot
        case newest

        var id: String { rawValue }
        var title: String {
            switch self {
            case .hot: return "最热"
            case .newest: return "最新"
            }
        }
    }

    /// QQ 音乐评论分页：优先走新版简洁版（1.2.2）`music.globalComment.CommentRead`
    /// - `.hot`：`GetHotCommentList`（`HotType=1`，按 `PageNum` 翻页）
    /// - `.newest`：`GetNewCommentList`（按 `LastCommentSeqNo` 游标翻页）
    /// 失败时回退老接口 `fcg_global_comment_h5.fcg`。
    struct QQCommentPage {
        let comments: [SongComment]
        let total: Int
        let hasMore: Bool
        let nextCursor: String?
    }

    func comments(
        songID: Int,
        limit: Int = 25,
        pagenum: Int = 0,
        sort: QQCommentSort = .hot,
        cursor: String? = nil
    ) async throws -> QQCommentPage {
        let safePage = max(pagenum, 0)
        let safeSize = min(max(limit, 1), 25)
        do {
            return try await commentsViaGlobalCommentRPC(
                songID: songID,
                limit: safeSize,
                pagenum: safePage,
                sort: sort,
                cursor: cursor
            )
        } catch {
            if Self.isCancellationError(error) || Task.isCancelled { throw error }
            guard safePage == 0 else { throw error }
            try Task.checkCancellation()
            return try await commentsViaLegacyH5(songID: songID, limit: safeSize, pagenum: safePage, sort: sort)
        }
    }

    private func commentsViaGlobalCommentRPC(
        songID: Int,
        limit: Int,
        pagenum: Int,
        sort: QQCommentSort,
        cursor: String?
    ) async throws -> QQCommentPage {
        let bizID = "\(songID)"
        let req0: [String: Any]
        switch sort {
        case .hot:
            req0 = [
                "module": "music.globalComment.CommentRead",
                "method": "GetHotCommentList",
                "param": [
                    "BizType": 1,
                    "BizId": bizID,
                    "LastCommentSeqNo": "",
                    "PageSize": limit,
                    "PageNum": pagenum,
                    "HotType": 1,
                    "WithAirborne": 1,
                    "PicEnable": 1
                ]
            ]
        case .newest:
            req0 = [
                "module": "music.globalComment.CommentRead",
                "method": "GetNewCommentList",
                "param": [
                    "BizType": 1,
                    "BizId": bizID,
                    "LastCommentSeqNo": cursor ?? "",
                    "PageSize": limit,
                    "PageNum": pagenum,
                    "FromCommentId": "",
                    "WithAirborne": 1,
                    "PicEnable": 1
                ]
            ]
        }

        let payload: [String: Any] = [
            "comm": mobileComm(),
            "req_0": req0
        ]
        let json = try await musicu(
            payload,
            cookie: QQMusicAuth.shared.cookieHeader,
            timeout: 10,
            userAgent: QQMusicConstants.UserAgent.androidWrite
        )
        if let topCode = Self.optionalInt(json["code"]), topCode != 0 {
            throw BeansAPIError.unknown("评论接口返回异常（code=\(topCode)）")
        }
        guard let req0Dict = json["req_0"] as? [String: Any] else {
            throw BeansAPIError.decoding("评论响应缺少 req_0")
        }
        if let reqCode = Self.optionalInt(req0Dict["code"]), reqCode != 0 {
            throw BeansAPIError.unknown("评论业务返回异常（code=\(reqCode)）")
        }
        guard let data = req0Dict["data"] as? [String: Any],
              let commentList = data["CommentList"] as? [String: Any] else {
            throw BeansAPIError.decoding("评论响应缺少 CommentList")
        }
        let rawItems = (commentList["Comments"] as? [[String: Any]]) ?? []
        let total = Self.optionalInt(commentList["Total"]) ?? 0
        let hasMoreFlag = (Self.optionalInt(commentList["HasMore"]) ?? 0) != 0

        var seen = Set<String>()
        var result: [SongComment] = []
        var lastSeqNo: String?
        let isHotMode = (sort == .hot)

        for item in rawItems {
            let seqNo = (item["SeqNo"] as? String) ?? ""
            if !seqNo.isEmpty { lastSeqNo = seqNo }
            var content = Self.decodeCommentEmoji(item["Content"] as? String ?? "")
            content = content.replacingOccurrences(of: "\\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty else { continue }
            var nick = item["Nick"] as? String ?? ""
            if nick.hasPrefix("@") { nick = String(nick.dropFirst()) }
            if nick.isEmpty { nick = "QQ音乐用户" }
            let cmID = (item["CmId"] as? String) ?? ""
            let time = Double(Self.optionalInt(item["PubTime"]) ?? 0)
            let key: String
            if !cmID.isEmpty {
                key = cmID
            } else if !seqNo.isEmpty {
                key = seqNo
            } else {
                key = "\(nick)_\(Int(time))_\(content.prefix(40))"
            }
            guard seen.insert(key).inserted else { continue }
            result.append(SongComment(
                id: Self.stableHashID(key),
                content: content,
                nickname: nick,
                avatarURL: Self.normalizedQQImageURL(item["Avatar"]),
                time: time > 0 ? Date(timeIntervalSince1970: time) : Date(),
                likedCount: Self.integerValue(item["PraiseNum"]),
                isHot: isHotMode
            ))
        }
        return QQCommentPage(
            comments: result,
            total: total,
            hasMore: hasMoreFlag && !result.isEmpty,
            nextCursor: lastSeqNo
        )
    }

    private func commentsViaLegacyH5(
        songID: Int,
        limit: Int,
        pagenum: Int,
        sort: QQCommentSort
    ) async throws -> QQCommentPage {
        let json = try await postForm("https://c.y.qq.com/base/fcgi-bin/fcg_global_comment_h5.fcg?format=json&cid=205360772&reqtype=2", body: [
            "biztype": 1,
            "topid": songID,
            "LoginUin": 0,
            "cmd": 8,
            "pagenum": max(pagenum, 0),
            "pagesize": min(max(limit, 1), 25)
        ])
        let hotList = ((json["hot_comment"] as? [String: Any])?["commentlist"] as? [[String: Any]]) ?? []
        let normalList = ((json["comment"] as? [String: Any])?["commentlist"] as? [[String: Any]]) ?? []
        let hotTotal = Self.optionalInt((json["hot_comment"] as? [String: Any])?["commenttotal"]) ?? hotList.count
        let normalTotal = Self.optionalInt((json["comment"] as? [String: Any])?["commenttotal"]) ?? 0

        let chosenItems: [(item: [String: Any], isHot: Bool)]
        let total: Int
        switch sort {
        case .hot:
            chosenItems = (pagenum == 0 ? hotList : []).map { ($0, true) }
            total = hotTotal
        case .newest:
            chosenItems = normalList.map { ($0, false) }
            total = normalTotal
        }

        var seen = Set<String>()
        var result: [SongComment] = []
        for (item, isHotItem) in chosenItems {
            let rootID = (item["rootcommentid"] as? String) ?? (item["rootcommentid"] as? NSNumber)?.stringValue ?? ""
            let commentID = (item["commentid"] as? String) ?? (item["commentid"] as? NSNumber)?.stringValue ?? ""
            var content = Self.decodeCommentEmoji(item["rootcommentcontent"] as? String ?? "")
            content = content.replacingOccurrences(of: "\\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty else { continue }
            var nick = item["nick"] as? String ?? ""
            if nick.isEmpty { nick = item["rootcommentnick"] as? String ?? "" }
            if nick.hasPrefix("@") { nick = String(nick.dropFirst()) }
            if nick.isEmpty { nick = "QQ音乐用户" }
            let time = item["time"] as? TimeInterval ?? 0
            let key: String
            if !rootID.isEmpty || !commentID.isEmpty {
                key = rootID + "_" + commentID
            } else {
                key = "\(nick)_\(Int(time))_\(content.prefix(40))"
            }
            guard seen.insert(key).inserted else { continue }
            result.append(SongComment(
                id: Self.stableHashID(key),
                content: content,
                nickname: nick,
                avatarURL: Self.normalizedQQImageURL(item["avatarurl"]),
                time: time > 0 ? Date(timeIntervalSince1970: time) : Date(),
                likedCount: Self.integerValue(item["praisenum"]),
                isHot: isHotItem
            ))
        }
        let hasMore = (sort == .newest) && !result.isEmpty && (total == 0 ? result.count >= limit : (pagenum + 1) * limit < total)
        return QQCommentPage(comments: result, total: total, hasMore: hasMore, nextCursor: nil)
    }

    /// QQ 评论表情解码（[em]eXXXXXX[/em] → 对应 Unicode 表情）
    static let commentEmojis: [String: String] = [
        "e400846": "😘",
        "e400874": "😴",
        "e400825": "😃",
        "e400847": "😙",
        "e400835": "😍",
        "e400873": "😳",
        "e400836": "😎",
        "e400867": "😭",
        "e400832": "😊",
        "e400837": "😏",
        "e400875": "😫",
        "e400831": "😉",
        "e400855": "😡",
        "e400823": "😄",
        "e400862": "😨",
        "e400844": "😖",
        "e400841": "😓",
        "e400830": "😈",
        "e400828": "😆",
        "e400833": "😋",
        "e400822": "😀",
        "e400843": "😕",
        "e400829": "😇",
        "e400824": "😂",
        "e400834": "😌",
        "e400877": "😷",
        "e400132": "🍉",
        "e400181": "🍺",
        "e401067": "☕️",
        "e400186": "🥧",
        "e400343": "🐷",
        "e400116": "🌹",
        "e400126": "🍃",
        "e400613": "💋",
        "e401236": "❤️",
        "e400622": "💔",
        "e400637": "💣",
        "e400643": "💩",
        "e400773": "🔪",
        "e400102": "🌛",
        "e401328": "🌞",
        "e400420": "👏",
        "e400914": "🙌",
        "e400408": "👍",
        "e400414": "👎",
        "e401121": "✋",
        "e400396": "👋",
        "e400384": "👉",
        "e401115": "✊",
        "e400402": "👌",
        "e400905": "🙈",
        "e400906": "🙉",
        "e400907": "🙊",
        "e400562": "👻",
        "e400932": "🙏",
        "e400644": "💪",
        "e400611": "💉",
        "e400185": "🎁",
        "e400655": "💰",
        "e400325": "🐥",
        "e400612": "💊",
        "e400198": "🎉",
        "e401685": "⚡️",
        "e400631": "💝",
        "e400768": "🔥",
        "e400432": "👑",
    ]
    private static let commentEmojiRegex = try? NSRegularExpression(pattern: #"\[em\](e\d+)\[/em\]"#)

    static func decodeCommentEmoji(_ raw: String) -> String {
        guard let regex = commentEmojiRegex, raw.contains("[em]") else { return raw }
        let nsRange = NSRange(raw.startIndex..., in: raw)
        let matches = regex.matches(in: raw, range: nsRange)
        guard !matches.isEmpty else { return raw }
        var output = ""
        output.reserveCapacity(raw.count)
        var cursor = raw.startIndex
        for match in matches {
            guard let fullRange = Range(match.range, in: raw),
                  let codeRange = Range(match.range(at: 1), in: raw) else { continue }
            output.append(contentsOf: raw[cursor..<fullRange.lowerBound])
            let code = String(raw[codeRange])
            if let emoji = commentEmojis[code] {
                output.append(emoji)
            }
            cursor = fullRange.upperBound
        }
        output.append(contentsOf: raw[cursor...])
        return output
    }

    /// QQ 峰尖榜总览（榜单列表在响应的 data.topList，字段为 topTitle / picUrl）
    func topLists() async throws -> [QQTopInfo] {
        let url = "https://c.y.qq.com/v8/fcg-bin/fcg_myqq_toplist.fcg?format=json"
        let json = try await get(url)
        let data = json["data"] as? [String: Any] ?? json
        let list = data["topList"] as? [[String: Any]] ?? []
        var result: [QQTopInfo] = []
        for item in list {
            guard let id = Self.optionalInt(item["id"]) else { continue }
            let name = item["topTitle"] as? String ?? (item["title"] as? String ?? "")
            // 总览接口同时返回 MV/有声等非歌曲榜单；它们的详情接口没有可解析的歌曲，
            // 继续展示会让用户点进一个空白榜单。只保留歌曲榜单。
            guard !Self.isNonSongTopList(id: id, name: name) else { continue }
            let songs = (item["songList"] as? [[String: Any]]) ?? []
            let topNames = songs.compactMap { $0["songname"] as? String }.prefix(3).map { $0 }
            result.append(QQTopInfo(
                id: id,
                name: name,
                subTitle: item["subTitle"] as? String ?? "",
                topSongNames: topNames,
                coverURL: Self.normalizedQQImageURL(item["picUrl"])
            ))
        }
        return result
    }

    static func isNonSongTopList(id: Int, name: String) -> Bool {
        // These IDs are currently exposed by QQ's overview endpoint but return no
        // playable song records from fcg_v8_toplist_cp.fcg.
        if id == 201 || id == 75 { return true }
        let normalized = name.lowercased()
        return normalized.contains("mv") || name.contains("有声") || name.contains("电台")
    }

    /// 某个峰尖榜的歌曲列表
    func topListSongs(topid: Int, limit: Int = 30) async throws -> [Song] {
        let url = "https://c.y.qq.com/v8/fcg-bin/fcg_v8_toplist_cp.fcg?format=json&page=detail&type=top&topid=\(topid)&song_begin=0&song_num=\(limit)"
        let json = try await get(url)
        let list = json["songlist"] as? [[String: Any]] ?? []
        return list.compactMap { item -> Song? in
            if let data = item["data"] as? [String: Any] {
                return song(from: data)
            }
            return song(from: item)
        }
    }

    /// 相似歌曲推荐（TrackRelationServer.GetSimilarSongs）
    func similarSongs(songID: Int, limit: Int = 15) async throws -> [Song] {
        guard songID > 0 else { return [] }
        let data = try await mobileMusicu(
            module: "music.recommend.TrackRelationServer",
            method: "GetSimilarSongs",
            param: ["songid": songID],
            throwOnBusinessError: true
        )
        let list = data["vecSong"] as? [[String: Any]] ?? []
        var result: [Song] = []
        for entry in list {
            let raw = (entry["track"] as? [String: Any]) ?? entry
            if let s = song(from: raw) {
                result.append(s)
                if result.count >= limit { break }
            }
        }
        return result
    }

    /// QQ 个性化每日推荐：
    /// 登录后优先调用腾讯官方「私人雷达 (TrackRelationServer.GetRadarSong)」+「猜你喜欢 (MbTrackRadioSvr.get_radio_track)」
    /// + 基于收藏歌曲的「相似歌曲 (TrackRelationServer.GetSimilarSongs)」；未登录或接口为空时回退三榜混合。
    func recommendSongs(limit: Int = 30) async throws -> [Song] {
        var songs: [Song] = []
        var seen = Set<String>()

        func appendUnique(_ batch: [Song]) {
            for s in batch {
                if seen.insert(s.identityKey).inserted {
                    songs.append(s)
                }
            }
        }

        var hadSuccess = false
        var lastError: Error?

        if QQMusicAuth.shared.hasCredentials {
            // 1. 私人雷达推荐（精准贴合当前账号听歌口味）
            do {
                let radarData = try await mobileMusicu(
                    module: "music.recommend.TrackRelationServer",
                    method: "GetRadarSong",
                    param: ["Page": 1, "ReqType": 0, "FavSongs": [], "EntranceSongs": []],
                    throwOnBusinessError: true
                )
                hadSuccess = true
                let vec = radarData["VecSongs"] as? [[String: Any]] ?? []
                let radarSongs = vec.compactMap { entry -> Song? in
                    let raw = (entry["Track"] as? [String: Any]) ?? (entry["track"] as? [String: Any]) ?? entry
                    return song(from: raw)
                }
                appendUnique(radarSongs)
            } catch {
                if Self.isCancellationError(error) || Task.isCancelled { throw error }
                lastError = error
            }

            // 2. 猜你喜欢电台（id=99）
            if songs.count < limit {
                do {
                    let radioData = try await mobileMusicu(
                        module: "music.radioProxy.MbTrackRadioSvr",
                        method: "get_radio_track",
                        param: ["id": 99, "num": 12, "from": 0, "scene": 0, "song_ids": []],
                        throwOnBusinessError: true
                    )
                    hadSuccess = true
                    let tracks = radioData["tracks"] as? [[String: Any]] ?? []
                    appendUnique(tracks.compactMap { song(from: $0) })
                } catch {
                    if Self.isCancellationError(error) || Task.isCancelled { throw error }
                    lastError = error
                }
            }

            // 3. 基于「我喜欢」中的随机种子拉取相似歌曲补充
            if songs.count < limit {
                do {
                    let favs = try await favoriteSongs(limit: 20)
                    if !favs.isEmpty {
                        let day = Calendar.current.ordinality(of: .day, in: .year, for: Date()) ?? 1
                        let seed1 = favs[day % favs.count]
                        let seed2 = favs[(day * 7 + 3) % favs.count]
                        for seed in [seed1, seed2] where seed.id > 0 {
                            do {
                                let sim = try await similarSongs(songID: seed.id, limit: 10)
                                hadSuccess = true
                                appendUnique(sim)
                            } catch {
                                if Self.isCancellationError(error) || Task.isCancelled { throw error }
                                lastError = error
                            }
                            if songs.count >= limit { break }
                        }
                    }
                } catch {
                    if Self.isCancellationError(error) || Task.isCancelled { throw error }
                    lastError = error
                }
            }

            if !songs.isEmpty {
                return Array(songs.prefix(limit))
            }
        }

        // 未登录兜底：热歌/新歌/飙升 三榜混合
        let day = Calendar.current.ordinality(of: .day, in: .year, for: Date()) ?? 0
        let per = max(8, (limit + 2) / 3)
        for topid in [26, 27, 62] {
            try Task.checkCancellation()
            do {
                let list = try await topListSongs(topid: topid, limit: per)
                hadSuccess = true
                appendUnique(list)
            } catch {
                if Self.isCancellationError(error) || Task.isCancelled { throw error }
                lastError = error
            }
        }
        if songs.isEmpty && !hadSuccess, let lastError {
            throw lastError
        }
        var rng = SeededRNG(state: UInt64(day) &* 2654435761)
        songs.shuffle(using: &rng)
        return Array(songs.prefix(limit))
    }

    /// QQ 歌手热门歌曲（现行 musicu GetSingerSongList 接口，替代已下线的 fcg_v8_singer_track_cp）
    /// QQ 歌手歌曲列表（order: 1 = 按热度，0 = 按发行时间倒序）
    func artistHotSongs(mid: String?, name: String, limit: Int = 120, order: Int = 1) async throws -> [Song] {
        guard let mid, !mid.isEmpty else { return [] }
        let targetCount = max(limit, 1)
        let pageSize = min(targetCount, 50)
        var songs: [Song] = []
        var seen = Set<String>()
        var begin = 0
        let qqAuth = QQMusicAuth.shared
        let cookie = qqAuth.hasCredentials ? qqAuth.cookieHeader : ""

        while songs.count < targetCount {
            try Task.checkCancellation()
            let payload: [String: Any] = [
                "comm": ["ct": 24, "cv": 0],
                "req_1": [
                    "module": "music.musichallSong.SongListInter",
                    "method": "GetSingerSongList",
                    "param": [
                        "singerMid": mid,
                        "begin": begin,
                        "num": pageSize,
                        "order": order,
                    ],
                ],
            ]
            let json: [String: Any]
            do {
                json = try await musicu(payload, cookie: cookie, timeout: 12)
            } catch {
                if Self.isCancellationError(error) || Task.isCancelled { throw error }
                if songs.isEmpty { throw error }
                break
            }
            let topCode = Self.optionalInt(json["code"])
            guard topCode == nil || topCode == 0,
                  let req = json["req_1"] as? [String: Any],
                  Self.optionalInt(req["code"]) == 0,
                  let data = req["data"] as? [String: Any],
                  let list = data["songList"] as? [[String: Any]],
                  !list.isEmpty else {
                break
            }

            var added = 0
            for item in list {
                let raw = (item["songInfo"] as? [String: Any]) ?? (item["musicData"] as? [String: Any]) ?? item
                guard let parsed = song(from: raw), seen.insert(parsed.identityKey).inserted else { continue }
                songs.append(parsed)
                added += 1
                if songs.count >= targetCount { break }
            }

            guard added > 0 else { break }
            begin += list.count
            if list.count < pageSize { break }
        }
        return Array(songs.prefix(targetCount))
    }

    /// QQ 歌手专辑（现行 musicu GetAlbumList 接口，必要时回退 fcg_v8_singer_album）
    func artistAlbums(mid: String?, name: String, limit: Int = 30) async throws -> [Album] {
        guard let mid, !mid.isEmpty else { return [] }
        try Task.checkCancellation()
        let qqAuth = QQMusicAuth.shared
        let cookie = qqAuth.hasCredentials ? qqAuth.cookieHeader : ""
        var hadSuccess = false
        var lastError: Error?
        let payload: [String: Any] = [
            "comm": ["ct": 24, "cv": 0],
            "req_1": [
                "module": "music.musichallAlbum.AlbumListServer",
                "method": "GetAlbumList",
                "param": [
                    "singerMid": mid,
                    "begin": 0,
                    "num": max(limit, 1),
                    "order": 0,
                ],
            ],
        ]
        do {
            let json = try await musicu(payload, cookie: cookie, timeout: 12)
            let req = json["req_1"] as? [String: Any]
            if Self.optionalInt(json["code"]) == 0, Self.optionalInt(req?["code"]) == 0 {
                hadSuccess = true
            }
            if let data = req?["data"] as? [String: Any],
               let list = data["albumList"] as? [[String: Any]],
               !list.isEmpty {
                var albums: [Album] = []
                for item in list {
                    let albumName = item["albumName"] as? String ?? ""
                    guard !albumName.isEmpty else { continue }
                    let albumMid = item["albumMid"] as? String ?? (item["albumMID"] as? String ?? "")
                    let pmid = item["pmid"] as? String ?? ""
                    let coverMid = !pmid.isEmpty ? pmid : (albumMid.isEmpty ? nil : albumMid)
                    let trackCount = Self.optionalInt(item["totalNum"])
                    let pubDate = (item["publishDate"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    albums.append(Album(
                        id: albumMid.isEmpty ? "qq-album-\(albumName)" : albumMid,
                        name: albumName,
                        artistName: (item["singerName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? name,
                        coverURL: Self.photoURL(coverMid),
                        source: .qq,
                        trackCount: (trackCount ?? 0) > 0 ? trackCount : nil,
                        publishDate: pubDate
                    ))
                }
                if !albums.isEmpty { return albums }
            }
        } catch {
            if Self.isCancellationError(error) || Task.isCancelled { throw error }
            lastError = error
        }

        try Task.checkCancellation()
        guard let url = Self.buildURL(
            "https://c.y.qq.com/v8/fcg-bin/fcg_v8_singer_album.fcg",
            queryItems: [
                ("singer_mid", mid), ("order", "time"), ("begin", "0"),
                ("num", String(limit)), ("format", "json"),
            ]
        ) else {
            if !hadSuccess, let lastError { throw lastError }
            return []
        }
        let json: [String: Any]
        do {
            json = try await get(url)
            hadSuccess = true
        } catch {
            if Self.isCancellationError(error) || Task.isCancelled { throw error }
            if !hadSuccess { throw lastError ?? error }
            return []
        }
        let data = json["data"] as? [String: Any] ?? [:]
        let list = data["list"] as? [[String: Any]] ?? []
        var albums: [Album] = []
        for item in list {
            let albumName = item["albumName"] as? String ?? ""
            guard !albumName.isEmpty else { continue }
            let albumMid = item["albumMID"] as? String ?? ""
            let pubDate = (item["pubTime"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            albums.append(Album(
                id: albumMid.isEmpty ? "qq-album-\(albumName)" : albumMid,
                name: albumName,
                artistName: name,
                coverURL: Self.normalizedQQImageURL(item["pic"]) ?? Self.photoURL(albumMid.isEmpty ? nil : albumMid),
                source: .qq,
                trackCount: Self.optionalInt(item["songnum"]),
                publishDate: pubDate
            ))
        }
        return albums
    }

    /// QQ 专辑完整曲目列表（官方 musicu `GetAlbumSongList` 接口，按专辑曲目顺序返回）
    func albumSongs(albumMid: String, limit: Int = 100) async throws -> [Song] {
        let trimmed = albumMid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let payload: [String: Any] = [
            "comm": ["ct": 24, "cv": 0],
            "req": [
                "module": "music.musichallAlbum.AlbumSongList",
                "method": "GetAlbumSongList",
                "param": [
                    "albumMid": trimmed,
                    "begin": 0,
                    "num": max(1, min(limit, 200)),
                    "order": 2,
                ],
            ],
        ]
        let json = try await musicu(payload, cookie: QQMusicAuth.shared.cookieHeader)
        let topCode = Self.optionalInt(json["code"])
        guard topCode == nil || topCode == 0,
              let req = json["req"] as? [String: Any],
              Self.optionalInt(req["code"]) == 0,
              let data = req["data"] as? [String: Any],
              let list = data["songList"] as? [[String: Any]] else {
            return []
        }
        var seen = Set<String>()
        var result: [Song] = []
        for entry in list {
            let songDict = (entry["songInfo"] as? [String: Any]) ?? entry
            if let parsed = song(from: songDict), seen.insert(parsed.identityKey).inserted {
                result.append(parsed)
            }
        }
        return result
    }

    /// 根据歌曲补查真实所属专辑（当本地缓存歌曲缺少 `qqAlbumMid` 或专辑名时调用）
    func resolveAlbum(for song: Song) async -> Album? {
        if let mid = song.qqAlbumMid, !mid.isEmpty {
            let name = song.album.trimmingCharacters(in: .whitespacesAndNewlines)
            return Album(
                id: mid,
                name: name.isEmpty ? song.name : name,
                artistName: song.artists,
                coverURL: song.coverURL ?? Self.photoURL(mid),
                source: .qq
            )
        }
        if let songmid = song.qqMid, !songmid.isEmpty {
            let qqAuth = QQMusicAuth.shared
            let payload: [String: Any] = [
                "comm": ["ct": 24, "cv": 0, "uin": qqAuth.hasCredentials ? qqAuth.uin : "0"],
                "songinfo": [
                    "module": "music.pf_song_detail_svr",
                    "method": "get_song_detail_yqq",
                    "param": ["song_mid": songmid],
                ],
            ]
            do {
                let json = try await musicu(payload, cookie: qqAuth.hasCredentials ? qqAuth.cookieHeader : "")
                if let block = json["songinfo"] as? [String: Any],
                   let data = block["data"] as? [String: Any],
                   let track = data["track_info"] as? [String: Any],
                   let albumDict = track["album"] as? [String: Any] {
                    let albumMid = (albumDict["mid"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let albumPmid = (albumDict["pmid"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let albumName = Self.stripHighlightTags(albumDict["name"] as? String ?? song.album)
                    if !albumMid.isEmpty {
                        return Album(
                            id: albumMid,
                            name: albumName.isEmpty ? song.name : albumName,
                            artistName: song.artists,
                            coverURL: Self.photoURL(albumPmid.isEmpty ? albumMid : albumPmid) ?? song.coverURL,
                            source: .qq
                        )
                    }
                }
            } catch {
                if Self.isCancellationError(error) || Task.isCancelled { return nil }
            }
        }
        let fallbackName = song.album.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fallbackName.isEmpty else { return nil }
        return Album(
            id: "qq-album-name-\(fallbackName)",
            name: fallbackName,
            artistName: song.artists,
            coverURL: song.coverURL,
            source: .qq
        )
    }
}

private struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}
