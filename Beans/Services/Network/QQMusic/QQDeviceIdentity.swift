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
        if let stored = readKeychainString(service: keychainService, account: keychainAccount),
           stored.count == 32 {
            return stored
        }
        if let legacy = UserDefaults.standard.string(forKey: legacyDefaultsKey), legacy.count == 32 {
            if writeKeychainString(legacy, service: keychainService, account: keychainAccount) {
                UserDefaults.standard.removeObject(forKey: legacyDefaultsKey)
            }
            return legacy
        }
        let generated = UUID().uuidString
            .replacingOccurrences(of: "-", with: "")
            .lowercased()
        _ = writeKeychainString(generated, service: keychainService, account: keychainAccount)
        return generated
    }

    static func readKeychainData(service: String, account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return data
    }

    static func readKeychainString(service: String, account: String) -> String? {
        guard let data = readKeychainData(service: service, account: account) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func writeKeychainData(_ data: Data, service: String, account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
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

    @discardableResult
    static func writeKeychainString(_ value: String, service: String, account: String) -> Bool {
        writeKeychainData(Data(value.utf8), service: service, account: account)
    }

    static func deleteKeychain(service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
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
    /// lock 仅保护内存状态（绝不跨越 Keychain IPC 持有）；keychainLock 仅串行化 Keychain 写/删。
    /// 锁顺序严格固定为：keychainLock -> lock。
    private let lock = NSLock()
    private let keychainLock = NSLock()
    private var memory: BeansAndroidSession?
    private var generation: UInt64 = 0

    var current: BeansAndroidSession? {
        let (cached, capturedGen): (BeansAndroidSession?, UInt64) = lock.withLock {
            (memory, generation)
        }
        if let cached { return cached }

        var loaded: BeansAndroidSession?
        var shouldRemoveLegacy = false
        if let data = BeansDeviceIdentity.readKeychainData(service: keychainService, account: keychainAccount),
           let value = try? JSONDecoder().decode(BeansAndroidSession.self, from: data) {
            loaded = value
            if UserDefaults.standard.object(forKey: legacyDefaultsKey) != nil {
                shouldRemoveLegacy = true
            }
        } else if let legacyData = UserDefaults.standard.data(forKey: legacyDefaultsKey),
                  let value = try? JSONDecoder().decode(BeansAndroidSession.self, from: legacyData) {
            if BeansDeviceIdentity.writeKeychainData(legacyData, service: keychainService, account: keychainAccount) {
                shouldRemoveLegacy = true
            }
            loaded = value
        }
        if shouldRemoveLegacy {
            UserDefaults.standard.removeObject(forKey: legacyDefaultsKey)
        }
        guard let loaded else { return nil }
        return lock.withLock {
            if let existing = memory { return existing }
            guard generation == capturedGen else { return memory }
            memory = loaded
            return loaded
        }
    }

    func update(_ value: BeansAndroidSession) {
        let encoded = try? JSONEncoder().encode(value)
        let capturedGen: UInt64 = lock.withLock {
            generation &+= 1
            memory = value
            return generation
        }
        keychainLock.withLock {
            let stillLatest = lock.withLock { generation == capturedGen }
            guard stillLatest else { return }
            if let encoded {
                _ = BeansDeviceIdentity.writeKeychainData(encoded, service: keychainService, account: keychainAccount)
            }
            UserDefaults.standard.removeObject(forKey: legacyDefaultsKey)
        }
    }

    func clear() {
        let capturedGen: UInt64 = lock.withLock {
            generation &+= 1
            memory = nil
            return generation
        }
        keychainLock.withLock {
            let stillLatest = lock.withLock { generation == capturedGen }
            guard stillLatest else { return }
            BeansDeviceIdentity.deleteKeychain(service: keychainService, account: keychainAccount)
            UserDefaults.standard.removeObject(forKey: legacyDefaultsKey)
        }
    }
}
