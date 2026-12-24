import Foundation
import Security
import WebKit

/// QQ 音乐登录态管理：支持手机号短信验证码登录（Android 协议）与手动 Cookie / cred.json 导入，
/// 凭证安全存储于系统 Keychain，并支持自动静默续期。
final class QQMusicAuth: ObservableObject {
    static let shared = QQMusicAuth()

    @Published var isLoggedIn = false
    @Published var nickname = ""
    /// QQ 音乐会员标识：nil 无 / "VIP" / "SVIP"（登录后尽力拉取，失败不阻塞）
    @Published var vipBadge: String?

    let stateLock = NSLock()
    let keychainLock = NSLock()
    var _cookies: [String: String] = [:]

    let defaults = UserDefaults.standard
    let cookieKey = "beans.qqmusic.cookie.v1"
    let keychainService = "com.beans.qqmusic.auth"
    let keychainAccount = "qqmusic.cookies.v1"
    let keychainRefreshAccount = "qqmusic.refresh.v1"
    let nickKey = "beans.qqmusic.nickname.v1"
    let vipKey = "beans.qqmusic.vip.v1"
    let euinKey = "beans.qqmusic.euin.v1"
    var _encryptUin = ""
    var authGeneration: UInt64 = 0
    var refreshInFlightTask: Task<Bool, Never>?
    var refreshInFlightID: UUID?
    var lastRefreshFailedAt: TimeInterval = 0
    let session: URLSession

    /// 线程安全的登录态判定（供后台网络层使用，避免跨线程读写 @Published isLoggedIn）
    var hasCredentials: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return !_cookies.isEmpty
    }

    var currentSessionGeneration: UInt64 {
        currentAuthGeneration
    }

    /// 规范化后的缓存账号标识（统一去除网页 Cookie 的 `"o"` 前缀，并在无 uin 时回退 playlistUin）。
    var cacheAccountID: String {
        let primary = uin
        return (primary.isEmpty || primary == "0") ? playlistUin : primary
    }

    var currentAuthGeneration: UInt64 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return authGeneration
    }

    var cookiesSnapshot: [String: String] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _cookies
    }

    var backupCookiesSnapshot: [String: String] {
        cookiesSnapshot
    }

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        session = URLSession(configuration: config, delegate: QQRedirectCookieGuardDelegate.shared, delegateQueue: nil)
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
            isLoggedIn = true
            nickname = savedNickname
            vipBadge = savedVIPBadge
        }
    }

    // MARK: - Keychain 凭证存储

    /// 原子更新或新增 Keychain 条目（避免先删后加在失败时丢失原凭证）
    func upsertKeychainData(_ data: Data, account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account,
        ]
        let updateAttributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }
        if updateStatus == errSecItemNotFound {
            var addAttributes = query
            addAttributes[kSecValueData as String] = data
            addAttributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return SecItemAdd(addAttributes as CFDictionary, nil) == errSecSuccess
        }
        return false
    }

    @discardableResult
    func saveCookiesToKeychain(_ dict: [String: String]) -> Bool {
        guard let data = try? JSONEncoder().encode(dict) else { return false }
        return upsertKeychainData(data, account: keychainAccount)
    }

    func loadCookiesFromKeychain() -> [String: String]? {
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

    func deleteCookiesFromKeychain() {
        for account in [keychainAccount, keychainRefreshAccount] {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keychainService,
                kSecAttrAccount as String: account,
            ]
            SecItemDelete(query as CFDictionary)
        }
    }

    func deleteRefreshMetaFromKeychain() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainRefreshAccount,
        ]
        SecItemDelete(query as CFDictionary)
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
            // 至少间隔 5 分钟避免短有效期凭证在每次切回前台时死循环续期
            if lastRefreshedAt > 0, now - lastRefreshedAt < 300 {
                return false
            }
            if musickeyCreateTime > 0, keyExpiresIn > 0 {
                let leadWindow = min(86_400.0, max(300.0, TimeInterval(keyExpiresIn) * 0.5))
                let expireAt = TimeInterval(musickeyCreateTime + keyExpiresIn)
                return now >= expireAt - leadWindow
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
        return upsertKeychainData(data, account: keychainRefreshAccount)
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

    @discardableResult
    func persistCookies(_ dict: [String: String]) -> Bool {
        if saveCookiesToKeychain(dict) {
            defaults.removeObject(forKey: cookieKey)
            return true
        }
        BeansLogger.shared.log("Keychain 写入 QQ 凭证失败，拒绝降级写入明文 UserDefaults", level: .error)
        return false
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

    private static func firstNonEmptyCookie(in snap: [String: String], keys: [String]) -> String {
        for key in keys {
            if let value = snap[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return ""
    }

    private static func sanitizeCookieComponent(_ raw: String) -> String {
        raw.filter { $0 != "\r" && $0 != "\n" && $0 != ";" }
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// g_tk（写操作接口签名；QQ/微信登录均优先使用音乐域凭证）。
    var gtk: Int {
        let key = Self.firstNonEmptyCookie(in: cookiesSnapshot, keys: [
            "qqmusic_key", "qm_keyst", "music_key", "wxskey",
            "wx_skey", "musickey", "p_skey", "skey",
        ])
        return key.isEmpty ? 5381 : Self.hash5381(key)
    }

    /// 播放接口 authst。QQ vkey 优先识别音乐域凭证，p_skey 仅作旧登录态兜底。
    var loginKey: String {
        Self.firstNonEmptyCookie(in: cookiesSnapshot, keys: [
            "qm_keyst", "qqmusic_key", "music_key", "wxskey",
            "wx_skey", "musickey", "p_skey",
        ])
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

    func makeCookieHeader(includeCompatibilityUIN: Bool) -> String {
        let snap = cookiesSnapshot
        let order = [
            "uin", "wxuin", "p_uin", "wxopenid",
            "qm_keyst", "qqmusic_key", "music_key", "wxskey", "wx_skey",
            "musickey", "p_skey", "skey", "pt4_token"
        ]
        var pairs: [String] = order.compactMap { key in
            guard let raw = snap[key] else { return nil }
            let value = Self.sanitizeCookieComponent(raw)
            guard !value.isEmpty else { return nil }
            if key == "uin", !Self.hasUsableAccountID(value) { return nil }
            return "\(key)=\(value)"
        }
        // 旧版保存的微信登录态可能只有 wxuin；部分 QQ 接口仍只读取 uin。
        if includeCompatibilityUIN,
           !Self.hasUsableAccountID(snap["uin"]),
           let rawWxuin = snap["wxuin"] {
            let wxuin = Self.sanitizeCookieComponent(rawWxuin)
            if !wxuin.isEmpty {
                pairs.insert("uin=\(wxuin)", at: 0)
            }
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
        stateLock.withLock {
            guard !_cookies.isEmpty, _encryptUin != trimmed else { return }
            _encryptUin = trimmed
            defaults.set(trimmed, forKey: euinKey)
        }
    }

    func logout() {
        // 先捕获服务端登出所需的 comm（含 musickey 与设备会话），再清理本地，最后异步通知服务端：
        // music.login.LoginServer.Logout 会让当前会话失效，减少设备管理里持续累积的活跃设备。
        let previousCanonicalID = cacheAccountID
        let previousRawID = rawUin
        let previousPlaylistID = playlistUin
        let logoutPayload: [String: Any]? = hasCredentials ? [
            "comm": QQMusicAPI.androidCommFields(qqAuth: self, includeLogin: true, includeSession: true),
            "req_0": [
                "module": "music.login.LoginServer",
                "method": "Logout",
                "param": [String: Any](),
            ],
        ] : nil

        let (inflightRefresh, logoutGeneration): (Task<Bool, Never>?, UInt64) = keychainLock.withLock {
            let result: (Task<Bool, Never>?, UInt64) = stateLock.withLock {
                authGeneration &+= 1
                let existing = refreshInFlightTask
                refreshInFlightTask = nil
                refreshInFlightID = nil
                lastRefreshFailedAt = 0
                _cookies = [:]
                _encryptUin = ""
                defaults.removeObject(forKey: cookieKey)
                defaults.removeObject(forKey: nickKey)
                defaults.removeObject(forKey: vipKey)
                defaults.removeObject(forKey: euinKey)
                return (existing, authGeneration)
            }
            deleteCookiesFromKeychain()
            return result
        }
        inflightRefresh?.cancel()

        AccountLifecycleCoordinator.shared.resetBackgroundCaches(
            previousAccountIDs: Set([previousCanonicalID, previousRawID, previousPlaylistID])
        )
        clearSharedHTTPCookies()
        updatePublishedState {
            guard self.currentAuthGeneration == logoutGeneration else { return }
            self.isLoggedIn = false
            self.nickname = ""
            self.vipBadge = nil
            MainActor.assumeIsolated {
                AccountLifecycleCoordinator.shared.resetMainActorState()
                self.clearWebViewQQCookies()
            }
            NotificationCenter.default.post(name: .beansQQLoginDidUpdate, object: nil)
        }

        if let logoutPayload {
            Task { _ = try? await self.androidMusicu(logoutPayload) }
        }
    }

    func clearSharedHTTPCookies() {
        let storage = HTTPCookieStorage.shared
        for cookie in storage.cookies ?? [] {
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if domain == "qq.com" || domain.hasSuffix(".qq.com")
                || domain == "tencent.com" || domain.hasSuffix(".tencent.com") {
                storage.deleteCookie(cookie)
            }
        }
    }

    @MainActor
    func clearWebViewQQCookies() {
        let dataStore = WKWebsiteDataStore.default()
        let cookieStore = dataStore.httpCookieStore
        cookieStore.getAllCookies { cookies in
            for cookie in cookies {
                let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                if domain == "qq.com" || domain.hasSuffix(".qq.com")
                    || domain == "tencent.com" || domain.hasSuffix(".tencent.com") {
                    cookieStore.delete(cookie)
                }
            }
        }
        let types: Set<String> = [
            WKWebsiteDataTypeCookies,
            WKWebsiteDataTypeLocalStorage,
            WKWebsiteDataTypeIndexedDBDatabases,
            WKWebsiteDataTypeSessionStorage,
        ]
        dataStore.fetchDataRecords(ofTypes: types) { records in
            let targets = records.filter { record in
                let domain = record.displayName.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                return domain == "qq.com" || domain.hasSuffix(".qq.com")
                    || domain == "tencent.com" || domain.hasSuffix(".tencent.com")
            }
            guard !targets.isEmpty else { return }
            dataStore.removeData(ofTypes: types, for: targets) {}
        }
    }

    // MARK: - 网页登录 / Cookie 导入

    // MARK: - 工具

    static let ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"

    /// 对应 wp_MusicApi 的 f()：n 初始 5381，key 取 skey/qqmusic_key —— g_tk 计算用
    static func hash5381(_ t: String) -> Int {
        var e: Double = 5381
        for unit in t.utf16 {
            e = e + Double(Self.toInt32Shift(e)) + Double(unit)
        }
        return Int(Self.toInt32(e) & 0x7FFF_FFFF)
    }

    /// JS ToInt32(d) << 5（32 位有符号截断）
    static func toInt32Shift(_ d: Double) -> Int32 {
        let u = Self.toUInt32(d)
        return Int32(bitPattern: u &* 32)
    }

    /// JS ToInt32(d)：对 2^32 取模后转有符号 32 位
    static func toInt32(_ d: Double) -> Int32 {
        Int32(bitPattern: Self.toUInt32(d))
    }

    static func toUInt32(_ d: Double) -> UInt32 {
        guard d.isFinite else { return 0 }
        let modulus = 4294967296.0
        var r = d.rounded(.towardZero).truncatingRemainder(dividingBy: modulus)
        if r < 0 { r += modulus }
        if r >= modulus { r = 0 }
        return UInt32(r)
    }

    /// URLSession and cookie callbacks are not guaranteed to run on the main
    /// thread. Keep Combine/SwiftUI-visible state changes on the main thread.
    func updatePublishedState(_ update: @escaping () -> Void) {
        if Thread.isMainThread {
            update()
        } else {
            DispatchQueue.main.async(execute: update)
        }
    }
}
