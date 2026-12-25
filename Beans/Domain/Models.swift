import Foundation

/// 音质等级（QQ 音乐官方档位）。
enum BeansAudioQuality: String, CaseIterable, Identifiable, Codable, Sendable {
    case standard
    case higher
    case exhigh
    case lossless
    case hires

    static let downloadStorageKey = AppSettings.Key.downloadAudioQuality

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .standard: return "标准"
        case .higher: return "较高"
        case .exhigh: return "极高 320k"
        case .lossless: return "无损 FLAC"
        case .hires: return "Hi-Res"
        }
    }

    /// 对应的 QQ 音乐 vkey 档位前缀（lossless 与 hires 均对应 F000 FLAC 档位）。
    var qqBR: String {
        switch self {
        case .standard: return "M500"
        case .higher, .exhigh: return "M800"
        case .lossless, .hires: return "F000"
        }
    }

    /// 音质从低到高的数值等级，用于判断本地已下载文件是否满足目标音质
    var qualityRank: Int {
        switch self {
        case .standard: return 1
        case .higher: return 2
        case .exhigh: return 3
        case .lossless: return 4
        case .hires: return 5
        }
    }

    var defaultFileExtension: String {
        switch self {
        case .standard, .higher, .exhigh: return "mp3"
        case .lossless, .hires: return "flac"
        }
    }

    /// 当前官方播放音质（默认 Hi-Res；不可用时由 QQ 接口自动降级）。
    static var current: BeansAudioQuality {
        let raw = UserDefaults.standard.string(forKey: AppSettings.Key.audioQuality) ?? Self.hires.rawValue
        return BeansAudioQuality(rawValue: raw) ?? .hires
    }

    /// 下载使用的独立音质设置，默认无损 FLAC。
    static var downloadCurrent: BeansAudioQuality {
        let raw = UserDefaults.standard.string(forKey: downloadStorageKey) ?? Self.lossless.rawValue
        return BeansAudioQuality(rawValue: raw) ?? .lossless
    }
}

/// 接口请求错误
enum BeansAPIError: LocalizedError {
    case network
    case httpStatus(Int, String)
    case decoding(String)
    case unknown(String)

    var errorDescription: String? {
        switch self {
        case .network: return "网络连接失败，请检查网络"
        case .httpStatus(let code, let snippet):
            return snippet.isEmpty ? "服务器响应异常（\(code)）" : "服务器响应异常（\(code)）\(snippet)"
        case .decoding(let snippet):
            return snippet.isEmpty ? "数据解析失败" : "数据解析失败：\(snippet)"
        case .unknown(let message): return message
        }
    }
}

/// 歌曲来源（仅保留 QQ 音乐）
enum SongSource: String, Codable, Sendable {
    case qq

    init(from decoder: Decoder) throws {
        _ = try? decoder.singleValueContainer().decode(String.self)
        self = .qq
    }
}

struct Song: Identifiable, Hashable, Codable {
    let id: Int
    let name: String
    let artists: String
    let album: String
    let coverURL: URL?
    let duration: TimeInterval
    let source: SongSource
    /// QQ 音乐 songmid（用于获取播放地址与歌词）
    let qqMid: String?
    /// QQ 音乐音频文件 media_mid；部分歌曲与 songmid 不同，取 vkey 时优先使用
    let qqMediaMid: String?
    /// QQ 音乐专辑 mid（用于跳转专辑详情）
    let qqAlbumMid: String?
    /// 付费/VIP 标记（QQ payplay：0 免费，非 0 付费/VIP）
    let fee: Int

    var formattedDuration: String {
        let total = max(0, Int(duration))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    var identityKey: String {
        if let mid = qqMid, !mid.isEmpty {
            return "qq-\(mid)"
        }
        return "qq-\(id)"
    }

    /// 跨页面/缓存匹配同一首歌曲（优先比对非空 qqMid，兜底比对正数数字 ID，避免 id == 0 时误匹配）。
    func matches(_ other: Song) -> Bool {
        if let lhsMid = qqMid, !lhsMid.isEmpty,
           let rhsMid = other.qqMid, !rhsMid.isEmpty {
            return lhsMid == rhsMid
        }
        if id > 0 && other.id > 0 && id == other.id {
            return true
        }
        if id == 0 && other.id == 0 && (qqMid?.isEmpty ?? true) && (other.qqMid?.isEmpty ?? true) {
            return name == other.name && artists == other.artists && album == other.album
        }
        return false
    }

    /// 用于复制的「歌名 - 歌手」文本
    var copyTitleAndArtistText: String {
        let trimmedArtists = artists.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedArtists.isEmpty ? name : "\(name) - \(trimmedArtists)"
    }

    var isVIP: Bool {
        fee != 0
    }

    init(
        id: Int,
        name: String,
        artists: String,
        album: String,
        coverURL: URL?,
        duration: TimeInterval,
        source: SongSource = .qq,
        qqMid: String? = nil,
        qqMediaMid: String? = nil,
        qqAlbumMid: String? = nil,
        fee: Int = 0
    ) {
        self.id = id
        self.name = name
        self.artists = artists
        self.album = album
        self.coverURL = coverURL
        self.duration = duration
        self.source = source
        self.qqMid = qqMid
        self.qqMediaMid = qqMediaMid
        self.qqAlbumMid = qqAlbumMid
        self.fee = fee
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, artists, album, coverURL, duration, source, qqMid, qqMediaMid, qqAlbumMid, fee
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        artists = try c.decodeIfPresent(String.self, forKey: .artists) ?? ""
        album = try c.decodeIfPresent(String.self, forKey: .album) ?? ""
        coverURL = (try? c.decodeIfPresent(URL.self, forKey: .coverURL))
            ?? (try? c.decodeIfPresent(String.self, forKey: .coverURL)).flatMap { $0.isEmpty ? nil : URL(string: $0) }
        duration = (try? c.decodeIfPresent(TimeInterval.self, forKey: .duration)) ?? 0
        source = (try? c.decodeIfPresent(SongSource.self, forKey: .source)) ?? .qq
        qqMid = try c.decodeIfPresent(String.self, forKey: .qqMid)
        qqMediaMid = try c.decodeIfPresent(String.self, forKey: .qqMediaMid)
        qqAlbumMid = try c.decodeIfPresent(String.self, forKey: .qqAlbumMid)
        fee = try c.decodeIfPresent(Int.self, forKey: .fee) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(artists, forKey: .artists)
        try c.encode(album, forKey: .album)
        try c.encodeIfPresent(coverURL, forKey: .coverURL)
        try c.encode(duration, forKey: .duration)
        try c.encode(source, forKey: .source)
        try c.encodeIfPresent(qqMid, forKey: .qqMid)
        try c.encodeIfPresent(qqMediaMid, forKey: .qqMediaMid)
        try c.encodeIfPresent(qqAlbumMid, forKey: .qqAlbumMid)
        try c.encode(fee, forKey: .fee)
    }
}

/// QQ 音乐歌手模型
struct Artist: Identifiable, Hashable {
    let id: String
    let name: String
    let coverURL: URL?
    let source: SongSource

    init(id: String, name: String, coverURL: URL?, source: SongSource = .qq) {
        self.id = id
        self.name = name
        self.coverURL = coverURL
        self.source = source
    }
}

/// QQ 音乐专辑模型
struct Album: Identifiable, Hashable {
    let id: String
    let name: String
    let artistName: String
    let coverURL: URL?
    let source: SongSource
    var trackCount: Int?
    var publishDate: String?

    init(
        id: String,
        name: String,
        artistName: String,
        coverURL: URL?,
        source: SongSource = .qq,
        trackCount: Int? = nil,
        publishDate: String? = nil
    ) {
        self.id = id
        self.name = name
        self.artistName = artistName
        self.coverURL = coverURL
        self.source = source
        self.trackCount = trackCount
        self.publishDate = publishDate
    }
}

/// QQ 音乐歌单类型（用于区分双向云端写操作权限）
enum QQPlaylistKind: String, Codable, Hashable {
    /// 我喜欢（dirid = 201，不可删除/取消收藏）
    case liked
    /// 当前账号自建歌单（支持删除歌单、增删歌曲）
    case created
    /// 当前账号收藏的他人歌单（支持取消收藏）
    case collected
    /// 外部发现/搜索歌单（支持收藏）
    case discover

    var sortRank: Int {
        switch self {
        case .liked: return 0
        case .created: return 1
        case .collected: return 2
        case .discover: return 3
        }
    }
}

/// QQ 音乐歌单模型
struct Playlist: Identifiable, Hashable, Codable {
    let id: Int
    let name: String
    var coverURL: URL?
    let trackCount: Int
    let creatorName: String
    let source: SongSource
    /// QQ 音乐自建歌单目录 ID（dirid，如 1/2/201；删除歌单与增删歌曲接口必需）
    let qqDirID: Int?
    /// QQ 音乐歌单归属类型（自建 / 收藏 / 我喜欢 / 外部发现）
    let qqKind: QQPlaylistKind

    /// 是否为 QQ 音乐「我的喜欢」歌单（统一判断入口，避免散落硬编码）。
    var isQQLikedPlaylist: Bool {
        id == QQMusicAPI.qqLikedPlaylistID || qqKind == .liked
    }

    /// 构建默认「我的喜欢」歌单占位模型。
    static func defaultQQLiked(trackCount: Int, creatorName: String = "") -> Playlist {
        Playlist(
            id: QQMusicAPI.qqLikedPlaylistID,
            name: AppCopy.Playlist.likedName,
            coverURL: QQMusicAPI.qqLikedCoverURL,
            trackCount: trackCount,
            creatorName: creatorName,
            source: .qq,
            qqDirID: QQMusicConstants.likedDirID,
            qqKind: .liked
        )
    }

    init(
        id: Int,
        name: String,
        coverURL: URL?,
        trackCount: Int = 0,
        creatorName: String = "",
        source: SongSource = .qq,
        qqDirID: Int? = nil,
        qqKind: QQPlaylistKind = .discover
    ) {
        self.id = id
        self.name = name
        self.coverURL = coverURL
        self.trackCount = trackCount
        self.creatorName = creatorName
        self.source = source
        self.qqDirID = qqDirID
        self.qqKind = qqKind
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, coverURL, trackCount, creatorName, source, qqDirID, qqKind
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        coverURL = (try? c.decodeIfPresent(URL.self, forKey: .coverURL))
            ?? (try? c.decodeIfPresent(String.self, forKey: .coverURL)).flatMap { $0.isEmpty ? nil : URL(string: $0) }
        trackCount = (try? c.decodeIfPresent(Int.self, forKey: .trackCount)) ?? 0
        creatorName = (try? c.decodeIfPresent(String.self, forKey: .creatorName)) ?? ""
        source = (try? c.decodeIfPresent(SongSource.self, forKey: .source)) ?? .qq
        qqDirID = try? c.decodeIfPresent(Int.self, forKey: .qqDirID)
        if let savedKind = try? c.decodeIfPresent(QQPlaylistKind.self, forKey: .qqKind) {
            qqKind = savedKind
        } else if id == QQMusicAPI.qqLikedPlaylistID {
            qqKind = .liked
        } else {
            qqKind = .discover
        }
    }
}

/// QQ 巅峰榜总览项
struct QQTopInfo: Identifiable, Hashable {
    let id: Int
    let name: String
    let subTitle: String
    let topSongNames: [String]
    let coverURL: URL?
}

struct LyricLine: Identifiable, Hashable {
    let id: UUID
    let time: Double
    let text: String
    /// 歌词翻译（QQ trans，可空）
    var translation: String?

    init(time: Double, text: String, translation: String? = nil) {
        self.id = UUID()
        self.time = time
        self.text = text
        self.translation = translation
    }

    static func == (lhs: LyricLine, rhs: LyricLine) -> Bool {
        lhs.time == rhs.time
            && lhs.text == rhs.text
            && lhs.translation == rhs.translation
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(time)
        hasher.combine(text)
        hasher.combine(translation)
    }
}

enum LyricParser {
    private static let offsetRegex = try? NSRegularExpression(
        pattern: #"\[offset:\s*([+-]?\d+)\]"#,
        options: [.caseInsensitive]
    )
    private static let timeTagRegex = try? NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#)

    private struct ParsedEntry {
        let rawTime: Double
        let text: String
    }

    /// 解析歌词；可选传入翻译歌词，基于未偏移时间戳单调对齐翻译后统一应用 [offset:]
    static func parse(_ raw: String, translationRaw: String? = nil) -> [LyricLine] {
        let rawOffset = declaredOffsetSeconds(in: raw) ?? 0
        let items = parseEntries(raw)
        var translations = Array<String?>(repeating: nil, count: items.count)

        if let translationRaw, !translationRaw.isEmpty, !items.isEmpty {
            let transOffset = declaredOffsetSeconds(in: translationRaw) ?? rawOffset
            let offsetDelta = transOffset - rawOffset
            let transEntries = parseEntries(translationRaw)
                .map { entry in
                    (
                        time: entry.rawTime - offsetDelta,
                        text: entry.text
                    )
                }
                .sorted { $0.time < $1.time }

            if !transEntries.isEmpty {
                let tolerance = 0.25
                var transCursor = 0
                for i in items.indices {
                    let targetTime = items[i].rawTime
                    while transCursor < transEntries.count && transEntries[transCursor].time < targetTime - tolerance {
                        transCursor += 1
                    }
                    var bestIdx: Int?
                    var bestDiff = Double.greatestFiniteMagnitude
                    var scan = transCursor
                    while scan < transEntries.count && transEntries[scan].time <= targetTime + tolerance {
                        let diff = abs(transEntries[scan].time - targetTime)
                        if diff < bestDiff {
                            bestDiff = diff
                            bestIdx = scan
                        }
                        scan += 1
                    }
                    if let bestIdx {
                        let candidate = transEntries[bestIdx].text
                        transCursor = bestIdx + 1
                        if isValidTranslationText(candidate) {
                            translations[i] = candidate
                        }
                    }
                }
            }
        }

        return zip(items, translations).map { item, translation in
            LyricLine(
                time: max(0, item.rawTime - rawOffset),
                text: item.text,
                translation: translation
            )
        }
        .sorted { $0.time < $1.time }
    }

    private static func isValidTranslationText(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty
            && trimmed != "//"
            && trimmed != "/"
            && !trimmed.contains("享有本翻译作品的著作权")
    }

    private static func parseEntries(_ raw: String) -> [ParsedEntry] {
        var entries: [ParsedEntry] = []
        for line in raw.components(separatedBy: .newlines) {
            let times = parseTimes(in: line)
            guard !times.isEmpty else { continue }
            let text: String
            if let regex = timeTagRegex {
                let nsRange = NSRange(line.startIndex..., in: line)
                text = regex.stringByReplacingMatches(in: line, options: [], range: nsRange, withTemplate: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                text = line.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !text.isEmpty else { continue }
            for time in times {
                entries.append(ParsedEntry(rawTime: time, text: text))
            }
        }
        return entries.sorted { $0.rawTime < $1.rawTime }
    }

    private static func declaredOffsetSeconds(in raw: String) -> Double? {
        guard let regex = offsetRegex,
              let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
              let range = Range(match.range(at: 1), in: raw),
              let milliseconds = Double(raw[range]) else {
            return nil
        }
        return milliseconds / 1000.0
    }

    private static func parseTimes(in line: String) -> [Double] {
        guard let regex = timeTagRegex else { return [] }
        var times: [Double] = []
        let range = NSRange(line.startIndex..., in: line)
        regex.enumerateMatches(in: line, options: [], range: range) { match, _, _ in
            guard let match else { return }
            guard let minuteRange = Range(match.range(at: 1), in: line),
                  let secondRange = Range(match.range(at: 2), in: line) else { return }
            let minutes = Double(line[minuteRange]) ?? 0
            let seconds = Double(line[secondRange]) ?? 0
            var fraction = 0.0
            if match.numberOfRanges > 3, let fracRange = Range(match.range(at: 3), in: line) {
                let raw = String(line[fracRange])
                fraction = (Double(raw) ?? 0) / pow(10, Double(max(raw.count, 1)))
            }
            times.append(minutes * 60 + seconds + fraction)
        }
        return times
    }
}

enum LyricTiming {
    static let userOffsetKey = AppSettings.Key.lyricOffset

    static func effectiveProgress(_ progress: Double, userOffset: Double? = nil) -> Double {
        let offset = userOffset ?? UserDefaults.standard.double(forKey: userOffsetKey)
        return progress + offset
    }

    static func seekTime(for line: LyricLine, userOffset: Double? = nil) -> Double {
        let offset = userOffset ?? UserDefaults.standard.double(forKey: userOffsetKey)
        return max(0, line.time - offset)
    }
}

// MARK: - 歌曲评论

struct SongComment: Identifiable, Hashable {
    let id: Int
    let content: String
    let nickname: String
    let avatarURL: URL?
    let time: Date
    let likedCount: Int
    let isHot: Bool

    init(id: Int, content: String, nickname: String, avatarURL: URL?, time: Date, likedCount: Int, isHot: Bool = false) {
        self.id = id
        self.content = content
        self.nickname = nickname
        self.avatarURL = avatarURL
        self.time = time
        self.likedCount = likedCount
        self.isHot = isHot
    }
}
