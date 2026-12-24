import Foundation

/// Signed media URLs carry their own `expire=` time, usually hours away; a resolved stream stays
/// usable until shortly before the earliest of them.
public enum StreamExpiry {
    public static func reuseUntil(_ urls: [URL], now: Date, margin: TimeInterval = 600, cap: TimeInterval = 3600,
                                  fallback: TimeInterval = 180) -> Date {
        guard let earliest = earliest(urls) else { return now.addingTimeInterval(fallback) }
        let until = Date(timeIntervalSince1970: earliest - margin)
        return min(until, now.addingTimeInterval(cap))
    }

    /// Whether any of them has run out, or is about to: an answer of 403 says no more than that then.
    public static func expired(_ urls: [URL], now: Date, margin: TimeInterval = 30) -> Bool {
        earliest(urls).map { $0 - margin <= now.timeIntervalSince1970 } ?? false
    }

    private static func earliest(_ urls: [URL]) -> TimeInterval? {
        urls.compactMap { url in
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "expire" }?.value.flatMap(TimeInterval.init)
        }.filter(\.isFinite).min()
    }
}
