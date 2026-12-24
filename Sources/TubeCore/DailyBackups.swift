import Foundation

/// Which daily snapshot folders to make and keep. Folders are named yyyy-MM-dd (UTC), so names sort by date.
public enum DailyBackups {
    public static let keep = 7
    public static func folder(in support: URL) -> URL { support.appendingPathComponent("Daily Backups", isDirectory: true) }

    public static func name(for date: Date) -> String { formatter.string(from: date) }
    private static var formatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    /// A day's snapshot is due when there's none for today yet.
    public static func isDue(existing: [String], now: Date) -> Bool { !existing.contains(name(for: now)) }

    /// Since when no copy has been made, once that's over three full days; nil while they're being made. `existing`: the folders with
    /// a copy in them. With none at all, it counts from `began`, when there was first something to copy.
    public static func stoppedSince(existing: [String], began: Date, now: Date) -> Date? {
        let last = snapshots(existing).last.flatMap(formatter.date) ?? began
        return now.timeIntervalSince(last) > 4 * 86_400 ? last : nil
    }

    /// The oldest snapshots beyond `keep`; anything not named like a snapshot is left alone. `lost`: when the store was found gone and
    /// a new one begun (`HistoryStore.copy`). The copies up to that day are all there is of the old one, so they stay.
    public static func expired(_ existing: [String], keep: Int = keep, lost: Date? = nil) -> [String] {
        snapshots(existing).filter { name in lost.map { name > Self.name(for: $0) } ?? true }.dropLast(keep)
    }

    /// Oldest first.
    static func snapshots(_ existing: [String]) -> [String] {
        existing.filter { $0.range(of: "^\\d{4}-\\d{2}-\\d{2}$", options: .regularExpression) != nil }.sorted()
    }
}
