import Foundation

extension QQMusicAPI {
    /// 通用 QQ 歌曲解析（各接口字段略有差异，此处统一容错）
    func song(from item: [String: Any]) -> Song? {
        let mid = item["songmid"] as? String ?? (item["mid"] as? String ?? "")
        let sid = Self.optionalInt(item["songid"]) ?? Self.optionalInt(item["id"]) ?? 0
        guard !mid.isEmpty || sid > 0 else { return nil }
        let singers = (item["singer"] as? [[String: Any]]) ?? (item["songer"] as? [[String: Any]]) ?? []
        let artists = singers.compactMap { $0["name"] as? String }.joined(separator: " / ")
        let albumDict = item["album"] as? [String: Any] ?? [:]
        let albumName = Self.stripHighlightTags(albumDict["name"] as? String ?? (item["albumname"] as? String ?? ""))
        let albumMid = [
            albumDict["mid"] as? String,
            item["albummid"] as? String
        ].compactMap { $0 }.first { !$0.isEmpty } ?? ""
        let albumPmid = albumDict["pmid"] as? String ?? ""
        let coverMid = !albumPmid.isEmpty ? albumPmid : albumMid
        let interval = Self.optionalInt(item["interval"]) ?? 0
        let pay = item["pay"] as? [String: Any]
        let fee = Self.optionalInt(item["fee"]) ?? Self.optionalInt(pay?["pay_play"]) ?? Self.optionalInt(pay?["payplay"]) ?? 0
        let file = item["file"] as? [String: Any]
        let mediaMid = [
            file?["media_mid"] as? String,
            item["strMediaMid"] as? String,
            item["media_mid"] as? String
        ].compactMap { $0 }.first { !$0.isEmpty }
        // QQ musicu 接口中 `title` 包含完整版本后缀（如 "(Instrumental)"、"(Live)"、"(伴奏)"），
        // `name` 仅为主歌名不含后缀；老 fcg 接口使用 `songname`。
        let songName = [
            item["title"] as? String,
            item["songname"] as? String,
            item["name"] as? String,
        ]
            .compactMap { $0 }
            .map { Self.stripHighlightTags($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
        return Song(
            id: sid,
            name: songName,
            artists: Self.stripHighlightTags(artists),
            album: albumName,
            coverURL: Self.photoURL(coverMid.isEmpty ? nil : coverMid),
            duration: TimeInterval(interval),
            source: .qq,
            qqMid: mid.isEmpty ? nil : mid,
            qqMediaMid: mediaMid,
            qqAlbumMid: albumMid.isEmpty ? nil : albumMid,
            fee: fee
        )
    }

    // MARK: - 工具

    static func maskedIdentity(_ value: String) -> String {
        guard value.count > 4 else { return value.isEmpty ? "空" : "***" }
        return "\(value.prefix(2))***\(value.suffix(2))"
    }

    static func elapsed(_ start: Date) -> String {
        String(format: "%.3fs", Date().timeIntervalSince(start))
    }

    static func cookieSummary(_ cookie: String) -> String {
        let names = cookie.split(separator: ";").compactMap { part -> String? in
            let name = part.split(separator: "=", maxSplits: 1).first.map(String.init) ?? ""
            return name.isEmpty ? nil : name
        }
        return "keys=[\(names.joined(separator: ","))] count=\(names.count)"
    }

    private static let responseSecretRegex: NSRegularExpression? = {
        let keys = [
            "musickey", "qm_keyst", "qqmusic_key", "music_key",
            "refresh_key", "refresh_token", "access_token", "authst",
            "vkey", "p_skey", "skey", "wxskey", "wx_skey", "pt4_token",
            "openid", "unionid", "sid", "uid", "aid", "ekey", "purl",
            "encrypt_login", "encrypt_uin", "encryptuin",
            "uin", "wxuin", "qq", "str_musicid", "musicid",
            "phoneno", "phone", "guid", "qimei36",
            "openudid", "openudid2", "udid",
            "nick", "nickname", "securityurl",
        ].joined(separator: "|")
        let pattern = #"("(?:\#(keys))"\s*:\s*)(?:"(?:\\.|[^"\\])*"|[^,\}\]\s]+)"#
        return try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    }()

    static func responseSummary(_ data: Data) -> String {
        let text = String(data: data, encoding: .utf8) ?? ""
        var compact = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        if let regex = responseSecretRegex {
            let range = NSRange(compact.startIndex..., in: compact)
            compact = regex.stringByReplacingMatches(in: compact, options: [], range: range, withTemplate: "$1\"<redacted>\"")
        }
        return "text=\(String(compact.prefix(300)))"
    }

    static func isSensitiveLogKey(_ key: String) -> Bool {
        let lower = key.lowercased()
        let exactSensitive: Set<String> = [
            "qq", "userid", "uid", "sid", "aid", "ekey", "guid", "traceid",
            "phoneno", "phone", "nick", "nickname", "musicid", "str_musicid",
            "securityurl", "music_key", "wx_skey", "encryptuin", "openudid2",
        ]
        if exactSensitive.contains(lower) {
            return true
        }
        let sensitiveTokens = [
            "authst", "musickey", "keyst", "qqmusic_key", "music_key", "vkey", "refresh_key",
            "uin", "g_tk", "token", "cookie", "secret", "password",
            "skey", "openid", "unionid", "purl", "encrypt_login", "qimei", "udid",
        ]
        return sensitiveTokens.contains { lower.contains($0) }
    }

    static func jsonSummary(_ value: [String: Any]) -> String {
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

    static func sanitizedURL(_ value: String) -> String {
        guard var components = URLComponents(string: value), var items = components.queryItems else { return value }
        let privateKeys: Set<String> = [
            "uin", "loginuin", "userid", "hostuin", "wxuin", "g_tk", "g_tk_new",
            "vkey", "guid", "skey", "p_skey", "openid", "musickey", "qm_keyst", "qqmusic_key",
            "authst", "refresh_token", "refresh_key", "access_token", "unionid",
            "pt4_token", "wxskey", "wx_skey", "sid", "uid", "aid", "ekey",
            "encrypt_uin", "encrypt_login", "phoneno", "qimei36", "openudid", "udid",
        ]
        items = items.map { item in
            privateKeys.contains(item.name.lowercased()) ? URLQueryItem(name: item.name, value: "<redacted>") : item
        }
        components.queryItems = items
        return components.string ?? value
    }

    func nestedArray(_ json: [String: Any], path: [String]) -> [[String: Any]] {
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

    static func optionalInt(_ value: Any?) -> Int? {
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

    static func integerValue(_ value: Any?) -> Int {
        optionalInt(value) ?? 0
    }

    static func decodeJSONStringValue(_ value: String) -> String {
        let quoted = "\"\(value)\""
        guard let data = quoted.data(using: .utf8),
              let decoded = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) as? String else {
            return value
        }
        return decoded
    }

    /// 跨启动稳定的 64 位 FNV-1a 哈希 ID（避免 Swift 随机 Hasher 导致重启后 ID 漂移）
    static func stableHashID(_ value: String) -> Int {
        AudioFileSupport.stablePositiveHashID(value)
    }

    static func initialData(from html: String) -> [String: Any]? {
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

    /// 兼容 GetUserPlaylist 在不同客户端版本中的嵌套位置。
    static func playlistArray(from json: [String: Any]) -> [[String: Any]] {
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
}
