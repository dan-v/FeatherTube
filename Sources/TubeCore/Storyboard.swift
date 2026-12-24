import Foundation

/// YouTube's scrub previews: sheets of `columns × rows` frames, one frame every `interval` seconds.
public struct Storyboard: Sendable, Equatable {
    public struct Sheet: Sendable, Equatable {
        public let url: URL
        public let duration: Double
        public init(url: URL, duration: Double) { self.url = url; self.duration = duration }
    }
    public struct Tile: Sendable, Equatable {
        public let sheet: URL
        public let column: Int
        public let row: Int
        public init(sheet: URL, column: Int, row: Int) { self.sheet = sheet; self.column = column; self.row = row }
    }
    public let sheets: [Sheet]
    public let columns: Int
    public let rows: Int
    public let interval: Double

    /// Nil unless the layout is usable and every sheet is an https image on YouTube's image host.
    public init?(sheets: [Sheet], columns: Int, rows: Int, fps: Double) {
        guard !sheets.isEmpty, columns > 0, rows > 0, columns <= 1000, rows <= 1000, fps.isFinite, fps > 0,
              sheets.allSatisfy({ $0.url.scheme == "https" && $0.url.host == "i.ytimg.com" && $0.duration.isFinite && $0.duration > 0 }) else { return nil }
        self.sheets = sheets; self.columns = columns; self.rows = rows; self.interval = 1 / fps
    }

    /// The frame shown at `seconds`: sheets are found by their durations, frames by the interval within a sheet.
    public func tile(at seconds: Double) -> Tile? {
        guard seconds.isFinite else { return nil }
        var start = 0.0
        for (index, sheet) in sheets.enumerated() {
            if seconds < start + sheet.duration || index == sheets.count - 1 {
                // Clamped as a Double: an extreme position or frame rate must not trap the conversion to Int.
                let frame = Int(min(Double(columns * rows - 1), max(0, (seconds - start) / interval)))
                return Tile(sheet: sheet.url, column: frame % columns, row: frame / columns)
            }
            start += sheet.duration
        }
        return nil
    }
}

/// "Most replayed": how often each stretch is watched, 0...1, drawn above the scrubber.
public struct Heatmap: Sendable, Equatable {
    public struct Segment: Sendable, Equatable {
        public let start: Double
        public let end: Double
        public let value: Double
        public init(start: Double, end: Double, value: Double) { self.start = start; self.end = end; self.value = value }
    }
    public let segments: [Segment]

    /// Keeps ordered, in-range segments and rescales so the most replayed stretch reaches 1; nil when there's nothing to draw.
    public init?(_ segments: [Segment], duration: Double?) {
        let limit = duration ?? .greatestFiniteMagnitude
        let valid = segments.filter { $0.start.isFinite && $0.end.isFinite && $0.value.isFinite && $0.start >= 0 && $0.end > $0.start && $0.start < limit && $0.value >= 0 }
            .sorted { $0.start < $1.start }
        guard valid.count >= 2, let peak = valid.map(\.value).max(), peak > 0 else { return nil }
        self.segments = valid.map { Segment(start: $0.start, end: min($0.end, limit), value: $0.value / peak) }
    }
}
