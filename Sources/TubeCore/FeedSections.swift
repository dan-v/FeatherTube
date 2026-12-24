import Foundation

/// Latest reads as days. Boundaries are computed once per grouping, then each video is
/// a few timestamp comparisons instead of several calendar calculations.
public enum FeedSections {
    /// By a date other than publication, such as when each video was watched (History).
    public static func group(_ videos: [FeedVideo], now: Date = Date(), calendar: Calendar = .current,
                             date: (FeedVideo) -> Double?) -> [(title: String, videos: [FeedVideo])] {
        group(videos, now: now, calendar: calendar, key: date)
    }

    public static func group(_ videos: [FeedVideo], now: Date = Date(), calendar: Calendar = .current) -> [(title: String, videos: [FeedVideo])] {
        group(videos, now: now, calendar: calendar, key: \.timestamp)
    }

    private static func group(_ videos: [FeedVideo], now: Date, calendar: Calendar,
                              key: (FeedVideo) -> Double?) -> [(title: String, videos: [FeedVideo])] {
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        let week = now.addingTimeInterval(-7 * 86_400).timeIntervalSince1970
        let month = now.addingTimeInterval(-31 * 86_400).timeIntervalSince1970
        let todayStart = today.timeIntervalSince1970, yesterdayStart = yesterday.timeIntervalSince1970
        let titles = ["Today", "Yesterday", "This week", "This month", "Earlier"]
        var buckets = Array(repeating: [FeedVideo](), count: titles.count)
        var order: [Int] = []
        for video in videos {
            let index: Int
            if let time = key(video) {
                index = time >= todayStart ? 0 : time >= yesterdayStart ? 1 : time > week ? 2 : time > month ? 3 : 4
            } else { index = 4 }
            if buckets[index].isEmpty { order.append(index) }
            buckets[index].append(video)
        }
        return order.map { (titles[$0], buckets[$0]) }
    }
}
