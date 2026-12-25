import Foundation

/// 配置备份与恢复服务：统一负责白名单设置序列化、凭证安全校验与多模块重载，解耦 UI 视图层。
enum BackupService {
    enum BackupKey {
        static let qqCookie = "beans.qqmusic.cookie.v1"
        static let qqNickname = "beans.qqmusic.nickname.v1"
        static let qqRefresh = "beans.qqmusic.refresh.v1"
        static let meta = "beans.backup.meta"
        static let encodedDataMarker = "__beansData__"
    }

    struct RestoreSummary {
        let restoredCount: Int
        let credentialRejected: Bool
    }

    private static let maxBackupFileBytes = 15 * 1024 * 1024
    private static let maxPerKeyDataBytes = 2 * 1024 * 1024
    private static let maxTotalDecodedBytes = 10 * 1024 * 1024

    private static let isoFormatter = ISO8601DateFormatter()
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    /// 显式白名单：仅允许备份/恢复非凭据、非隐私、非缓存的应用设置键。
    static let safeBackupKeys: Set<String> = [
        AppSettings.Key.audioQuality,
        AppSettings.Key.downloadAudioQuality,
        AppSettings.Key.autoResumeLast,
        AppSettings.Key.autoSkipOnFailure,
        AppSettings.Key.mixesWithOthers,
        AppSettings.Key.hapticsEnabled,
        AppSettings.Key.showSongVIPBadge,
        AppSettings.Key.tabLabelsVisible,
        AppSettings.Key.lyricTranslation,
        AppSettings.Key.lyricOffset,
        AppSettings.Key.librarySectionOrder,
        AppSettings.Key.syncedPlaylistOrder,
        AppSettings.Key.playMode,
        AppSettings.Key.lastLyricsPage,
        AppSettings.Key.audioCacheMaxSizeMB,
        AppSettings.Key.audioCacheWifiOnly,
        AppSettings.Key.equalizerEnabled,
        AppSettings.Key.equalizerBandGains,
        AppSettings.Key.equalizerPreset,
        AppSettings.Key.equalizerCustomPresetName,
        AppSettings.Key.equalizerCustomPresets,
        AppSettings.Key.equalizerPreampGain,
    ]

    static func defaultFilename() -> String {
        "Beans设置备份-\(dateFormatter.string(from: Date()))"
    }

    static func containsCredentials(_ json: [String: Any]?) -> Bool {
        guard let json else { return false }
        if let rawCookies = json[BackupKey.qqCookie] as? [String: Any], !rawCookies.isEmpty {
            return true
        }
        return json[BackupKey.qqRefresh] != nil
    }

    @MainActor
    static func makeBackupData(includeAccounts: Bool) -> (data: Data, itemCount: Int)? {
        let defaults = UserDefaults.standard
        var payload: [String: Any] = [:]
        for key in safeBackupKeys {
            guard let value = defaults.object(forKey: key) else { continue }
            if let data = value as? Data, data.count > maxPerKeyDataBytes { continue }
            let safe = backupJSONSafe(value)
            guard JSONSerialization.isValidJSONObject([key: safe]) else { continue }
            payload[key] = safe
        }
        if includeAccounts {
            let cookies = QQMusicAuth.shared.backupCookiesSnapshot
            if !cookies.isEmpty {
                payload[BackupKey.qqCookie] = cookies
            }
            if !QQMusicAuth.shared.nickname.isEmpty {
                payload[BackupKey.qqNickname] = QQMusicAuth.shared.nickname
            }
            if let meta = QQMusicAuth.shared.loadRefreshMetaFromKeychain(),
               let metaData = try? JSONEncoder().encode(meta),
               let metaObj = try? JSONSerialization.jsonObject(with: metaData) {
                payload[BackupKey.qqRefresh] = metaObj
            }
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        payload[BackupKey.meta] = [
            "app": "Beans Music",
            "created": isoFormatter.string(from: Date()),
            "version": version,
            "includedAccounts": includeAccounts,
            "excluded": [
                includeAccounts ? nil : "account",
                "search history",
                "logs",
            ].compactMap { $0 }.joined(separator: ", "),
        ] as [String: Any]

        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else {
            return nil
        }
        BeansLogger.shared.log("导出配置备份（\(payload.count) 项，账号=\(includeAccounts ? "包含" : "排除")）", level: .info)
        return (data, payload.count)
    }

    /// 后台线程读取并校验备份 JSON，并在结束后清理临时副本。
    static func readBackupJSON(at url: URL) async -> Result<[String: Any], BeansAPIError> {
        await Task.detached(priority: .userInitiated) {
            defer { try? FileManager.default.removeItem(at: url) }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let fileSize = values.fileSize,
                  fileSize > 0,
                  fileSize <= maxBackupFileBytes else {
                return .failure(BeansAPIError.unknown("备份文件过大或不可读取"))
            }
            guard let data = try? Data(contentsOf: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .failure(BeansAPIError.unknown("备份文件解析失败"))
            }
            return .success(json)
        }.value
    }

    /// 恢复白名单内的应用设置；登录凭据绝不落盘到明文 UserDefaults，仅经校验后写入 Keychain。
    @MainActor
    static func restore(from json: [String: Any]) -> RestoreSummary {
        let defaults = UserDefaults.standard
        var count = 0
        var totalDecodedBytes = 0
        for (key, value) in json {
            guard safeBackupKeys.contains(key) else { continue }
            guard let restored = backupPlistSafe(value, totalDecodedBytes: &totalDecodedBytes) else { continue }
            defaults.set(restored, forKey: key)
            count += 1
        }
        defaults.removeObject(forKey: BackupKey.qqCookie)
        defaults.removeObject(forKey: BackupKey.qqRefresh)
        BeansEqualizer.shared.reloadFromDefaults()
        PlayerManager.active?.reloadPreferencesFromDefaults()
        AudioCacheManager.shared.enforceLimit()
        NotificationCenter.default.post(name: .beansLibrarySectionOrderDidUpdate, object: nil)

        var credentialRejected = false
        if let rawCookies = json[BackupKey.qqCookie] as? [String: Any] {
            let cookies = rawCookies.reduce(into: [String: String]()) { result, pair in
                if let val = pair.value as? String, !val.isEmpty {
                    result[pair.key] = val
                }
            }
            if QQMusicAuth.shared.hasValidLogin(cookies) {
                var restoredMeta: QQMusicAuth.RefreshCredentialMeta?
                if let rawMeta = json[BackupKey.qqRefresh],
                   JSONSerialization.isValidJSONObject(rawMeta),
                   let metaData = try? JSONSerialization.data(withJSONObject: rawMeta) {
                    restoredMeta = try? JSONDecoder().decode(QQMusicAuth.RefreshCredentialMeta.self, from: metaData)
                }
                let nick = json[BackupKey.qqNickname] as? String
                QQMusicAuth.shared.importCookies(cookies, nickname: nick, refreshMeta: restoredMeta)
                count += 1
            } else if !cookies.isEmpty {
                credentialRejected = true
            }
        }
        BeansLogger.shared.log("恢复配置备份：\(count) 项设置", level: .info)
        return RestoreSummary(restoredCount: count, credentialRejected: credentialRejected)
    }

    private static func backupJSONSafe(_ value: Any) -> Any {
        if let data = value as? Data {
            return [BackupKey.encodedDataMarker: data.base64EncodedString()]
        }
        if let date = value as? Date { return date.timeIntervalSince1970 }
        if let dict = value as? [String: Any] { return dict.mapValues { backupJSONSafe($0) } }
        if let array = value as? [Any] { return array.map { backupJSONSafe($0) } }
        if let dict = value as? [String: String] { return dict }
        if let array = value as? [String] { return array }
        return value
    }

    private static func backupPlistSafe(_ value: Any, totalDecodedBytes: inout Int) -> Any? {
        if let dict = value as? [String: Any], dict.count == 1,
           let b64 = dict[BackupKey.encodedDataMarker] as? String {
            let maxEncodedLength = ((maxPerKeyDataBytes + 2) / 3) * 4 + 4
            guard b64.utf8.count <= maxEncodedLength,
                  let data = Data(base64Encoded: b64),
                  data.count <= maxPerKeyDataBytes,
                  totalDecodedBytes + data.count <= maxTotalDecodedBytes else {
                return nil
            }
            totalDecodedBytes += data.count
            return data
        }
        if value is String || value is NSNumber { return value }
        if let array = value as? [Any] {
            var mapped: [Any] = []
            mapped.reserveCapacity(array.count)
            for item in array {
                guard let mv = backupPlistSafe(item, totalDecodedBytes: &totalDecodedBytes) else { return nil }
                mapped.append(mv)
            }
            return mapped
        }
        if let dict = value as? [String: Any] {
            var result: [String: Any] = [:]
            for (k, v) in dict {
                guard let mv = backupPlistSafe(v, totalDecodedBytes: &totalDecodedBytes) else { return nil }
                result[k] = mv
            }
            return result
        }
        return nil
    }
}
