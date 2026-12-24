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
final class BeansLogger: ObservableObject, @unchecked Sendable {
    static let shared = BeansLogger()

    @Published private(set) var entries: [BeansLogEntry] = []

    private let maxEntries = 5000
    private let maxLogFileBytes = 10 * 1024 * 1024
    private let maxLogRetentionDays = 7
    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.beans.logger.io", qos: .utility)
    private var recentEntries: [BeansLogEntry] = []
    private var publishScheduled = false
    private var clearGeneration: UInt64 = 0
    private var cachedLogDirectory: URL?
    private var lastPrunedStamp: String?

    private static let formatterLock = NSLock()
    private static let lineFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()
    private static let fileStampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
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
        let capturedGeneration = clearGeneration
        lock.unlock()
        if shouldSchedulePublish {
            DispatchQueue.main.async { [weak self] in
                self?.publishLatestEntriesOnMain()
            }
        }
        ioQueue.async { [weak self] in
            self?.writeOnIOQueue(formattedLine, date: now, expectedGeneration: capturedGeneration)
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

    private func currentClearGeneration() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return clearGeneration
    }

    /// 清空内存日志与日志文件
    func clear() {
        lock.lock()
        clearGeneration &+= 1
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
            let dir = self.resolveLogDirectoryURL()
            try? FileManager.default.removeItem(at: dir)
            self.cachedLogDirectory = nil
            self.lastPrunedStamp = nil
        }
        log("日志已清空", level: .info)
    }

    // MARK: - 文件持久化

    private func resolveLogDirectoryURL() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("BeansLogs", isDirectory: true)
    }

    private func ensureLogDirectoryOnIOQueue() -> URL {
        if let cached = cachedLogDirectory,
           FileManager.default.fileExists(atPath: cached.path) {
            return cached
        }
        var dir = resolveLogDirectoryURL()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        cachedLogDirectory = dir
        return dir
    }

    private func fileURL(for date: Date, in dir: URL) -> URL {
        dir.appendingPathComponent("beans-\(Self.fileStampString(date)).log")
    }

    private func pruneOldLogsOnIOQueue(in dir: URL, now: Date) {
        let todayStamp = Self.fileStampString(now)
        guard lastPrunedStamp != todayStamp else { return }
        lastPrunedStamp = todayStamp

        let cutoffDate = Calendar.current.date(byAdding: .day, value: -maxLogRetentionDays, to: now)
            ?? now.addingTimeInterval(-Double(maxLogRetentionDays) * 86_400)
        let cutoffStamp = Self.fileStampString(cutoffDate)

        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        ) else { return }

        for url in files {
            let name = url.lastPathComponent
            guard name.hasPrefix("beans-"), url.pathExtension == "log" else { continue }
            let stampStart = name.index(name.startIndex, offsetBy: "beans-".count)
            if name.distance(from: stampStart, to: name.endIndex) >= 8 {
                let stampEnd = name.index(stampStart, offsetBy: 8)
                let stamp = String(name[stampStart..<stampEnd])
                if stamp.allSatisfy(\.isASCII) && stamp.allSatisfy(\.isNumber) {
                    if stamp < cutoffStamp {
                        try? FileManager.default.removeItem(at: url)
                    }
                    continue
                }
            }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modified < cutoffDate {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private func appendFile(_ source: URL, to destination: URL) -> Bool {
        guard let input = try? FileHandle(forReadingFrom: source) else { return false }
        defer { try? input.close() }
        if !FileManager.default.fileExists(atPath: destination.path) {
            FileManager.default.createFile(atPath: destination.path, contents: nil)
        }
        guard let output = try? FileHandle(forWritingTo: destination) else { return false }
        defer { try? output.close() }
        do {
            _ = try output.seekToEnd()
            while true {
                let chunk = try input.read(upToCount: 64 * 1024) ?? Data()
                if chunk.isEmpty { break }
                try output.write(contentsOf: chunk)
            }
            return true
        } catch {
            return false
        }
    }

    /// 异步导出日志快照文件（不阻塞主线程，且避免分享时与后台写入/轮转竞争）
    func exportLogURLAsync(filter: BeansLogLevel? = nil) async -> URL {
        let now = Date()
        let stamp = Self.fileStampString(now)
        return await withCheckedContinuation { continuation in
            ioQueue.async { [weak self] in
                guard let self else {
                    let fallback = FileManager.default.temporaryDirectory
                        .appendingPathComponent("BeansLogExport/beans-\(stamp)-empty.log")
                    continuation.resume(returning: fallback)
                    return
                }
                let exportDir = FileManager.default.temporaryDirectory.appendingPathComponent("BeansLogExport", isDirectory: true)
                try? FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)
                let suffix = filter?.rawValue.lowercased() ?? "all"
                let exportURL = exportDir.appendingPathComponent("beans-\(stamp)-\(suffix).log")
                try? FileManager.default.removeItem(at: exportURL)
                if filter == nil {
                    let dir = self.ensureLogDirectoryOnIOQueue()
                    let allFiles = (try? FileManager.default.contentsOfDirectory(
                        at: dir,
                        includingPropertiesForKeys: [.contentModificationDateKey],
                        options: .skipsHiddenFiles
                    )) ?? []
                    let beanLogs = allFiles
                        .filter { $0.lastPathComponent.hasPrefix("beans-") && $0.pathExtension == "log" }
                        .sorted { lhs, rhs in
                            let lName = lhs.lastPathComponent
                            let rName = rhs.lastPathComponent
                            let lStamp = String(lName.dropFirst("beans-".count).prefix(8))
                            let rStamp = String(rName.dropFirst("beans-".count).prefix(8))
                            if lStamp != rStamp { return lStamp < rStamp }
                            let lRotated = lName.hasSuffix(".1.log")
                            let rRotated = rName.hasSuffix(".1.log")
                            if lRotated != rRotated { return lRotated }
                            return lName < rName
                        }
                    let crashLogs = allFiles
                        .filter { $0.lastPathComponent.hasPrefix("crash-") && $0.pathExtension == "log" }
                        .sorted { $0.lastPathComponent < $1.lastPathComponent }

                    var appendedAny = false
                    for file in beanLogs {
                        if self.appendFile(file, to: exportURL) {
                            appendedAny = true
                        }
                    }
                    if !crashLogs.isEmpty {
                        if let header = "\n========== Crash Diagnostics ==========\n".data(using: .utf8) {
                            self.appendData(header, to: exportURL)
                        }
                        for crashFile in crashLogs {
                            if let title = "\n--- \(crashFile.lastPathComponent) ---\n".data(using: .utf8) {
                                self.appendData(title, to: exportURL)
                            }
                            if self.appendFile(crashFile, to: exportURL) {
                                appendedAny = true
                            }
                        }
                    }
                    if appendedAny {
                        continuation.resume(returning: exportURL)
                        return
                    }
                    try? FileManager.default.removeItem(at: exportURL)
                }
                let snapshotText = self.text(filteredBy: filter)
                try? snapshotText.write(to: exportURL, atomically: true, encoding: .utf8)
                continuation.resume(returning: exportURL)
            }
        }
    }

    private func appendData(_ data: Data, to destination: URL) {
        if !FileManager.default.fileExists(atPath: destination.path) {
            FileManager.default.createFile(atPath: destination.path, contents: data)
            return
        }
        guard let output = try? FileHandle(forWritingTo: destination) else { return }
        defer { try? output.close() }
        do {
            _ = try output.seekToEnd()
            try output.write(contentsOf: data)
        } catch {}
    }

    private func writeOnIOQueue(_ line: String, date: Date, expectedGeneration: UInt64) {
        guard currentClearGeneration() == expectedGeneration else { return }
        let dir = ensureLogDirectoryOnIOQueue()
        pruneOldLogsOnIOQueue(in: dir, now: date)
        let url = fileURL(for: date, in: dir)
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        if fileSize > maxLogFileBytes {
            let rotated = url.deletingPathExtension().appendingPathExtension("1.log")
            try? FileManager.default.removeItem(at: rotated)
            try? FileManager.default.moveItem(at: url, to: rotated)
        }
        let payload = (line + "\n").data(using: .utf8) ?? Data()
        if FileManager.default.fileExists(atPath: url.path) {
            guard let handle = try? FileHandle(forWritingTo: url) else {
                // 文件已存在但句柄暂时无法打开时，仅丢弃当前单行，严禁走 atomic 覆盖整份历史日志
                return
            }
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
