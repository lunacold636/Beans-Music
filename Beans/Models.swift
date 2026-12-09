import Foundation

/// 音质等级（QQ 音乐官方档位）。
enum BeansAudioQuality: String, CaseIterable, Identifiable, Codable, Sendable {
    case standard
    case higher
    case exhigh
    case lossless
    case hires

    static let downloadStorageKey = "beans.downloadAudioQuality"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .standard: return beansLocalized("标准", "Standard")
        case .higher: return beansLocalized("较高", "Higher")
        case .exhigh: return beansLocalized("极高 320k", "320k")
        case .lossless: return beansLocalized("无损 FLAC", "FLAC")
        case .hires: return "Hi-Res"
        }
    }

    /// 对应的 QQ 音乐 vkey 档位前缀。
    var qqBR: String {
        switch self {
        case .standard: return "M500"
        case .higher, .exhigh: return "M800"
        case .lossless, .hires: return "F000"
        }
    }

    var defaultFileExtension: String {
        switch self {
        case .standard, .higher, .exhigh: return "mp3"
        case .lossless, .hires: return "flac"
        }
    }

    /// 从高到低的降级链。
    var fallbackChain: [BeansAudioQuality] {
        switch self {
        case .standard: return [.standard]
        case .higher: return [.higher, .standard]
        case .exhigh: return [.exhigh, .standard]
        case .lossless: return [.lossless, .exhigh, .standard]
        case .hires: return [.hires, .lossless, .exhigh, .standard]
        }
    }

    /// 当前官方播放音质（默认 Hi-Res；不可用时由 QQ 接口自动降级）。
    static var current: BeansAudioQuality {
        let raw = UserDefaults.standard.string(forKey: "beans.audioQuality") ?? Self.hires.rawValue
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
        coverURL = try c.decodeIfPresent(URL.self, forKey: .coverURL)
        duration = try c.decodeIfPresent(TimeInterval.self, forKey: .duration) ?? 0
        source = try c.decodeIfPresent(SongSource.self, forKey: .source) ?? .qq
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
    let specialType: Int
    let source: SongSource
    /// QQ 音乐自建歌单目录 ID（dirid，如 1/2/201；删除歌单与增删歌曲接口必需）
    let qqDirID: Int?
    /// QQ 音乐歌单归属类型（自建 / 收藏 / 我喜欢 / 外部发现）
    let qqKind: QQPlaylistKind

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
        self.specialType = 0
        self.source = source
        self.qqDirID = qqDirID
        self.qqKind = qqKind
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, coverURL, trackCount, creatorName, specialType, source, qqDirID, qqKind
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        coverURL = try c.decodeIfPresent(URL.self, forKey: .coverURL)
        trackCount = try c.decodeIfPresent(Int.self, forKey: .trackCount) ?? 0
        creatorName = try c.decodeIfPresent(String.self, forKey: .creatorName) ?? ""
        specialType = try c.decodeIfPresent(Int.self, forKey: .specialType) ?? 0
        source = try c.decodeIfPresent(SongSource.self, forKey: .source) ?? .qq
        qqDirID = try c.decodeIfPresent(Int.self, forKey: .qqDirID)
        if let savedKind = try c.decodeIfPresent(QQPlaylistKind.self, forKey: .qqKind) {
            qqKind = savedKind
        } else if id == -201 {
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
}

enum LyricParser {
    private static let offsetRegex = try? NSRegularExpression(pattern: #"\[offset:([+-]?\d+)\]"#)
    private static let timeTagRegex = try? NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#)

    /// 解析歌词；可选传入翻译歌词，按最近时间戳（±150ms 容差）合并到对应行
    static func parse(_ raw: String, translationRaw: String? = nil) -> [LyricLine] {
        var lines = parseCore(raw, offset: declaredOffsetSeconds(in: raw))
        if let translationRaw, !translationRaw.isEmpty {
            let trans = parseCore(translationRaw, offset: declaredOffsetSeconds(in: translationRaw))
                .filter { line in
                    let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    return !trimmed.isEmpty
                        && trimmed != "//"
                        && trimmed != "/"
                        && !trimmed.contains("享有本翻译作品的著作权")
                }
            if !trans.isEmpty {
                for i in lines.indices {
                    if let matched = nearestTranslation(for: lines[i].time, in: trans, tolerance: 0.25) {
                        lines[i].translation = matched
                    }
                }
            }
        }
        return lines
    }

    private static func nearestTranslation(for time: Double, in sortedTrans: [LyricLine], tolerance: Double) -> String? {
        var low = 0
        var high = sortedTrans.count - 1
        while low < high {
            let mid = (low + high) / 2
            if sortedTrans[mid].time < time {
                low = mid + 1
            } else {
                high = mid
            }
        }
        var bestIdx = low
        var bestDiff = abs(sortedTrans[low].time - time)
        if low > 0 {
            let prevDiff = abs(sortedTrans[low - 1].time - time)
            if prevDiff < bestDiff {
                bestDiff = prevDiff
                bestIdx = low - 1
            }
        }
        return bestDiff <= tolerance ? sortedTrans[bestIdx].text : nil
    }

    private static func parseCore(_ raw: String, offset: Double) -> [LyricLine] {
        var lines: [LyricLine] = []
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
            for time in times {
                lines.append(LyricLine(time: max(0, time + offset), text: text))
            }
        }
        return lines.sorted { $0.time < $1.time }
    }

    private static func declaredOffsetSeconds(in raw: String) -> Double {
        guard let regex = offsetRegex,
              let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
              let range = Range(match.range(at: 1), in: raw),
              let milliseconds = Double(raw[range]) else {
            return 0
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
    static let userOffsetKey = "beans.lyricOffset"

    static func effectiveProgress(_ progress: Double, userOffset: Double? = nil) -> Double {
        let offset = userOffset ?? UserDefaults.standard.double(forKey: userOffsetKey)
        return max(0, progress + offset)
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
