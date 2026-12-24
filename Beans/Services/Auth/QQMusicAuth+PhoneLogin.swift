import Foundation

extension QQMusicAuth {
    // MARK: - 手机号 + 短信验证码登录（Android 平台协议）

    enum PhoneAuthSendResult {
        case sent
        case captcha(URL)
        case frequencyLimit
        case failure(String)
    }

    static func isTrustedCaptchaURL(_ url: URL, allowBlank: Bool = false) -> Bool {
        if allowBlank && url.absoluteString == "about:blank" {
            return true
        }
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return false
        }
        let allowedDomains = ["qq.com", "tencent.com", "gtimg.cn", "qcloud.com"]
        return allowedDomains.contains { host == $0 || host.hasSuffix(".\($0)") }
    }

    private static func safeInt64(_ value: Any?, fallback: Int64 = 0) -> Int64 {
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return fallback }
            return n.int64Value
        }
        if let n = value as? Int64 { return n }
        if let n = value as? Int { return Int64(n) }
        if let s = value as? String, let n = Int64(s.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return n
        }
        return fallback
    }

    private static func safeString(_ value: Any?, fallback: String = "") -> String {
        if let s = value as? String { return s }
        if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            return n.stringValue
        }
        return fallback
    }

    func sendPhoneAuthCode(phone: String, countryCode: Int = 86) async -> PhoneAuthSendResult {
        let digits = phone.filter(\.isNumber)
        guard !digits.isEmpty else { return .failure("请输入有效的手机号") }
        let payload: [String: Any] = [
            "comm": QQMusicAPI.androidCommFields(
                qqAuth: self,
                includeLogin: false,
                extras: ["tmeLoginMethod": 3]
            ),
            "req_0": [
                "module": "music.login.LoginServer",
                "method": "SendPhoneAuthCode",
                "param": [
                    "tmeAppid": "qqmusic",
                    "areaCode": "\(countryCode)",
                    "phoneNo": digits,
                ],
            ],
        ]
        do {
            let json = try await androidMusicu(payload)
            guard let req = json["req_0"] as? [String: Any] else {
                return .failure("发送验证码失败：响应异常")
            }
            let code = QQMusicAPI.optionalInt(req["code"]) ?? -1
            let data = req["data"] as? [String: Any] ?? [:]
            switch code {
            case 0:
                return .sent
            case 20276:
                if let urlStr = data["securityURL"] as? String,
                   let url = URL(string: urlStr) {
                    if Self.isTrustedCaptchaURL(url) {
                        return .captcha(url)
                    }
                    BeansLogger.shared.log("QQ 登录验证码 securityURL 校验失败（非可信 HTTPS 域名）", level: .warn)
                    return .failure("触发安全验证，但验证地址不可信")
                }
                return .failure("触发安全验证，但未返回验证地址")
            case 100001:
                return .frequencyLimit
            default:
                let msg = (data["msg"] as? String) ?? (req["msg"] as? String) ?? "发送失败（错误码 \(code)）"
                return .failure(msg)
            }
        } catch {
            return .failure("发送验证码失败：\(error.localizedDescription)")
        }
    }

    func loginWithPhoneAuthCode(phone: String, code: String) async throws {
        let digits = phone.filter(\.isNumber)
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !digits.isEmpty, !trimmedCode.isEmpty else {
            throw BeansAPIError.unknown("请输入手机号和验证码")
        }
        // 登录前建立/复用当日匿名设备会话，让服务端能把本次登录归并到同一台设备。
        _ = await QQMusicAPI.shared.ensureAndroidSession()
        let payload: [String: Any] = [
            "comm": QQMusicAPI.androidCommFields(
                qqAuth: self,
                includeLogin: false,
                extras: ["tmeLoginMethod": 3, "tmeLoginType": 0]
            ),
            "req_0": [
                "module": "music.login.LoginServer",
                "method": "Login",
                "param": [
                    "phoneNo": digits,
                    "code": trimmedCode,
                    "loginMode": 1,
                ],
            ],
        ]
        let json = try await androidMusicu(payload)
        guard let req = json["req_0"] as? [String: Any] else {
            throw BeansAPIError.unknown("登录接口响应异常")
        }
        let reqCode = QQMusicAPI.optionalInt(req["code"]) ?? -1
        let data = req["data"] as? [String: Any] ?? [:]
        guard reqCode == 0, let musickey = data["musickey"] as? String, !musickey.isEmpty else {
            switch reqCode {
            case 20279:
                throw BeansAPIError.unknown("登录设备数量超限，请先清理其他设备")
            case 20277, 20278, 20450:
                throw BeansAPIError.unknown("账号受限，请尝试扫码或网页登录")
            case 104604:
                throw BeansAPIError.unknown("操作过于频繁，请稍后再试")
            default:
                let msg = (data["msg"] as? String) ?? (req["msg"] as? String) ?? "验证码错误或已失效（\(reqCode)）"
                throw BeansAPIError.unknown(msg)
            }
        }

        func str(_ key: String) -> String {
            Self.safeString(data[key])
        }
        func int64Val(_ key: String) -> Int64 {
            Self.safeInt64(data[key])
        }

        let openid = str("openid")
        let strMusicID = str("str_musicid").isEmpty ? str("musicid") : str("str_musicid")
        let musicID = Int(int64Val("musicid"))
        let parsedLoginType = Int(int64Val("loginType"))
        let loginType = parsedLoginType != 0
            ? parsedLoginType
            : ((!openid.isEmpty || strMusicID.count >= 15) ? 1 : 2)

        var cookies: [String: String] = [
            "musickey": musickey,
            "qm_keyst": musickey,
            "qqmusic_key": musickey,
        ]
        if !strMusicID.isEmpty {
            if loginType == 1 || strMusicID.count >= 15 {
                cookies["wxuin"] = strMusicID
            } else {
                cookies["uin"] = strMusicID
            }
        }
        if !openid.isEmpty {
            cookies["wxopenid"] = openid
        }
        let euin = str("encryptUin")
        if !euin.isEmpty {
            cookies["euin"] = euin
        }
        let nick = str("nick")
        if !nick.isEmpty {
            cookies["nick"] = nick
        }

        let meta = RefreshCredentialMeta(
            loginType: loginType,
            openid: openid,
            unionid: str("unionid"),
            accessToken: str("access_token"),
            refreshToken: str("refresh_token"),
            refreshKey: str("refresh_key"),
            strMusicID: strMusicID,
            musicID: musicID,
            musickey: musickey,
            expiredAt: int64Val("expired_at"),
            musickeyCreateTime: int64Val("musickeyCreateTime"),
            keyExpiresIn: int64Val("keyExpiresIn"),
            lastRefreshedAt: Date().timeIntervalSince1970
        )
        importCookies(cookies, nickname: nick.isEmpty ? nil : nick, refreshMeta: meta)
        // 与 authcode_login.py 一致，登录后顺手刷新一次凭证以确保长期有效（失败可忽略）
        _ = await refreshTokenIfNeeded(force: true)
    }

    func androidMusicu(_ payload: [String: Any]) async throws -> [String: Any] {
        guard let body = try? JSONSerialization.data(withJSONObject: payload),
              let url = URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg") else {
            throw BeansAPIError.unknown("请求参数错误")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("QQMusic 20090008(android 13)", forHTTPHeaderField: "User-Agent")
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        request.httpBody = body
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw BeansAPIError.httpStatus(http.statusCode, "")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BeansAPIError.unknown("响应解析失败")
        }
        return obj
    }

    /// 网页登录（WKWebView 读取）或手动粘贴 Cookie / cred.json 导入登录态
    func importCookies(_ dict: [String: String], nickname: String?, refreshMeta: RefreshCredentialMeta? = nil) {
        guard !dict.isEmpty else { return }
        let previousCanonicalID = cacheAccountID
        let previousRawID = rawUin
        let previousPlaylistID = playlistUin
        let hadPrevious = hasCredentials
        let newEuin = (dict["euin"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedNickname = nickname ?? Self.fallbackNickname(dict)
        let (inflightRefresh, importGeneration): (Task<Bool, Never>?, UInt64) = keychainLock.withLock {
            let result: (Task<Bool, Never>?, UInt64) = stateLock.withLock {
                authGeneration &+= 1
                let existing = refreshInFlightTask
                refreshInFlightTask = nil
                refreshInFlightID = nil
                lastRefreshFailedAt = 0
                _cookies = dict
                _encryptUin = newEuin
                if newEuin.isEmpty {
                    defaults.removeObject(forKey: euinKey)
                } else {
                    defaults.set(newEuin, forKey: euinKey)
                }
                defaults.removeObject(forKey: vipKey)
                defaults.set(resolvedNickname, forKey: nickKey)
                return (existing, authGeneration)
            }
            if !persistCookies(dict) {
                BeansLogger.shared.log("导入 QQ 登录态时 Keychain 持久化失败，本次登录可能无法在重启后保留", level: .error)
            }
            if let refreshMeta {
                if !saveRefreshMetaToKeychain(refreshMeta) {
                    BeansLogger.shared.log("导入 QQ 登录态时刷新元数据写入 Keychain 失败，自动续期可能不可用", level: .error)
                }
            } else {
                // 切号导入无自动续期凭据的 Cookie 时，必须清除旧账号的续期元数据，防止前台静默覆盖新账号。
                deleteRefreshMetaFromKeychain()
            }
            return result
        }
        inflightRefresh?.cancel()

        let newCanonicalID = cacheAccountID
        let accountChanged = hadPrevious
            && !previousCanonicalID.isEmpty
            && previousCanonicalID != "0"
            && previousCanonicalID != newCanonicalID
        if accountChanged {
            AccountLifecycleCoordinator.shared.resetBackgroundCaches(
                previousAccountIDs: Set([previousCanonicalID, previousRawID, previousPlaylistID])
            )
            clearSharedHTTPCookies()
        }

        updatePublishedState {
            guard self.currentAuthGeneration == importGeneration else { return }
            if accountChanged {
                MainActor.assumeIsolated {
                    AccountLifecycleCoordinator.shared.resetMainActorState()
                }
            }
            self.isLoggedIn = true
            self.nickname = resolvedNickname
            self.vipBadge = nil
            NotificationCenter.default.post(name: .beansQQLoginDidUpdate, object: nil)
        }
        // 登录成功后异步刷新会员标识与真实昵称（失败静默降级）
        Task { await self.fetchVIPStatus() }
        Task { await self.fetchProfile() }
    }

    /// 从 `cred.json` 解析自动续期元数据（refresh_key / refresh_token / openid 等）
    static func parseRefreshMeta(_ raw: String) -> RefreshCredentialMeta? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"),
              let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        func str(_ key: String) -> String {
            Self.safeString(obj[key])
        }
        func int64Val(_ key: String) -> Int64 {
            Self.safeInt64(obj[key])
        }
        let refreshToken = str("refresh_token")
        let refreshKey = str("refresh_key")
        let musickey = str("musickey").isEmpty ? str("qm_keyst") : str("musickey")
        guard !refreshToken.isEmpty || !refreshKey.isEmpty, !musickey.isEmpty else {
            return nil
        }
        let openid = str("openid").isEmpty ? str("wxopenid") : str("openid")
        let strMusicID = str("str_musicid").isEmpty ? str("musicid") : str("str_musicid")
        let musicID = Int(int64Val("musicid"))
        let loginType = Int(int64Val("loginType")) != 0
            ? Int(int64Val("loginType"))
            : ((!openid.isEmpty || strMusicID.count >= 15) ? 1 : 2)
        return RefreshCredentialMeta(
            loginType: loginType,
            openid: openid,
            unionid: str("unionid"),
            accessToken: str("access_token"),
            refreshToken: refreshToken,
            refreshKey: refreshKey,
            strMusicID: strMusicID,
            musicID: musicID,
            musickey: musickey,
            expiredAt: int64Val("expired_at"),
            musickeyCreateTime: int64Val("musickeyCreateTime"),
            keyExpiresIn: int64Val("keyExpiresIn"),
            lastRefreshedAt: Date().timeIntervalSince1970
        )
    }

    /// 自动静默续期 QQ / 微信登录态（基于 `music.login.LoginServer.Login`）
    @discardableResult
    func refreshTokenIfNeeded(force: Bool = false) async -> Bool {
        let now = Date().timeIntervalSince1970
        let precheck: (existing: Task<Bool, Never>?, hasCookies: Bool, generation: UInt64, coolingDown: Bool) = stateLock.withLock {
            let cooling = !force && lastRefreshFailedAt > 0 && (now - lastRefreshFailedAt) < 900
            return (refreshInFlightTask, !_cookies.isEmpty, authGeneration, cooling)
        }
        if let existing = precheck.existing {
            return await existing.value
        }
        if precheck.coolingDown {
            return false
        }

        guard precheck.hasCookies, let meta = loadRefreshMetaFromKeychain() else {
            return false
        }
        guard force || meta.shouldRefreshNow else {
            return true
        }

        let capturedGeneration = precheck.generation
        let taskID = UUID()
        enum InstallResult {
            case existing(Task<Bool, Never>)
            case installed(Task<Bool, Never>)
            case stale
        }
        let installResult: InstallResult = stateLock.withLock {
            if let existing = refreshInFlightTask {
                return .existing(existing)
            }
            guard authGeneration == capturedGeneration, !_cookies.isEmpty else {
                return .stale
            }
            let created = Task<Bool, Never> {
                await self.performTokenRefresh(with: meta, expectedGeneration: capturedGeneration)
            }
            refreshInFlightTask = created
            refreshInFlightID = taskID
            return .installed(created)
        }
        switch installResult {
        case .stale:
            return false
        case .existing(let existingTask):
            return await existingTask.value
        case .installed(let task):
            let result = await task.value
            stateLock.withLock {
                if refreshInFlightID == taskID {
                    refreshInFlightTask = nil
                    refreshInFlightID = nil
                }
            }
            return result
        }
    }

    func performTokenRefresh(with meta: RefreshCredentialMeta, expectedGeneration: UInt64) async -> Bool {
        guard !Task.isCancelled, currentAuthGeneration == expectedGeneration else {
            return false
        }
        var param: [String: Any] = [
            "openid": meta.openid,
            "refresh_token": meta.refreshToken,
            "musickey": meta.musickey,
            "refresh_key": meta.refreshKey,
            "loginMode": 2,
        ]
        if meta.loginType == 1 {
            param["str_musicid"] = meta.strMusicID.isEmpty ? uin : meta.strMusicID
            param["unionid"] = meta.unionid
        } else {
            param["access_token"] = meta.accessToken
            param["expired_in"] = meta.expiredAt
            param["musicid"] = meta.musicID > 0 ? meta.musicID : (Int(uin) ?? 0)
        }
        // 续期前同样确保设备会话可用，保持与登录一致的设备身份。
        _ = await QQMusicAPI.shared.ensureAndroidSession()
        guard !Task.isCancelled, currentAuthGeneration == expectedGeneration else {
            return false
        }
        let payload: [String: Any] = [
            "comm": QQMusicAPI.androidCommFields(
                qqAuth: self,
                includeLogin: false,
                extras: ["tmeLoginType": meta.loginType]
            ),
            "req_0": [
                "module": "music.login.LoginServer",
                "method": "Login",
                "param": param,
            ],
        ]
        do {
            let json = try await androidMusicu(payload)
            guard !Task.isCancelled, currentAuthGeneration == expectedGeneration else {
                return false
            }
            let req = json["req_0"] as? [String: Any]
            let reqCode = QQMusicAPI.optionalInt(req?["code"]) ?? -1
            guard let req,
                  reqCode == 0,
                  let data = req["data"] as? [String: Any],
                  let newKey = data["musickey"] as? String,
                  !newKey.isEmpty else {
                let definitiveInvalid = QQMusicAPI.isDefinitiveAuthError(code: reqCode)
                    || reqCode == 20277 || reqCode == 20278 || reqCode == 20450
                if definitiveInvalid {
                    keychainLock.withLock {
                        let matches = stateLock.withLock { () -> Bool in
                            guard authGeneration == expectedGeneration else { return false }
                            lastRefreshFailedAt = Date().timeIntervalSince1970
                            return true
                        }
                        if matches {
                            deleteRefreshMetaFromKeychain()
                        }
                    }
                    BeansLogger.shared.log("QQ 登录态续期凭证已彻底失效（code=\(reqCode)），已移除失效续期元数据避免重复请求", level: .warn)
                } else {
                    stateLock.withLock {
                        if authGeneration == expectedGeneration {
                            lastRefreshFailedAt = Date().timeIntervalSince1970
                        }
                    }
                    BeansLogger.shared.log("QQ 登录态续期未返回有效凭证（code=\(reqCode)），进入 15 分钟退避冷却", level: .warn)
                }
                return false
            }

            func str(_ key: String, fallback: String) -> String {
                if let s = data[key] as? String, !s.isEmpty { return s }
                if let n = data[key] as? NSNumber,
                   CFGetTypeID(n) != CFBooleanGetTypeID(),
                   n.int64Value > 0 {
                    return n.stringValue
                }
                return fallback
            }
            func int64Val(_ key: String, fallback: Int64) -> Int64 {
                Self.safeInt64(data[key], fallback: fallback)
            }

            let newOpenID = str("openid", fallback: meta.openid)
            let newStrMusicID = str("str_musicid", fallback: meta.strMusicID)
            let newRefreshToken = str("refresh_token", fallback: meta.refreshToken)
            let newRefreshKey = str("refresh_key", fallback: meta.refreshKey)
            let newAccessToken = str("access_token", fallback: meta.accessToken)
            let newUnionID = str("unionid", fallback: meta.unionid)
            let newMusicID = Int(int64Val("musicid", fallback: Int64(meta.musicID)))

            let updatedMeta = RefreshCredentialMeta(
                loginType: meta.loginType,
                openid: newOpenID,
                unionid: newUnionID,
                accessToken: newAccessToken,
                refreshToken: newRefreshToken,
                refreshKey: newRefreshKey,
                strMusicID: newStrMusicID,
                musicID: newMusicID,
                musickey: newKey,
                expiredAt: int64Val("expired_at", fallback: meta.expiredAt),
                musickeyCreateTime: int64Val("musickeyCreateTime", fallback: Int64(Date().timeIntervalSince1970)),
                keyExpiresIn: int64Val("keyExpiresIn", fallback: meta.keyExpiresIn),
                lastRefreshedAt: Date().timeIntervalSince1970
            )
            let applied: Bool = keychainLock.withLock {
                let transition: (previous: [String: String], updated: [String: String])? = stateLock.withLock {
                    guard authGeneration == expectedGeneration, !_cookies.isEmpty else { return nil }
                    let previous = _cookies
                    _cookies["musickey"] = newKey
                    _cookies["qm_keyst"] = newKey
                    _cookies["qqmusic_key"] = newKey
                    if !newOpenID.isEmpty, meta.loginType == 1 {
                        _cookies["wxopenid"] = newOpenID
                    }
                    if !newStrMusicID.isEmpty {
                        if meta.loginType == 1 || newStrMusicID.count >= 15 {
                            _cookies["wxuin"] = newStrMusicID
                        } else {
                            _cookies["uin"] = newStrMusicID
                        }
                    }
                    return (previous, _cookies)
                }
                guard let transition else { return false }
                let metaSaved = saveRefreshMetaToKeychain(updatedMeta)
                let cookiesSaved = metaSaved ? persistCookies(transition.updated) : false
                if !metaSaved || !cookiesSaved {
                    if metaSaved && !cookiesSaved {
                        _ = saveRefreshMetaToKeychain(meta)
                    }
                    stateLock.withLock {
                        if authGeneration == expectedGeneration {
                            _cookies = transition.previous
                        }
                    }
                    BeansLogger.shared.log("QQ 登录态续期写入 Keychain 失败（metaSaved=\(metaSaved) cookiesSaved=\(cookiesSaved)），已回滚内存凭证", level: .error)
                    return false
                }
                stateLock.withLock {
                    if authGeneration == expectedGeneration {
                        lastRefreshFailedAt = 0
                    }
                }
                return true
            }
            guard applied else {
                BeansLogger.shared.log("QQ 登录态续期未应用（账号已切换、登出或 Keychain 写入失败）", level: .info)
                return false
            }
            if currentAuthGeneration == expectedGeneration,
               let euin = data["encryptUin"] as? String, !euin.isEmpty {
                updateEncryptUin(euin)
            }
            guard currentAuthGeneration == expectedGeneration else { return false }
            updatePublishedState {
                guard self.currentAuthGeneration == expectedGeneration else { return }
                NotificationCenter.default.post(name: .beansQQLoginDidUpdate, object: nil)
            }
            BeansLogger.shared.log("QQ 登录态自动续期成功", level: .info)
            Task { await self.fetchVIPStatus() }
            return true
        } catch {
            if !Task.isCancelled && !QQMusicAPI.isCancellationError(error) {
                stateLock.withLock {
                    if authGeneration == expectedGeneration {
                        lastRefreshFailedAt = Date().timeIntervalSince1970
                    }
                }
            }
            BeansLogger.shared.log("QQ 登录态续期请求失败：\(error.localizedDescription)", level: .warn)
            return false
        }
    }

    /// 返回网页登录 Cookie 缺少哪一部分，便于区分 QQ 登录和微信登录失败原因。
    static func loginValidationMessage(_ dict: [String: String]) -> String? {
        guard hasUsableAccountID(accountID(from: dict)) else {
            return "未读取到 QQ/微信账号标识，请确认网页登录已经完成"
        }

        let credentialKeys = [
            "p_skey", "skey", "qqmusic_key", "qm_keyst",
            "music_key", "wxskey", "wx_skey", "musickey"
        ]
        guard credentialKeys.contains(where: { !(dict[$0] ?? "").isEmpty }) else {
            return "已读取到账号，但缺少 QQ 音乐登录凭证，请在网页中重新登录后再同步"
        }
        return nil
    }

    /// Cookie 是否包含有效登录态，兼容 QQ 登录的 uin 和微信登录的 wxuin。
    func hasValidLogin(_ dict: [String: String]) -> Bool {
        Self.loginValidationMessage(dict) == nil
    }

    /// 网页登录关注的 Cookie 名（WKWebView 读取时按此过滤）
    static let webCookieNames: Set<String> = [
        "uin", "wxuin", "p_uin", "wxopenid", "skey", "p_skey",
        "qqmusic_key", "qm_keyst", "music_key", "wxskey", "wx_skey",
        "musickey", "pt4_token", "pt2gguin", "pt_login_sig", "pt4_aid",
        "qmusic_s", "pgv_pvid", "pgv_info", "ptnick", "nick", "nickname",
    ]

    /// 解析浏览器复制出来的完整 Cookie 字符串 ("a=b; c=d")，
    /// 也兼容直接粘贴 cred.json JSON 对象（含 str_musicid / musicid / musickey / openid）。
    static func parseCookieHeader(_ header: String) -> [String: String] {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{"),
           let data = trimmed.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            var dict: [String: String] = [:]
            func str(_ key: String) -> String? {
                if let s = obj[key] as? String, !s.isEmpty { return s }
                if let n = obj[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
                    let s = n.stringValue
                    return s.isEmpty || s == "0" ? nil : s
                }
                return nil
            }
            if let uid = str("str_musicid") ?? str("musicid") ?? str("wxuin") ?? str("uin") {
                if str("openid") != nil || str("wxopenid") != nil || QQMusicAPI.optionalInt(obj["loginType"]) == 1 || uid.count >= 15 {
                    dict["wxuin"] = uid
                } else {
                    dict["uin"] = uid
                }
            }
            if let openid = str("wxopenid") ?? str("openid") {
                dict["wxopenid"] = openid
            }
            if let key = str("musickey") ?? str("qm_keyst") ?? str("qqmusic_key") {
                dict["qm_keyst"] = key
                dict["qqmusic_key"] = key
                dict["musickey"] = key
            }
            if let nick = str("nick") ?? str("nickname") {
                dict["nick"] = nick
            }
            if let euin = str("encryptUin") ?? str("encrypt_uin") ?? str("euin") {
                dict["euin"] = euin
            }
            if !dict.isEmpty { return dict }
        }

        let cleaned = trimmed.lowercased().hasPrefix("cookie:")
            ? String(trimmed.dropFirst("cookie:".count))
            : trimmed
        var dict: [String: String] = [:]
        for part in cleaned.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard kv.count == 2 else { continue }
            let key = kv[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let value = kv[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty, !value.isEmpty {
                dict[key] = value
            }
        }
        return dict
    }

    /// QQ/微信账号 ID 转显示昵称；优先 ptlogin 下发的 ptnick_* / nick Cookie。
    static func fallbackNickname(_ dict: [String: String]) -> String {
        if let key = dict.keys.first(where: { $0.hasPrefix("ptnick") }),
           let raw = dict[key], !raw.isEmpty {
            return raw.removingPercentEncoding ?? raw
        }
        if let nick = dict["nick"], !nick.isEmpty { return nick }
        let clean = normalizedUIN(accountID(from: dict))
        return clean.isEmpty ? "QQ音乐用户" : "QQ音乐用户 \(clean)"
    }

    static func accountID(from cookies: [String: String]) -> String {
        for key in ["uin", "p_uin", "wxuin", "pt2gguin"] {
            guard let value = cookies[key],
                  hasUsableAccountID(value) else { continue }
            return value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return "0"
    }

    static func hasUsableAccountID(_ raw: String?) -> Bool {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return false }
        let norm = normalizedUIN(value)
        return !norm.isEmpty && norm != "0"
    }

    static func normalizedUIN(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return "" }
        if value.hasPrefix("o") || value.hasPrefix("O") {
            value = String(value.dropFirst())
        }
        if !value.isEmpty && value.allSatisfy({ $0.isASCII && $0.isNumber }) {
            let trimmedZeros = value.drop(while: { $0 == "0" })
            return trimmedZeros.isEmpty ? "0" : String(trimmedZeros)
        }
        return value
    }
}
