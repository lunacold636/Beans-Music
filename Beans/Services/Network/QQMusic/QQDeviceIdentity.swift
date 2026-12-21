import Foundation
import Security
import CryptoKit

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
// MARK: - 统一 Android 设备指纹（方案 A + B）

/// 全局 Android 设备身份：每个安装独立、长期不变，所有 Android 协议请求共用。
/// - GUID 存 Keychain（重装保留），旧版 UserDefaults 值自动迁移；
/// - aid / OpenUDID2 由 GUID 派生，保证稳定且格式正确；
/// - phonetype / os_ver 固定成同一机型档案，与 UA 的 `android 13` 对齐。
enum BeansDeviceIdentity {
    /// 有效 QIMEI36（保持既有值不变，避免随机值被服务端判为无效指纹）。
    static let qimei36 = "6c9d3cd110abca9b16311cee10001e717614"
    /// 固定机型：Xiaomi 13，与 osVersion 13 同一档案。
    static let phonetype = "2211133C"
    static let osVersion = "13"
    static let channelID = "10003505"

    /// 回滚开关：true 时恢复旧版 5 字段 comm（不携带设备信息）。
    static var useLegacyComm: Bool {
        get { UserDefaults.standard.bool(forKey: "beans.qqmusic.legacyComm.v1") }
        set { UserDefaults.standard.set(newValue, forKey: "beans.qqmusic.legacyComm.v1") }
    }

    /// 32 位小写 hex，Keychain 持久化；重装后仍保持不变。
    static let guid: String = loadOrCreateGUID()

    /// 32 位小写 hex，由 GUID 派生，作为 Android OpenUDID2。
    static let openUDID2: String = String(hexDigest(guid + "|openudid2").prefix(32))

    /// 16 位小写 hex，由 GUID 派生，模拟 ANDROID_ID。
    static let aid: String = String(hexDigest(guid + "|aid").prefix(16))

    private static let keychainService = "com.beans.qqmusic.device"
    private static let keychainAccount = "device.guid.v1"
    private static let legacyDefaultsKey = "beans.qqmusic.fixedDeviceGuid.v1"

    private static func loadOrCreateGUID() -> String {
        if let stored = readKeychain(), stored.count == 32 { return stored }
        if let legacy = UserDefaults.standard.string(forKey: legacyDefaultsKey), legacy.count == 32 {
            if writeKeychain(legacy) {
                UserDefaults.standard.removeObject(forKey: legacyDefaultsKey)
            }
            return legacy
        }
        let generated = String(
            (UUID().uuidString + UUID().uuidString)
                .replacingOccurrences(of: "-", with: "")
                .prefix(32)
                .lowercased()
        )
        _ = writeKeychain(generated)
        return generated
    }

    private static func readKeychain() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else { return nil }
        return value
    }

    @discardableResult
    private static func writeKeychain(_ value: String) -> Bool {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
        ]
        let updateAttributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecSuccess { return true }
        if updateStatus == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = data
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
        }
        return false
    }

    private static func hexDigest(_ input: String) -> String {
        SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Android 匿名设备会话（music.getSession.session.GetSession 获取，按自然日刷新）。
struct BeansAndroidSession: Codable {
    let uid: String
    let sid: String
    let savedAt: TimeInterval

    var savedToday: Bool {
        Calendar.current.isDateInToday(Date(timeIntervalSince1970: savedAt))
    }
}

/// 设备会话缓存：内存 + Keychain 持久化（跨启动复用，自动迁移旧版明文 UserDefaults）。
final class BeansAndroidSessionStore {
    static let shared = BeansAndroidSessionStore()
    private let legacyDefaultsKey = "beans.qqmusic.androidSession.v1"
    private let keychainService = "com.beans.qqmusic.device"
    private let keychainAccount = "android.session.v1"
    private let lock = NSLock()
    private var memory: BeansAndroidSession?

    var current: BeansAndroidSession? {
        lock.lock()
        defer { lock.unlock() }
        if let memory { return memory }
        if let data = readKeychainData(),
           let value = try? JSONDecoder().decode(BeansAndroidSession.self, from: data) {
            memory = value
            if UserDefaults.standard.object(forKey: legacyDefaultsKey) != nil {
                UserDefaults.standard.removeObject(forKey: legacyDefaultsKey)
            }
            return value
        }
        if let legacyData = UserDefaults.standard.data(forKey: legacyDefaultsKey),
           let value = try? JSONDecoder().decode(BeansAndroidSession.self, from: legacyData) {
            if writeKeychainData(legacyData) {
                UserDefaults.standard.removeObject(forKey: legacyDefaultsKey)
            }
            memory = value
            return value
        }
        return nil
    }

    func update(_ value: BeansAndroidSession) {
        lock.lock()
        memory = value
        if let data = try? JSONEncoder().encode(value) {
            _ = writeKeychainData(data)
        }
        UserDefaults.standard.removeObject(forKey: legacyDefaultsKey)
        lock.unlock()
    }

    func clear() {
        lock.lock()
        memory = nil
        deleteKeychainData()
        UserDefaults.standard.removeObject(forKey: legacyDefaultsKey)
        lock.unlock()
    }

    private func readKeychainData() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return data
    }

    @discardableResult
    private func writeKeychainData(_ data: Data) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
        ]
        let updateAttributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, updateAttributes as CFDictionary)
        if status == errSecSuccess { return true }
        if status == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = data
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
        }
        return false
    }

    private func deleteKeychainData() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
