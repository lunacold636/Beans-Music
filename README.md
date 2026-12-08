# Beans Music (QQ 音乐纯净定制版)

基于 [XIaodou0416/Beans-Music](https://github.com/XIaodou0416/Beans-Music) 深度定制的纯原生 SwiftUI iOS QQ 音乐客户端（零第三方依赖），专注于无广告、纯净快速的个人听歌体验。

## 核心特性

- **纯 QQ 音乐官方源**：已彻底移除网易云、酷狗及所有第三方音源与脚本，使用 QQ 音乐官方 `musicu.fcg` / `vkey` 接口与绿钻无损音质（`F000` FLAC / `M800` / `M500` / `C400`），支持单节点故障同音质备用 CDN 重试。
- **个性化首页推荐**：基于 `GetRadarSong`、`MbTrackRadioSvr.get_radio_track` 与 `GetSimilarSongs` 结合账号“我喜欢”生成口味推荐。
- **无限滚动搜索**：采用 `DoSearchForQQMusicMobile` + `QIMEI36`，支持流式下拉分页加载。
- **QQ 音乐式播放页**：顶部退出按钮 + 手势下滑关闭、大尺寸专辑封面、实时双行歌词预览与防误触歌词点选、单排 5 键控制栏，以及完整的 10 段参量均衡器（实时音频无阻塞锁处理）。
- **本地 LRU 音频磁盘缓存**：按音质档位隔离缓存（`关闭 / 1 GB / 5 GB / 30 GB`，默认 `5 GB`），支持“仅 Wi-Fi 自动缓存”与一键清空，二次收听 0 API 请求秒播。
- **安全凭证与双向歌单同步**：登录 Cookie 自动存储于 iOS Keychain；音乐库 QQ 歌单支持完整双向云端同步（新建/删除自建歌单、收藏/取消收藏他人歌单、歌单内增删歌曲、红心“我喜欢”同步），纯本地歌单独立管理。

## 构建说明

本项目使用 `XcodeGen` 管理工程（`project.yml`），兼容 Xcode 16.2（iOS 18.2 SDK）与 Xcode 26（iOS 26 SDK）：

```bash
xcodegen generate
xcodebuild -project Beans.xcodeproj \
  -scheme Beans \
  -configuration Release \
  -sdk iphoneos \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build
```
