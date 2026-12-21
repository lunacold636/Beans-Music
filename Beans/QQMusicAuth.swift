import Foundation
import Security

/// QQ 音乐扫码登录（逆向自 wp_MusicApi util/login_qq_scan.js，仅供学习交流）
/// 流程：ptqrshow 生成二维码 -> ptqrlogin 轮询扫码状态 -> check_sig 拿 skey/p_skey
///      -> graph.qq.com oauth2 authorize 换 code -> musicu.fcg QQConnectLogin 换 musickey
/// 登录后播放请求携带 qq.com 域 Cookie（p_skey / qqmusic_key），QQ 歌曲播放成功率显著提升。
final class QQMusicAuth: ObservableObject {
    static let shared = QQMusicAuth()

    @Published private(set) var isLoggedIn = false
    @Published private(set) var nickname = ""
    /// QQ 音乐会员标识：nil 无 / "VIP" / "SVIP"（登录后尽力拉取，失败不阻塞）
    @Published private(set) var vipBadge: String?

    private let stateLock = NSLock()
    private var _cookies: [String: String] = [:]
    private var _qrsig = ""

    private let defaults = UserDefaults.standard
    private let cookieKey = "beans.qqmusic.cookie.v1"
    private let keychainService = "com.beans.qqmusic.auth"
    private let keychainAccount = "qqmusic.cookies.v1"
    private let keychainRefreshAccount = "qqmusic.refresh.v1"
    private let nickKey = "beans.qqmusic.nickname.v1"
    private let vipKey = "beans.qqmusic.vip.v1"
    private let euinKey = "beans.qqmusic.euin.v1"
    private var _encryptUin = ""
    private var refreshInFlightTask: Task<Bool, Never>?
    private var refreshInFlightID: UUID?
    private let session: URLSession
    private let redirectBlocker = NoRedirectDelegate()

    private var cookiesSnapshot: [String: String] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _cookies
    }

    var backupCookiesSnapshot: [String: String] {
        cookiesSnapshot
    }

    private func setCookies(_ newCookies: [String: String]) {
        stateLock.lock()
        _cookies = newCookies
        stateLock.unlock()
    }

    private func updateCookies(_ mutate: (inout [String: String]) -> Void) {
        stateLock.lock()
        mutate(&_cookies)
        stateLock.unlock()
    }

    private var qrsig: String {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _qrsig
        }
        set {
            stateLock.lock()
            _qrsig = newValue
            stateLock.unlock()
        }
    }

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        session = URLSession(configuration: config, delegate: redirectBlocker, delegateQueue: nil)
        let loadedCookies: [String: String]
        if let keychainCookies = loadCookiesFromKeychain(), !keychainCookies.isEmpty {
            loadedCookies = keychainCookies
            // 清理可能残留的明文 UserDefaults Cookie
            if defaults.object(forKey: cookieKey) != nil {
                defaults.removeObject(forKey: cookieKey)
            }
        } else if let legacySaved = defaults.dictionary(forKey: cookieKey) as? [String: String], !legacySaved.isEmpty {
            loadedCookies = legacySaved
            // 自动将历史明文 Cookie 平滑迁移至 Keychain
            if saveCookiesToKeychain(legacySaved) {
                defaults.removeObject(forKey: cookieKey)
            }
        } else {
            loadedCookies = [:]
        }
        if !loadedCookies.isEmpty {
            _cookies = loadedCookies
            _encryptUin = defaults.string(forKey: euinKey) ?? loadedCookies["euin"] ?? ""
            let savedNickname = defaults.string(forKey: nickKey) ?? ""
            let rawVIP = defaults.string(forKey: vipKey)
            let savedVIPBadge = (rawVIP?.isEmpty == false) ? rawVIP : nil
            updatePublishedState {
                self.isLoggedIn = true
                self.nickname = savedNickname
                self.vipBadge = savedVIPBadge
            }
        }
    }

    // MARK: - Keychain 凭证存储

    @discardableResult
    private func saveCookiesToKeychain(_ dict: [String: String]) -> Bool {
        guard let data = try? JSONEncoder().encode(dict) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
        ]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    private func loadCookiesFromKeychain() -> [String: String]? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode([String: String].self, from: data)
    }

    private func deleteCookiesFromKeychain() {
        for account in [keychainAccount, keychainRefreshAccount] {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keychainService,
                kSecAttrAccount as String: account,
            ]
            SecItemDelete(query as CFDictionary)
        }
    }

    struct RefreshCredentialMeta: Codable {
        var loginType: Int
        var openid: String
        var unionid: String
        var accessToken: String
        var refreshToken: String
        var refreshKey: String
        var strMusicID: String
        var musicID: Int
        var musickey: String
        var expiredAt: Int64
        var musickeyCreateTime: Int64
        var keyExpiresIn: Int64
        var lastRefreshedAt: TimeInterval

        var shouldRefreshNow: Bool {
            guard !refreshToken.isEmpty || !refreshKey.isEmpty else { return false }
            let now = Date().timeIntervalSince1970
            if musickeyCreateTime > 0, keyExpiresIn > 0 {
                let expireAt = TimeInterval(musickeyCreateTime + keyExpiresIn)
                return now >= expireAt - 86_400
            }
            if expiredAt > 0 {
                return now >= TimeInterval(expiredAt) - 86_400
            }
            return now - lastRefreshedAt >= 12 * 3_600
        }
    }

    @discardableResult
    func saveRefreshMetaToKeychain(_ meta: RefreshCredentialMeta) -> Bool {
        guard let data = try? JSONEncoder().encode(meta) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainRefreshAccount,
        ]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    func loadRefreshMetaFromKeychain() -> RefreshCredentialMeta? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainRefreshAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(RefreshCredentialMeta.self, from: data)
    }

    private func persistCookies(_ dict: [String: String]) {
        if saveCookiesToKeychain(dict) {
            defaults.removeObject(forKey: cookieKey)
        } else {
            defaults.set(dict, forKey: cookieKey)
        }
    }

    // MARK: - 登录状态

    /// 登录账号 ID。QQ 登录通常使用 uin，微信登录通常使用 wxuin。
    var uin: String {
        Self.normalizedUIN(Self.accountID(from: cookiesSnapshot))
    }

    /// 原始账号 ID（保留 o 前缀，歌单增删等写操作接口需要）。
    /// 微信网页登录没有 uin 时回退到 wxuin。
    var rawUin: String {
        Self.accountID(from: cookiesSnapshot)
    }

    var isWeChatLogin: Bool {
        let snap = cookiesSnapshot
        return Self.hasUsableAccountID(snap["wxuin"]) || !(snap["wxopenid"] ?? "").isEmpty
    }

    /// QQ 歌单接口使用的 QQ 账号 ID。微信登录通常没有可用的 QQ uin，
    /// 此时返回 0，让官方接口根据 wxuin / wxopenid Cookie 识别账号。
    var playlistUin: String {
        let snap = cookiesSnapshot
        if (Self.hasUsableAccountID(snap["wxuin"]) || !(snap["wxopenid"] ?? "").isEmpty),
           !Self.hasUsableAccountID(snap["p_uin"]),
           !Self.hasUsableAccountID(snap["pt2gguin"]) {
            return Self.normalizedUIN(snap["wxuin"] ?? "0")
        }
        for key in ["uin", "p_uin", "pt2gguin"] {
            guard let value = snap[key],
                  Self.hasUsableAccountID(value) else { continue }
            return Self.normalizedUIN(value)
        }
        return "0"
    }

    /// QQ/微信登录态可用于歌单接口的身份候选。微信登录时 wxuin 也必须尝试；
    /// 部分账号的歌单/喜欢接口不会仅凭 uin=0 + Cookie 返回数据。
    var playlistIdentityCandidates: [String] {
        let snap = cookiesSnapshot
        let rawValues = [
            snap["p_uin"],
            snap["pt2gguin"],
            snap["uin"],
            snap["wxuin"],
            playlistUin,
            "0",
        ]
        return rawValues.compactMap { value -> String? in
            guard let value, Self.hasUsableAccountID(value) || value == "0" else { return nil }
            return Self.normalizedUIN(value)
        }.reduce(into: [String]()) { result, value in
            if !result.contains(value) { result.append(value) }
        }
    }

    /// g_tk（写操作接口签名；QQ/微信登录均优先使用音乐域凭证）。
    var gtk: Int {
        let snap = cookiesSnapshot
        let key = snap["qqmusic_key"]
            ?? snap["qm_keyst"]
            ?? snap["wxskey"]
            ?? snap["p_skey"]
            ?? snap["skey"]
            ?? ""
        return key.isEmpty ? 5381 : Self.hash5381(key)
    }

    /// 播放接口 authst。QQ vkey 优先识别音乐域凭证，p_skey 仅作旧登录态兜底。
    var loginKey: String {
        let snap = cookiesSnapshot
        return snap["qm_keyst"] ?? snap["qqmusic_key"] ?? snap["music_key"]
            ?? snap["wxskey"] ?? snap["musickey"] ?? snap["p_skey"] ?? ""
    }

    /// 发给 u.y.qq.com 的 Cookie 串（含 qqmusic_key 时 VIP 歌曲播放成功率最高）
    var cookieHeader: String {
        makeCookieHeader(includeCompatibilityUIN: true)
    }

    /// 不注入兼容用的 uin=wxuin，给微信登录的歌单接口使用。
    /// 部分 QQ 接口会优先读取 uin，误把 wxuin 当成 QQ uin 后会返回空歌单。
    var playlistCookieHeader: String {
        makeCookieHeader(includeCompatibilityUIN: false)
    }

    private func makeCookieHeader(includeCompatibilityUIN: Bool) -> String {
        let snap = cookiesSnapshot
        let order = [
            "uin", "wxuin", "p_uin", "wxopenid",
            "qm_keyst", "qqmusic_key", "music_key", "wxskey", "wx_skey",
            "musickey", "p_skey", "skey", "pt4_token"
        ]
        var pairs: [String] = order.compactMap { key in
            guard let value = snap[key], !value.isEmpty else { return nil }
            return "\(key)=\(value)"
        }
        // 旧版保存的微信登录态可能只有 wxuin；部分 QQ 接口仍只读取 uin。
        if includeCompatibilityUIN,
           !Self.hasUsableAccountID(snap["uin"]),
           let wxuin = snap["wxuin"],
           !wxuin.isEmpty {
            pairs.insert("uin=\(wxuin)", at: 0)
        }
        return pairs.joined(separator: "; ")
    }

    /// 加密 UIN（encrypt_uin，收藏/取消收藏歌单等 musicu 写接口使用）
    var encryptUin: String {
        stateLock.lock()
        let current = _encryptUin
        let cookieFallback = _cookies["euin"] ?? ""
        stateLock.unlock()
        return !current.isEmpty ? current : cookieFallback
    }

    func updateEncryptUin(_ value: String?) {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return }
        stateLock.lock()
        let changed = _encryptUin != trimmed
        if changed { _encryptUin = trimmed }
        stateLock.unlock()
        if changed {
            defaults.set(trimmed, forKey: euinKey)
        }
    }

    func logout() {
        setCookies([:])
        qrsig = ""
        stateLock.lock()
        _encryptUin = ""
        stateLock.unlock()
        deleteCookiesFromKeychain()
        defaults.removeObject(forKey: cookieKey)
        defaults.removeObject(forKey: nickKey)
        defaults.removeObject(forKey: vipKey)
        defaults.removeObject(forKey: euinKey)
        updatePublishedState {
            self.isLoggedIn = false
            self.nickname = ""
            self.vipBadge = nil
        }
    }

    // MARK: - 网页登录 / Cookie 导入

    // MARK: - 手机号 + 短信验证码登录（Android 平台协议）

    enum PhoneAuthSendResult {
        case sent
        case captcha(URL)
        case frequencyLimit
        case failure(String)
    }

    func sendPhoneAuthCode(phone: String, countryCode: Int = 86) async -> PhoneAuthSendResult {
        let digits = phone.filter(\.isNumber)
        guard !digits.isEmpty else { return .failure("请输入有效的手机号") }
        let payload: [String: Any] = [
            "comm": [
                "ct": "11",
                "cv": "20090008",
                "v": "20090008",
                "tmeAppID": "qqmusic",
                "tmeLoginMethod": 3,
            ],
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
            let code = (req["code"] as? Int) ?? (req["code"] as? NSNumber)?.intValue ?? -1
            let data = req["data"] as? [String: Any] ?? [:]
            switch code {
            case 0:
                return .sent
            case 20276:
                if let urlStr = data["securityURL"] as? String, let url = URL(string: urlStr) {
                    return .captcha(url)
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
        let payload: [String: Any] = [
            "comm": [
                "ct": "11",
                "cv": "20090008",
                "v": "20090008",
                "tmeAppID": "qqmusic",
                "tmeLoginMethod": 3,
                "tmeLoginType": 0,
            ],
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
        let reqCode = (req["code"] as? Int) ?? (req["code"] as? NSNumber)?.intValue ?? -1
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
            if let s = data[key] as? String { return s }
            if let n = data[key] as? NSNumber { return n.stringValue }
            return ""
        }
        func int64Val(_ key: String) -> Int64 {
            if let n = data[key] as? Int64 { return n }
            if let n = data[key] as? Int { return Int64(n) }
            if let n = data[key] as? NSNumber { return n.int64Value }
            if let s = data[key] as? String, let n = Int64(s) { return n }
            return 0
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
            updateEncryptUin(euin)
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

    private func androidMusicu(_ payload: [String: Any]) async throws -> [String: Any] {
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
        let (data, _) = try await session.data(for: request)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BeansAPIError.unknown("响应解析失败")
        }
        return obj
    }

    /// 网页登录（WKWebView 读取）或手动粘贴 Cookie / cred.json 导入登录态
    func importCookies(_ dict: [String: String], nickname: String?, refreshMeta: RefreshCredentialMeta? = nil) {
        guard !dict.isEmpty else { return }
        setCookies(dict)
        let resolvedNickname = nickname ?? Self.fallbackNickname(dict)
        persistCookies(dict)
        if let refreshMeta {
            saveRefreshMetaToKeychain(refreshMeta)
        }
        defaults.set(resolvedNickname, forKey: nickKey)
        updatePublishedState {
            self.isLoggedIn = true
            self.nickname = resolvedNickname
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
            if let s = obj[key] as? String { return s }
            if let n = obj[key] as? NSNumber { return n.stringValue }
            return ""
        }
        func int64Val(_ key: String) -> Int64 {
            if let n = obj[key] as? Int64 { return n }
            if let n = obj[key] as? Int { return Int64(n) }
            if let n = obj[key] as? NSNumber { return n.int64Value }
            if let s = obj[key] as? String, let n = Int64(s) { return n }
            return 0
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
        stateLock.lock()
        if let existing = refreshInFlightTask {
            stateLock.unlock()
            return await existing.value
        }
        let hasCookies = !_cookies.isEmpty
        stateLock.unlock()

        guard hasCookies, let meta = loadRefreshMetaFromKeychain() else {
            return false
        }
        guard force || meta.shouldRefreshNow else {
            return true
        }

        let taskID = UUID()
        let task = Task<Bool, Never> {
            await self.performTokenRefresh(with: meta)
        }
        stateLock.lock()
        // 二次检查避免并发竞态下重复发起
        if let existing = refreshInFlightTask {
            stateLock.unlock()
            task.cancel()
            return await existing.value
        }
        refreshInFlightTask = task
        refreshInFlightID = taskID
        stateLock.unlock()

        let result = await task.value

        stateLock.lock()
        if refreshInFlightID == taskID {
            refreshInFlightTask = nil
            refreshInFlightID = nil
        }
        stateLock.unlock()
        return result
    }

    private func performTokenRefresh(with meta: RefreshCredentialMeta) async -> Bool {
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
        let payload: [String: Any] = [
            "comm": [
                "ct": 11,
                "cv": "20090008",
                "v": "20090008",
                "tmeAppID": "qqmusic",
                "tmeLoginType": meta.loginType,
            ],
            "req_0": [
                "module": "music.login.LoginServer",
                "method": "Login",
                "param": param,
            ],
        ]
        do {
            let json = try await musicu(payload)
            guard let req = json["req_0"] as? [String: Any],
                  (req["code"] as? Int ?? -1) == 0,
                  let data = req["data"] as? [String: Any],
                  let newKey = data["musickey"] as? String,
                  !newKey.isEmpty else {
                BeansLogger.shared.log("QQ 登录态续期未返回有效凭证，保留当前凭证", level: .warn)
                return false
            }

            func str(_ key: String, fallback: String) -> String {
                if let s = data[key] as? String, !s.isEmpty { return s }
                if let n = data[key] as? NSNumber, n.int64Value > 0 { return n.stringValue }
                return fallback
            }
            func int64Val(_ key: String, fallback: Int64) -> Int64 {
                if let n = data[key] as? Int64 { return n }
                if let n = data[key] as? Int { return Int64(n) }
                if let n = data[key] as? NSNumber { return n.int64Value }
                if let s = data[key] as? String, let n = Int64(s) { return n }
                return fallback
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
            saveRefreshMetaToKeychain(updatedMeta)

            updateCookies { dict in
                dict["musickey"] = newKey
                dict["qm_keyst"] = newKey
                dict["qqmusic_key"] = newKey
                if !newOpenID.isEmpty, meta.loginType == 1 {
                    dict["wxopenid"] = newOpenID
                }
                if !newStrMusicID.isEmpty {
                    if meta.loginType == 1 || newStrMusicID.count >= 15 {
                        dict["wxuin"] = newStrMusicID
                    } else {
                        dict["uin"] = newStrMusicID
                    }
                }
            }
            persistCookies(cookiesSnapshot)
            if let euin = data["encryptUin"] as? String, !euin.isEmpty {
                updateEncryptUin(euin)
            }
            updatePublishedState {
                NotificationCenter.default.post(name: .beansQQLoginDidUpdate, object: nil)
            }
            BeansLogger.shared.log("QQ 登录态自动续期成功", level: .info)
            await fetchVIPStatus()
            return true
        } catch {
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
                if let n = obj[key] as? NSNumber {
                    let s = n.stringValue
                    return s.isEmpty || s == "0" ? nil : s
                }
                return nil
            }
            if let uid = str("str_musicid") ?? str("musicid") ?? str("wxuin") ?? str("uin") {
                if str("openid") != nil || str("wxopenid") != nil || obj["loginType"] as? Int == 1 || uid.count >= 15 {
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

    private static func accountID(from cookies: [String: String]) -> String {
        for key in ["uin", "wxuin", "pt2gguin"] {
            guard let value = cookies[key],
                  hasUsableAccountID(value) else { continue }
            return value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return "0"
    }

    private static func hasUsableAccountID(_ raw: String?) -> Bool {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return false }
        return value != "0" && value != "o0"
    }

    private static func normalizedUIN(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return "" }
        return value.hasPrefix("o") ? String(value.dropFirst()) : value
    }
    // MARK: - 扫码登录

    enum ScanState: Equatable {
        case waiting
        case scanned
        case success(String)   // 昵称
        case expired
        case error(String)
    }

    /// 获取二维码图片（PNG），并保存 qrsig 供轮询使用
    func fetchQRCode() async throws -> Data {
        qrsig = ""
        guard var comps = URLComponents(string: "https://ssl.ptlogin2.qq.com/ptqrshow") else {
            throw BeansAPIError.unknown("QQ 登录地址无效")
        }
        comps.queryItems = [
            URLQueryItem(name: "appid", value: "716027609"),
            URLQueryItem(name: "e", value: "2"),
            URLQueryItem(name: "l", value: "M"),
            URLQueryItem(name: "s", value: "3"),
            URLQueryItem(name: "d", value: "72"),
            URLQueryItem(name: "v", value: "4"),
            URLQueryItem(name: "t", value: String(format: "%.6f", Double.random(in: 0...1))),
            URLQueryItem(name: "daid", value: "383"),
            URLQueryItem(name: "pt_3rd_aid", value: "100497308"),
        ]
        guard let qrURL = comps.url else {
            throw BeansAPIError.unknown("QQ 登录地址构造失败")
        }
        var request = URLRequest(url: qrURL)
        request.setValue(Self.ua, forHTTPHeaderField: "User-Agent")
        request.setValue("https://xui.ptlogin2.qq.com/", forHTTPHeaderField: "Referer")
        let (data, response) = try await session.data(for: request)
        collectCookies(from: response)
        guard let qr = cookiesSnapshot["qrsig"], !qr.isEmpty else {
            throw BeansAPIError.unknown("获取 QQ 二维码失败，请检查网络后重试")
        }
        qrsig = qr
        return data
    }

    /// 单次轮询扫码状态（调用方以 3 秒间隔重复调用）
    func poll() async throws -> ScanState {
        guard !qrsig.isEmpty else { return .expired }
        guard var comps = URLComponents(string: "https://ssl.ptlogin2.qq.com/ptqrlogin") else {
            throw BeansAPIError.unknown("QQ 轮询地址无效")
        }
        comps.queryItems = [
            URLQueryItem(name: "u1", value: "https://graph.qq.com/oauth2.0/login_jump"),
            URLQueryItem(name: "ptqrtoken", value: "\(Self.hash33(qrsig))"),
            URLQueryItem(name: "ptredirect", value: "0"),
            URLQueryItem(name: "h", value: "1"),
            URLQueryItem(name: "t", value: "1"),
            URLQueryItem(name: "g", value: "1"),
            URLQueryItem(name: "from_ui", value: "1"),
            URLQueryItem(name: "ptlang", value: "2052"),
            URLQueryItem(name: "action", value: "0-0-\(Int(Date().timeIntervalSince1970 * 1000))"),
            URLQueryItem(name: "js_ver", value: "22080914"),
            URLQueryItem(name: "js_type", value: "1"),
            URLQueryItem(name: "login_sig", value: ""),
            URLQueryItem(name: "pt_uistyle", value: "40"),
            URLQueryItem(name: "aid", value: "716027609"),
            URLQueryItem(name: "daid", value: "383"),
            URLQueryItem(name: "pt_3rd_aid", value: "100497308"),
            URLQueryItem(name: "o1vId", value: "49283d5cbb01a744d46314da4608d929"),
        ]
        guard let pollURL = comps.url else {
            throw BeansAPIError.unknown("QQ 轮询地址构造失败")
        }
        var request = URLRequest(url: pollURL)
        request.setValue(Self.ua, forHTTPHeaderField: "User-Agent")
        request.setValue("https://xui.ptlogin2.qq.com/", forHTTPHeaderField: "Referer")
        request.setValue("qrsig=\(qrsig)", forHTTPHeaderField: "Cookie")
        let (data, response) = try await session.data(for: request)
        collectCookies(from: response)
        guard let text = String(data: data, encoding: .utf8),
              let parsed = Self.parsePTUI(text) else {
            return .error("QQ 登录接口异常，请重试")
        }
        switch parsed.code {
        case "0":
            guard let url = parsed.url else { return .error("登录成功但凭证获取失败") }
            do {
                try await completeOAuth(redirectURL: url)
            } catch {
                return .error(error.localizedDescription)
            }
            let resolvedNickname = parsed.nickname
            persistCookies(cookiesSnapshot)
            defaults.set(resolvedNickname, forKey: nickKey)
            updatePublishedState {
                self.nickname = resolvedNickname
                self.isLoggedIn = true
                NotificationCenter.default.post(name: .beansQQLoginDidUpdate, object: nil)
            }
            Task { await self.fetchVIPStatus() }
            Task { await self.fetchProfile() }
            return .success(resolvedNickname)
        case "65", "68":
            return .expired
        case "67":
            return .scanned
        case "66":
            return .waiting
        default:
            return .waiting
        }
    }

    // MARK: - 授权换 musickey

    private func completeOAuth(redirectURL: String) async throws {
        // check_sig 跳转链必须携带 qrsig（ptlogin2.qq.com 域），否则校验失败、拿不到 skey/p_skey
        var loginCookie = cookieHeader
        if !qrsig.isEmpty {
            loginCookie = "qrsig=\(qrsig)" + (loginCookie.isEmpty ? "" : "; " + loginCookie)
        }
        // 1. 依次访问 check_sig 跳转链，收集 skey / p_skey（最多 6 跳）
        var current = redirectURL
        for _ in 0..<6 {
            guard let url = URL(string: current) else { break }
            var request = URLRequest(url: url)
            request.setValue(Self.ua, forHTTPHeaderField: "User-Agent")
            request.setValue("https://xui.ptlogin2.qq.com/", forHTTPHeaderField: "Referer")
            request.setValue(loginCookie, forHTTPHeaderField: "Cookie")
            let (_, response) = try await session.data(for: request)
            collectCookies(from: response)
            loginCookie = cookieHeader
            if !qrsig.isEmpty {
                loginCookie = "qrsig=\(qrsig)" + (loginCookie.isEmpty ? "" : "; " + loginCookie)
            }
            guard let http = response as? HTTPURLResponse,
                  (300...399).contains(http.statusCode),
                  let location = http.value(forHTTPHeaderField: "Location"),
                  !location.isEmpty else { break }
            if let locURL = URL(string: location), locURL.scheme != nil {
                current = location
            } else if let base = URL(string: current),
                      let resolved = URL(string: location, relativeTo: base) {
                current = resolved.absoluteString
            } else {
                break
            }
        }

        // 2. graph.qq.com oauth2 authorize 换 code
        loginCookie = cookieHeader
        let snap = cookiesSnapshot
        let gtk = Self.hash5381(snap["qqmusic_key"] ?? snap["p_skey"] ?? snap["skey"] ?? "")
        let fields: [String: String] = [
            "response_type": "code",
            "client_id": "100497308",
            "redirect_uri": "https://y.qq.com/portal/wx_redirect.html?login_type=1&surl=https://y.qq.com/",
            "scope": "all",
            "state": "state",
            "switch": "",
            "from_ptlogin": "1",
            "src": "1",
            "update_auth": "1",
            "openapi": "80901010_1030",
            "g_tk": "\(gtk)",
            "auth_time": "\(Int(Date().timeIntervalSince1970 * 1000))",
            "ui": "DFEC5395-9E69-4D3E-96A6-300BB770874D",
        ]
        guard let authorizeURL = URL(string: "https://graph.qq.com/oauth2.0/authorize") else {
            throw BeansAPIError.unknown("QQ 授权地址无效")
        }
        var authRequest = URLRequest(url: authorizeURL)
        authRequest.httpMethod = "POST"
        authRequest.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        authRequest.setValue(Self.ua, forHTTPHeaderField: "User-Agent")
        authRequest.setValue("https://graph.qq.com/", forHTTPHeaderField: "Referer")
        authRequest.setValue(loginCookie, forHTTPHeaderField: "Cookie")
        authRequest.httpBody = Self.formEncode(fields).data(using: .utf8)
        let (_, authResponse) = try await session.data(for: authRequest)
        collectCookies(from: authResponse)
        guard let http = authResponse as? HTTPURLResponse,
              let location = http.value(forHTTPHeaderField: "Location"),
              let code = Self.extractCode(from: location) else {
            throw BeansAPIError.unknown("QQ 授权失败，请重新扫码")
        }

        // 3. musicu.fcg QQConnectLogin 换 musickey（登录态 Cookie 持久化）
        loginCookie = cookieHeader
        let body = "{\"comm\":{\"g_tk\":5381,\"platform\":\"yqq\",\"ct\":24,\"cv\":0},\"req\":{\"module\":\"QQConnectLogin.LoginServer\",\"method\":\"QQLogin\",\"param\":{\"code\":\"\(code)\"}}}"
        guard let musicuURL = URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg") else {
            throw BeansAPIError.unknown("QQ 登录接口地址无效")
        }
        var loginRequest = URLRequest(url: musicuURL)
        loginRequest.httpMethod = "POST"
        loginRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        loginRequest.setValue(Self.ua, forHTTPHeaderField: "User-Agent")
        loginRequest.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        loginRequest.setValue(loginCookie, forHTTPHeaderField: "Cookie")
        loginRequest.httpBody = body.data(using: .utf8)
        let (loginData, loginResponse) = try await session.data(for: loginRequest)
        collectCookies(from: loginResponse)
        // 部分 QQ 登录响应把音乐域凭证放在 JSON 中而不是 Set-Cookie，必须显式持久化。
        if let json = try? JSONSerialization.jsonObject(with: loginData) as? [String: Any],
           let req = json["req"] as? [String: Any],
           let data = req["data"] as? [String: Any] {
            updateCookies { dict in
                if let musicKey = data["musickey"] as? String, !musicKey.isEmpty {
                    dict["musickey"] = musicKey
                    dict["qm_keyst"] = musicKey
                    dict["qqmusic_key"] = musicKey
                }
                if let musicID = data["musicid"] as? Int, musicID > 0 {
                    dict["uin"] = "\(musicID)"
                } else if let musicID = data["musicid"] as? String, !musicID.isEmpty {
                    dict["uin"] = musicID
                }
            }
        }
    }

    // MARK: - 会员状态

    /// 拉取 QQ 音乐会员标识（逆向自 musicu.fcg music.member.getVipInfo，仅供学习交流）。
    /// 携带登录 Cookie 请求，接口字段各家实现略有差异，这里做递归宽松解析：
    /// - 命中 svip 相关字段且数值 > 0 -> SVIP
    /// - 命中 vipType / vip_type 且数值 > 0 -> VIP
    /// - 请求失败或字段缺失 -> nil（不阻塞登录，也不弹错误）
    @MainActor
    func fetchVIPStatus() async {
        guard isLoggedIn, !uin.isEmpty, uin != "0" else {
            if vipBadge != nil {
                vipBadge = nil
                defaults.removeObject(forKey: vipKey)
            }
            return
        }
        do {
            let payload: [String: Any] = [
                "comm": ["ct": 24, "cv": 0, "uin": uin],
                "req_0": [
                    "module": "music.member.getVipInfo",
                    "method": "get_vip_info",
                    "param": ["uin": uin]
                ]
            ]
            let json = try await musicu(payload)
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
    private static func parseVIPBadge(_ json: [String: Any]) -> String? {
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

    /// 拉取 QQ 音乐真实昵称（fcg_get_profile_homepage；扫码/网页/Cookie 登录后调用，失败静默保留旧昵称）
    @MainActor
    func fetchProfile() async {
        guard isLoggedIn, !uin.isEmpty, uin != "0" else { return }
        do {
            let urlString = "https://c.y.qq.com/rsc/fcgi-bin/fcg_get_profile_homepage.fcg?cid=205360838&userid=\(uin)&reqfrom=1&g_tk=5381&loginUin=\(uin)&hostUin=0&format=json&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0"
            guard let url = URL(string: urlString) else { return }
            var request = URLRequest(url: url)
            request.setValue(Self.ua, forHTTPHeaderField: "User-Agent")
            request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            let code = obj["code"] as? Int ?? -1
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
    private static func extractNickname(_ json: [String: Any]) -> String? {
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

        guard isLoggedIn, !uin.isEmpty, uin != "0" else { return detail }

        async let vipTask: [String: Any]? = {
            let payload: [String: Any] = [
                "comm": ["ct": 24, "cv": 0, "uin": self.uin],
                "req_0": [
                    "module": "music.member.getVipInfo",
                    "method": "get_vip_info",
                    "param": ["uin": self.uin]
                ]
            ]
            return try? await self.musicu(payload)
        }()

        async let profileTask: [String: Any]? = {
            let urlString = "https://c.y.qq.com/rsc/fcgi-bin/fcg_get_profile_homepage.fcg?cid=205360838&userid=\(self.uin)&reqfrom=1&g_tk=5381&loginUin=\(self.uin)&hostUin=0&format=json&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0"
            guard let url = URL(string: urlString) else { return nil }
            var request = URLRequest(url: url)
            request.setValue(Self.ua, forHTTPHeaderField: "User-Agent")
            request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
            request.setValue(self.cookieHeader, forHTTPHeaderField: "Cookie")
            guard let (data, response) = try? await self.session.data(for: request),
                  let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }()

        if let vipJSON = await vipTask {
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

        if let profileJSON = await profileTask {
            let code = profileJSON["code"] as? Int ?? -1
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

    private static func extractVIPDetailFields(_ json: [String: Any]) -> (level: Int?, expireText: String?) {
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
                        if let n = v as? Int, n > 0 { bestLevel = max(bestLevel ?? 0, n) }
                        else if let s = v as? String, let n = Int(s), n > 0 { bestLevel = max(bestLevel ?? 0, n) }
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

    private static func extractProfileHomepageFields(_ json: [String: Any]) -> (avatarURL: String?, likedSongs: Int?, createdPlaylists: Int?, following: Int?, followers: Int?) {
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
            return trimmed.hasPrefix("http://") ? "https://" + trimmed.dropFirst(7) : trimmed
        }

        let nums = creator?["nums"] as? [String: Any]
        let following = (nums?["follownum"] as? Int) ?? (nums?["follow_num"] as? Int)
        let followers = (nums?["fansnum"] as? Int) ?? (nums?["fans_num"] as? Int)

        var likedSongs: Int?
        var createdPlaylists: Int?
        if let list = data["mymusic"] as? [[String: Any]] {
            if let first = list.first, let n = first["num0"] as? Int { likedSongs = n }
            if list.count > 1, let n = list[1]["num0"] as? Int { createdPlaylists = n }
        } else if let myDict = mymusic {
            if let n = myDict["num0"] as? Int { likedSongs = n }
            if let n = myDict["num1"] as? Int { createdPlaylists = n }
        }

        return (avatarURL, likedSongs, createdPlaylists, following, followers)
    }

    /// musicu.fcg 统一 POST（携带当前登录 Cookie）
    private func musicu(_ payload: [String: Any]) async throws -> [String: Any] {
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

    // MARK: - 工具

    private static let ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"

    private func collectCookies(from response: URLResponse) {
        guard let http = response as? HTTPURLResponse,
              let url = http.url,
              let headers = http.allHeaderFields as? [String: String] else { return }
        let setCookies = HTTPCookie.cookies(withResponseHeaderFields: headers, for: url)
        guard !setCookies.isEmpty else { return }
        updateCookies { dict in
            for cookie in setCookies where !cookie.name.isEmpty {
                dict[cookie.name] = cookie.value
            }
        }
    }

    /// 解析 ptuiCB('66','','0','','') 形式的 JSONP 回调
    /// 兼容两种历史格式：code,url,'0',msg,nick 与 code,'0',url,msg,nick
    private static func parsePTUI(_ text: String) -> (code: String, url: String?, nickname: String)? {
        guard let open = text.firstIndex(of: "("), let close = text.lastIndex(of: ")") else { return nil }
        let inner = text[text.index(after: open)..<close]
        let parts = inner.split(separator: ",", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: CharacterSet(charactersIn: "'\" "))
        }
        guard parts.count >= 5 else { return nil }
        let url: String
        if parts[1].hasPrefix("http") {
            url = parts[1]
        } else {
            url = parts.count > 2 ? parts[2] : ""
        }
        return (parts[0], url.isEmpty ? nil : url, parts[4])
    }

    private static func extractCode(from urlString: String) -> String? {
        guard let url = URL(string: urlString),
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = comps.queryItems,
              let code = items.first(where: { $0.name == "code" })?.value else { return nil }
        return code
    }

    private static let formURLEncodedAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    private static func formEncode(_ fields: [String: String]) -> String {
        fields.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: formURLEncodedAllowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: formURLEncodedAllowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
    }

    /// 对应 JS: e += (e << 5) + t.charCodeAt(n); return 2147483647 & e（e 初始 0）—— ptqrtoken 用
    /// JS 的 e 是 IEEE-754 double（累加不截断 32 位），必须用 Double 精确模拟，
    /// 否则长 qrsig 在 Int64 中溢出导致 ptqrtoken 错误、登录接口返回异常。
    static func hash33(_ t: String) -> Int {
        var e: Double = 0
        for unit in t.utf16 {
            e = e + Double(Self.toInt32Shift(e)) + Double(unit)
        }
        return Int(Self.toInt32(e) & 0x7FFF_FFFF)
    }

    /// 对应 wp_MusicApi 的 f()：n 初始 5381，key 取 skey/qqmusic_key —— oauth g_tk 用
    static func hash5381(_ t: String) -> Int {
        var e: Double = 5381
        for unit in t.utf16 {
            e = e + Double(Self.toInt32Shift(e)) + Double(unit)
        }
        return Int(Self.toInt32(e) & 0x7FFF_FFFF)
    }

    /// JS ToInt32(d) << 5（32 位有符号截断）
    private static func toInt32Shift(_ d: Double) -> Int32 {
        let u = Self.toUInt32(d)
        return Int32(bitPattern: u &* 32)
    }

    /// JS ToInt32(d)：对 2^32 取模后转有符号 32 位
    private static func toInt32(_ d: Double) -> Int32 {
        Int32(bitPattern: Self.toUInt32(d))
    }

    private static func toUInt32(_ d: Double) -> UInt32 {
        var r = d.truncatingRemainder(dividingBy: 4294967296.0)
        if r < 0 { r += 4294967296.0 }
        return UInt32(r)
    }

    /// URLSession and cookie callbacks are not guaranteed to run on the main
    /// thread. Keep Combine/SwiftUI-visible state changes on the main thread.
    private func updatePublishedState(_ update: @escaping () -> Void) {
        if Thread.isMainThread {
            update()
        } else {
            DispatchQueue.main.async(execute: update)
        }
    }

}

/// 拦截自动重定向，手动处理 302（oauth authorize 需要从 Location 拿 code）
private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
