import Foundation

/// Videos a resolve (a click, a hover, look-ahead) found YouTube no longer serves, or serves only to some viewers.
/// Latest keeps what it has read for two weeks (`FeedMerge`), a video that has gone private or been removed since included, and every
/// picture of one is a 404: a card with a missing-image glyph that can never play. What a failure already said is kept, never
/// asked for: this costs no request. Each finding is re-checked after `recheckAfter`, when the video may be back.
public struct UnavailableVideos: Codable, Equatable, Sendable {
    public enum Reason: String, Codable, Sendable {
        /// Gone for everyone: left out of the feeds.
        case privateVideo, removed
        /// Still there for someone with a membership, a confirmed age, or in another country: shown, just not prefetched.
        case membersOnly, ageRestricted, regionBlocked
        /// Paid (Primetime Channels, a rental, a purchase) or a Short: there, but never played here, so left out like a gone video.
        case paid, short

        public var gone: Bool { [.privateVideo, .removed, .paid, .short].contains(self) }

        /// Not started (a premiere, an upcoming stream) will play soon, and offline, the session and the unexplained say
        /// nothing about the video, so none of them is kept.
        public init?(_ kind: FailureMessage.Kind) {
            switch kind {
            case .privateVideo: self = .privateVideo
            case .removed: self = .removed
            case .membersOnly: self = .membersOnly
            case .ageRestricted: self = .ageRestricted
            case .regionBlocked: self = .regionBlocked
            case .paid: self = .paid
            case .short: self = .short
            case .offline, .upcoming, .justEnded, .sessionRejected, .signInNeeded, .botCheck, .other: return nil
            }
        }
    }

    public struct Entry: Codable, Equatable, Sendable {
        public var reason: Reason
        public var seen: Date
        public init(reason: Reason, seen: Date) { self.reason = reason; self.seen = seen }
    }

    /// A private video can be made public again, and a region or age rule can change.
    public static let recheckAfter: TimeInterval = 7 * 86_400
    /// About 30 bytes each on disk; a feed of 300 videos never comes near it.
    public static let limit = 500

    public private(set) var entries: [String: Entry]

    public init(entries: [String: Entry] = [:]) { self.entries = entries }

    /// The reason a failure's message gives, read as the player reads it.
    public static func reason(forFailure raw: String) -> Reason? {
        Reason(FailureMessage.Kind(message: FailureMessage.summary(raw)))
    }

    /// Records what a failure said. Returns whether anything changed.
    @discardableResult
    public mutating func record(_ videoID: String, _ reason: Reason, now: Date) -> Bool {
        guard videoID.count == 11, videoID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return false }
        let fresh = entries[videoID].map { $0.reason == reason && now.timeIntervalSince($0.seen) < 86_400 } ?? false
        guard !fresh else { return false }
        entries[videoID] = Entry(reason: reason, seen: now)
        prune(now: now)
        return true
    }

    /// The video played after all (made public again, or the account gained access).
    @discardableResult
    public mutating func clear(_ videoID: String) -> Bool { entries.removeValue(forKey: videoID) != nil }

    public func reason(for videoID: String, now: Date) -> Reason? {
        guard let entry = entries[videoID], now.timeIntervalSince(entry.seen) < Self.recheckAfter else { return nil }
        return entry.reason
    }

    /// Gone and not yet due for a re-check: what the feeds leave out.
    public func goneIDs(now: Date) -> Set<String> {
        Set(entries.lazy.filter { $0.value.reason.gone && now.timeIntervalSince($0.value.seen) < Self.recheckAfter }.map(\.key))
    }

    /// Drops findings due for a re-check, then the oldest past `limit`.
    public mutating func prune(now: Date) {
        entries = entries.filter { now.timeIntervalSince($0.value.seen) < Self.recheckAfter }
        guard entries.count > Self.limit else { return }
        let kept = entries.sorted { $0.value.seen > $1.value.seen }.prefix(Self.limit)
        entries = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
    }
}
