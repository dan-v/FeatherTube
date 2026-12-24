import Foundation

public struct CaptionCue: Codable, Hashable, Sendable {
    public let start: Double
    public let end: Double
    public let text: String
    public init(start: Double, end: Double, text: String) { self.start = start; self.end = end; self.text = text }
}

/// WebVTT as YouTube serves it: cue settings, inline timing/class tags and entities removed,
/// near-zero "transition" cues from auto-captions dropped, cues sorted by start.
public enum WebVTT {
    public static func parse(_ source: String) -> [CaptionCue] {
        var cues: [CaptionCue] = []
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var index = 0
        while index < lines.count {
            let line = lines[index]
            guard line.contains("-->"), let (start, end) = timing(line) else { index += 1; continue }
            index += 1
            var text: [String] = []
            while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                let cleaned = clean(lines[index])
                if !cleaned.isEmpty { text.append(cleaned) }
                index += 1
            }
            guard end - start >= 0.05, !text.isEmpty else { continue }
            cues.append(CaptionCue(start: start, end: end, text: text.joined(separator: "\n")))
        }
        return cues.sorted { $0.start < $1.start }
    }

    /// The cue showing at `time` (latest start at or before it that has not ended), by binary search.
    public static func active(in cues: [CaptionCue], at time: Double) -> CaptionCue? {
        guard time.isFinite else { return nil }
        var low = 0, high = cues.count
        while low < high { let mid = (low + high) / 2; if cues[mid].start <= time { low = mid + 1 } else { high = mid } }
        var candidate = low - 1
        // Overlapping auto-caption cues: the newest one that still covers the time wins.
        while candidate >= 0 {
            if cues[candidate].end > time { return cues[candidate] }
            if time - cues[candidate].start > 300 { break }   // no real cue lasts longer; keeps a gap between cues cheap
            candidate -= 1
        }
        return nil
    }

    /// When what's showing changes next after `time`: the showing cue's end or the next cue's start, whichever comes first.
    public static func nextChange(in cues: [CaptionCue], after time: Double) -> Double? {
        guard time.isFinite else { return nil }
        var low = 0, high = cues.count
        while low < high { let mid = (low + high) / 2; if cues[mid].start <= time { low = mid + 1 } else { high = mid } }
        let start = low < cues.count ? cues[low].start : nil
        let end = active(in: cues, at: time)?.end
        return [start, end].compactMap { $0 }.min()
    }

    static func timing(_ line: String) -> (Double, Double)? {
        let parts = line.components(separatedBy: "-->")
        guard parts.count == 2, let start = seconds(parts[0]),
              let end = seconds(parts[1].split(separator: " ", omittingEmptySubsequences: true).first.map(String.init) ?? ""),
              end > start else { return nil }
        return (start, end)
    }

    static func seconds(_ value: String) -> Double? {
        let fields = value.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard (2...3).contains(fields.count) else { return nil }
        var total = 0.0
        for field in fields { guard let number = Double(field), number.isFinite, number >= 0 else { return nil }; total = total * 60 + number }
        return total
    }

    static func clean(_ line: String) -> String {
        var text = line.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
        // "&amp;" last: "&amp;lt;" is the text "&lt;", not "<".
        for (entity, character) in [("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&#39;", "'"), ("&quot;", "\""), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        return text.trimmingCharacters(in: .whitespaces)
    }
}
