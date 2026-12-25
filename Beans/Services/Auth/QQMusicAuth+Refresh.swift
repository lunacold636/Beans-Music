import Foundation

extension QQMusicAuth {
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
}
