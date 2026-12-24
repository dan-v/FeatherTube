import Foundation
import TubeCore

/// What the account's own player answers said about a video, kept in memory for the session that read them: where to report a
/// watch, and where YouTube would resume it. Signed in, `PlayerSource`'s TV answer fills it at no cost (it is the request a
/// start makes anyway, look-ahead included); the web player read that sharper previews or a report make fills it otherwise.
/// Never logged, and gone when the account changes. The only copy on disk rides with a stream `PlaybackCacheStore` keeps across a
/// relaunch (its private file, dropped with the cache on any session change), so a start from that cache still resumes where
/// the account would; it comes back only for the same account and keeps its age.
@MainActor
enum AccountPlayback {
    private struct Kept { let extras: AccountPlayerExtras; let at: Date; let session: UUID }
    private static var kept: [String: Kept] = [:]
    /// About a stream's lifetime: a tracking address that old belongs to a watch that's over.
    static let lifetime: TimeInterval = 6 * 3600
    /// The resume position is the account's as of that reading; you may have watched on elsewhere since. Half an hour, not the
    /// tracking addresses' six: an older position isn't offered, here or from the playback cache's file.
    static let startLifetime: TimeInterval = 30 * 60
    static let limit = 64

    /// `session`: the generation the answer was asked for in; one asked under another account is dropped.
    static func remember(_ extras: AccountPlayerExtras?, for videoID: String, session: UUID? = nil, now: Date = Date()) {
        let session = session ?? PremiumSession.generation
        guard let extras, session == PremiumSession.generation else { return }
        kept[videoID] = Kept(extras: extras, at: now, session: session)
        if kept.count > limit, let oldest = kept.min(by: { $0.value.at < $1.value.at })?.key { kept[oldest] = nil }
        PlaybackCacheStore.accountWatchChanged(videoID)
    }

    /// What's known for this video and when it was read, for the playback cache's file.
    static func reading(for videoID: String, now: Date = Date()) -> (extras: AccountPlayerExtras, at: Date)? {
        guard let extras = extras(for: videoID, now: now), let entry = kept[videoID] else { return nil }
        return (extras, entry.at)
    }

    /// From the playback cache's file at launch: kept with its first reading's time, so the six hours still count from then,
    /// and never over something this launch has already read.
    static func restore(_ extras: AccountPlayerExtras, for videoID: String, readAt: Date, session: UUID, now: Date = Date()) {
        guard session == PremiumSession.generation, now.timeIntervalSince(readAt) < lifetime, kept[videoID].map({ $0.at < readAt }) ?? true else { return }
        // A position past its half hour doesn't come back from disk; the addresses do.
        var extras = extras
        if now.timeIntervalSince(readAt) >= startLifetime {
            guard extras.tracking != nil else { return }
            extras = AccountPlayerExtras(tracking: extras.tracking, startSeconds: nil)
        }
        kept[videoID] = Kept(extras: extras, at: readAt, session: session)
        if kept.count > limit, let oldest = kept.min(by: { $0.value.at < $1.value.at })?.key { kept[oldest] = nil }
    }

    static func extras(for videoID: String, now: Date = Date()) -> AccountPlayerExtras? {
        guard let entry = kept[videoID] else { return nil }
        guard entry.session == PremiumSession.generation, now.timeIntervalSince(entry.at) < lifetime else { kept[videoID] = nil; return nil }
        return entry.extras
    }

    /// The account's resume position for this video, as its last answer gave it, if that was under half an hour ago.
    static func startSeconds(for videoID: String, now: Date = Date()) -> Double? {
        guard let entry = kept[videoID], now.timeIntervalSince(entry.at) < startLifetime else { return nil }
        return extras(for: videoID, now: now)?.startSeconds
    }

    static func forget() { kept.removeAll() }

    /// For the harness: how many videos are known, never what they say.
    static var count: Int { kept.count }
}

extension PremiumSession {
    /// Watch reports never leave under a development session: its data may hold a real account. `--allow-real-watch-pings`
    /// is the only way past that, for a deliberate live check by hand; no script, check or harness passes it.
    static var watchPingsBlocked: Bool { usesLocalSession && !CommandLine.arguments.contains("--allow-real-watch-pings") }
}
