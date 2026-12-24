import Foundation

/// What a watch page's `next` response adds to a lean resolve: chapters, the most-replayed graph and the channel's name.
public struct WatchMarks: Sendable, Equatable {
    public struct Chapter: Sendable, Equatable {
        public let start: Double
        public let title: String
        public init(start: Double, title: String) { self.start = start; self.title = title }
    }
    public let chapters: [Chapter]
    public let heat: [Heatmap.Segment]
    public let channelTitle: String?

    public init(chapters: [Chapter] = [], heat: [Heatmap.Segment] = [], channelTitle: String? = nil) {
        self.chapters = chapters; self.heat = heat; self.channelTitle = channelTitle
    }

    public static func parse(inWatchNext response: [String: Any]) -> WatchMarks {
        let player = playerBarChapters(response)
        return WatchMarks(chapters: player.isEmpty ? panelChapters(response) : player, heat: heat(response), channelTitle: channelTitle(response))
    }

    /// The chapters a description declares by YouTube's own rule: three or more timestamps in order, starting at zero.
    public static func chapters(inDescription description: String) -> [Chapter] {
        var found: [Chapter] = []
        for line in description.split(whereSeparator: \.isNewline) {
            guard let entry = chapterLine(String(line)) else { continue }
            if let last = found.last, entry.start <= last.start { continue }
            found.append(entry)
        }
        guard found.count >= 3, found[0].start == 0 else { return [] }
        return found
    }

    private static func chapterLine(_ line: String) -> Chapter? {
        let separators = CharacterSet(charactersIn: " \t-–—:|•·▶►()[]")
        let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.count >= 2 else { return nil }
        // The timestamp opens the line, or closes it ("Intro - 0:00").
        if let start = seconds(words[0].trimmingCharacters(in: separators)) {
            let title = words.dropFirst().joined(separator: " ").trimmingCharacters(in: separators)
            return title.isEmpty ? nil : Chapter(start: start, title: title)
        }
        if let start = seconds(words[words.count - 1].trimmingCharacters(in: separators)) {
            let title = words.dropLast().joined(separator: " ").trimmingCharacters(in: separators)
            return title.isEmpty ? nil : Chapter(start: start, title: title)
        }
        return nil
    }

    /// `m:ss`, `mm:ss` or `h:mm:ss`.
    static func seconds(_ text: String) -> Double? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3, parts.allSatisfy({ !$0.isEmpty && $0.count <= 2 && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }) else { return nil }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == parts.count, numbers.dropFirst().allSatisfy({ $0 < 60 }), parts.last?.count == 2 else { return nil }
        if parts.count == 3, parts[1].count != 2 { return nil }
        return Double(numbers.reduce(0) { $0 * 60 + $1 })
    }

    private static func playerBarChapters(_ response: [String: Any]) -> [Chapter] {
        let map = Lockups.path(response, "playerOverlays", "playerOverlayRenderer", "decoratedPlayerBarRenderer", "decoratedPlayerBarRenderer",
                               "playerBar", "multiMarkersPlayerBarRenderer", "markersMap") as? [Any] ?? []
        for key in ["DESCRIPTION_CHAPTERS", "AUTO_CHAPTERS"] {
            for case let entry as [String: Any] in map where entry["key"] as? String == key {
                let chapters = (Lockups.path(entry, "value", "chapters") as? [Any] ?? []).compactMap { item -> Chapter? in
                    guard let start = number(Lockups.path(item, "chapterRenderer", "timeRangeStartMillis")),
                          let title = text(Lockups.path(item, "chapterRenderer", "title")) else { return nil }
                    return Chapter(start: start / 1000, title: title)
                }
                if !chapters.isEmpty { return chapters }
            }
        }
        return []
    }

    private static func panelChapters(_ response: [String: Any]) -> [Chapter] {
        let panels = response["engagementPanels"] as? [Any] ?? []
        for panel in ["engagement-panel-macro-markers-description-chapters", "engagement-panel-macro-markers-auto-chapters"] {
            for item in panels where Lockups.path(item, "engagementPanelSectionListRenderer", "panelIdentifier") as? String == panel {
                let rows = Lockups.path(item, "engagementPanelSectionListRenderer", "content", "macroMarkersListRenderer", "contents") as? [Any] ?? []
                let chapters = rows.compactMap { row -> Chapter? in
                    guard let time = text(Lockups.path(row, "macroMarkersListItemRenderer", "timeDescription")), let start = seconds(time),
                          let title = text(Lockups.path(row, "macroMarkersListItemRenderer", "title")) else { return nil }
                    return Chapter(start: start, title: title)
                }
                if !chapters.isEmpty { return chapters }
            }
        }
        return []
    }

    private static func heat(_ response: [String: Any]) -> [Heatmap.Segment] {
        let mutations = Lockups.path(response, "frameworkUpdates", "entityBatchUpdate", "mutations") as? [Any] ?? []
        for mutation in mutations {
            guard let list = Lockups.path(mutation, "payload", "macroMarkersListEntity", "markersList") as? [String: Any],
                  list["markerType"] as? String == "MARKER_TYPE_HEATMAP", let markers = list["markers"] as? [Any] else { continue }
            return markers.compactMap { marker -> Heatmap.Segment? in
                guard let marker = marker as? [String: Any], let start = number(marker["startMillis"]), let length = number(marker["durationMillis"]),
                      let value = number(marker["intensityScoreNormalized"]) else { return nil }
                return .init(start: start / 1000, end: (start + length) / 1000, value: value)
            }
        }
        return []
    }

    private static func channelTitle(_ response: [String: Any]) -> String? {
        let sections = Lockups.path(response, "contents", "twoColumnWatchNextResults", "results", "results", "contents") as? [Any] ?? []
        for section in sections {
            if let title = text(Lockups.path(section, "videoSecondaryInfoRenderer", "owner", "videoOwnerRenderer", "title")) { return title }
        }
        return nil
    }

    private static func text(_ value: Any?) -> String? {
        guard let value = value as? [String: Any] else { return nil }
        let joined = value["simpleText"] as? String ?? (value["runs"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined()
        return joined.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// YouTube sends these as numbers or as strings of digits.
    private static func number(_ value: Any?) -> Double? {
        if let value = value as? NSNumber { return value.doubleValue }
        return (value as? String).flatMap(Double.init)
    }
}
