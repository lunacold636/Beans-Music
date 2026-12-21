import Foundation
import SwiftUI

// MARK: - 日志级别

enum BeansLogLevel: String, CaseIterable {
    case debug = "DEBUG"
    case info = "INFO"
    case warn = "WARN"
    case error = "ERROR"

    var tint: Color {
        switch self {
        case .debug: return .secondary
        case .info: return .blue
        case .warn: return .orange
        case .error: return .red
        }
    }
}

// MARK: - 单条日志

struct BeansLogEntry: Identifiable, Equatable {
    let id = UUID()
    let date: Date
    let level: BeansLogLevel
    let message: String
}

// MARK: - 全局日志中心

/// 全局日志中心：线程安全格式化 + 内存环形缓存 + 后台串行队列落盘（不阻塞主线程）。
final class BeansLogger: ObservableObject {
    static let shared = BeansLogger()

    @Published private(set) var entries: [BeansLogEntry] = []

    private let maxEntries = 5000
    private let maxLogFileBytes = 10 * 1024 * 1024
    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.beans.logger.io", qos: .utility)
    private var recentEntries: [BeansLogEntry] = []
    private var publishScheduled = false

    private static let formatterLock = NSLock()
    private static let lineFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()
    private static let fileStampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd"
        return f
    }()

    private init() {
        log("Beans Music 启动（版本 \(Self.appVersion)）", level: .info)
    }

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    static func dateString(_ date: Date) -> String {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return lineFormatter.string(from: date)
    }

    private static func fileStampString(_ date: Date) -> String {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return fileStampFormatter.string(from: date)
    }

    /// 记录一条日志（任意线程可调用，文件写入异步串行执行）
    func log(_ message: String, level: BeansLogLevel = .debug) {
        let now = Date()
        let entry = BeansLogEntry(date: now, level: level, message: message)
        let formattedLine = "[\(Self.dateString(now))] [\(level.rawValue)] \(message)"
        lock.lock()
        recentEntries.append(entry)
        if recentEntries.count > maxEntries {
            recentEntries.removeFirst(recentEntries.count - maxEntries)
        }
        let shouldSchedulePublish = !publishScheduled
        if shouldSchedulePublish {
            publishScheduled = true
        }
        lock.unlock()
        if shouldSchedulePublish {
            DispatchQueue.main.async { [weak self] in
                self?.publishLatestEntriesOnMain()
            }
        }
        ioQueue.async { [weak self] in
            self?.writeOnIOQueue(formattedLine, date: now)
        }
    }

    private func publishLatestEntriesOnMain() {
        lock.lock()
        publishScheduled = false
        let snapshot = recentEntries
        lock.unlock()
        entries = snapshot
    }

    /// 全部日志文本（按时间正序）
    var fullText: String {
        text(filteredBy: nil)
    }

    /// 按可选级别过滤后的日志文本
    func text(filteredBy level: BeansLogLevel?) -> String {
        lock.lock()
        let snapshot = recentEntries
        lock.unlock()
        let filtered = level.map { target in snapshot.filter { $0.level == target } } ?? snapshot
        return filtered.map(\.line).joined(separator: "\n")
    }

    /// 清空内存日志与日志文件
    func clear() {
        lock.lock()
        recentEntries = []
        let shouldSchedulePublish = !publishScheduled
        if shouldSchedulePublish {
            publishScheduled = true
        }
        lock.unlock()
        if shouldSchedulePublish {
            DispatchQueue.main.async { [weak self] in
                self?.publishLatestEntriesOnMain()
            }
        }
        ioQueue.async { [weak self] in
            guard let self else { return }
            try? FileManager.default.removeItem(at: self.logDirectory)
        }
        log("日志已清空", level: .info)
    }

    // MARK: - 文件持久化

    private var logDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        var dir = base.appendingPathComponent("BeansLogs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir
    }

    private func fileURL(for date: Date) -> URL {
        logDirectory.appendingPathComponent("beans-\(Self.fileStampString(date)).log")
    }

    /// 异步导出日志快照文件（不阻塞主线程，且避免分享时与后台写入/轮转竞争）
    func exportLogURLAsync(filter: BeansLogLevel? = nil) async -> URL {
        let now = Date()
        let fallbackText = text(filteredBy: filter)
        let liveURL: URL? = filter == nil ? fileURL(for: now) : nil
        return await withCheckedContinuation { continuation in
            ioQueue.async {
                let exportDir = FileManager.default.temporaryDirectory.appendingPathComponent("BeansLogExport", isDirectory: true)
                try? FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)
                let suffix = filter?.rawValue.lowercased() ?? "all"
                let exportURL = exportDir.appendingPathComponent("beans-\(Self.fileStampString(now))-\(suffix).log")
                try? FileManager.default.removeItem(at: exportURL)
                if let liveURL,
                   FileManager.default.fileExists(atPath: liveURL.path),
                   (try? FileManager.default.copyItem(at: liveURL, to: exportURL)) != nil {
                    continuation.resume(returning: exportURL)
                    return
                }
                try? fallbackText.write(to: exportURL, atomically: true, encoding: .utf8)
                continuation.resume(returning: exportURL)
            }
        }
    }

    private func writeOnIOQueue(_ line: String, date: Date) {
        let url = fileURL(for: date)
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        if fileSize > maxLogFileBytes {
            let rotated = url.deletingPathExtension().appendingPathExtension("1.log")
            try? FileManager.default.removeItem(at: rotated)
            try? FileManager.default.moveItem(at: url, to: rotated)
        }
        let payload = (line + "\n").data(using: .utf8) ?? Data()
        if FileManager.default.fileExists(atPath: url.path),
           let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            do {
                _ = try handle.seekToEnd()
                try handle.write(contentsOf: payload)
            } catch {
                // 磁盘满或 IO 错误时静默放弃写入，避免崩溃
            }
        } else {
            try? payload.write(to: url, options: .atomic)
        }
    }
}

extension BeansLogEntry {
    var line: String {
        "[\(BeansLogger.dateString(date))] [\(level.rawValue)] \(message)"
    }
}
