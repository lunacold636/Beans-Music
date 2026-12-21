import Foundation
import CryptoKit

final class QQMusicAPI {
    static let shared = QQMusicAPI()
    /// QQ「我的喜欢」不是“创建歌单”列表中的普通歌单，使用稳定占位 ID 进入专用加载流程。
    static let qqLikedPlaylistID = -201
    static let qqLikedCoverURL = URL(string: "https://y.gtimg.cn/mediastyle/global/img/cover_like.png")

    let base = "https://u.y.qq.com/cgi-bin/musicu.fcg"
    let searchBase = "https://c.y.qq.com/soso/fcgi-bin/search_for_qq_cp"
    let session: URLSession
    final class CachedLyricEntry: NSObject {
        let lyric: String
        let translation: String?
        init(lyric: String, translation: String?) {
            self.lyric = lyric
            self.translation = translation
        }
    }
    let lyricCache = NSCache<NSString, CachedLyricEntry>()
    let sessionFetchLock = NSLock()
    var androidSessionTask: Task<BeansAndroidSession?, Never>?
    var androidSessionTaskID: UUID?
    var androidSessionGeneration: UInt64 = 0
    static let vkeyGuidLock = NSLock()
    static var cachedVkeyGuid: String?

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        session = URLSession(configuration: config, delegate: QQRedirectCookieGuardDelegate.shared, delegateQueue: nil)
        lyricCache.countLimit = 200
    }

    static func buildURL(_ base: String, queryItems: [(String, String)]) -> String? {
        var components = URLComponents(string: base)
        components?.queryItems = queryItems.map { URLQueryItem(name: $0.0, value: $0.1) }
        return components?.url?.absoluteString
    }

    static func isCancellationError(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    // MARK: - 基础请求

    func get(_ urlString: String, referer: String = "https://y.qq.com/", cookie: String = "") async throws -> [String: Any] {
        try Task.checkCancellation()
        guard let url = URL(string: urlString) else { throw BeansAPIError.unknown("请求地址无效") }
        let startedAt = Date()
        BeansLogger.shared.log("QQ HTTP GET 开始 url=\(Self.sanitizedURL(urlString)) referer=\(referer) cookie=\(Self.cookieSummary(cookie))", level: .debug)
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 16_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 QQMusic/9.0.5", forHTTPHeaderField: "User-Agent")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue(cookie.isEmpty ? "uin=0; qqmusic_fromtag=66" : cookie, forHTTPHeaderField: "Cookie")
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            BeansLogger.shared.log("QQ HTTP GET 完成 status=\(status) bytes=\(data.count) elapsed=\(Self.elapsed(startedAt))", level: .debug)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                BeansLogger.shared.log("QQ HTTP GET 非 200 status=\(status) response=\(Self.responseSummary(data))", level: .warn)
                throw BeansAPIError.network
            }
            guard let json = parseJSON(data) else {
                let summary = Self.responseSummary(data)
                BeansLogger.shared.log("QQ HTTP GET JSON 解析失败 response=\(summary)", level: .error)
                throw BeansAPIError.decoding(summary)
            }
            BeansLogger.shared.log("QQ HTTP GET JSON 结构 \(Self.jsonSummary(json))", level: .debug)
            return json
        } catch {
            if Self.isCancellationError(error) || Task.isCancelled {
                throw error
            }
            BeansLogger.shared.log("QQ HTTP GET 异常 elapsed=\(Self.elapsed(startedAt)) error=\(error.localizedDescription)", level: .error)
            throw error
        }
    }

    /// musicu.fcg 统一入口：POST JSON body（与 wp_MusicApi 一致）；登录后附加 QQ Cookie
    func musicu(
        _ payload: [String: Any],
        cookie: String = "",
        timeout: TimeInterval = 6,
        userAgent: String = "Mozilla/5.0 (compatible; MSIE 9.0; Windows NT 6.1; WOW64; Trident/5.0)"
    ) async throws -> [String: Any] {
        try Task.checkCancellation()
        guard let body = try? JSONSerialization.data(withJSONObject: payload),
              let url = URL(string: base) else {
            throw BeansAPIError.unknown("请求参数错误")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        // musicu 偶发挂起/风控，搜索保持短超时，歌单同步允许更长时间完成回退请求。
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        if !cookie.isEmpty {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        request.httpBody = body
        let startedAt = Date()
        BeansLogger.shared.log("QQ musicu POST 开始 timeout=\(timeout)s cookie=\(Self.cookieSummary(cookie)) payload=\(Self.jsonSummary(payload))", level: .debug)
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            BeansLogger.shared.log("QQ musicu POST 完成 status=\(status) bytes=\(data.count) elapsed=\(Self.elapsed(startedAt))", level: .debug)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                BeansLogger.shared.log("QQ musicu 非 200 status=\(status) response=\(Self.responseSummary(data))", level: .warn)
                throw BeansAPIError.network
            }
            guard let json = parseJSON(data) else {
                let summary = Self.responseSummary(data)
                BeansLogger.shared.log("QQ musicu JSON 解析失败 response=\(summary)", level: .error)
                throw BeansAPIError.decoding(summary)
            }
            BeansLogger.shared.log("QQ musicu JSON 结构 \(Self.jsonSummary(json))", level: .debug)
            return json
        } catch {
            if Self.isCancellationError(error) || Task.isCancelled {
                throw error
            }
            BeansLogger.shared.log("QQ musicu 异常 elapsed=\(Self.elapsed(startedAt)) error=\(error.localizedDescription)", level: .error)
            throw error
        }
    }

    static let formURLEncodedAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    /// 表单 POST（fcg 老接口统一走这里，如 H5 评论接口；参数值做严格 RFC 3986 表单编码避免 &/=/+ 截断）
    func postForm(_ urlString: String, body: [String: Any], referer: String = "https://y.qq.com/", cookie: String = "") async throws -> [String: Any] {
        try Task.checkCancellation()
        guard let url = URL(string: urlString) else { throw BeansAPIError.unknown("请求地址无效") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 16_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 QQMusic/9.0.5", forHTTPHeaderField: "User-Agent")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue(cookie.isEmpty ? "uin=0; qqmusic_fromtag=66" : cookie, forHTTPHeaderField: "Cookie")
        let encoded = body.map { key, value -> String in
            let k = key.addingPercentEncoding(withAllowedCharacters: Self.formURLEncodedAllowed) ?? key
            let v = "\(value)".addingPercentEncoding(withAllowedCharacters: Self.formURLEncodedAllowed) ?? "\(value)"
            return "\(k)=\(v)"
        }.joined(separator: "&")
        request.httpBody = encoded.data(using: .utf8)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw BeansAPIError.network
        }
        guard let json = parseJSON(data) else {
            throw BeansAPIError.decoding(Self.responseSummary(data))
        }
        return json
    }

    /// 兼容纯 JSON 与 JSONP（`callback({...})`）两种响应；QQ 部分老接口会前置 `while(1);` 防护前缀
    func parseJSON(_ data: Data) -> [String: Any]? {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return obj
        }
        guard var text = String(data: data, encoding: .utf8) else { return nil }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("while(1);") {
            text = String(text.dropFirst("while(1);".count))
        }
        guard let start = text.firstIndex(of: "{"),
              let end = text.lastIndex(of: "}") else { return nil }
        let slice = text[start...end]
        return try? JSONSerialization.jsonObject(with: Data(slice.utf8)) as? [String: Any]
    }

    static func photoURL(_ mid: String?, size: String = "300x300") -> URL? {
        guard let mid, !mid.isEmpty else { return nil }
        return URL(string: "https://y.gtimg.cn/music/photo_new/T002R\(size)M000\(mid).jpg")
    }

    /// 歌手头像（T001 歌手模板；T002 专辑模板对歌手 mid 会 404，搜索歌手必须用 T001）
    static func singerPhotoURL(_ mid: String?, size: String = "300x300") -> URL? {
        guard let mid, !mid.isEmpty else { return nil }
        return URL(string: "https://y.gtimg.cn/music/photo_new/T001R\(size)M000\(mid).jpg")
    }

    static func normalizedQQImageURL(_ raw: Any?) -> URL? {
        guard var value = raw as? String else { return nil }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        value = value.replacingOccurrences(of: "\\/", with: "/")
        value = decodeJSONStringValue(value)
        let lower = value.lowercased()
        if lower.hasPrefix("data:image") { return nil }
        if lower.hasPrefix("http://") {
            value = "https://" + String(value.dropFirst(7))
        } else if value.hasPrefix("//") {
            value = "https:" + value
        } else if value.hasPrefix("/") {
            value = "https://y.gtimg.cn" + value
        } else if !lower.hasPrefix("https://") {
            value = "https://y.gtimg.cn/" + value.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        return URL(string: value)
            ?? value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed).flatMap(URL.init(string:))
    }

    /// 移动端通用 comm 参数（用于 DoSearchForQQMusicMobile、私人雷达、猜你喜欢、相似歌曲等接口）
    func mobileComm() -> [String: Any] {
        Self.androidCommFields(qqAuth: QQMusicAuth.shared)
    }

    /// 统一 Android comm：登录 / 续期 / 搜索 / 写接口全部复用，避免设备字段不一致。
    /// - Parameters:
    ///   - includeLogin: 是否注入 qq/authst/tmeLoginType（登录请求本身不需要）。
    ///   - includeSession: 是否注入 GetSession 得到的 uid/sid。
    ///   - extras: 额外字段（如 tmeLoginMethod），最后覆盖。
    static func androidCommFields(
        qqAuth: QQMusicAuth,
        includeLogin: Bool = true,
        includeSession: Bool = true,
        extras: [String: Any] = [:]
    ) -> [String: Any] {
        // 应急回滚：恢复旧版精简 comm（不携带 guid/aid/phonetype/session）。
        if BeansDeviceIdentity.useLegacyComm {
            var legacy: [String: Any] = [
                "ct": "11",
                "cv": "20090008",
                "v": "20090008",
                "tmeAppID": "qqmusic",
            ]
            if includeLogin, qqAuth.hasCredentials {
                let uid = qqAuth.isWeChatLogin ? qqAuth.playlistUin : qqAuth.uin
                if !uid.isEmpty && uid != "0" { legacy["qq"] = uid }
                if !qqAuth.loginKey.isEmpty { legacy["authst"] = qqAuth.loginKey }
                legacy["tmeLoginType"] = qqAuth.isWeChatLogin ? "1" : "2"
            }
            for (key, value) in extras { legacy[key] = value }
            return legacy
        }

        let guid = BeansDeviceIdentity.guid
        var comm: [String: Any] = [
            "ct": "11",
            "cv": "20090008",
            "v": "20090008",
            "chid": BeansDeviceIdentity.channelID,
            "tmeAppID": "qqmusic",
            "QIMEI36": BeansDeviceIdentity.qimei36,
            "OpenUDID": guid,
            "udid": guid,
            "OpenUDID2": BeansDeviceIdentity.openUDID2,
            "aid": BeansDeviceIdentity.aid,
            "os_ver": BeansDeviceIdentity.osVersion,
            "phonetype": BeansDeviceIdentity.phonetype,
        ]

        var identity = guid
        if includeLogin, qqAuth.hasCredentials {
            let uid = qqAuth.isWeChatLogin ? qqAuth.playlistUin : qqAuth.uin
            if !uid.isEmpty && uid != "0" {
                comm["qq"] = uid
                identity = uid
            }
            if !qqAuth.loginKey.isEmpty {
                comm["authst"] = qqAuth.loginKey
            }
            comm["tmeLoginType"] = qqAuth.isWeChatLogin ? "1" : "2"
        }

        if includeSession, let session = BeansAndroidSessionStore.shared.current {
            comm["uid"] = session.uid
            comm["sid"] = session.sid
            if identity == guid { identity = session.uid }
        }
        comm["traceid"] = "10002_\(identity)_\(Int(Date().timeIntervalSince1970))"

        for (key, value) in extras { comm[key] = value }
        return comm
    }

    /// 获取/刷新 Android 匿名会话（sid/uid）。当天有效则复用，并对并发请求合并去重；失败静默返回 nil。
    @discardableResult
    func ensureAndroidSession(force: Bool = false) async -> BeansAndroidSession? {
        guard !Task.isCancelled else { return nil }
        let store = BeansAndroidSessionStore.shared
        if !force, let cached = store.current, cached.savedToday { return cached }

        let taskID = UUID()
        let (task, previousTask, isOwner): (Task<BeansAndroidSession?, Never>, Task<BeansAndroidSession?, Never>?, Bool) = sessionFetchLock.withLock {
            if !force, let existing = androidSessionTask {
                return (existing, nil, false)
            }
            let prev = force ? androidSessionTask : nil
            androidSessionGeneration &+= 1
            let expectedGeneration = androidSessionGeneration
            let created = Task<BeansAndroidSession?, Never> { [weak self] in
                guard let self else { return nil }
                return await self.fetchAndroidSession(expectedGeneration: expectedGeneration)
            }
            androidSessionTask = created
            androidSessionTaskID = taskID
            return (created, prev, true)
        }
        previousTask?.cancel()

        let result = await task.value
        if isOwner {
            sessionFetchLock.withLock {
                if androidSessionTaskID == taskID {
                    androidSessionTask = nil
                    androidSessionTaskID = nil
                }
            }
        }
        return result
    }

    func fetchAndroidSession(expectedGeneration: UInt64? = nil) async -> BeansAndroidSession? {
        guard !Task.isCancelled else { return nil }
        let store = BeansAndroidSessionStore.shared
        let staleUID = store.current?.uid ?? ""
        let payload: [String: Any] = [
            "comm": Self.androidCommFields(
                qqAuth: QQMusicAuth.shared,
                includeLogin: false,
                includeSession: false
            ),
            "req_0": [
                "module": "music.getSession.session",
                "method": "GetSession",
                "param": ["uid": staleUID, "vkey": 0, "caller": store.current == nil ? 2 : 1],
            ],
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload),
              let url = URL(string: base) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("QQMusic 20090008(android 13)", forHTTPHeaderField: "User-Agent")
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        request.httpBody = body
        guard let (data, response) = try? await session.data(for: request),
              !Task.isCancelled,
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = parseJSON(data),
              let req = json["req_0"] as? [String: Any],
              Self.optionalInt(req["code"]) == 0,
              let reqData = req["data"] as? [String: Any],
              let sessionData = reqData["session"] as? [String: Any] else {
            return nil
        }
        let uid: String
        if let value = sessionData["uid"] as? String {
            uid = value
        } else if let value = sessionData["uid"] as? NSNumber,
                  CFGetTypeID(value) != CFBooleanGetTypeID() {
            uid = value.stringValue
        } else {
            return nil
        }
        guard let sid = sessionData["sid"] as? String, !sid.isEmpty, !uid.isEmpty else { return nil }
        if let expectedGeneration {
            let isLatest = sessionFetchLock.withLock { androidSessionGeneration == expectedGeneration }
            guard isLatest else { return nil }
        }
        let value = BeansAndroidSession(uid: uid, sid: sid, savedAt: Date().timeIntervalSince1970)
        store.update(value)
        return value
    }

    /// 移动端 musicu.fcg 请求（使用 Android 移动端 UA 与统一设备指纹）
    func mobileMusicu(
        module: String,
        method: String,
        param: [String: Any],
        timeout: TimeInterval = 10,
        throwOnBusinessError: Bool = false
    ) async throws -> [String: Any] {
        try Task.checkCancellation()
        // 先确保当日匿名会话可用（失败静默，不阻塞业务请求）。
        _ = await ensureAndroidSession()
        try Task.checkCancellation()
        guard let url = URL(string: base) else { throw BeansAPIError.unknown("请求地址无效") }
        let payload: [String: Any] = [
            "comm": mobileComm(),
            "req_0": [
                "module": module,
                "method": method,
                "param": param,
            ],
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            throw BeansAPIError.unknown("请求参数错误")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("QQMusic 20090008(android 13)", forHTTPHeaderField: "User-Agent")
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        let cookie = QQMusicAuth.shared.cookieHeader
        if !cookie.isEmpty {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        request.httpBody = body
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else {
            throw BeansAPIError.network
        }
        guard http.statusCode == 200 else {
            throw BeansAPIError.httpStatus(http.statusCode, "")
        }
        guard let json = parseJSON(data) else {
            throw BeansAPIError.decoding(Self.responseSummary(data))
        }
        if let topCode = Self.optionalInt(json["code"]), topCode != 0 {
            BeansLogger.shared.log("QQ mobileMusicu 顶层错误 \(module).\(method) code=\(topCode)", level: .warn)
            if throwOnBusinessError {
                throw BeansAPIError.unknown("QQ 接口错误 \(module).\(method)（code=\(topCode)）")
            }
        }
        if let req = json["req_0"] as? [String: Any] {
            if let reqCode = Self.optionalInt(req["code"]), reqCode != 0 {
                BeansLogger.shared.log("QQ mobileMusicu 业务错误 \(module).\(method) code=\(reqCode)", level: .warn)
                if throwOnBusinessError {
                    throw BeansAPIError.unknown("QQ 接口错误 \(module).\(method)（code=\(reqCode)）")
                }
            }
            if let dataObj = req["data"] as? [String: Any] {
                return dataObj
            }
        }
        return [:]
    }

    static func stripHighlightTags(_ raw: String) -> String {
        raw.replacingOccurrences(of: "<em>", with: "")
            .replacingOccurrences(of: "</em>", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// search_for_qq_cp 搜索 URL（未登录可用；t：0 单曲 / 8 专辑）
    func clientSearchURL(keyword: String, limit: Int, type: Int, page: Int = 1) -> URL? {
        var comps = URLComponents(string: searchBase)
        comps?.queryItems = [
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "w", value: keyword),
            URLQueryItem(name: "n", value: "\(limit)"),
            URLQueryItem(name: "p", value: "\(max(page, 1))"),
            URLQueryItem(name: "t", value: "\(type)"),
        ]
        return comps?.url
    }
}
