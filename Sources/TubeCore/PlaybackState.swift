import Foundation

public struct WatchRecord: Codable, Identifiable, Hashable, Sendable {
    public var id: String { video.id }
    public let video: FeedVideo
    public let seconds: Double
    /// Watched to the end at some time. It stays while the video is watched again.
    public let completed: Bool
    /// When it was last watched to the end: a position saved after that is from watching it again. Absent in older files.
    public let finishedAt: Date?
    let completionEligible: Bool?
    public let updatedAt: Date

    public init(video: FeedVideo, seconds: Double, completed: Bool, updatedAt: Date = Date(), completionEligible: Bool? = nil, finishedAt: Date? = nil) {
        self.video = video
        self.seconds = seconds
        self.completed = completed
        self.finishedAt = completed ? finishedAt ?? updatedAt : nil
        self.completionEligible = completionEligible
        self.updatedAt = updatedAt
    }

    /// As it was written down, `finishedAt` absent on a finished video included.
    init(video: FeedVideo, seconds: Double, completed: Bool, finishedAt: Date?, completionEligible: Bool?, updatedAt: Date) {
        self.video = video; self.seconds = seconds; self.completed = completed
        self.finishedAt = finishedAt; self.completionEligible = completionEligible; self.updatedAt = updatedAt
    }

    /// Finished, and played again since.
    var isRewatch: Bool { completed && finishedAt.map { updatedAt > $0 } == true }
}

/// What this Mac knows of what was watched, the queue and the dismissed videos. Only videos explicitly queued by the user are eligible
/// to advance.
public struct PlaybackState: Codable, Sendable {
    public private(set) var queue: [FeedVideo]
    /// Every video watched, newest first, with no limit: each record is also where its video resumes.
    public private(set) var history: [WatchRecord]
    /// Views ask about every visible card on every render. Kept in step by hand, so saving a position costs the same however long
    /// history is.
    private var recordsByID: [String: WatchRecord] = [:]
    /// The app's bound, not the file's: a saved limit would outlive the build that raised it.
    public let queueLimit: Int
    /// Videos dismissed from the feeds ("not interested"), newest first. Separate from watched, so history
    /// and Continue watching stay truthful; bounded, since old uploads leave the feeds anyway.
    public private(set) var dismissed: [String] = [] { didSet { dismissedSet = Set(dismissed) } }
    private var dismissedSet: Set<String> = []
    static let dismissedLimit = 2_000

    public init(queue: [FeedVideo] = [], history: [WatchRecord] = [], queueLimit: Int = 500) {
        self.queueLimit = queueLimit
        var queued = Set<String>()
        self.queue = Array(queue.filter { Self.valid($0) && queued.insert($0.id).inserted }.prefix(self.queueLimit))
        var recorded = Set<String>()
        self.history = history.sorted { $0.updatedAt > $1.updatedAt }.filter { Self.valid($0) && recorded.insert($0.id).inserted }
        reindex()
    }

    /// From the app's own store, which only ever holds what passed the checks above, newest first and once each.
    init(storedQueue: [FeedVideo], history: [WatchRecord], dismissed: [String]) {
        queueLimit = 500
        queue = storedQueue; self.history = history; self.dismissed = dismissed
        dismissedSet = Set(dismissed)
        reindex()
    }

    private mutating func reindex() {
        recordsByID = Dictionary(history.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public mutating func takeQueuedVideo(id: String) -> FeedVideo? {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return nil }
        return queue.remove(at: index)
    }

    /// False when it changed nothing (a full queue, which keeps everything in it, or a video no longer there).
    @discardableResult
    public mutating func apply(_ edit: QueueEdit) -> Bool {
        let before = queue
        switch edit {
        case .insert(let video, let place):
            if queue.contains(where: { $0.id == video.id }) { move(video.id, to: place) }
            else if Self.valid(video), queue.count < queueLimit { queue.insert(video, at: min(queue.count, max(0, place))) }
        case .remove(let id): queue.removeAll { $0.id == id }
        case .move(let id, let place): move(id, to: place)
        }
        return queue != before
    }

    /// `place` is where it ends up, counted without it.
    private mutating func move(_ id: String, to place: Int) {
        guard let video = takeQueuedVideo(id: id) else { return }
        queue.insert(video, at: min(queue.count, max(0, place)))
    }

    /// The queue becomes exactly these, in this order (a shuffle, a clear, its undo), as many as there's room for.
    public mutating func replaceQueue(with videos: [FeedVideo]) {
        var seen = Set<String>()
        queue = Array(videos.filter { Self.valid($0) && seen.insert($0.id).inserted }.prefix(queueLimit))
    }

    public mutating func recordWatch(_ video: FeedVideo, seconds: Double, completed: Bool = false, at date: Date = Date(), settled: Bool = true) {
        guard Self.valid(video), seconds.isFinite, seconds >= 0, seconds < 1e11 else { return }
        let prior = recordsByID[video.id]
        let duration = video.duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        // Stopping in the outro or end screen counts as watched: such positions are never resumed, so they'd otherwise stay unwatched.
        let finished = completed || settled && duration.map { Self.isNearEnd(seconds, of: $0) } == true
        // Watching it again doesn't remove the watched marker, and keeps its own place.
        let finishedAt = finished ? date : prior?.completed == true ? prior?.finishedAt ?? prior?.updatedAt : nil
        let position = duration.map { min($0, seconds) } ?? seconds
        let record = WatchRecord(video: video, seconds: position, completed: finishedAt != nil, updatedAt: date, completionEligible: settled, finishedAt: finishedAt)
        // A video being watched is the first already: its place moves on without touching the rest.
        if history.first?.id == video.id { history[0] = record }
        else {
            if prior != nil { history.removeAll { $0.id == video.id } }
            history.insert(record, at: 0)
        }
        recordsByID[video.id] = record
    }

    /// Finished, including records saved near the end before the outro counted (older, stricter rule).
    public func isWatched(_ videoID: String) -> Bool {
        guard let record = recordsByID[videoID] else { return false }
        return record.completed || record.completionEligible != false && record.video.duration.map { Self.isNearEnd(record.seconds, of: $0) } == true
    }

    /// Stopping in the outro counts as finished: the last tenth, at least a minute and at most five
    /// (never more than a quarter of a short video), so end screens, credits and closing sponsors don't leave it unfinished.
    public static func isNearEnd(_ seconds: Double, of duration: Double) -> Bool {
        duration > 0 && duration - seconds <= min(max(60, duration * 0.1), 300, duration * 0.25)
    }
    public func record(for videoID: String) -> WatchRecord? { recordsByID[videoID] }

    /// Where to go on from: not in a finished video (unless it's being watched again), nor a few seconds in, nor near the end.
    public func resumePosition(for videoID: String) -> Double? {
        guard let record = record(for: videoID), !record.completed || record.isRewatch, record.seconds >= 5 else { return nil }
        if record.completionEligible != false, let duration = record.video.duration, duration.isFinite, Self.isNearEnd(record.seconds, of: duration) { return nil }
        return record.seconds
    }

    /// The explicit undo for a watched marker: the video starts over and keeps its place in history.
    public mutating func markUnwatched(id: String) {
        guard let index = history.firstIndex(where: { $0.id == id }), isWatched(id) else { return }
        let record = history[index]
        history[index] = WatchRecord(video: record.video, seconds: 0, completed: false, updatedAt: record.updatedAt)
        recordsByID[id] = history[index]
    }

    /// A record put back as it was (the undo of a mark): its position, and its place in History by when it was watched.
    public mutating func restoreWatchRecord(_ record: WatchRecord) {
        removeWatchRecord(id: record.id)
        history.insert(record, at: history.firstIndex { $0.updatedAt < record.updatedAt } ?? history.endIndex)
        recordsByID[record.id] = record
    }

    public func isQueued(_ videoID: String) -> Bool { queue.contains { $0.id == videoID } }

    public func isDismissed(_ videoID: String) -> Bool { dismissedSet.contains(videoID) }

    /// Returns the IDs that weren't already dismissed, for undo.
    @discardableResult
    public mutating func dismiss(_ videoIDs: [String]) -> [String] {
        var seen = dismissedSet
        let fresh = videoIDs.filter { VideoLink.canonicalURL($0) != nil && seen.insert($0).inserted }
        guard !fresh.isEmpty else { return [] }
        dismissed = Array((fresh + dismissed).prefix(Self.dismissedLimit))
        return fresh
    }

    public mutating func undismiss(_ videoIDs: [String]) {
        let ids = Set(videoIDs)
        dismissed.removeAll { ids.contains($0) }
    }

    public mutating func removeWatchRecord(id: String) {
        guard recordsByID.removeValue(forKey: id) != nil else { return }
        history.removeAll { $0.id == id }
    }

    private static func valid(_ video: FeedVideo) -> Bool { video.isPlausible }
    private static func valid(_ record: WatchRecord) -> Bool {
        valid(record.video) && record.seconds.isFinite && record.seconds >= 0 && record.seconds < 1e11
    }

    /// This with another's: this one's queue and dismissals first, and of two records of a video the later one.
    public func merged(with other: PlaybackState) -> PlaybackState {
        var merged = PlaybackState(queue: queue + other.queue, history: history + other.history, queueLimit: queueLimit)
        merged.dismiss(dismissed + other.dismissed)
        return merged
    }

    private enum CodingKeys: String, CodingKey { case queue, history, dismissed }
    public init(from decoder: Decoder) throws { self = try Saved(from: decoder).state }

    /// A file or backup as it was found. An entry this build can't read is left out; it doesn't take the rest with it.
    public struct Saved: Decodable {
        public let state: PlaybackState
        /// How many entries were left out because they can't be read or can't be right (not for being there twice).
        public let unreadable: Int
        /// It has a list of history at all, if an empty one.
        public let listsHistory: Bool

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            func list<Entry: Decodable>(_ key: CodingKeys) throws -> [Lenient<Entry>] { try container.decodeIfPresent([Lenient<Entry>].self, forKey: key) ?? [] }
            listsHistory = container.contains(.history)
            // Files from before Dismiss existed have no list of dismissed videos.
            let queue: [Lenient<FeedVideo>] = try list(.queue), history: [Lenient<WatchRecord>] = try list(.history), dismissed: [Lenient<String>] = try list(.dismissed)
            var state = PlaybackState(queue: queue.compactMap(\.value), history: history.compactMap(\.value))
            var once = Set<String>()
            state.dismissed = Array(dismissed.compactMap(\.value).filter { once.insert($0).inserted }.prefix(PlaybackState.dismissedLimit))
            self.state = state
            unreadable = queue.count { $0.value.map(PlaybackState.valid) != true }
                + history.count { $0.value.map(PlaybackState.valid) != true } + dismissed.count { $0.value == nil }
        }
    }
}

/// A value from a saved list, or nil when this one can't be read.
struct Lenient<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

/// One change to the queue, with the change that undoes it. Undo by inverse rather than by snapshot: undoing one video's change
/// touches only that video, so what was added, played or moved since stays as it is.
public enum QueueEdit: Equatable, Sendable {
    /// In at this place (clamped); a video already queued moves there.
    case insert(FeedVideo, at: Int)
    case remove(id: String)
    case move(id: String, to: Int)

    /// The edit that undoes this one, given the queue just before it; nil when it changes nothing.
    public func inverse(before queue: [FeedVideo]) -> QueueEdit? {
        switch self {
        case .insert(let video, _):
            if let index = queue.firstIndex(where: { $0.id == video.id }) { return .move(id: video.id, to: index) }
            return .remove(id: video.id)
        case .remove(let id):
            guard let index = queue.firstIndex(where: { $0.id == id }) else { return nil }
            return .insert(queue[index], at: index)
        case .move(let id, _):
            guard let index = queue.firstIndex(where: { $0.id == id }) else { return nil }
            return .move(id: id, to: index)
        }
    }
}
