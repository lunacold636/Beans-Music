import Foundation

/// 全 App 高频中文文案中心：统一交互提示、状态文案与错误提示，避免散落硬编码字符串。
enum AppCopy {
    enum Action {
        static let cancel = "取消"
        static let confirm = "确定"
        static let done = "完成"
        static let delete = "删除"
        static let retry = "重试"
        static let playNext = "下一首播放"
        static let playNow = "立即播放"
        static let addToPlaylist = "添加到歌单"
        static let multiSelect = "多选歌曲"
        static let removeFromPlaylist = "移出歌单"
        static let unlike = "取消喜欢"
        static let like = "喜欢"
        static let download = "下载"
    }

    enum Auth {
        static let requireQQLoginInSettings = "请先在设置中登录 QQ 音乐"
        static let requireQQLoginForPlaylist = "请先在「音乐库 → 右上角设置」中登录 QQ 音乐后添加到歌单"
        static let checkLoginStatus = "请检查 QQ 音乐登录态"
        static let checkLoginOrRetry = "请检查 QQ 音乐登录态或稍后重试"
    }

    enum Playlist {
        static let likedName = "我的喜欢"
        static let createdPrefix = "自建"
        static let collectedPrefix = "收藏"
        static let missingDirID = "未获取到歌单目录 ID，请下拉刷新歌单后重试"
        static let noWritablePlaylists = "暂无可添加的自建歌单"
        static let refreshFailedKeepCache = "刷新歌单失败，已保留本地缓存"

        static func addedSingle(to name: String) -> String {
            "已添加到「\(name)」"
        }

        static func addedBatch(count: Int, to name: String) -> String {
            "已将 \(count) 首歌曲添加到「\(name)」"
        }

        static func addFailed(_ reason: String) -> String {
            "添加失败：\(reason)"
        }
    }

    enum Playback {
        static let alreadyPlayingSong = "当前正在播放该歌曲"
        static let addedSingleToPlayNext = "已加入下一首播放"

        static func addedBatchToPlayNext(count: Int) -> String {
            "已将 \(count) 首歌曲加入下一首播放"
        }
    }

    enum Download {
        static let inProgress = "正在下载中，请稍候"
        static let missingQQIdentity = "缺少 QQ 音乐歌曲标识"
        static let failed = "下载失败"
        static let noLogs = "暂无日志"
    }
}
