import Foundation

/// QQ 音乐搜索类型（musicu search_type：0 单曲 / 1 歌手 / 2 专辑 / 3 歌单 / 4 MV / 7 歌词 / 8 用户）
enum QQSearchType: Int {
    case song = 0
    case artist = 1
    case album = 2
}

/// QQ 音乐接口（搜索 / 播放地址 / 歌词 / 热搜）
/// 参考 wp_MusicApi（https://github.com/GitHub-ZC/wp_MusicApi）逆向结论：
/// - 歌曲搜索改用 client_search_cp（t=0），该接口对家庭/移动/数据中心网络均可用；
///   歌手/专辑搜索使用 musicu.fcg POST JSON（search_type 1/2），专辑空结果时自动用 client_search_cp t=8 兜底。
/// - vkey 播放地址经 musicu.fcg 获取，VIP 歌曲返回空；部分数据中心 IP 会被风控返回空，家庭网络正常。
final class QQMusicAPI {
    static let shared = QQMusicAPI()
    /// QQ「我的喜欢」不是“创建歌单”列表中的普通歌单，使用稳定占位 ID 进入专用加载流程。
    static let qqLikedPlaylistID = -201
    private static let qqLikedCoverURL = URL(string: "https://y.gtimg.cn/mediastyle/global/img/cover_like.png")

    private let base = "https://u.y.qq.com/cgi-bin/musicu.fcg"
    private let searchBase = "https://c.y.qq.com/soso/fcgi-bin/search_for_qq_cp"
    private let session: URLSession
    private final class CachedLyricEntry: NSObject {
        let lyric: String
        let translation: String?
        init(lyric: String, translation: String?) {
            self.lyric = lyric
            self.translation = translation
        }
    }
    private let lyricCache = NSCache<NSString, CachedLyricEntry>()

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        session = URLSession(configuration: config)
        lyricCache.countLimit = 200
    }

    private static func isCancellationError(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    // MARK: - 基础请求

    private func get(_ urlString: String, referer: String = "https://y.qq.com/", cookie: String = "") async throws -> [String: Any] {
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
                BeansLogger.shared.log("QQ HTTP GET JSON 解析失败 response=\(Self.responseSummary(data))", level: .error)
                let snippet = String(data: data, encoding: .utf8)?.prefix(120) ?? ""
                throw BeansAPIError.decoding(String(snippet))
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
    private func musicu(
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
                BeansLogger.shared.log("QQ musicu JSON 解析失败 response=\(Self.responseSummary(data))", level: .error)
                let snippet = String(data: data, encoding: .utf8)?.prefix(120) ?? ""
                throw BeansAPIError.decoding(String(snippet))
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

    private static let formURLEncodedAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    /// 表单 POST（fcg 老接口统一走这里，如 H5 评论接口；参数值做严格 RFC 3986 表单编码避免 &/=/+ 截断）
    private func postForm(_ urlString: String, body: [String: Any], referer: String = "https://y.qq.com/", cookie: String = "") async throws -> [String: Any] {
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
            let snippet = String(data: data, encoding: .utf8)?.prefix(120) ?? ""
            throw BeansAPIError.decoding(String(snippet))
        }
        return json
    }

    /// 兼容纯 JSON 与 JSONP（`callback({...})`）两种响应；QQ 部分老接口会前置 `while(1);` 防护前缀
    private func parseJSON(_ data: Data) -> [String: Any]? {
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

    private static func photoURL(_ mid: String?, size: String = "300x300") -> URL? {
        guard let mid, !mid.isEmpty else { return nil }
        return URL(string: "https://y.gtimg.cn/music/photo_new/T002R\(size)M000\(mid).jpg")
    }

    /// 歌手头像（T001 歌手模板；T002 专辑模板对歌手 mid 会 404，搜索歌手必须用 T001）
    private static func singerPhotoURL(_ mid: String?, size: String = "300x300") -> URL? {
        guard let mid, !mid.isEmpty else { return nil }
        return URL(string: "https://y.gtimg.cn/music/photo_new/T001R\(size)M000\(mid).jpg")
    }

    private static func normalizedQQImageURL(_ raw: Any?) -> URL? {
        guard var value = raw as? String else { return nil }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        value = value.replacingOccurrences(of: "\\/", with: "/")
        value = decodeJSONStringValue(value)
        if value.hasPrefix("data:image") { return nil }
        if value.hasPrefix("http://") {
            value = "https://" + String(value.dropFirst(7))
        } else if value.hasPrefix("//") {
            value = "https:" + value
        } else if value.hasPrefix("/") {
            value = "https://y.gtimg.cn" + value
        } else if !value.hasPrefix("https://") {
            value = "https://y.gtimg.cn/" + value.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        return URL(string: value)
            ?? value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed).flatMap(URL.init(string:))
    }

    private static let deviceGuidKey = "beans.qqmusic.fixedDeviceGuid.v1"

    /// 持久化固定单设备 GUID：整个 App 生命周期内恒定，避免 QQ 音乐判定为多台新设备触发登录设备超限。
    static var fixedDeviceGuid: String {
        if let existing = UserDefaults.standard.string(forKey: deviceGuidKey), existing.count == 32 {
            return existing
        }
        let generated = (UUID().uuidString + UUID().uuidString)
            .replacingOccurrences(of: "-", with: "")
            .prefix(32)
            .lowercased()
        let value = String(generated)
        UserDefaults.standard.set(value, forKey: deviceGuidKey)
        return value
    }

    /// 移动端通用 comm 参数（用于 DoSearchForQQMusicMobile、私人雷达、猜你喜欢、相似歌曲等接口）
    private func mobileComm() -> [String: Any] {
        let auth = QQMusicAuth.shared
        let guid = Self.fixedDeviceGuid
        var comm: [String: Any] = [
            "ct": "11",
            "cv": "20090008",
            "v": "20090008",
            "chid": "10003505",
            "tmeAppID": "qqmusic",
            "QIMEI36": "6c9d3cd110abca9b16311cee10001e717614",
            "OpenUDID": guid,
            "udid": guid,
        ]
        if auth.isLoggedIn {
            let uid = auth.isWeChatLogin ? auth.playlistUin : auth.uin
            if !uid.isEmpty && uid != "0" {
                comm["qq"] = uid
            }
            if !auth.loginKey.isEmpty {
                comm["authst"] = auth.loginKey
            }
            comm["tmeLoginType"] = auth.isWeChatLogin ? "1" : "2"
        }
        return comm
    }

    /// 移动端 musicu.fcg 请求（使用 Android 移动端 UA 与固定设备指纹）
    private func mobileMusicu(module: String, method: String, param: [String: Any], timeout: TimeInterval = 10) async throws -> [String: Any] {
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
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw BeansAPIError.network
        }
        guard let json = parseJSON(data) else {
            throw BeansAPIError.decoding("QQ mobileMusicu JSON 解析失败")
        }
        return (json["req_0"] as? [String: Any])?["data"] as? [String: Any] ?? [:]
    }

    private static func stripHighlightTags(_ raw: String) -> String {
        raw.replacingOccurrences(of: "<em>", with: "")
            .replacingOccurrences(of: "</em>", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func musicuSearchPayload(keyword: String, limit: Int, type: QQSearchType) -> [String: Any] {
        [
            "comm": mobileComm(),
            "req_1": [
                "module": "music.search.SearchCgiService",
                "method": "DoSearchForQQMusicMobile",
                "param": [
                    "searchid": "\(Int(Date().timeIntervalSince1970 * 1000))",
                    "query": keyword,
                    "num_per_page": limit,
                    "page_num": 1,
                    "search_type": type.rawValue,
                    "highlight": 0,
                    "grp": 1,
                ],
            ],
        ]
    }

    /// search_for_qq_cp 搜索 URL（未登录可用；t：0 单曲 / 8 专辑）
    private func clientSearchURL(keyword: String, limit: Int, type: Int, page: Int = 1) -> URL? {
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

    // MARK: - 搜索

    /// 搜索歌曲（优先移动端 DoSearchForQQMusicMobile + QIMEI36，稳定可用）
    func searchSongs(keyword: String, limit: Int = 30, offset: Int = 0) async throws -> [Song] {
        let pageSize = max(limit, 1)
        let page = max(offset, 0) / pageSize + 1
        let data = try await mobileMusicu(
            module: "music.search.SearchCgiService",
            method: "DoSearchForQQMusicMobile",
            param: [
                "searchid": "\(Int(Date().timeIntervalSince1970 * 1000))",
                "query": keyword,
                "search_type": 0,
                "num_per_page": pageSize,
                "page_num": page,
                "highlight": 0,
                "grp": 1,
            ]
        )
        let body = data["body"] as? [String: Any] ?? [:]
        let list = body["item_song"] as? [[String: Any]] ?? []
        let parsed = list.compactMap { song(from: $0) }
        if !parsed.isEmpty { return parsed }

        // 兜底：旧版 client_search_cp
        if let url = clientSearchURL(keyword: keyword, limit: pageSize, type: 0, page: page),
           let json = try? await get(url.absoluteString, referer: "https://y.qq.com/portal/player.html") {
            let legacyList = ((json["data"] as? [String: Any])?["song"] as? [String: Any])?["list"] as? [[String: Any]] ?? []
            return legacyList.compactMap { song(from: $0) }
        }
        return []
    }

    /// 搜索歌手（移动端 DoSearchForQQMusicMobile search_type=1 为主，支持 page 翻页）
    func searchArtists(keyword: String, limit: Int = 30, page: Int = 1) async throws -> [Artist] {
        let safePage = max(page, 1)
        if let data = try? await mobileMusicu(
            module: "music.search.SearchCgiService",
            method: "DoSearchForQQMusicMobile",
            param: [
                "searchid": "\(Int(Date().timeIntervalSince1970 * 1000))",
                "query": keyword,
                "search_type": 1,
                "num_per_page": limit,
                "page_num": safePage,
                "highlight": 0,
                "grp": 1,
            ]
        ) {
            let body = data["body"] as? [String: Any] ?? [:]
            let list = body["singer"] as? [[String: Any]] ?? []
            var artists: [Artist] = []
            for item in list {
                let rawName = item["singerName"] as? String ?? (item["name"] as? String ?? (item["title"] as? String ?? ""))
                let name = Self.stripHighlightTags(rawName)
                guard !name.isEmpty else { continue }
                let mid = item["singerMID"] as? String ?? (item["mid"] as? String)
                let numericID = item["singerID"] as? Int ?? (item["id"] as? Int ?? 0)
                artists.append(Artist(
                    id: mid ?? "qq-\(numericID)-\(name)",
                    name: name,
                    coverURL: Self.normalizedQQImageURL(item["singerPic"]) ?? Self.singerPhotoURL(mid),
                    source: .qq
                ))
            }
            if !artists.isEmpty || safePage > 1 { return artists }
        }
        guard safePage == 1 else { return [] }
        // 兜底：smartbox_new.fcg 联想接口
        if let encoded = keyword.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let url = URL(string: "https://c.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg?format=json&s_from=pc_header&type=1&key=\(encoded)"),
           let json = try? await get(url.absoluteString) {
            let singer = (json["data"] as? [String: Any])?["singer"] as? [String: Any] ?? [:]
            let list = singer["itemlist"] as? [[String: Any]] ?? []
            var artists: [Artist] = []
            for item in list.prefix(limit) {
                let name = Self.stripHighlightTags(item["name"] as? String ?? "")
                guard !name.isEmpty else { continue }
                let mid = item["mid"] as? String
                let numericID = item["id"] as? String ?? ""
                artists.append(Artist(
                    id: mid ?? "qq-\(numericID)-\(name)",
                    name: name,
                    coverURL: Self.normalizedQQImageURL(item["pic"]) ?? Self.singerPhotoURL(mid),
                    source: .qq
                ))
            }
            if !artists.isEmpty { return artists }
        }
        // 兜底 2：歌曲搜索结果里的歌手名去重
        if let songs = try? await searchSongs(keyword: keyword, limit: 40) {
            var seen = Set<String>()
            var artists: [Artist] = []
            for song in songs {
                for part in song.artists.components(separatedBy: " / ") {
                    let name = part.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty, !seen.contains(name) else { continue }
                    seen.insert(name)
                    artists.append(Artist(id: "qq-name-\(name)", name: name, coverURL: nil, source: .qq))
                    if artists.count >= limit { break }
                }
                if artists.count >= limit { break }
            }
            if !artists.isEmpty { return artists }
        }
        return []
    }

    /// 搜索专辑（移动端 DoSearchForQQMusicMobile search_type=2 为主，支持 page 翻页）
    func searchAlbums(keyword: String, limit: Int = 30, page: Int = 1) async throws -> [Album] {
        let safePage = max(page, 1)
        if let data = try? await mobileMusicu(
            module: "music.search.SearchCgiService",
            method: "DoSearchForQQMusicMobile",
            param: [
                "searchid": "\(Int(Date().timeIntervalSince1970 * 1000))",
                "query": keyword,
                "search_type": 2,
                "num_per_page": limit,
                "page_num": safePage,
                "highlight": 0,
                "grp": 1,
            ]
        ) {
            let body = data["body"] as? [String: Any] ?? [:]
            let list = body["item_album"] as? [[String: Any]] ?? []
            if !list.isEmpty || safePage > 1 {
                return parseAlbumItems(list)
            }
        }
        if let url = clientSearchURL(keyword: keyword, limit: limit, type: 8, page: safePage),
           let json = try? await get(url.absoluteString, referer: "https://y.qq.com/portal/player.html") {
            let list = ((json["data"] as? [String: Any])?["album"] as? [String: Any])?["list"] as? [[String: Any]] ?? []
            if !list.isEmpty {
                return parseAlbumItems(list)
            }
        }
        return []
    }

    private func parseAlbumItems(_ items: [[String: Any]]) -> [Album] {
        var albums: [Album] = []
        for item in items {
            let rawName = item["name"] as? String ?? (item["albumname"] as? String ?? item["albumName"] as? String ?? "")
            let name = Self.stripHighlightTags(rawName)
            guard !name.isEmpty else { continue }
            let mid = item["albummid"] as? String ?? (item["mid"] as? String ?? item["albumMID"] as? String)
            let pmid = item["pmid"] as? String ?? mid
            let singer = (item["singer"] as? [[String: Any]]) ?? (item["singer_list"] as? [[String: Any]]) ?? []
            var artistName = singer.compactMap { $0["name"] as? String }.joined(separator: " / ")
            if artistName.isEmpty {
                artistName = Self.stripHighlightTags(item["singer"] as? String ?? (item["singerName"] as? String ?? ""))
            }
            let numericID = item["id"] as? Int ?? 0
            albums.append(Album(
                id: mid ?? "qq-album-\(numericID)-\(name)",
                name: name,
                artistName: artistName,
                coverURL: Self.photoURL(pmid) ?? Self.normalizedQQImageURL(item["pic"]),
                source: .qq,
                trackCount: item["song_num"] as? Int ?? (item["total"] as? Int)
            ))
        }
        return albums
    }

    /// QQ 音乐热搜词
    func hotKeys(limit: Int = 10) async throws -> [String] {
        let url = "https://c.y.qq.com/splcloud/fcgi-bin/gethotkey.fcg?format=json&inCharset=utf8&outCharset=utf-8"
        let json = try await get(url)
        let data = json["data"] as? [String: Any] ?? [:]
        let hots = data["hotkey"] as? [[String: Any]] ?? []
        return hots.compactMap { $0["k"] as? String }.prefix(limit).map { $0 }
    }

    // MARK: - 歌单管理（双向同步：创建 / 删除 / 收藏 / 增删歌曲 / 我喜欢）

    private static let androidWriteUserAgent = "QQMusic 20090008(android 13)"

    /// Android 客户端风格写接口 comm（所有值为字符串，与官方客户端 / qqmusic_api 一致，支持微信与 QQ 登录态）。
    private static func writeComm(qqAuth: QQMusicAuth) -> [String: Any] {
        let uinStr = qqAuth.isWeChatLogin ? qqAuth.playlistUin : qqAuth.uin
        var comm: [String: Any] = [
            "ct": "11",
            "cv": "20090008",
            "v": "20090008",
            "tmeAppID": "qqmusic",
            "tmeLoginType": qqAuth.isWeChatLogin ? "1" : "2",
        ]
        if let num = Int(uinStr), num > 0 {
            comm["qq"] = uinStr
        }
        let key = qqAuth.loginKey
        if !key.isEmpty {
            comm["authst"] = key
        }
        return comm
    }

    /// Web Cookie 风格写接口兜底 comm（适配纯网页 Cookie 登录态）。
    private static func webWriteComm(qqAuth: QQMusicAuth) -> [String: Any] {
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

    private func resolveNumericSongID(for song: Song, qqAuth: QQMusicAuth) async -> Int {
        if song.id > 0 { return song.id }
        guard let mid = song.qqMid, !mid.isEmpty else { return 0 }
        let payload: [String: Any] = [
            "comm": ["ct": 24, "cv": 0, "uin": qqAuth.isLoggedIn ? qqAuth.uin : "0"],
            "songinfo": [
                "module": "music.pf_song_detail_svr",
                "method": "get_song_detail_yqq",
                "param": ["song_mid": mid],
            ],
        ]
        guard let json = try? await musicu(payload, cookie: qqAuth.isLoggedIn ? qqAuth.cookieHeader : ""),
              let block = json["songinfo"] as? [String: Any],
              let data = block["data"] as? [String: Any],
              let track = data["track_info"] as? [String: Any] else { return 0 }
        return Self.integerValue(track["id"])
    }

    /// 创建 QQ 云端自建歌单（优先官方 musicu PlaylistBaseWrite.AddPlaylist，失败回退 create_playlist.fcg）
    func createPlaylist(name: String) async throws -> Bool {
        let qqAuth = QQMusicAuth.shared
        guard qqAuth.isLoggedIn else { return false }
        let payload: [String: Any] = [
            "comm": Self.writeComm(qqAuth: qqAuth),
            "req_1": [
                "module": "music.musicasset.PlaylistBaseWrite",
                "method": "AddPlaylist",
                "param": ["dirName": name],
            ],
        ]
        if let json = try? await musicu(payload, cookie: qqAuth.playlistCookieHeader, timeout: 15, userAgent: Self.androidWriteUserAgent),
           let req = json["req_1"] as? [String: Any],
           Self.optionalInt(req["code"]) == 0,
           let data = req["data"] as? [String: Any] {
            let dirID = Self.optionalInt(data["dirId"]) ?? 0
            let retCode = Self.optionalInt(data["retCode"])
            if dirID > 0 || retCode == 0 {
                BeansLogger.shared.log("QQ 云端新建歌单成功（musicu）：\(name) dirId=\(dirID)", level: .info)
                return true
            }
        }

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

    /// 宽松提取接口 code（兼容 Int / String / "code":"0" 等形态）
    private static func extractCode(_ json: [String: Any]) -> Int? {
        if let n = json["code"] as? Int { return n }
        if let s = json["code"] as? String, let n = Int(s) { return n }
        if let n = json["ret"] as? Int { return n }
        if let s = json["ret"] as? String, let n = Int(s) { return n }
        return nil
    }

    /// 删除 QQ 云端自建歌单（需要真实 dirid；优先官方 musicu PlaylistBaseWrite.DelPlaylist，失败回退 JSON 版 fcg_fav_modsongdir）
    func deletePlaylist(dirid: Int) async throws -> Bool {
        let qqAuth = QQMusicAuth.shared
        guard qqAuth.isLoggedIn, dirid > 0, dirid != 201 else { return false }
        let payload: [String: Any] = [
            "comm": Self.writeComm(qqAuth: qqAuth),
            "req_1": [
                "module": "music.musicasset.PlaylistBaseWrite",
                "method": "DelPlaylist",
                "param": ["dirId": dirid],
            ],
        ]
        if let json = try? await musicu(payload, cookie: qqAuth.playlistCookieHeader, timeout: 15, userAgent: Self.androidWriteUserAgent),
           let req = json["req_1"] as? [String: Any],
           Self.optionalInt(req["code"]) == 0,
           let data = req["data"] as? [String: Any] {
            let deletedDirID = Self.optionalInt(data["dirId"]) ?? 0
            let retCode = Self.optionalInt(data["retCode"])
            if deletedDirID > 0 || retCode == 0 {
                BeansLogger.shared.log("QQ 云端删除歌单成功（musicu）：dirid=\(dirid)", level: .info)
                return true
            }
        }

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
        guard qqAuth.isLoggedIn, dissid > 0 else { return false }
        var euin = qqAuth.encryptUin
        if euin.isEmpty {
            _ = try? await favoriteSongs(limit: 1)
            euin = qqAuth.encryptUin
        }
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

    private func modifyPlaylistSongs(dirid: Int, tid: Int, songs: [Song], add: Bool) async throws -> Bool {
        let qqAuth = QQMusicAuth.shared
        guard qqAuth.isLoggedIn, dirid > 0, !songs.isEmpty else { return false }
        var songInfos: [[String: Any]] = []
        for song in songs {
            let sid = await resolveNumericSongID(for: song, qqAuth: qqAuth)
            if sid > 0 {
                songInfos.append(["songId": sid, "songType": 0])
            }
        }
        guard !songInfos.isEmpty else {
            BeansLogger.shared.log("QQ 云端歌单\(add ? "添加" : "移除")歌曲失败：未能解析歌曲数字 ID dirid=\(dirid)", level: .warn)
            return false
        }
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
        let pageSize = 300
        let targetLimit = limit > 0 ? limit : Int.max
        let identities = qqAuth.playlistIdentityCandidates.map(Self.maskedIdentity).joined(separator: ",")
        BeansLogger.shared.log("QQ 我的喜欢加载开始 limit=\(limit <= 0 ? "无上限" : String(limit)) loggedIn=\(qqAuth.isLoggedIn) identities=[\(identities)] playlistUin=\(Self.maskedIdentity(qqAuth.playlistUin)) gtk=已计算", level: .info)
        guard qqAuth.isLoggedIn else {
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
                guard let json = try? await musicu(pagePayload, cookie: cookie, timeout: 20) else {
                    try Task.checkCancellation()
                    break
                }
                if let req = json["req_1"] as? [String: Any],
                   let data = req["data"] as? [String: Any] {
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
        if let favJson = try? await get(legacyFavURL, referer: "https://y.qq.com/n/yqq/playlist", cookie: qqAuth.cookieHeader),
           let mapid = Self.likedMapID(favJson), mapid > 1000 {
            try Task.checkCancellation()
            BeansLogger.shared.log("QQ 我的喜欢旧接口成功 mapid=\(mapid)", level: .info)
            let detailURL = "https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg?type=1&json=1&utf8=1&onlysong=0&new_format=1&disstid=\(mapid)&loginUin=0&hostUin=0&format=json&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0"
            if let detailJson = try? await get(detailURL, referer: "https://y.qq.com/", cookie: qqAuth.cookieHeader),
               let cdlist = detailJson["cdlist"] as? [[String: Any]],
               let rawSongs = cdlist.first?["songlist"] as? [[String: Any]] {
                let songs = rawSongs.prefix(targetLimit).compactMap { song(from: Self.unwrapQQSong($0)) }
                BeansLogger.shared.log("QQ 我的喜欢旧详情 mapid=\(mapid) cdlist=\(cdlist.count) rawSongs=\(rawSongs.count) parsedSongs=\(songs.count)", level: songs.isEmpty ? .warn : .info)
                if !songs.isEmpty && (limit > 0 || rawSongs.count < pageSize) { return songs }
            }
        }

        for identity in identityCandidates {
            try Task.checkCancellation()
            let favURL = "https://c.y.qq.com/splcloud/fcgi-bin/fcg_musiclist_getmyfav.fcg?dirid=201&dirinfo=1&uin=\(identity)&loginUin=\(identity)&hostUin=0&g_tk=\(qqAuth.gtk)&format=json&utf8=1"
            for cookie in cookieCandidates {
                try Task.checkCancellation()
                guard let favJson = try? await get(favURL, referer: "https://y.qq.com/n/ryqq_v2/profile/create", cookie: cookie) else {
                    try Task.checkCancellation()
                    continue
                }
                let songs = Self.favoriteSongArray(from: favJson)
                    .prefix(targetLimit)
                    .compactMap { song(from: ($0["track_info"] as? [String: Any]) ?? $0) }
                BeansLogger.shared.log("QQ 我的喜欢带身份接口 identity=\(Self.maskedIdentity(identity)) raw=\(Self.favoriteSongArray(from: favJson).count) parsed=\(songs.count)", level: songs.isEmpty ? .warn : .info)
                if !songs.isEmpty { return songs }
            }
        }

        try Task.checkCancellation()
        guard let mapid = await likedPlaylistID(qqAuth: qqAuth, cookies: cookieCandidates), mapid > 1000 else {
            try Task.checkCancellation()
            BeansLogger.shared.log("QQ 我的喜欢歌单解析失败：未找到真实歌单 ID", level: .error)
            return []
        }
        let fallbackLimit = limit > 0 ? limit : pageSize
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
    private func likedPlaylistID(qqAuth: QQMusicAuth, cookies: [String]) async -> Int? {
        let favURL = "https://c.y.qq.com/splcloud/fcgi-bin/fcg_musiclist_getmyfav.fcg?dirid=201&dirinfo=1&g_tk=\(qqAuth.gtk)&format=json&utf8=1"
        for cookie in cookies {
            guard !Task.isCancelled else { return nil }
            guard let favJson = try? await get(favURL, referer: "https://y.qq.com/n/yqq/playlist", cookie: cookie) else { continue }
            if let id = Self.likedMapID(favJson), id > 1000 { return id }

            let data = favJson["data"] as? [String: Any] ?? favJson
            if let first = (data["cdlist"] as? [[String: Any]])?.first {
                let id = Self.integerValue(first["dissid"] ?? first["diss_id"])
                if id > 1000 { return id }
            }
        }

        let identities = qqAuth.playlistIdentityCandidates
        for identity in identities {
            guard !Task.isCancelled else { return nil }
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
                guard !Task.isCancelled else { return nil }
                guard let json = try? await musicu(payload, cookie: cookie, timeout: 15) else { continue }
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
    private static func likedMapID(_ json: [String: Any]) -> Int? {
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
    private static func favoriteSongArray(from json: [String: Any]) -> [[String: Any]] {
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
    private static func unwrapQQSong(_ item: [String: Any]) -> [String: Any] {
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

    // MARK: - 播放 / 歌词

    /// 指定音质获取播放地址（br: M800=320kbps 高质量 / M500=128kbps 低质量），下载用
    func songURL(songmid: String, mediaMid: String? = nil, br: String) async throws -> String? {
        let qqAuth = QQMusicAuth.shared
        let uin = qqAuth.isLoggedIn ? qqAuth.uin : "0"
        let loginKey = qqAuth.isLoggedIn ? qqAuth.loginKey : ""
        let guid = Self.deviceGuid
        let resolvedMediaMid = await resolveMediaMid(songmid: songmid, provided: mediaMid, qqAuth: qqAuth)
        return try await vkeyURL(songmid: songmid, mediaMid: resolvedMediaMid, br: br, uin: uin, loginKey: loginKey, guid: guid, qqAuth: qqAuth)
    }

    struct SongURLResult {
        let url: String
        let br: String
        let attemptedBRs: [String]
    }

    /// 通过 vkey 获取 QQ 音乐播放地址（对齐 wp_MusicApi：GET + data JSON + filename + CDN 分发）。
    /// 优先请求当前官方音质；会员歌曲在目标档位不可用时，继续尝试兼容档位。
    func songURL(
        songmid: String,
        mediaMid: String? = nil,
        quality: BeansAudioQuality = .current
    ) async throws -> String? {
        let qqAuth = QQMusicAuth.shared
        let uin = qqAuth.isLoggedIn ? qqAuth.uin : "0"
        let loginKey = qqAuth.isLoggedIn ? qqAuth.loginKey : ""
        let guid = Self.deviceGuid
        let resolvedMediaMid = await resolveMediaMid(songmid: songmid, provided: mediaMid, qqAuth: qqAuth)
        let preferredBR = Self.qqBR(for: quality)
        let fallbackBRs = Self.downwardBRChain(startingAt: preferredBR)
        // 独家 VIP 曲库并不保证所有档位都存在；仅向下兼容降级，不反向升档。
        for br in fallbackBRs {
            if let url = try await vkeyURL(songmid: songmid, mediaMid: resolvedMediaMid, br: br, uin: uin, loginKey: loginKey, guid: guid, qqAuth: qqAuth) {
                return url
            }
        }
        return nil
    }

    /// 返回 QQ 实际命中的 BR，供播放器在 AVPlayer 真正失败时继续向下切换。
    func songURLResult(
        songmid: String,
        mediaMid: String? = nil,
        quality: BeansAudioQuality = .current
    ) async throws -> SongURLResult? {
        let qqAuth = QQMusicAuth.shared
        let uin = qqAuth.isLoggedIn ? qqAuth.uin : "0"
        let loginKey = qqAuth.isLoggedIn ? qqAuth.loginKey : ""
        let guid = Self.deviceGuid
        let resolvedMediaMid = await resolveMediaMid(songmid: songmid, provided: mediaMid, qqAuth: qqAuth)
        let preferredBR = Self.qqBR(for: quality)
        let fallbackBRs = Self.downwardBRChain(startingAt: preferredBR)
        var attemptedBRs: [String] = []
        for br in fallbackBRs {
            attemptedBRs.append(br)
            if let url = try await vkeyURL(
                songmid: songmid,
                mediaMid: resolvedMediaMid,
                br: br,
                uin: uin,
                loginKey: loginKey,
                guid: guid,
                qqAuth: qqAuth
            ) {
                return SongURLResult(url: url, br: br, attemptedBRs: attemptedBRs)
            }
        }
        return nil
    }

    private static func downwardBRChain(startingAt br: String) -> [String] {
        switch br.uppercased() {
        case "F000": return ["F000", "M800", "M500", "C400"]
        case "M800": return ["M800", "M500", "C400"]
        case "M500": return ["M500", "C400"]
        case "C400": return ["C400"]
        default: return [br, "M800", "M500", "C400"]
        }
    }

    /// 兼容旧调用方：使用当前官方播放音质。
    func songURL(songmid: String, mediaMid: String? = nil) async throws -> String? {
        try await songURL(songmid: songmid, mediaMid: mediaMid, quality: .current)
    }

    /// 搜索接口经常不返回 file.media_mid；独家 VIP 歌曲的 media_mid 又常与 songmid 不同，必须补拉详情。
    private func resolveMediaMid(songmid: String, provided: String?, qqAuth: QQMusicAuth) async -> String {
        if let provided, !provided.isEmpty { return provided }
        let payload: [String: Any] = [
            "comm": ["ct": 24, "cv": 0, "uin": qqAuth.isLoggedIn ? qqAuth.uin : "0"],
            "songinfo": [
                "module": "music.pf_song_detail_svr",
                "method": "get_song_detail_yqq",
                "param": ["song_mid": songmid],
            ],
        ]
        guard let json = try? await musicu(payload, cookie: qqAuth.isLoggedIn ? qqAuth.cookieHeader : ""),
              let block = json["songinfo"] as? [String: Any],
              let data = block["data"] as? [String: Any],
              let track = data["track_info"] as? [String: Any],
              let file = track["file"] as? [String: Any],
              let mediaMid = file["media_mid"] as? String,
              !mediaMid.isEmpty else {
            BeansLogger.shared.log("QQ 歌曲详情未返回 media_mid，回退 songmid", level: .debug)
            return songmid
        }
        BeansLogger.shared.log("QQ 歌曲详情：media_mid=已获取 是否不同=\(mediaMid == songmid ? "否" : "是")", level: .debug)
        return mediaMid
    }

    /// 单次 vkey 请求（GET musicu.fcg，data 参数格式与 wp_MusicApi 完全一致）
    private func vkeyURL(songmid: String, mediaMid: String?, br: String, uin: String, loginKey: String, guid: String, qqAuth: QQMusicAuth) async throws -> String? {
        // 音质与扩展名：M500/M800 为 mp3，F000（无损）为 flac
        let ext: String
        if br.hasPrefix("F") {
            ext = "flac"
        } else if br.hasPrefix("C") {
            ext = "m4a"
        } else {
            ext = "mp3"
        }
        let preferredMid = (mediaMid?.isEmpty == false ? mediaMid : nil) ?? songmid
        // QQ 官方 Web 格式为 prefix + songmid + media_mid；其余格式用于兼容不同年代接口。
        var filenames = [
            "\(br)\(songmid)\(preferredMid).\(ext)",
            "\(br)\(preferredMid).\(ext)",
            "\(br)\(songmid)\(songmid).\(ext)",
            "\(br)\(songmid).\(ext)",
        ]
        var seenFilenames = Set<String>()
        filenames = filenames.filter { seenFilenames.insert($0).inserted }

        // 优先走 Android `music.vkey.GetVkey.UrlGetVkey`（与登录/续期/搜索保持同一 Android 协议栈，降低跨端风控）
        if let androidURL = try? await androidVkeyURL(
            songmid: songmid,
            filenames: filenames,
            br: br,
            uin: uin,
            guid: guid,
            qqAuth: qqAuth
        ) {
            return androidURL
        }

        let param: [String: Any] = [
            "filename": filenames,
            "guid": guid,
            "songmid": Array(repeating: songmid, count: filenames.count),
            "songtype": Array(repeating: 0, count: filenames.count),
            "uin": uin,
            "loginflag": qqAuth.isLoggedIn ? 1 : 0,
            "platform": "20",
        ]
        var comm: [String: Any] = [
            "uin": Int(uin) ?? 0,
            "format": "json",
            "ct": loginKey.isEmpty ? 24 : 19,
            "cv": 0,
            "g_tk": qqAuth.gtk,
        ]
        if !loginKey.isEmpty { comm["authst"] = loginKey }
        let payload: [String: Any] = [
            "comm": comm,
            "req": [
                "module": "CDN.SrfCdnDispatchServer",
                "method": "GetCdnDispatch",
                "param": ["guid": guid, "calltype": 0, "userip": ""],
            ],
            "req_0": [
                "module": "vkey.GetVkeyServer",
                "method": "CgiGetVkey",
                "param": param,
            ],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let dataString = String(data: data, encoding: .utf8),
              var comps = URLComponents(string: "https://u.y.qq.com/cgi-bin/musicu.fcg") else { return nil }
        comps.queryItems = [
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "data", value: dataString),
        ]
        guard let url = comps.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:80.0) Gecko/20100101 Firefox/80.0", forHTTPHeaderField: "User-Agent")
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://y.qq.com", forHTTPHeaderField: "Origin")
        request.setValue(qqAuth.isLoggedIn ? qqAuth.cookieHeader : "uin=0; qqmusic_fromtag=66", forHTTPHeaderField: "Cookie")
        let (responseData, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let json = parseJSON(responseData),
              let req = json["req_0"] as? [String: Any],
              let reqData = req["data"] as? [String: Any] else { return nil }
        return try await resolvePlayableVkeyURL(from: reqData, br: br, qqAuth: qqAuth)
    }

    private func androidVkeyURL(
        songmid: String,
        filenames: [String],
        br: String,
        uin: String,
        guid: String,
        qqAuth: QQMusicAuth
    ) async throws -> String? {
        let param: [String: Any] = [
            "uin": uin,
            "filename": filenames,
            "guid": guid,
            "songmid": Array(repeating: songmid, count: filenames.count),
            "songtype": Array(repeating: 0, count: filenames.count),
            "ctx": 0,
        ]
        let reqData = try await mobileMusicu(
            module: "music.vkey.GetVkey",
            method: "UrlGetVkey",
            param: param,
            timeout: 12
        )
        return try await resolvePlayableVkeyURL(from: reqData, br: br, qqAuth: qqAuth)
    }

    private func resolvePlayableVkeyURL(from reqData: [String: Any], br: String, qqAuth: QQMusicAuth) async throws -> String? {
        guard let infos = reqData["midurlinfo"] as? [[String: Any]] else { return nil }
        let playableInfos = infos.filter { ($0["purl"] as? String)?.isEmpty == false }
        guard !playableInfos.isEmpty else {
            let result = infos.first?["result"] ?? "unknown"
            BeansLogger.shared.log("QQ vkey 无可播地址：音质=\(br) result=\(result) 已登录=\(qqAuth.isLoggedIn ? "是" : "否")", level: .debug)
            return nil
        }
        let sips = reqData["sip"] as? [String] ?? []
        let cdnBases = Array(Self.qqCDNBases(from: sips).prefix(3))
        var indeterminateCandidate: String?
        for info in playableInfos.prefix(2) {
            guard let purl = info["purl"] as? String, !purl.isEmpty else { continue }
            let candidateURLs: [String]
            if purl.hasPrefix("http") {
                candidateURLs = [purl]
            } else {
                candidateURLs = cdnBases.map { base in
                    let secureBase = base.hasPrefix("http://") ? "https://" + String(base.dropFirst("http://".count)) : base
                    let suffix = purl.hasPrefix("/") ? String(purl.dropFirst()) : purl
                    return secureBase + suffix
                }
            }
            for candidate in candidateURLs {
                try Task.checkCancellation()
                guard let url = URL(string: candidate) else { continue }
                switch await probeAudioURL(url, cookie: qqAuth.isLoggedIn ? qqAuth.cookieHeader : "") {
                case .playable:
                    let filename = info["filename"] as? String ?? "unknown"
                    BeansLogger.shared.log("QQ 音频地址验证成功：音质=\(br) 文件=\(filename)", level: .debug)
                    return candidate
                case .forbidden:
                    // 明确 403/404/HTML 的候选绝不兜底保留，继续检查下一候选或降级 BR。
                    continue
                case .indeterminate:
                    indeterminateCandidate = indeterminateCandidate ?? candidate
                }
            }
        }
        // 仅在网络波动或节点不支持 Range 探测（非明确 403/404）时保留地址交给 AVPlayer 验证。
        if let indeterminateCandidate {
            BeansLogger.shared.log("QQ CDN 预探测超时或不支持 Range，保留地址交给 AVPlayer：音质=\(br)", level: .debug)
            return indeterminateCandidate
        }
        BeansLogger.shared.log("QQ vkey 返回地址但 CDN 验证失败：音质=\(br) 候选=\(playableInfos.count)", level: .debug)
        return nil
    }

    private enum AudioProbeResult {
        case playable
        case forbidden
        case indeterminate
    }

    /// 在交给 AVPlayer 前验证 CDN，避免 purl 非空但实际 404 的假成功地址。
    private func probeAudioURL(_ url: URL, cookie: String) async -> AudioProbeResult {
        var request = URLRequest(url: url)
        request.timeoutInterval = 3.5
        request.setValue("bytes=0-2047", forHTTPHeaderField: "Range")
        request.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:80.0) Gecko/20100101 Firefox/80.0", forHTTPHeaderField: "User-Agent")
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://y.qq.com", forHTTPHeaderField: "Origin")
        if !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else {
            // 超时、TLS/CDN 节点暂时不支持 Range 等情况不能证明会员地址失效，
            // 交给 AVPlayer 继续尝试，避免把有效地址错误降级到最低音质。
            return .indeterminate
        }
        if [403, 404, 410, 451].contains(http.statusCode) {
            return .forbidden
        }
        guard http.statusCode == 200 || http.statusCode == 206, !data.isEmpty else {
            return .indeterminate
        }
        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if contentType.contains("text/html") || contentType.contains("application/json") {
            return .forbidden
        }
        return .playable
    }

    /// 固定设备 GUID（持久化）：vkey 与 guid 强相关，随机 guid 会导致播放地址失效
    private static var deviceGuid: String {
        let key = "beans.qqmusic.guid.v1"
        if let saved = UserDefaults.standard.string(forKey: key), !saved.isEmpty {
            return saved
        }
        let guid = String(format: "%09d", Int.random(in: 100000000...999999999))
        UserDefaults.standard.set(guid, forKey: key)
        return guid
    }

    private static func qqBR(for quality: BeansAudioQuality) -> String {
        switch quality {
        case .standard: return "M500"
        case .higher, .exhigh: return "M800"
        case .lossless, .hires: return "F000"
        }
    }

    /// 常见官方音频 CDN 域名列表，供 AVPlayer 单节点连接失败时同音质切节点重试。
    static let qqAudioFallbackHosts: [String] = [
        "isure.stream.qqmusic.qq.com",
        "dl.stream.qqmusic.qq.com",
        "ws.stream.qqmusic.qq.com",
        "streamoc.music.tc.qq.com",
    ]

    /// 保留相同 vkey 与路径，切换到下一个未尝试的官方 CDN 域名（避免因单节点 -1004 直接降级音质）。
    static func alternateCDNURL(for url: URL, excludingHosts: Set<String>) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let excluded = Set(excludingHosts.map { $0.lowercased() })
        for host in qqAudioFallbackHosts where !excluded.contains(host.lowercased()) {
            components.scheme = "https"
            components.host = host
            if let candidate = components.url {
                return candidate
            }
        }
        return nil
    }

    /// QQ 返回的 SIP 可能只包含当前分配到的节点。保留官方节点的同时补充
    /// 常见备用 CDN，避免会员地址只落到一个临时失效节点。
    private static func qqCDNBases(from sips: [String]) -> [String] {
        let fallbacks = qqAudioFallbackHosts.map { "https://\($0)/" }
        var result: [String] = []
        var seen = Set<String>()
        for raw in sips + fallbacks {
            var base = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !base.isEmpty else { continue }
            if !base.hasPrefix("http://") && !base.hasPrefix("https://") {
                base = "https://" + base
            }
            if !base.hasSuffix("/") {
                base += "/"
            }
            let key = base.lowercased()
            if seen.insert(key).inserted {
                result.append(base)
            }
        }
        return result
    }

    /// QQ 音乐歌词与翻译（LRC 文本，带内存缓存避免视图重绘重复拉取）
    /// 优先走 `music.musichallSong.PlayLyricInfo.GetPlayLyricInfo`（返回完整 `trans` 翻译），失败回退旧 `fcg_query_lyric_new.fcg`。
    func lyricWithTranslation(songmid: String) async throws -> (lyric: String, translation: String?)? {
        let cacheKey = songmid as NSString
        if let cached = lyricCache.object(forKey: cacheKey) {
            return (cached.lyric, cached.translation)
        }

        let payload: [String: Any] = [
            "comm": ["ct": 24, "cv": 0],
            "req": [
                "module": "music.musichallSong.PlayLyricInfo",
                "method": "GetPlayLyricInfo",
                "param": [
                    "songMID": songmid,
                    "trans": 1,
                    "roma": 1,
                    "qrc": 0,
                    "crypt": 0,
                    "trans_t": 0,
                    "roma_t": 0,
                ],
            ],
        ]
        if let json = try? await musicu(payload, cookie: QQMusicAuth.shared.cookieHeader),
           let req = json["req"] as? [String: Any],
           let data = req["data"] as? [String: Any],
           let rawLyric = Self.decodeLyricPayload(data["lyric"] as? String),
           !rawLyric.isEmpty {
            let decodedTrans = Self.decodeLyricPayload(data["trans"] as? String)
            let trans = (decodedTrans?.isEmpty == false) ? decodedTrans : nil
            lyricCache.setObject(CachedLyricEntry(lyric: rawLyric, translation: trans), forKey: cacheKey)
            return (rawLyric, trans)
        }

        guard let mid = songmid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
        let url = "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg?songmid=\(mid)&format=json&nobase64=1&g_tk=5381"
        let json = try await get(url, referer: "https://y.qq.com/portal/player.html")
        guard let rawLyric = json["lyric"] as? String, !rawLyric.isEmpty else { return nil }
        let lyric = Self.decodeHTMLEntities(rawLyric)
        let rawTrans = (json["trans"] as? String).map(Self.decodeHTMLEntities)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let trans = (rawTrans?.isEmpty == false) ? rawTrans : nil
        lyricCache.setObject(CachedLyricEntry(lyric: lyric, translation: trans), forKey: cacheKey)
        return (lyric, trans)
    }

    private static func decodeLyricPayload(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let decoded: String
        if let data = Data(base64Encoded: trimmed, options: .ignoreUnknownCharacters),
           let text = String(data: data, encoding: .utf8),
           !text.isEmpty {
            decoded = text
        } else {
            decoded = trimmed
        }
        return decodeHTMLEntities(decoded).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&#32;", with: " ")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }

    /// QQ 音乐歌词（LRC 文本，兼容旧调用）
    func lyric(songmid: String) async throws -> String? {
        try await lyricWithTranslation(songmid: songmid)?.lyric
    }

    // MARK: - 评论区 / 排行榜 / 推荐 / 歌单

    /// QQ 音乐评论分页（fcg_global_comment_h5；topid 必须用数字 songid 并带 cid/reqtype，用 songmid 会返回空）
    /// pagenum 从 0 开始；热评只在第一页返回，翻页只取普通评论
    struct QQCommentPage {
        let comments: [SongComment]
        let total: Int
    }

    func comments(songID: Int, limit: Int = 25, pagenum: Int = 0) async throws -> QQCommentPage {
        let json = try await postForm("https://c.y.qq.com/base/fcgi-bin/fcg_global_comment_h5.fcg?format=json&cid=205360772&reqtype=2", body: [
            "biztype": 1,
            "topid": songID,
            "LoginUin": 0,
            "cmd": 8,
            "pagenum": max(pagenum, 0),
            "pagesize": min(max(limit, 1), 25)
        ])
        let hot = pagenum == 0 ? (((json["hot_comment"] as? [String: Any])?["commentlist"] as? [[String: Any]]) ?? []) : []
        let normal = ((json["comment"] as? [String: Any])?["commentlist"] as? [[String: Any]]) ?? []
        let commentTotal = ((json["comment"] as? [String: Any])?["commenttotal"] as? Int) ?? 0
        var seen = Set<String>()
        var result: [SongComment] = []
        let taggedItems: [(item: [String: Any], isHot: Bool)] =
            hot.map { ($0, true) } + normal.map { ($0, false) }
        for (item, isHotItem) in taggedItems {
            let rootID = item["rootcommentid"] as? String ?? ""
            let commentID = item["commentid"] as? String ?? ""
            let key = rootID + "_" + commentID
            guard !key.isEmpty, !seen.contains(key) else { continue }
            seen.insert(key)
            var content = Self.decodeCommentEmoji(item["rootcommentcontent"] as? String ?? "")
            content = content.replacingOccurrences(of: "\\n", with: "\n")
            guard !content.isEmpty else { continue }
            var nick = item["nick"] as? String ?? ""
            if nick.isEmpty { nick = item["rootcommentnick"] as? String ?? "" }
            if nick.hasPrefix("@") { nick = String(nick.dropFirst()) }
            let avatar = item["avatarurl"] as? String ?? ""
            let time = item["time"] as? TimeInterval ?? 0
            result.append(SongComment(
                id: key.hashValue,
                content: content,
                nickname: nick,
                avatarURL: avatar.isEmpty ? nil : URL(string: avatar),
                time: time > 0 ? Date(timeIntervalSince1970: time) : Date(),
                likedCount: item["praisenum"] as? Int ?? 0,
                isHot: isHotItem
            ))
        }
        return QQCommentPage(comments: result, total: commentTotal)
    }

    /// QQ 评论表情解码（[em]eXXXXXX[/em] → 对应 Unicode 表情）
    private static let commentEmojis: [String: String] = [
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
    private static func decodeCommentEmoji(_ raw: String) -> String {
        var text = raw
        while let range = text.range(of: #"\[em\]e\d+\[/em\]"#, options: .regularExpression) {
            let token = String(text[range])
            let code = token.replacingOccurrences(of: "[em]", with: "").replacingOccurrences(of: "[/em]", with: "")
            text.replaceSubrange(range, with: commentEmojis[code] ?? "")
        }
        return text
    }

    /// QQ 峰尖榜总览（榜单列表在响应的 data.topList，字段为 topTitle / picUrl）
    func topLists() async throws -> [QQTopInfo] {
        let url = "https://c.y.qq.com/v8/fcg-bin/fcg_myqq_toplist.fcg?format=json"
        let json = try await get(url)
        let data = json["data"] as? [String: Any] ?? json
        let list = data["topList"] as? [[String: Any]] ?? []
        var result: [QQTopInfo] = []
        for item in list {
            guard let id = item["id"] as? Int else { continue }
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

    private static func isNonSongTopList(id: Int, name: String) -> Bool {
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
            param: ["songid": songID]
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

        if QQMusicAuth.shared.isLoggedIn {
            // 1. 私人雷达推荐（精准贴合当前账号听歌口味）
            if let radarData = try? await mobileMusicu(
                module: "music.recommend.TrackRelationServer",
                method: "GetRadarSong",
                param: ["Page": 1, "ReqType": 0, "FavSongs": [], "EntranceSongs": []]
            ) {
                let vec = radarData["VecSongs"] as? [[String: Any]] ?? []
                let radarSongs = vec.compactMap { entry -> Song? in
                    let raw = (entry["Track"] as? [String: Any]) ?? (entry["track"] as? [String: Any]) ?? entry
                    return song(from: raw)
                }
                appendUnique(radarSongs)
            }

            // 2. 猜你喜欢电台（id=99）
            if songs.count < limit,
               let radioData = try? await mobileMusicu(
                module: "music.radioProxy.MbTrackRadioSvr",
                method: "get_radio_track",
                param: ["id": 99, "num": 12, "from": 0, "scene": 0, "song_ids": []]
               ) {
                let tracks = radioData["tracks"] as? [[String: Any]] ?? []
                appendUnique(tracks.compactMap { song(from: $0) })
            }

            // 3. 基于「我喜欢」中的随机种子拉取相似歌曲补充
            if songs.count < limit,
               let favs = try? await favoriteSongs(limit: 20),
               !favs.isEmpty {
                let day = Calendar.current.ordinality(of: .day, in: .year, for: Date()) ?? 1
                let seed1 = favs[day % favs.count]
                let seed2 = favs[(day * 7 + 3) % favs.count]
                for seed in [seed1, seed2] where seed.id > 0 {
                    if let sim = try? await similarSongs(songID: seed.id, limit: 10) {
                        appendUnique(sim)
                    }
                    if songs.count >= limit { break }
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
            guard let list = try? await topListSongs(topid: topid, limit: per) else { continue }
            appendUnique(list)
        }
        var rng = SeededRNG(state: UInt64(day) &* 2654435761)
        songs.shuffle(using: &rng)
        return Array(songs.prefix(limit))
    }

    /// 用户歌单（创建 + 收藏合并）。
    /// 微信网页登录可能没有 QQ uin，优先使用带微信 Cookie 的官方 GetUserPlaylist 接口，
    /// 同时保留旧版 fcg 接口作为 QQ 登录和部分旧账号的快速通道。
    func userPlaylists(uin: String) async throws -> [Playlist] {
        let qqAuth = QQMusicAuth.shared
        BeansLogger.shared.log("QQ 歌单列表加载开始 requestedUin=\(Self.maskedIdentity(uin)) playlistUin=\(Self.maskedIdentity(qqAuth.playlistUin)) identities=\(qqAuth.playlistIdentityCandidates.map(Self.maskedIdentity).joined(separator: ",")) cookies=\(cookieCandidatesSummary(qqAuth))", level: .info)
        guard qqAuth.isLoggedIn else { return [] }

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

        // QQ/微信登录都尝试旧接口；部分微信态账号必须显式带 wxuin 才会返回歌单。
        for legacyUin in legacyUins {
            try Task.checkCancellation()
            let createdURL = "https://c.y.qq.com/rsc/fcgi-bin/fcg_user_created_diss?hostUin=0&hostuin=\(legacyUin)&sin=0&size=200&g_tk=\(qqAuth.gtk)&loginUin=\(legacyUin)&format=json&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0"
            for cookie in cookieCandidates {
                try Task.checkCancellation()
                guard let created = try? await get(createdURL, referer: "https://y.qq.com/portal/profile.html", cookie: cookie) else {
                    try Task.checkCancellation()
                    continue
                }
                let data = created["data"] as? [String: Any] ?? created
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

        for legacyUin in legacyUins {
            try Task.checkCancellation()
            let collectURL = "https://c.y.qq.com/fav/fcgi-bin/fcg_get_profile_order_asset.fcg?ct=20&cid=205360956&userid=\(legacyUin)&reqtype=3&sin=0&ein=80&g_tk=\(qqAuth.gtk)"
            for cookie in cookieCandidates {
                try Task.checkCancellation()
                guard let collected = try? await get(collectURL, referer: "https://y.qq.com/portal/profile.html", cookie: cookie) else {
                    try Task.checkCancellation()
                    continue
                }
                let data = collected["data"] as? [String: Any] ?? collected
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
            for officialUin in officialUins {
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
                    guard let json = try? await musicu(payload, cookie: cookie, timeout: 15) else {
                        try Task.checkCancellation()
                        continue
                    }
                    let list = Self.playlistArray(from: json)
                    if !list.isEmpty {
                        list.forEach { append($0, kind: kindForOrder) }
                        break
                    }
                }
                if !playlists.isEmpty && order != 3 { break }
            }
        }

        try Task.checkCancellation()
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
        BeansLogger.shared.log("QQ 歌单列表加载结束 count=\(playlists.count) likedPresent=\(playlists.contains { $0.id == Self.qqLikedPlaylistID }) names=\(playlists.map(\.name).joined(separator: " | "))", level: playlists.isEmpty ? .error : .info)

        playlists.sort { lhs, rhs in
            if lhs.qqKind.sortRank != rhs.qqKind.sortRank {
                return lhs.qqKind.sortRank < rhs.qqKind.sortRank
            }
            return lhs.name < rhs.name
        }
        return playlists
    }

    /// QQ 歌单项解析，兼容旧 fcg 和 musicu GetUserPlaylist 的字段命名，同时保留 dirid 与自建/收藏归属。
    private static func playlist(fromQQDiss item: [String: Any], kind: QQPlaylistKind, defaultCreator: String = "") -> Playlist? {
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
        ].lazy.compactMap { normalizedQQImageURL(item[$0]) }.first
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

    private static func optionalInt(_ value: Any?) -> Int? {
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

    private static func integerValue(_ value: Any?) -> Int {
        optionalInt(value) ?? 0
    }

    private static func decodeJSONStringValue(_ value: String) -> String {
        let quoted = "\"\(value)\""
        guard let data = quoted.data(using: .utf8),
              let decoded = try? JSONSerialization.jsonObject(with: data) as? String else {
            return value
        }
        return decoded
    }

    private static func initialData(from html: String) -> [String: Any]? {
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

    private static func hotRecommendArray(from json: [String: Any]) -> [[String: Any]] {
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

    private static func hotRecommendPlaylist(_ item: [String: Any]) -> Playlist? {
        let id = integerValue(item["dissid"] ?? item["diss_id"] ?? item["tid"] ?? item["id"])
        let name = (item["dissname"] as? String) ?? (item["title"] as? String) ?? (item["name"] as? String) ?? ""
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id > 0, !trimmedName.isEmpty else { return nil }
        let cover = normalizedQQImageURL(item["imgurl"] ?? item["picurl"] ?? item["pic_url"] ?? item["cover"])
        let songCount = integerValue(item["songnum"] ?? item["song_cnt"])
        return Playlist(id: id, name: trimmedName, coverURL: cover, trackCount: songCount, source: .qq)
    }

    /// 兼容 GetUserPlaylist 在不同客户端版本中的嵌套位置。
    private static func playlistArray(from json: [String: Any]) -> [[String: Any]] {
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

        let pattern = #""imgurl"\s*:\s*"([^"]+)".*?"dissname"\s*:\s*"([^"]*)".*?"listennum"\s*:\s*([0-9]+).*?"dissid"\s*:\s*([0-9]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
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
        return try await recommendPlaylistsFallback(limit: limit)
    }

    /// 官网 SSR 为了懒加载通常只返回占位 data URI，使用歌单详情接口一次性补齐真实 logo。
    private func enrichHotPlaylistCovers(_ playlists: [Playlist]) async -> [Playlist] {
        let ids = playlists.map(\.id).map(String.init).joined(separator: ",")
        guard !ids.isEmpty else { return playlists }
        let url = "https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg?type=1&json=1&utf8=1&onlysong=0&new_format=1&disstid=\(ids)&loginUin=0&hostUin=0&format=json&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0"
        guard let json = try? await get(url, referer: "https://y.qq.com/") else {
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
    private func recommendPlaylistsFallback(limit: Int = 12) async throws -> [Playlist] {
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
            guard let id = item["tid"] as? Int ?? (item["id"] as? Int) else { continue }
            let name = item["title"] as? String ?? ""
            let pic = Self.normalizedQQImageURL(item["cover"]) ?? Self.normalizedQQImageURL(item["pic_url"])
            let songNum = item["songnum"] as? Int ?? 0
            playlists.append(Playlist(id: id, name: name, coverURL: pic, trackCount: songNum, source: .qq))
        }
        return playlists
    }

    /// QQ 歌单内歌曲（主通道 fcg_ucc_getcdinfo_byids_cp，Mineradio 逆向；兜底 musicu GetPlaylistDetail）
    func playlistSongs(listID: Int) async throws -> [Song] {
        try await playlistSongsUnlimited(listID: listID)
    }

    private func playlistSongs(listID: Int, preferredCookie: String?, limit: Int) async throws -> [Song] {
        let targetLimit = limit > 0 ? limit : Int.max
        let requestNum = limit > 0 ? limit : 300
        BeansLogger.shared.log("QQ 歌单歌曲加载开始 listID=\(listID) limit=\(limit > 0 ? String(limit) : "无上限") preferredCookie=\(preferredCookie == nil ? "无" : "有")", level: .info)
        if listID == Self.qqLikedPlaylistID {
            return try await favoriteSongs(limit: limit)
        }
        let qqAuth = QQMusicAuth.shared
        let cookie = preferredCookie ?? (qqAuth.isLoggedIn ? qqAuth.playlistCookieHeader : "")
        let loginUins = (qqAuth.isLoggedIn ? qqAuth.playlistIdentityCandidates : ["0"])
            .reduce(into: [String]()) { result, value in
                if !result.contains(value) { result.append(value) }
            }
        for loginUin in loginUins {
            try Task.checkCancellation()
            let detailURL = "https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg?type=1&json=1&utf8=1&onlysong=0&new_format=1&disstid=\(listID)&loginUin=\(loginUin)&hostUin=0&format=json&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0"
            if let detailJson = try? await get(detailURL, referer: "https://y.qq.com/n/yqq/playlist", cookie: cookie),
               let cdlist = detailJson["cdlist"] as? [[String: Any]],
               let songlist = cdlist.first?["songlist"] as? [[String: Any]],
               !songlist.isEmpty {
                let songs = songlist.prefix(targetLimit).compactMap { item -> Song? in
                    // 部分接口返回会把歌曲包在 track_info 里，先解包再走统一解析
                    let raw = (item["track_info"] as? [String: Any]) ?? item
                    return song(from: raw)
                }
                if !songs.isEmpty { return songs }
            }
        }
        // 兜底：musicu GetPlaylistDetail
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
            guard let json = try? await musicu(payload, cookie: cookie) else { continue }
            let list = nestedArray(json, path: ["req_1", "data", "songlist"])
            let songs = list.prefix(targetLimit).compactMap { item -> Song? in
                let raw = (item["track_info"] as? [String: Any]) ?? item
                return song(from: raw)
            }
            if !songs.isEmpty { return songs }
        }
        return []
    }

    /// 加载 QQ 普通歌单的全部歌曲。QQ 单次接口最多返回约 300 首，
    /// 这里按 song_begin 分页，直到接口返回不足一页或没有新歌曲。
    private func playlistSongsUnlimited(listID: Int) async throws -> [Song] {
        if listID == Self.qqLikedPlaylistID {
            return try await favoriteSongs(limit: 0)
        }

        let pageSize = 300
        let firstPage = try await playlistSongs(listID: listID, preferredCookie: nil, limit: pageSize)
        guard firstPage.count >= pageSize else { return firstPage }

        let qqAuth = QQMusicAuth.shared
        let cookie = qqAuth.isLoggedIn ? qqAuth.playlistCookieHeader : ""
        let loginUin = qqAuth.playlistIdentityCandidates.first ?? "0"
        var songs = firstPage
        var seen = Set(firstPage.map(\.identityKey))
        var begin = firstPage.count

        while true {
            try Task.checkCancellation()
            let detailURL = "https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg?type=1&json=1&utf8=1&onlysong=0&new_format=1&disstid=\(listID)&loginUin=\(loginUin)&hostUin=0&song_begin=\(begin)&song_num=\(pageSize)&format=json&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0"
            guard let detailJson = try? await get(detailURL, referer: "https://y.qq.com/n/yqq/playlist", cookie: cookie),
                  let cdlist = detailJson["cdlist"] as? [[String: Any]],
                  let songlist = cdlist.first?["songlist"] as? [[String: Any]],
                  !songlist.isEmpty else { break }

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

    private func cookieCandidatesSummary(_ auth: QQMusicAuth) -> String {
        let values = [auth.playlistCookieHeader, auth.cookieHeader].filter { !$0.isEmpty }
        return values.enumerated().map { "#\($0.offset):\(Self.cookieSummary($0.element))" }.joined(separator: " ")
    }

    /// 歌单第一首歌曲封面（歌单封面缺失时的兜底；失败返回 nil）
    func firstSongCover(listID: Int) async throws -> URL? {
        let songs = try await playlistSongs(listID: listID, preferredCookie: nil, limit: 1)
        return songs.first?.coverURL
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
        let cookie = qqAuth.isLoggedIn ? qqAuth.cookieHeader : ""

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
            guard let json = try? await musicu(payload, cookie: cookie, timeout: 12),
                  let req = json["req_1"] as? [String: Any],
                  let data = req["data"] as? [String: Any],
                  let list = data["songList"] as? [[String: Any]],
                  !list.isEmpty else {
                try Task.checkCancellation()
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
        let cookie = qqAuth.isLoggedIn ? qqAuth.cookieHeader : ""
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
        if let json = try? await musicu(payload, cookie: cookie, timeout: 12),
           let req = json["req_1"] as? [String: Any],
           let data = req["data"] as? [String: Any],
           let list = data["albumList"] as? [[String: Any]],
           !list.isEmpty {
            var albums: [Album] = []
            for item in list {
                let albumName = item["albumName"] as? String ?? ""
                guard !albumName.isEmpty else { continue }
                let albumMid = item["albumMid"] as? String ?? (item["albumMID"] as? String ?? "")
                let pmid = item["pmid"] as? String ?? ""
                let coverMid = !pmid.isEmpty ? pmid : (albumMid.isEmpty ? nil : albumMid)
                let trackCount = item["totalNum"] as? Int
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

        try Task.checkCancellation()
        let url = "https://c.y.qq.com/v8/fcg-bin/fcg_v8_singer_album.fcg?singer_mid=\(mid)&order=time&begin=0&num=\(limit)&format=json"
        guard let json = try? await get(url) else { return [] }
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
                trackCount: item["songnum"] as? Int,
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
        guard let req = json["req"] as? [String: Any],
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
                "comm": ["ct": 24, "cv": 0, "uin": qqAuth.isLoggedIn ? qqAuth.uin : "0"],
                "songinfo": [
                    "module": "music.pf_song_detail_svr",
                    "method": "get_song_detail_yqq",
                    "param": ["song_mid": songmid],
                ],
            ]
            if let json = try? await musicu(payload, cookie: qqAuth.isLoggedIn ? qqAuth.cookieHeader : ""),
               let block = json["songinfo"] as? [String: Any],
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

    /// 通用 QQ 歌曲解析（各接口字段略有差异，此处统一容错）
    private func song(from item: [String: Any]) -> Song? {
        let mid = item["songmid"] as? String ?? (item["mid"] as? String ?? "")
        let sid = item["songid"] as? Int ?? (item["id"] as? Int ?? 0)
        guard !mid.isEmpty || sid > 0 else { return nil }
        let singers = (item["singer"] as? [[String: Any]]) ?? (item["songer"] as? [[String: Any]]) ?? []
        let artists = singers.compactMap { $0["name"] as? String }.joined(separator: " / ")
        let albumDict = item["album"] as? [String: Any] ?? [:]
        let albumName = Self.stripHighlightTags(albumDict["name"] as? String ?? (item["albumname"] as? String ?? ""))
        let albumPmid = albumDict["pmid"] as? String ?? ""
        let albumMid = !albumPmid.isEmpty ? albumPmid : (albumDict["mid"] as? String ?? (item["albummid"] as? String ?? ""))
        let interval = item["interval"] as? Int ?? 0
        let pay = item["pay"] as? [String: Any]
        let fee = (item["fee"] as? Int) ?? (pay?["pay_play"] as? Int) ?? (pay?["payplay"] as? Int) ?? 0
        let file = item["file"] as? [String: Any]
        let mediaMid = file?["media_mid"] as? String
            ?? item["strMediaMid"] as? String
            ?? item["media_mid"] as? String
        let rawSongName = item["songname"] as? String ?? (item["name"] as? String ?? (item["title"] as? String ?? ""))
        return Song(
            id: sid,
            name: Self.stripHighlightTags(rawSongName),
            artists: Self.stripHighlightTags(artists),
            album: albumName,
            coverURL: Self.photoURL(albumMid.isEmpty ? nil : albumMid),
            duration: TimeInterval(interval),
            source: .qq,
            qqMid: mid.isEmpty ? nil : mid,
            qqMediaMid: mediaMid,
            qqAlbumMid: albumMid.isEmpty ? nil : albumMid,
            fee: fee
        )
    }

    // MARK: - 工具

    private static func maskedIdentity(_ value: String) -> String {
        guard value.count > 4 else { return value.isEmpty ? "空" : "***" }
        return "\(value.prefix(2))***\(value.suffix(2))"
    }

    private static func elapsed(_ start: Date) -> String {
        String(format: "%.3fs", Date().timeIntervalSince(start))
    }

    private static func cookieSummary(_ cookie: String) -> String {
        let names = cookie.split(separator: ";").compactMap { part -> String? in
            let name = part.split(separator: "=", maxSplits: 1).first.map(String.init) ?? ""
            return name.isEmpty ? nil : name
        }
        return "keys=[\(names.joined(separator: ","))] count=\(names.count)"
    }

    private static func responseSummary(_ data: Data) -> String {
        let text = String(data: data, encoding: .utf8) ?? ""
        var compact = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        let secretPattern = #"("(?:musickey|qm_keyst|qqmusic_key|refresh_key|refresh_token|access_token|authst|vkey)"\s*:\s*")[^"]*(")"#
        if let regex = try? NSRegularExpression(pattern: secretPattern, options: .caseInsensitive) {
            let range = NSRange(compact.startIndex..., in: compact)
            compact = regex.stringByReplacingMatches(in: compact, options: [], range: range, withTemplate: "$1<redacted>$2")
        }
        return "text=\(String(compact.prefix(300)))"
    }

    private static func isSensitiveLogKey(_ key: String) -> Bool {
        let lower = key.lowercased()
        if lower == "qq" || lower == "userid" {
            return true
        }
        let sensitiveTokens = [
            "authst", "musickey", "keyst", "qqmusic_key", "vkey",
            "uin", "g_tk", "token", "cookie", "secret", "password",
            "skey", "openid", "purl",
        ]
        return sensitiveTokens.contains { lower.contains($0) }
    }

    private static func jsonSummary(_ value: [String: Any]) -> String {
        var lines: [String] = []
        func describe(_ value: Any, path: String, depth: Int) {
            guard lines.count < 160 else { return }
            if let dict = value as? [String: Any] {
                let keys = dict.keys.sorted()
                let codes = ["code", "ret", "result", "message", "msg"].compactMap { key -> String? in
                    guard let item = dict[key] else { return nil }
                    return "\(key)=\(String(describing: item).prefix(80))"
                }
                lines.append("\(path): dict keys=[\(keys.joined(separator: ","))] \(codes.joined(separator: " "))")
                guard depth < 4 else { return }
                for key in keys {
                    guard let child = dict[key] else { continue }
                    if Self.isSensitiveLogKey(key) {
                        lines.append("\(path).\(key): <redacted>")
                    } else {
                        describe(child, path: "\(path).\(key)", depth: depth + 1)
                    }
                }
            } else if let array = value as? [Any] {
                lines.append("\(path): array count=\(array.count)")
                guard depth < 4 else { return }
                if let first = array.first { describe(first, path: "\(path)[0]", depth: depth + 1) }
            } else {
                lines.append("\(path): \(String(describing: value).prefix(120))")
            }
        }
        describe(value, path: "$", depth: 0)
        return lines.joined(separator: " | ")
    }

    private static func sanitizedURL(_ value: String) -> String {
        guard var components = URLComponents(string: value), var items = components.queryItems else { return value }
        let privateKeys = Set(["uin", "loginUin", "userid", "hostUin", "g_tk", "g_tk_new"])
        items = items.map { item in
            privateKeys.contains(item.name) ? URLQueryItem(name: item.name, value: "<redacted>") : item
        }
        components.queryItems = items
        return components.string ?? value
    }

    private func nestedArray(_ json: [String: Any], path: [String]) -> [[String: Any]] {
        var current: Any = json
        for key in path {
            if let dict = current as? [String: Any] {
                current = dict[key] ?? [:]
            } else {
                return []
            }
        }
        return (current as? [[String: Any]]) ?? []
    }
}

/// 可播种随机数生成器（用于每日推荐按日期确定性打乱，同一天内刷新结果一致）
private struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}
