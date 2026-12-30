import Foundation

extension QQMusicAuth {
    // MARK: - 登录设备管理（music.login.LoginServer）

    struct QQLoginDeviceScreen: Identifiable, Hashable {
        let id: String
        let name: String
    }

    struct QQLoginDevice: Identifiable, Hashable {
        let id: String
        let name: String
        let type: String
        let ct: Int
        let lastLoginTime: Int64
        let location: String
        let isLocalDevice: Bool
        let isPlayToday: Bool
        let screens: [QQLoginDeviceScreen]
    }

    struct QQDevicesListResult {
        let devices: [QQLoginDevice]
        let devicesNum: Int
        let maxLimitNum: Int
        let phoneNo: String
        let errCodeGetPhoneNo: Int
        let tip: String

        var isPhoneUnbound: Bool {
            errCodeGetPhoneNo == 104404 || errCodeGetPhoneNo == 20281
        }
    }

    enum QQDeviceDeleteResult {
        case success(String)
        case stillExceeded(String)
        case smsCodeExpired(String)
        case smsCodeInvalid(String)
        case frequencyLimit(String)
        case ticketExpired(String)
        case failure(String)
    }

    private var deviceManageUIN: String {
        let primary = isWeChatLogin ? playlistUin : uin
        if !primary.isEmpty && primary != "0" { return primary }
        return cacheAccountID
    }

    private var deviceManageLoginType: Int {
        isWeChatLogin ? 1 : 2
    }

    private var deviceManageCookieHeader: String {
        let base = cookieHeader
        let loginType = deviceManageLoginType
        if base.contains("tmeLoginType=") {
            return base
        }
        return base.isEmpty ? "tmeLoginType=\(loginType)" : "\(base); tmeLoginType=\(loginType)"
    }

    /// 统一发送设备管理相关 musicu.fcg 请求（同时携带 Android comm 与 Cookie 双路鉴权）。
    /// 注意：日志中严禁打印 musickey / authst / smsCode / 明文手机号。
    private func deviceManageMusicu(
        method: String,
        param: [String: Any],
        commExtras: [String: Any] = [:]
    ) async throws -> (topCode: Int, reqCode: Int, data: [String: Any], rawReq: [String: Any]) {
        guard hasCredentials else {
            throw BeansAPIError.unknown("请先登录 QQ 音乐账号")
        }
        let activeUin = deviceManageUIN
        var extras: [String: Any] = [
            "g_tk": gtk,
            "format": "json",
        ]
        if !activeUin.isEmpty && activeUin != "0" {
            extras["uin"] = activeUin
        }
        if let sessionUID = BeansAndroidSessionStore.shared.current?.uid, !sessionUID.isEmpty {
            extras["uid"] = sessionUID
        } else {
            extras["uid"] = BeansDeviceIdentity.guid
        }
        for (key, value) in commExtras {
            extras[key] = value
        }

        let payload: [String: Any] = [
            "comm": QQMusicAPI.androidCommFields(
                qqAuth: self,
                includeLogin: true,
                includeSession: true,
                extras: extras
            ),
            "req_0": [
                "module": "music.login.LoginServer",
                "method": method,
                "param": param,
            ],
        ]

        guard let body = try? JSONSerialization.data(withJSONObject: payload),
              let url = URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg") else {
            throw BeansAPIError.unknown("请求参数错误")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(QQMusicConstants.UserAgent.androidWrite, forHTTPHeaderField: "User-Agent")
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        request.setValue(deviceManageCookieHeader, forHTTPHeaderField: "Cookie")
        request.httpBody = body

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            BeansLogger.shared.log("设备管理 \(method) HTTP 异常 status=\(http.statusCode)", level: .warn)
            throw BeansAPIError.httpStatus(http.statusCode, "")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            BeansLogger.shared.log("设备管理 \(method) 响应 JSON 解析失败", level: .warn)
            throw BeansAPIError.unknown("响应解析失败")
        }
        let topCode = QQMusicAPI.optionalInt(obj["code"]) ?? -1
        let req0 = obj["req_0"] as? [String: Any] ?? [:]
        let reqCode = QQMusicAPI.optionalInt(req0["code"]) ?? -1
        let reqData = req0["data"] as? [String: Any] ?? [:]
        let level: BeansLogLevel = (topCode == 0 && reqCode == 0) ? .info : .warn
        BeansLogger.shared.log("设备管理 \(method) topCode=\(topCode) reqCode=\(reqCode)", level: level)
        return (topCode, reqCode, reqData, req0)
    }

    /// 拉取已登录设备列表（`listCurrent=true` 为当前活跃设备，`false` 为全部历史设备）。
    func fetchLoginDevices(listCurrent: Bool = true) async throws -> QQDevicesListResult {
        if BeansAndroidSessionStore.shared.current == nil {
            _ = await QQMusicAPI.shared.ensureAndroidSession()
        }
        let activeUin = deviceManageUIN
        var param: [String: Any] = [
            "token": "",
            "uin": activeUin,
        ]
        if listCurrent {
            param["listCurrent"] = 1
        }
        let result = try await deviceManageMusicu(method: "GetDevicesList", param: param)
        if result.reqCode == 1000 {
            throw BeansAPIError.unknown("登录票据已失效，请重新登录")
        }
        guard result.topCode == 0, result.reqCode == 0 else {
            let errMsg = Self.safeString(result.data["errMsg"])
            let fallback = errMsg.isEmpty ? "获取设备列表失败（错误码 \(result.reqCode)）" : errMsg
            throw BeansAPIError.unknown(fallback)
        }

        let rawDevices = result.data["devices"] as? [[String: Any]] ?? []
        let devices: [QQLoginDevice] = rawDevices.enumerated().map { idx, item in
            let idStr = Self.safeString(item["id"])
            let name = Self.safeString(item["name"], fallback: "未知设备")
            let type = Self.safeString(item["type"])
            let ct = QQMusicAPI.optionalInt(item["ct"]) ?? 0
            let lastLoginTime = Self.safeInt64(item["lastLoginTime"])
            let location = Self.safeString(item["location"])
            let isLocal = (QQMusicAPI.optionalInt(item["isLocalDevice"]) ?? 0) == 1
            let isPlayRaw = item["isPlay"]
            let isPlayToday: Bool
            if let b = isPlayRaw as? Bool {
                isPlayToday = b
            } else {
                isPlayToday = (QQMusicAPI.optionalInt(isPlayRaw) ?? 0) != 0
            }
            let rawScreens = item["screens"] as? [[String: Any]] ?? []
            let screens: [QQLoginDeviceScreen] = rawScreens.enumerated().compactMap { sIdx, sItem in
                let sName = Self.safeString(sItem["name"])
                guard !sName.isEmpty else { return nil }
                return QQLoginDeviceScreen(id: "\(idStr.isEmpty ? "\(idx)" : idStr)_\(sIdx)_\(sName)", name: sName)
            }
            return QQLoginDevice(
                id: idStr.isEmpty ? "device_\(idx)_\(name)" : idStr,
                name: name,
                type: type,
                ct: ct,
                lastLoginTime: lastLoginTime,
                location: location,
                isLocalDevice: isLocal,
                isPlayToday: isPlayToday,
                screens: screens
            )
        }

        let devicesNum = QQMusicAPI.optionalInt(result.data["devicesNum"]) ?? devices.count
        let maxLimitNum = QQMusicAPI.optionalInt(result.data["maxLimitNum"]) ?? 5
        let phoneNo = Self.safeString(result.data["phoneNo"])
        let errCodeGetPhoneNo = QQMusicAPI.optionalInt(result.data["errCodeGetPhoneNo"]) ?? 0
        let tip = Self.safeString(result.data["tip"])

        BeansLogger.shared.log(
            "设备管理 GetDevicesList listCurrent=\(listCurrent) count=\(devices.count) devicesNum=\(devicesNum) maxLimit=\(maxLimitNum) hasPhone=\(!phoneNo.isEmpty) phoneErr=\(errCodeGetPhoneNo)",
            level: .info
        )

        return QQDevicesListResult(
            devices: devices,
            devicesNum: devicesNum,
            maxLimitNum: maxLimitNum,
            phoneNo: phoneNo,
            errCodeGetPhoneNo: errCodeGetPhoneNo,
            tip: tip
        )
    }

    /// 发送设备管理短信验证码（已登录态，入参仅 phoneNo + uin）。
    func sendDeviceManageAuthCode(phoneNo: String) async -> PhoneAuthSendResult {
        let trimmed = phoneNo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure("未获取到绑定手机号，请先前往 QQ 音乐绑定手机号")
        }
        let param: [String: Any] = [
            "phoneNo": trimmed,
            "uin": deviceManageUIN,
        ]
        do {
            let result = try await deviceManageMusicu(method: "SendPhoneAuthCode", param: param)
            if result.reqCode == 1000 {
                return .failure("登录票据已失效，请重新登录")
            }
            if result.reqCode == 0 {
                let errTip = Self.safeString(result.data["errTip"])
                if !errTip.isEmpty {
                    return .failure(errTip)
                }
                return .sent
            }
            let securityStr = Self.safeString(result.data["securityURL"])
            if !securityStr.isEmpty, let url = URL(string: securityStr) {
                if Self.isTrustedCaptchaURL(url) {
                    return .captcha(url)
                }
                BeansLogger.shared.log("设备管理验证码 securityURL 校验失败（非可信 HTTPS 域名）", level: .warn)
                return .failure("触发安全验证，但验证地址不可信")
            }
            if result.reqCode > 100000 && result.reqCode < 100008 {
                return .frequencyLimit
            }
            let errTip = Self.safeString(result.data["errTip"])
            let msg = !errTip.isEmpty ? errTip : Self.safeString(result.data["msg"], fallback: "网络繁忙，请稍后再试（\(result.reqCode)）")
            return .failure(msg)
        } catch {
            return .failure("发送验证码失败：\(error.localizedDescription)")
        }
    }

    /// 移除指定登录设备（或车载设备的某个屏幕）。
    func removeLoginDevice(
        _ device: QQLoginDevice,
        phoneNo: String,
        smsCode: String,
        curDeviceName: String,
        curDeviceModel: String,
        delType: String? = nil,
        screenName: String? = nil
    ) async -> QQDeviceDeleteResult {
        let trimmedCode = smsCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCode.isEmpty else {
            return .smsCodeInvalid("请输入手机验证码")
        }
        var param: [String: Any] = [
            "phoneNo": phoneNo,
            "token": "",
            "smsCode": trimmedCode,
            "uin": deviceManageUIN,
            "deviceID": device.id,
            "ct": device.ct,
            "loginType": deviceManageLoginType,
            "curDeviceModel": curDeviceModel,
            "curDeviceName": curDeviceName,
            "force": 0,
        ]
        if let delType, !delType.isEmpty {
            param["delType"] = delType
        }
        if let screenName, !screenName.isEmpty {
            param["screenName"] = screenName
        }

        do {
            let result = try await deviceManageMusicu(method: "DelDevice", param: param)
            switch result.reqCode {
            case 0:
                let newMusicKey = Self.safeString(result.data["musicKey"])
                let newRefreshKey = Self.safeString(result.data["refreshKey"])
                let expiresIn = Self.safeInt64(result.data["expiresIn"])
                if !newMusicKey.isEmpty && !newRefreshKey.isEmpty {
                    updateCredentialsAfterDeviceDelete(
                        musicKey: newMusicKey,
                        refreshKey: newRefreshKey,
                        expiresIn: expiresIn
                    )
                }
                return .success("已移除设备")
            case 20261:
                return .smsCodeExpired("验证码已失效，请重新获取")
            case -24422, 20271:
                return .smsCodeInvalid("验证码错误，请重试")
            case -104500, 20279:
                return .stillExceeded("当前设备数量仍超出上限，请继续移除")
            case 100003:
                return .frequencyLimit("操作过于频繁，请稍后再试")
            case 1000:
                return .ticketExpired("登录票据已失效，请重新登录")
            default:
                let errTip = Self.safeString(result.data["errTiP"])
                let errTipAlt = Self.safeString(result.data["errTip"])
                let tip = !errTip.isEmpty ? errTip : (!errTipAlt.isEmpty ? errTipAlt : "网络繁忙，请稍后再试（\(result.reqCode)）")
                return .failure(tip)
            }
        } catch {
            return .failure("移除设备失败：\(error.localizedDescription)")
        }
    }

    private func updateCredentialsAfterDeviceDelete(musicKey: String, refreshKey: String, expiresIn: Int64) {
        let now = Date().timeIntervalSince1970
        let nowSec = Int64(now)
        keychainLock.withLock {
            let updatedCookies: [String: String]? = stateLock.withLock {
                guard !_cookies.isEmpty else { return nil }
                var next = _cookies
                next["musickey"] = musicKey
                next["qm_keyst"] = musicKey
                next["qqmusic_key"] = musicKey
                _cookies = next
                return next
            }
            guard let updatedCookies else { return }
            _ = persistCookies(updatedCookies)
            if var meta = loadRefreshMetaFromKeychain() {
                meta.musickey = musicKey
                meta.refreshKey = refreshKey
                meta.musickeyCreateTime = nowSec
                if expiresIn > 0 {
                    meta.keyExpiresIn = expiresIn
                    meta.expiredAt = nowSec + expiresIn
                }
                meta.lastRefreshedAt = now
                _ = saveRefreshMetaToKeychain(meta)
            }
        }
        BeansLogger.shared.log("设备管理 DelDevice 已同步更新登录凭证", level: .info)
    }
}
