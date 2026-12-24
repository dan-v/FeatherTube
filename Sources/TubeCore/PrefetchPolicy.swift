import Foundation

/// Pre-resolving a video is an optimization, so it gives way to the battery, the network and whatever is playing.
public enum PrefetchPolicy {
    /// A resting pointer or keyboard selection guesses; the next queued video is close to certain.
    public enum Intent: Sendable { case browsing, queue }

    public struct Conditions: Sendable {
        /// `starved`: the video playing is waiting for the network. `slowNetwork`: a weak link, or media that lately came slowly.
        public var lowPower = false, hot = false, starved = false, expensiveNetwork = false, constrainedNetwork = false, slowNetwork = false
        public init(lowPower: Bool = false, hot: Bool = false, starved: Bool = false, expensiveNetwork: Bool = false, constrainedNetwork: Bool = false, slowNetwork: Bool = false) {
            self.lowPower = lowPower; self.hot = hot; self.starved = starved
            self.expensiveNetwork = expensiveNetwork; self.constrainedNetwork = constrainedNetwork; self.slowNetwork = slowNetwork
        }
    }

    public static func allows(_ intent: Intent, _ conditions: Conditions) -> Bool {
        if conditions.lowPower || conditions.hot || conditions.expensiveNetwork || conditions.constrainedNetwork { return false }
        // A guess costs one request to YouTube and two small reads. A video playing well doesn't notice; one short of data does.
        return intent == .queue || !conditions.starved && !conditions.slowNetwork
    }

    /// Below this many bits per second a guess would be felt by what you asked for.
    public static let slowThroughput = 4_000_000.0
}

/// How many guesses a minute are sent to YouTube, whose bot checks count requests: twenty is more cards than anyone rests on, and a
/// pointer left wandering over the grid stops there. A press isn't a guess, and always goes.
public struct GuessLimit: Sendable {
    public static let perMinute = 20
    private var made: [Date] = []
    public init() {}
    public mutating func allows(now: Date = Date()) -> Bool {
        made.removeAll { now.timeIntervalSince($0) > 60 }
        guard made.count < Self.perMinute else { return false }
        made.append(now)
        return true
    }
}

/// Automatic retries that wait longer after each failure, so a dead network or a rejected session
/// doesn't cost a request or helper run on every page change. Explicit retries ignore it.
public struct RetryBackoff: Sendable {
    public let base: TimeInterval, limit: TimeInterval
    private var failures: [String: (count: Int, until: Date)] = [:]

    public init(base: TimeInterval = 60, limit: TimeInterval = 1800) { self.base = base; self.limit = limit }

    public func allows(_ key: String, now: Date = Date()) -> Bool {
        guard let failure = failures[key] else { return true }
        return now >= failure.until
    }

    public mutating func recordFailure(_ key: String, now: Date = Date()) {
        let count = (failures[key]?.count ?? 0) + 1
        // 2^n overflows long before the limit matters.
        failures[key] = (count, now.addingTimeInterval(min(limit, base * pow(2, Double(min(count - 1, 20))))))
        if failures.count > 64, let oldest = failures.min(by: { $0.value.until < $1.value.until })?.key { failures[oldest] = nil }
    }

    public mutating func recordSuccess(_ key: String) { failures[key] = nil }
}
