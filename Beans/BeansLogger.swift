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
        let snapshot = recentEntries
        lock.unlock()
        DispatchQueue.main.async { [weak self] in
            self?.entries = snapshot
        }
        ioQueue.async { [weak self] in
            self?.writeOnIOQueue(formattedLine, date: now)
        }
    }

    /// 全部日志文本（按时间正序）
    var fullText: String {
        lock.lock()
        let snapshot = recentEntries
        lock.unlock()
        return snapshot.map(\.line).joined(separator: "\n")
    }

    /// 清空内存日志与日志文件
    func clear() {
        lock.lock()
        recentEntries = []
        lock.unlock()
        DispatchQueue.main.async { [weak self] in
            self?.entries = []
        }
        ioQueue.async { [weak self] in
            guard let self else { return }
            try? FileManager.default.removeItem(at: self.logDirectory)
        }
        log("日志已清空", level: .info)
    }

    // MARK: - 文件持久化

    private var logDirectory: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BeansLogs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func fileURL(for date: Date) -> URL {
        logDirectory.appendingPathComponent("beans-\(Self.fileStampString(date)).log")
    }

    /// 导出日志文件（等待挂起写入刷盘后返回）
    func exportLogURL() -> URL {
        let now = Date()
        let fallbackText = fullText
        return ioQueue.sync {
            let url = fileURL(for: now)
            if !FileManager.default.fileExists(atPath: url.path) {
                try? fallbackText.write(to: url, atomically: true, encoding: .utf8)
            }
            return url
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
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            handle.seekToEndOfFile()
            handle.write(payload)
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
