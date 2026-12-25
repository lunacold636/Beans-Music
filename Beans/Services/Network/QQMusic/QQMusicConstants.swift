import Foundation

/// QQ 音乐接口常量中心：统一收口协议端点、目录 ID、分片上限、UA 与 Referer 魔法值。
enum QQMusicConstants {
    /// 「我的喜欢」歌单在 QQ 音乐服务端的固定目录 ID
    static let likedDirID = 201
    /// 「我的喜欢」本地占位歌单 ID
    static let likedPlaylistID = -201
    /// 批量写歌单单次请求的曲目分片上限
    static let playlistWriteChunkSize = 50
    /// 歌单/喜欢分页单页最大条数
    static let playlistFetchPageSize = 300
    /// 歌单写操作后等待 QQ 读副本最终一致性的延迟（2 秒）
    static let playlistMutationRefreshDelayNs: UInt64 = 2_000_000_000

    enum Endpoint {
        static let musicu = "https://u.y.qq.com/cgi-bin/musicu.fcg"
        static let search = "https://c.y.qq.com/soso/fcgi-bin/search_for_qq_cp"
        static let likedCoverURL = URL(string: "https://y.gtimg.cn/mediastyle/global/img/cover_like.png")
    }

    enum UserAgent {
        static let androidWrite = "QQMusic 20090008(android 13)"
        static let iosWeb = "Mozilla/5.0 (iPhone; CPU iPhone OS 16_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 QQMusic/9.0.5"
        static let iosCover = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15"
        static let desktopChrome = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
        static let audioStream = "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:80.0) Gecko/20100101 Firefox/80.0"
        static let legacyMusicu = "Mozilla/5.0 (compatible; MSIE 9.0; Windows NT 6.1; WOW64; Trident/5.0)"
    }

    enum Referer {
        static let home = "https://y.qq.com/"
        static let playlist = "https://y.qq.com/n/yqq/playlist"
        static let profile = "https://y.qq.com/portal/profile.html"
    }
}
