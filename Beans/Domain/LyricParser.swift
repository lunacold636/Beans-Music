import Foundation

struct LyricLine: Identifiable, Hashable {
    let id: UUID
    let time: Double
    let text: String
    /// 歌词翻译（QQ trans，可空）
    var translation: String?

    init(time: Double, text: String, translation: String? = nil) {
        self.id = UUID()
        self.time = time
        self.text = text
        self.translation = translation
    }

    static func == (lhs: LyricLine, rhs: LyricLine) -> Bool {
        lhs.time == rhs.time
            && lhs.text == rhs.text
            && lhs.translation == rhs.translation
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(time)
        hasher.combine(text)
        hasher.combine(translation)
    }
}

enum LyricParser {
    private static let offsetRegex = try? NSRegularExpression(
        pattern: #"\[offset:\s*([+-]?\d+)\]"#,
        options: [.caseInsensitive]
    )
    private static let timeTagRegex = try? NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#)

    private struct ParsedEntry {
        let rawTime: Double
        let text: String
    }

    /// 解析歌词；可选传入翻译歌词，基于未偏移时间戳单调对齐翻译后统一应用 [offset:]
    static func parse(_ raw: String, translationRaw: String? = nil) -> [LyricLine] {
        let rawOffset = declaredOffsetSeconds(in: raw) ?? 0
        let items = parseEntries(raw)
        var translations = Array<String?>(repeating: nil, count: items.count)

        if let translationRaw, !translationRaw.isEmpty, !items.isEmpty {
            let transOffset = declaredOffsetSeconds(in: translationRaw) ?? rawOffset
            let offsetDelta = transOffset - rawOffset
            let transEntries = parseEntries(translationRaw)
                .map { entry in
                    (
                        time: entry.rawTime - offsetDelta,
                        text: entry.text
                    )
                }
                .sorted { $0.time < $1.time }

            if !transEntries.isEmpty {
                let tolerance = 0.25
                var transCursor = 0
                for i in items.indices {
                    let targetTime = items[i].rawTime
                    while transCursor < transEntries.count && transEntries[transCursor].time < targetTime - tolerance {
                        transCursor += 1
                    }
                    var bestIdx: Int?
                    var bestDiff = Double.greatestFiniteMagnitude
                    var scan = transCursor
                    while scan < transEntries.count && transEntries[scan].time <= targetTime + tolerance {
                        let diff = abs(transEntries[scan].time - targetTime)
                        if diff < bestDiff {
                            bestDiff = diff
                            bestIdx = scan
                        }
                        scan += 1
                    }
                    if let bestIdx {
                        let candidate = transEntries[bestIdx].text
                        transCursor = bestIdx + 1
                        if isValidTranslationText(candidate) {
                            translations[i] = candidate
                        }
                    }
                }
            }
        }

        return zip(items, translations).map { item, translation in
            LyricLine(
                time: max(0, item.rawTime - rawOffset),
                text: item.text,
                translation: translation
            )
        }
        .sorted { $0.time < $1.time }
    }

    private static func isValidTranslationText(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty
            && trimmed != "//"
            && trimmed != "/"
            && !trimmed.contains("享有本翻译作品的著作权")
    }

    private static func parseEntries(_ raw: String) -> [ParsedEntry] {
        var entries: [ParsedEntry] = []
        for line in raw.components(separatedBy: .newlines) {
            let times = parseTimes(in: line)
            guard !times.isEmpty else { continue }
            let text: String
            if let regex = timeTagRegex {
                let nsRange = NSRange(line.startIndex..., in: line)
                text = regex.stringByReplacingMatches(in: line, options: [], range: nsRange, withTemplate: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                text = line.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !text.isEmpty else { continue }
            for time in times {
                entries.append(ParsedEntry(rawTime: time, text: text))
            }
        }
        return entries.sorted { $0.rawTime < $1.rawTime }
    }

    private static func declaredOffsetSeconds(in raw: String) -> Double? {
        guard let regex = offsetRegex,
              let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
              let range = Range(match.range(at: 1), in: raw),
              let milliseconds = Double(raw[range]) else {
            return nil
        }
        return milliseconds / 1000.0
    }

    private static func parseTimes(in line: String) -> [Double] {
        guard let regex = timeTagRegex else { return [] }
        var times: [Double] = []
        let range = NSRange(line.startIndex..., in: line)
        regex.enumerateMatches(in: line, options: [], range: range) { match, _, _ in
            guard let match else { return }
            guard let minuteRange = Range(match.range(at: 1), in: line),
                  let secondRange = Range(match.range(at: 2), in: line) else { return }
            let minutes = Double(line[minuteRange]) ?? 0
            let seconds = Double(line[secondRange]) ?? 0
            var fraction = 0.0
            if match.numberOfRanges > 3, let fracRange = Range(match.range(at: 3), in: line) {
                let raw = String(line[fracRange])
                fraction = (Double(raw) ?? 0) / pow(10, Double(max(raw.count, 1)))
            }
            times.append(minutes * 60 + seconds + fraction)
        }
        return times
    }
}

enum LyricTiming {
    static let userOffsetKey = AppSettings.Key.lyricOffset

    static func effectiveProgress(_ progress: Double, userOffset: Double? = nil) -> Double {
        let offset = userOffset ?? UserDefaults.standard.double(forKey: userOffsetKey)
        return progress + offset
    }

    static func seekTime(for line: LyricLine, userOffset: Double? = nil) -> Double {
        let offset = userOffset ?? UserDefaults.standard.double(forKey: userOffsetKey)
        return max(0, line.time - offset)
    }
}
