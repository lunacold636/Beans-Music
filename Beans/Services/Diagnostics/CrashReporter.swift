import Foundation
import MetricKit
import UIKit

/// 闪退检测与崩溃日志：
/// 1) 订阅系统 `MetricKit` (`MXDiagnosticPayload`)，在下次启动时安全接收 Swift trap、`EXC_BAD_ACCESS`、看门狗超时等系统级崩溃诊断并落盘；
/// 2) 捕获未捕获 `NSException`；
/// 3) 检测启动阶段异常退出。
/// 不注册非 async-signal-safe 的 POSIX signal 处理器，以免崩溃时死锁或吞掉系统原生崩溃报告。
final class CrashReporter: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = CrashReporter()

    /// 启动是否仍在进行（正常完成前为 true；若上次退出时仍为 true，说明启动阶段发生闪退）
    private static let launchKey = "beans.launchInProgress"

    private static var previousExceptionHandler: (@convention(c) (NSException) -> Void)?
    private static let deviceSummary: (model: String, os: String) = {
        if Thread.isMainThread {
            return MainActor.assumeIsolated {
                (UIDevice.current.model, "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)")
            }
        }
        let info = ProcessInfo.processInfo.operatingSystemVersionString
        return ("iOS Device", info)
    }()

    private override init() {
        _ = Self.deviceSummary
        super.init()

        let wasInProgress = UserDefaults.standard.bool(forKey: Self.launchKey)
        if wasInProgress {
            BeansLogger.shared.log("⚠ 检测到上次启动阶段异常退出（疑似闪退），导出全部日志可一并查看 crash-*.log 详情", level: .error)
        }
        UserDefaults.standard.set(true, forKey: Self.launchKey)

        MXMetricManager.shared.add(self)

        Self.previousExceptionHandler = NSGetUncaughtExceptionHandler()
        NSSetUncaughtExceptionHandler { exception in
            let detail = """
            [未捕获 NSException] \(exception.name.rawValue)
            reason: \(exception.reason ?? "无")
            stack:
            \(exception.callStackSymbols.joined(separator: "\n"))
            """
            CrashReporter.writeCrash(detail)
            CrashReporter.previousExceptionHandler?(exception)
        }
    }

    deinit {
        MXMetricManager.shared.remove(self)
    }

    /// 启动正常完成后调用，标记本次启动成功（避免下次误报启动闪退）
    func markLaunchCompleted() {
        UserDefaults.standard.set(false, forKey: Self.launchKey)
    }

    // MARK: - MetricKit 系统崩溃与异常诊断回调

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            guard let crashes = payload.crashDiagnostics, !crashes.isEmpty else { continue }
            for crash in crashes {
                let jsonText = String(data: crash.jsonRepresentation(), encoding: .utf8) ?? "<unavailable>"
                let detail = """
                [MetricKit 系统崩溃诊断]
                terminationReason: \(crash.terminationReason ?? "unknown")
                exceptionType: \(crash.exceptionType?.intValue ?? -1)
                exceptionCode: \(crash.exceptionCode?.intValue ?? -1)
                signal: \(crash.signal?.intValue ?? -1)
                virtualMemoryRegionInfo: \(crash.virtualMemoryRegionInfo ?? "none")
                payload:
                \(jsonText)
                """
                Self.writeCrash(detail)
                BeansLogger.shared.log(
                    "收到系统上次崩溃诊断：signal=\(crash.signal?.intValue ?? -1) reason=\(crash.terminationReason ?? "unknown")（已写入 crash-*.log，可通过导出日志获取）",
                    level: .error
                )
            }
        }
    }

    /// 异常内容写入崩溃日志文件（存储在 Library/Caches/BeansLogs，避免经由 Files 文件共享直接暴露）
    static func writeCrash(_ text: String) {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        var dir = base.appendingPathComponent("BeansLogs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)

        let now = Date()
        let unixMillis = Int64(now.timeIntervalSince1970 * 1000)
        let suffix = String(UUID().uuidString.prefix(8)).lowercased()
        let file = dir.appendingPathComponent("crash-\(unixMillis)-\(suffix).log")
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let summary = Self.deviceSummary
        let content = """
        Beans Music 异常日志
        时间戳(ms)：\(unixMillis)
        版本：\(version) (build \(build))
        设备：\(summary.model)
        系统：\(summary.os)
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
