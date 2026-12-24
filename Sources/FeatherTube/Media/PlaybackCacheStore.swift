import Foundation
import TubeCore

/// The newest resolved streams, kept across a relaunch: their signed URLs stay good for hours (reuse is capped at an hour
/// by `StreamExpiry`), so the first clicks after reopening the app needn't wait for the helper. What's stored is the
/// helper's own reply, compressed, decoded again on load by the same code that decoded it first.
///
/// Signed in, each entry also carries what the account's answers said of its video (`AccountWatch`), so a start from this
/// cache after a relaunch still resumes where the account would; it's back in memory before the first click can use the entry.
///
/// The file holds media URLs signed for this network and those watch addresses, not session cookies; it is private to the user (0600), dropped
/// whenever the playback cache is cleared (a session change, recovery from an expired URL), and pruned of expired entries.
@MainActor
enum PlaybackCacheStore {
    struct Entry: Codable, Sendable {
        let key: String
        let until: Date
        let lean: Bool
        /// The helper's stdout, LZFSE-compressed.
        let reply: Data
        /// Absent in files from before.
        var videoID: String? = nil
        /// Signed in, what the account's answers said of this video (`AccountPlayback`) when the file was written.
        var account: AccountWatch? = nil
        /// Answered in this process, not by the helper (`Stream.answeredInProcess`). Absent in files from before: read as the helper's.
        var inProcess: Bool? = nil
    }

    /// Where to report a watch of the video and where the account would resume it, when they were read, and whose they are
    /// (a hash of the session's identity cookies, as the account context's cache keys it). Back at launch only for the same
    /// account and under six hours from that reading; addresses only to YouTube's stats paths (`WatchTracking`'s own check).
    struct AccountWatch: Codable, Sendable {
        let playback: URL?, watchtime: URL?
        let startSeconds: Double?
        let readAt: Date
        let account: String

        var extras: AccountPlayerExtras? {
            let tracking = playback.flatMap { playback in watchtime.flatMap { WatchTracking(playback: playback, watchtime: $0) } }
            let start = startSeconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            guard tracking != nil || start != nil else { return nil }
            return AccountPlayerExtras(tracking: tracking, startSeconds: start)
        }
    }

    static let limit = 12
    private static var entries: [String: Entry] = [:]
    private static var scheduled = false
    /// Writes and removals run in order here, so a clear can't be undone by a write queued before it.
    private nonisolated static let queue = DispatchQueue(label: "FeatherTube.PlaybackCacheStore", qos: .utility)
    private nonisolated static var url: URL { AppFolders.caches.appendingPathComponent("playback-cache.json") }

    static func remember(key: String, until: Date, lean: Bool, reply: Data, videoID: String? = nil, inProcess: Bool = false) {
        guard until > Date(), let packed = try? (reply as NSData).compressed(using: .lzfse) as Data else { return }
        entries[key] = Entry(key: key, until: until, lean: lean, reply: packed, videoID: videoID, inProcess: inProcess)
        prune()
        schedule()
    }

    /// `AccountPlayback` learned something of this video: the file carries it if a stream of the video is kept.
    static func accountWatchChanged(_ videoID: String) {
        if entries.values.contains(where: { $0.videoID == videoID }) { schedule() }
    }

    /// Whether a reply is kept for this key (the checks: a native start's stream never is, the helper's answer after it is).
    static func isRemembered(_ key: String) -> Bool { entries[key] != nil }

    static func forget(_ key: String) {
        if entries.removeValue(forKey: key) != nil { schedule() }
    }

    static func clear() {
        entries.removeAll()
        queue.async { try? FileManager.default.removeItem(at: url) }
    }

    private static func prune() {
        let now = Date()
        let kept = entries.values.filter { $0.until > now }.sorted { $0.until > $1.until }.prefix(limit)
        entries = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0) })
    }

    /// Coalesced: a burst of resolves (look-ahead) becomes one write a second later.
    private static func schedule() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            MainActor.assumeIsolated {
                guard scheduled else { return }
                write()
            }
        }
    }

    private static func write() {
        scheduled = false
        prune()
        // What the account's answers said of each kept video, as known now; nothing signed out.
        let account = YouTubeAccount.sessionFingerprint
        let snapshot = entries.values.map { entry -> Entry in
            var entry = entry
            entry.account = account.flatMap { account in
                entry.videoID.flatMap { AccountPlayback.reading(for: $0) }.map {
                    AccountWatch(playback: $0.extras.tracking?.playback, watchtime: $0.extras.tracking?.watchtime,
                                 startSeconds: $0.extras.startSeconds, readAt: $0.at, account: account)
                }
            }
            return entry
        }
        queue.async {
            if snapshot.isEmpty { try? FileManager.default.removeItem(at: url); return }
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? AppFolders.writePrivate(data, to: url)
        }
    }

    /// The checks: a scheduled write now, and done.
    static func flush() {
        if scheduled { write() }
        queue.sync {}
    }

    /// The checks: as if the app had just launched, with nothing in memory.
    static func forgetInMemory() { entries.removeAll() }

    /// Reads, drops what has expired, and decodes the rest, all off the main actor. Unreadable entries are skipped.
    static func load() async -> [(entry: Entry, stream: Stream)] {
        let restored = await withCheckedContinuation { (continuation: CheckedContinuation<[(entry: Entry, stream: Stream)], Never>) in
            queue.async {
                guard let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([Entry].self, from: data) else {
                    continuation.resume(returning: []); return
                }
                let now = Date()
                let decoded = saved.filter { $0.until > now }.compactMap { entry -> (entry: Entry, stream: Stream)? in
                    guard let reply = try? (entry.reply as NSData).decompressed(using: .lzfse) as Data,
                          var stream = try? Resolver.decodeStream(reply) else { return nil }
                    stream.lean = entry.lean
                    stream.answeredInProcess = entry.inProcess ?? false
                    stream.answeredAt = .distantPast   // before this launch, on who knows what network
                    return (entry, stream)
                }
                continuation.resume(returning: decoded)
            }
        }
        for item in restored where entries[item.entry.key] == nil { entries[item.entry.key] = item.entry }
        prune()
        return restored
    }
}
