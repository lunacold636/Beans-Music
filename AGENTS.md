# Beans-Music 版本号与 IPA 打包规范

1. **版本号（`MARKETING_VERSION`）与构建号（`CURRENT_PROJECT_VERSION`）维护**

   - 采用语义化版本 `MAJOR.MINOR.PATCH`（如 `1.1.0` → `1.1.1`）：
     - 架构/大版本升级：升 `MAJOR`，`Build` 重置为 `1`。
     - 大功能新增：升 `MINOR`，`Build` 重置为 `1`。
     - 小功能新增/优化：升 `PATCH`，`Build` 重置为 `1`。
     - 仅修复 bug 或当前版本重打：保持 `MARKETING_VERSION` 不变，仅将 `CURRENT_PROJECT_VERSION` 递增 `+1`。
   - 若用户指定了版本号或构建号，以用户指定值为准。

2. **配置双处同步**

   - 因本地环境可能未安装 `xcodegen`，修改版本后必须**同时更新**：
     - `project.yml`
     - `Beans.xcodeproj/project.pbxproj`（Debug 与 Release 两处）
   - 构建完成后，用 `plutil -p build/Build/Products/Release-iphoneos/Beans.app/Info.plist` 校验 `CFBundleShortVersionString` 与 `CFBundleVersion` 与目标一致。

3. **IPA 文件命名**

   - 无签名 IPA 文件名必须包含版本号与构建号，统一格式为：`Beans-v<MARKETING_VERSION>-build<CURRENT_PROJECT_VERSION>-unsigned.ipa`（例如 `Beans-v1.1.1-build2-unsigned.ipa`）。
   - 打包完成后清理临时 `Payload/` 目录，不要残留无版本号的旧 `Beans-unsigned.ipa`。
