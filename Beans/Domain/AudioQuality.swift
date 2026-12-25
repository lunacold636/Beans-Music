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
