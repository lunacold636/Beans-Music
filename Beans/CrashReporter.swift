import Foundation
import UIKit

/// 闪退检测与崩溃日志：捕获未捕获 NSException，并在下次启动时检测上次是否异常退出。
/// 不注册非 async-signal-safe 的 POSIX signal 处理器，以免崩溃时死锁或吞掉系统原生崩溃报告。
final class CrashReporter {
    static let shared = CrashReporter()

    /// 启动是否仍在进行（正常完成前为 true；若上次退出时仍为 true，说明可能闪退）
    private static let launchKey = "beans.launchInProgress"

    private init() {
        let wasInProgress = UserDefaults.standard.bool(forKey: Self.launchKey)
        if wasInProgress {
            BeansLogger.shared.log("⚠ 检测到上次运行异常退出（疑似闪退）。可在系统分析日志或 crash-*.log 中查看详情", level: .error)
        }
        UserDefaults.standard.set(true, forKey: Self.launchKey)

        NSSetUncaughtExceptionHandler { exception in
            let detail = """
            [未捕获异常] \(exception.name.rawValue)
            reason: \(exception.reason ?? "无")
            stack:
            \(exception.callStackSymbols.joined(separator: "\n"))
            """
            CrashReporter.writeCrash(detail)
        }
    }

    /// 启动正常完成后调用，标记本次启动成功（避免下次误报闪退）
    func markLaunchCompleted() {
        UserDefaults.standard.set(false, forKey: Self.launchKey)
    }

    /// 异常内容写入崩溃日志文件
    static func writeCrash(_ text: String) {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let dir = docs.appendingPathComponent("BeansLogs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let stamp = formatter.string(from: Date())

        let file = dir.appendingPathComponent("crash-\(stamp.replacingOccurrences(of: ":", with: "-")).log")
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let device = UIDevice.current.model
        let os = UIDevice.current.systemName + " " + UIDevice.current.systemVersion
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
    }
}
