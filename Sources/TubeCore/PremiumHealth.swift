import Foundation

/// Whether the account's Premium path is quietly broken: whether the last few videos came with Premium's formats, counting only
/// what says something about the path itself (no answer, a refused or unreadable one, a signed-out session, SABR only, a solve
/// that failed, or its source left alone after one of these). A video of its own (live, members only, paid, no formats) says
/// nothing, and isn't recorded.
/// Kept across launches, so a break that outlives a relaunch still shows; one answer with Premium's formats clears it.
public struct PremiumHealth: Codable, Equatable, Sendable {
    public struct Outcome: Codable, Equatable, Sendable {
        public let at: Date
        /// nil when it answered with the account's formats.
        public let failure: String?
    }
    /// Failures in a row before it's worth saying.
    public static let threshold = 4
    /// A break that hasn't been seen for this long isn't current.
    public static let stale: TimeInterval = 3 * 86_400
    static let kept = 12

    public private(set) var outcomes: [Outcome] = []
    public init() {}

    public mutating func served(at now: Date) { record(Outcome(at: now, failure: nil)) }
    public mutating func failed(_ reason: String, at now: Date) { record(Outcome(at: now, failure: reason)) }

    /// An answer counted as served turned out unusable after all (its addresses refused with 403, or not decodable): it becomes
    /// that failure, so a path that answers and then fails every time still adds up to a break.
    public mutating func revoke(_ reason: String, at now: Date) {
        if let last = outcomes.last, last.failure == nil { outcomes.removeLast() }
        record(Outcome(at: now, failure: reason))
    }

    private mutating func record(_ outcome: Outcome) {
        outcomes.append(outcome)
        if outcomes.count > Self.kept { outcomes.removeFirst(outcomes.count - Self.kept) }
    }

    /// The failures since the last answer with Premium's formats, when there are enough of them and the last is recent: how many,
    /// the most frequent reason among them, and when they began.
    public func warning(now: Date) -> (count: Int, reason: String, since: Date)? {
        let run = outcomes.reversed().prefix { $0.failure != nil }
        guard run.count >= Self.threshold, let last = run.first, now.timeIntervalSince(last.at) < Self.stale,
              let first = run.last else { return nil }
        let reasons = Dictionary(grouping: run.compactMap(\.failure), by: { $0 }).mapValues(\.count)
        let reason = reasons.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }!.key
        return (run.count, reason, first.at)
    }

    /// The reason in a sentence's words.
    public static func describe(_ reason: String) -> String {
        switch reason {
        case "sabr": "YouTube now answers this account with a streaming format the app can’t play"
        case "drm": "YouTube now answers this account only with encrypted video"
        case "forbidden": "YouTube refused the account’s video addresses"
        case "logged_out": "YouTube answered as if the account were signed out"
        case "solve": "YouTube changed its player and the app can’t read it yet"
        default: "YouTube’s answer to the account couldn’t be used"
        }
    }
}
