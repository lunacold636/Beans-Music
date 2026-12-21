import Foundation
import UIKit

/// 闪退检测与崩溃日志：捕获未捕获 NSException，并在下次启动时检测上次是否异常退出。
/// 不注册非 async-signal-safe 的 POSIX signal 处理器，以免崩溃时死锁或吞掉系统原生崩溃报告。
final class CrashReporter {
    static let shared = CrashReporter()

    /// 启动是否仍在进行（正常完成前为 true；若上次退出时仍为 true，说明可能闪退）
    private static let launchKey = "beans.launchInProgress"

    private static let lock = NSLock()
    private static var previousExceptionHandler: (@convention(c) (NSException) -> Void)?
    private static var cachedDeviceModel = "iOS Device"
    private static var cachedOSVersion = "iOS"

    private init() {
        if Thread.isMainThread {
            Self.cachedDeviceModel = UIDevice.current.model
            Self.cachedOSVersion = UIDevice.current.systemName + " " + UIDevice.current.systemVersion
        } else {
            DispatchQueue.main.async {
                Self.lock.lock()
                Self.cachedDeviceModel = UIDevice.current.model
                Self.cachedOSVersion = UIDevice.current.systemName + " " + UIDevice.current.systemVersion
                Self.lock.unlock()
            }
        }

        let wasInProgress = UserDefaults.standard.bool(forKey: Self.launchKey)
        if wasInProgress {
            BeansLogger.shared.log("⚠ 检测到上次运行异常退出（疑似闪退）。可在系统分析日志或 crash-*.log 中查看详情", level: .error)
        }
        UserDefaults.standard.set(true, forKey: Self.launchKey)

        Self.previousExceptionHandler = NSGetUncaughtExceptionHandler()
        NSSetUncaughtExceptionHandler { exception in
            let detail = """
            [未捕获异常] \(exception.name.rawValue)
            reason: \(exception.reason ?? "无")
            stack:
            \(exception.callStackSymbols.joined(separator: "\n"))
            """
            CrashReporter.writeCrash(detail)
            CrashReporter.previousExceptionHandler?(exception)
        }
    }

    /// 启动正常完成后调用，标记本次启动成功（避免下次误报闪退）
    func markLaunchCompleted() {
        UserDefaults.standard.set(false, forKey: Self.launchKey)
    }

    /// 异常内容写入崩溃日志文件（存储在 Library/Caches/BeansLogs，避免经由 Files 文件共享暴露）
    static func writeCrash(_ text: String) {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        var dir = base.appendingPathComponent("BeansLogs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)

        let now = Date()
        let displayFormatter = DateFormatter()
        displayFormatter.locale = Locale(identifier: "en_US_POSIX")
        displayFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        let stamp = displayFormatter.string(from: now)

        let fileFormatter = DateFormatter()
        fileFormatter.locale = Locale(identifier: "en_US_POSIX")
        fileFormatter.dateFormat = "yyyy-MM-dd_HH-mm-ss-SSS"
        let fileStamp = fileFormatter.string(from: now)
        let suffix = String(UUID().uuidString.prefix(8)).lowercased()

        let file = dir.appendingPathComponent("crash-\(fileStamp)-\(suffix).log")
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        Self.lock.lock()
        let device = Self.cachedDeviceModel
        let os = Self.cachedOSVersion
        Self.lock.unlock()
        let content = """
        Beans Music 异常日志
        时间：\(stamp)
        版本：\(version) (build \(build))
        设备：\(device)
        系统：\(os)
        -------------------------
        \(text)
        """
        try? content.data(using: .utf8)?.write(to: file, options: .atomic)

        // 仅保留最近 10 份崩溃日志，避免无限堆积
        if let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        ) {
            let crashFiles = files
                .filter { $0.lastPathComponent.hasPrefix("crash-") && $0.pathExtension == "log" }
                .sorted { lhs, rhs in
                    let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    return lDate > rDate
                }
            for stale in crashFiles.dropFirst(10) {
                try? FileManager.default.removeItem(at: stale)
            }
        }
    }
}
