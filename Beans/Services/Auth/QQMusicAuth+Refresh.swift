import Foundation

extension QQMusicAuth {
    // MARK: - 会员状态

    /// 拉取 QQ 音乐会员标识（逆向自 musicu.fcg music.member.getVipInfo，仅供学习交流）。
    /// 携带登录 Cookie 请求，接口字段各家实现略有差异，这里做递归宽松解析：
    /// - 命中 svip 相关字段且数值 > 0 -> SVIP
    /// - 命中 vipType / vip_type 且数值 > 0 -> VIP
    /// - 请求失败或字段缺失 -> nil（不阻塞登录，也不弹错误）
    @MainActor
    func fetchVIPStatus() async {
        let capturedGen = currentAuthGeneration
        let currentUin = uin
        guard hasCredentials, !currentUin.isEmpty, currentUin != "0" else {
            if vipBadge != nil {
                vipBadge = nil
                defaults.removeObject(forKey: vipKey)
            }
            return
        }
        do {
            let payload: [String: Any] = [
                "comm": ["ct": 24, "cv": 0, "uin": currentUin],
                "req_0": [
                    "module": "music.member.getVipInfo",
                    "method": "get_vip_info",
                    "param": ["uin": currentUin]
                ]
            ]
            let json = try await musicu(payload)
            guard currentAuthGeneration == capturedGen, hasCredentials else { return }
            let req0 = json["req_0"] as? [String: Any]
            let reqCode = QQMusicAPI.optionalInt(req0?["code"])
            guard reqCode == 0, req0?["data"] is [String: Any] else { return }
            let badge = Self.parseVIPBadge(json)
            if badge != vipBadge {
                vipBadge = badge
                if let badge, !badge.isEmpty {
                    defaults.set(badge, forKey: vipKey)
                } else {
                    defaults.removeObject(forKey: vipKey)
                }
            }
        } catch {
            // 尽力而为：接口波动不影响登录与播放
        }
    }

    /// 解析 `music.member.getVipInfo` 响应中的会员标识（限定在 data 子树内精准匹配字段，兼容 Int / Bool / 数字字符串）
    static func parseVIPBadge(_ json: [String: Any]) -> String? {
        let root: Any = (json["req_0"] as? [String: Any])?["data"]
            ?? json["data"]
            ?? json

        func parsePositiveInt(_ value: Any) -> Int? {
            if let n = value as? Int { return n }
            if let n = value as? NSNumber {
                if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? 1 : 0 }
                return n.intValue
            }
            if let s = value as? String {
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if trimmed == "true" { return 1 }
                if trimmed == "false" { return 0 }
                return Int(trimmed)
            }
            return nil
        }

        let svipKeys = Set(["is_svip", "issvip", "svip", "svip_flag", "svipflag", "super_vip", "supervip"])
        let vipTypeKeys = Set(["viptype", "vip_type"])
        let vipFlagKeys = Set(["is_vip", "isvip", "vip"])

        var vipType = 0
        var vipFlag = false
        var svipFlag = false

        func walk(_ value: Any, depth: Int) {
            guard depth <= 3 else { return }
            if let dict = value as? [String: Any] {
                for (key, v) in dict {
                    let lower = key.lowercased()
                    if svipKeys.contains(lower) {
                        if let n = parsePositiveInt(v), n > 0 { svipFlag = true }
                    } else if vipTypeKeys.contains(lower) {
                        if let n = parsePositiveInt(v), n > 0 { vipType = max(vipType, n) }
                    } else if vipFlagKeys.contains(lower) {
                        if let n = parsePositiveInt(v), n > 0 { vipFlag = true }
                    }
                    walk(v, depth: depth + 1)
                }
            } else if let arr = value as? [Any] {
                for item in arr {
                    walk(item, depth: depth + 1)
                }
            }
        }
        walk(root, depth: 0)
        if svipFlag || vipType >= 11 { return "SVIP" }
        if vipType > 0 || vipFlag { return "VIP" }
        return nil
    }

    func profileHomepageURL(uin: String) -> URL? {
        var components = URLComponents(string: "https://c.y.qq.com/rsc/fcgi-bin/fcg_get_profile_homepage.fcg")
        components?.queryItems = [
            URLQueryItem(name: "cid", value: "205360838"),
            URLQueryItem(name: "userid", value: uin),
            URLQueryItem(name: "reqfrom", value: "1"),
            URLQueryItem(name: "g_tk", value: String(gtk)),
            URLQueryItem(name: "loginUin", value: uin),
            URLQueryItem(name: "hostUin", value: "0"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "inCharset", value: "utf8"),
            URLQueryItem(name: "outCharset", value: "utf-8"),
            URLQueryItem(name: "notice", value: "0"),
            URLQueryItem(name: "platform", value: "yqq.json"),
            URLQueryItem(name: "needNewCode", value: "0"),
        ]
        return components?.url
    }

    /// 拉取 QQ 音乐真实昵称（fcg_get_profile_homepage；扫码/网页/Cookie 登录后调用，失败静默保留旧昵称）
    @MainActor
    func fetchProfile() async {
        let capturedGen = currentAuthGeneration
        let currentUin = uin
        guard hasCredentials, !currentUin.isEmpty, currentUin != "0" else { return }
        do {
            guard let url = profileHomepageURL(uin: currentUin) else { return }
            var request = URLRequest(url: url)
            request.setValue(Self.ua, forHTTPHeaderField: "User-Agent")
            request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            let (data, response) = try await session.data(for: request)
            guard currentAuthGeneration == capturedGen, hasCredentials else { return }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            let code = QQMusicAPI.optionalInt(obj["code"]) ?? -1
            // code 1000 = 资料接口不可用（Mineradio 排障记录），不视为未登录，改用 Cookie 兜底
            guard code == 0 || code == 1000 else { return }
            if let nick = Self.extractNickname(obj), !nick.isEmpty, nick != nickname {
                nickname = nick
                defaults.set(nick, forKey: nickKey)
                return
            }
            // 资料接口拿不到昵称时，用 ptlogin 下发的 ptnick_* Cookie 兜底
            let snap = cookiesSnapshot
            if let key = snap.keys.first(where: { $0.hasPrefix("ptnick") }),
               let raw = snap[key], !raw.isEmpty {
                let nick = raw.removingPercentEncoding ?? raw
                if nick != nickname {
                    nickname = nick
                    defaults.set(nick, forKey: nickKey)
                }
            }
        } catch {
            // 尽力而为：接口波动不影响登录
        }
    }

    /// 从个人主页响应中提取昵称（data.mymusic.info.nick 优先，其次递归找 nick/nickname）
    static func extractNickname(_ json: [String: Any]) -> String? {
        if let data = json["data"] as? [String: Any],
           let mymusic = data["mymusic"] as? [String: Any],
           let info = mymusic["info"] as? [String: Any],
           let nick = info["nick"] as? String, !nick.isEmpty {
            return nick
        }
        var found: String?
        func walk(_ value: Any) {
            if found != nil { return }
            if let dict = value as? [String: Any] {
                if let nick = dict["nick"] as? String, !nick.isEmpty, !nick.contains("QQ音乐用户") { found = nick; return }
                if let nick = dict["nickname"] as? String, !nick.isEmpty, !nick.contains("QQ音乐用户") { found = nick; return }
                for (_, v) in dict { walk(v) }
            } else if let arr = value as? [Any] {
                for v in arr { walk(v) }
            }
        }
        walk(json)
        return found
    }

    struct AccountDetailInfo {
        var uin: String
        var nickname: String
        var avatarURL: String?
        var vipBadge: String?
        var vipLevel: Int?
        var vipExpireText: String?
        var loginMethod: String
        var hasAutoRefresh: Bool
        var lastRefreshedAt: Date?
        var tokenExpiresAt: Date?
        var likedSongsCount: Int?
        var createdPlaylistsCount: Int?
        var followingCount: Int?
        var followersCount: Int?
    }

    /// 拉取已登录账号的详细资料（头像、会员详情、主页计数、本地续期状态），任何子接口失败均静默降级。
    @MainActor
    func fetchAccountDetail() async -> AccountDetailInfo {
        let meta = loadRefreshMetaFromKeychain()
        let snap = cookiesSnapshot
        let loginMethod: String = {
            if let type = meta?.loginType {
                switch type {
                case 1: return "微信登录"
                case 2: return "QQ 登录"
                case 3: return "手机号登录"
                default: break
                }
            }
            if !(snap["wxuin"] ?? "").isEmpty || !(snap["wxopenid"] ?? "").isEmpty {
                return "微信登录"
            }
            return "Cookie 登录"
        }()

        let hasAutoRefresh = meta.map { !$0.refreshToken.isEmpty || !$0.refreshKey.isEmpty } ?? false
        let lastRefreshedAt = meta.flatMap { $0.lastRefreshedAt > 0 ? Date(timeIntervalSince1970: $0.lastRefreshedAt) : nil }
        let tokenExpiresAt: Date? = meta.flatMap { m in
            if m.musickeyCreateTime > 0, m.keyExpiresIn > 0 {
                return Date(timeIntervalSince1970: TimeInterval(m.musickeyCreateTime + m.keyExpiresIn))
            }
            if m.expiredAt > 0 {
                return Date(timeIntervalSince1970: TimeInterval(m.expiredAt))
            }
            return nil
        }

        var detail = AccountDetailInfo(
            uin: uin,
            nickname: nickname,
            avatarURL: nil,
            vipBadge: vipBadge,
            vipLevel: nil,
            vipExpireText: nil,
            loginMethod: loginMethod,
            hasAutoRefresh: hasAutoRefresh,
            lastRefreshedAt: lastRefreshedAt,
            tokenExpiresAt: tokenExpiresAt,
            likedSongsCount: nil,
            createdPlaylistsCount: nil,
            followingCount: nil,
            followersCount: nil
        )

        let capturedGen = currentAuthGeneration
        let currentUin = uin
        guard isLoggedIn, !currentUin.isEmpty, currentUin != "0" else { return detail }

        async let vipTask: [String: Any]? = {
            let payload: [String: Any] = [
                "comm": ["ct": 24, "cv": 0, "uin": currentUin],
                "req_0": [
                    "module": "music.member.getVipInfo",
                    "method": "get_vip_info",
                    "param": ["uin": currentUin]
                ]
            ]
            do {
                return try await self.musicu(payload)
            } catch {
                if QQMusicAPI.isCancellationError(error) || Task.isCancelled { return nil }
                return nil
            }
        }()

        let profileURL = profileHomepageURL(uin: currentUin)
        let currentCookieHeader = cookieHeader
        async let profileTask: [String: Any]? = {
            guard let url = profileURL else { return nil }
            var request = URLRequest(url: url)
            request.setValue(Self.ua, forHTTPHeaderField: "User-Agent")
            request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
            request.setValue(currentCookieHeader, forHTTPHeaderField: "Cookie")
            do {
                let (data, response) = try await self.session.data(for: request)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
                return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            } catch {
                if QQMusicAPI.isCancellationError(error) || Task.isCancelled { return nil }
                return nil
            }
        }()

        let vipJSON = await vipTask
        let profileJSON = await profileTask
        guard !Task.isCancelled, currentAuthGeneration == capturedGen, hasCredentials else { return detail }

        if let vipJSON {
            if let badge = Self.parseVIPBadge(vipJSON) {
                detail.vipBadge = badge
                if badge != vipBadge {
                    vipBadge = badge
                    defaults.set(badge, forKey: vipKey)
                }
            }
            let vipInfo = Self.extractVIPDetailFields(vipJSON)
            detail.vipLevel = vipInfo.level
            detail.vipExpireText = vipInfo.expireText
        }

        if let profileJSON {
            let code = QQMusicAPI.optionalInt(profileJSON["code"]) ?? -1
            if code == 0 || code == 1000 {
                if let nick = Self.extractNickname(profileJSON), !nick.isEmpty {
                    detail.nickname = nick
                    if nick != nickname {
                        nickname = nick
                        defaults.set(nick, forKey: nickKey)
                    }
                }
                let parsed = Self.extractProfileHomepageFields(profileJSON)
                detail.avatarURL = parsed.avatarURL
                detail.likedSongsCount = parsed.likedSongs
                detail.createdPlaylistsCount = parsed.createdPlaylists
                detail.followingCount = parsed.following
                detail.followersCount = parsed.followers
            }
        }

        return detail
    }

    static func extractVIPDetailFields(_ json: [String: Any]) -> (level: Int?, expireText: String?) {
        let root: Any = (json["req_0"] as? [String: Any])?["data"]
            ?? json["data"]
            ?? json
        var bestLevel: Int?
        var expireText: String?

        func walk(_ value: Any, depth: Int) {
            guard depth <= 3 else { return }
            if let dict = value as? [String: Any] {
                for (k, v) in dict {
                    let lower = k.lowercased()
                    if lower == "viplevel" || lower == "vip_level" || lower == "svip_level" || lower == "sviplevel" {
                        if let n = QQMusicAPI.optionalInt(v), n > 0 { bestLevel = max(bestLevel ?? 0, n) }
                    } else if expireText == nil,
                              lower == "svip_endtime" || lower == "vip_endtime" || lower == "due_date" || lower == "endtime" {
                        if let s = v as? String, !s.isEmpty, s != "0", !s.hasPrefix("1970") {
                            expireText = s
                        }
                    }
                    walk(v, depth: depth + 1)
                }
            } else if let arr = value as? [Any] {
                for item in arr { walk(item, depth: depth + 1) }
            }
        }
        walk(root, depth: 0)
        return (bestLevel, expireText)
    }

    static func extractProfileHomepageFields(_ json: [String: Any]) -> (avatarURL: String?, likedSongs: Int?, createdPlaylists: Int?, following: Int?, followers: Int?) {
        guard let data = json["data"] as? [String: Any] else {
            return (nil, nil, nil, nil, nil)
        }
        let creator = data["creator"] as? [String: Any]
        let mymusic = data["mymusic"] as? [String: Any]
        let myInfo = mymusic?["info"] as? [String: Any]

        let rawAvatar = (creator?["headpic"] as? String)
            ?? (myInfo?["headpic"] as? String)
            ?? (creator?["headurl"] as? String)
        let avatarURL: String? = rawAvatar.flatMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return trimmed.lowercased().hasPrefix("http://") ? "https://" + trimmed.dropFirst(7) : trimmed
        }

        let nums = creator?["nums"] as? [String: Any]
        let following = QQMusicAPI.optionalInt(nums?["follownum"]) ?? QQMusicAPI.optionalInt(nums?["follow_num"])
        let followers = QQMusicAPI.optionalInt(nums?["fansnum"]) ?? QQMusicAPI.optionalInt(nums?["fans_num"])

        var likedSongs: Int?
        var createdPlaylists: Int?
        if let list = data["mymusic"] as? [[String: Any]] {
            if let first = list.first, let n = QQMusicAPI.optionalInt(first["num0"]) { likedSongs = n }
            if list.count > 1, let n = QQMusicAPI.optionalInt(list[1]["num0"]) { createdPlaylists = n }
        } else if let myDict = mymusic {
            if let n = QQMusicAPI.optionalInt(myDict["num0"]) { likedSongs = n }
            if let n = QQMusicAPI.optionalInt(myDict["num1"]) { createdPlaylists = n }
        }

        return (avatarURL, likedSongs, createdPlaylists, following, followers)
    }

    /// musicu.fcg 统一 POST（携带当前登录 Cookie）
    func musicu(_ payload: [String: Any]) async throws -> [String: Any] {
        guard let body = try? JSONSerialization.data(withJSONObject: payload),
              let url = URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg") else {
            throw BeansAPIError.unknown("请求参数错误")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.ua, forHTTPHeaderField: "User-Agent")
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        request.httpBody = body
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BeansAPIError.network
        }
        return obj
    }
}
