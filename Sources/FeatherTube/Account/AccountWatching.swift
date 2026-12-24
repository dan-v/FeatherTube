import Foundation
import TubeCore

/// What watching asks of the account besides the video: sharper previews, where a watch is reported and whether it should be.
extension YouTubeAccount {
    /// The account's tracking addresses for this video. Usually already known from the TV answer the start came from
    /// (`AccountPlayback`); otherwise from the account's web player read, shared with sharper previews. It reports nothing itself.
    /// Under a development session nothing leaves: its data holds a real session.
    static func watchTracking(videoID: String) async -> WatchTracking? {
        guard !PremiumSession.watchPingsBlocked, VideoLink.canonicalURL(videoID) != nil else { return nil }
        if let known = AccountPlayback.extras(for: videoID)?.tracking { return known }
        guard let data = await webPlayer(videoID: videoID) else { return nil }
        return await Task.detached(priority: .utility) { AccountPlayerExtras(playerResponse: data, videoID: videoID)?.tracking }.value
    }

    static func sendWatchPing(_ url: URL) async {
        guard !PremiumSession.watchPingsBlocked else { return }
        await client.report(url)
    }

    /// The account's web player response's scrub previews (320 px; a native resolve's client stops at 160). Signed in only:
    /// signed out the web client answers UNPLAYABLE. One read after the first frame; it reports nothing.
    static func sharperStoryboard(videoID: String) async -> Storyboard? {
        guard let data = await webPlayer(videoID: videoID) else { return nil }
        return await Task.detached(priority: .utility) { InnerTubePlayer.storyboard(inPlayerResponse: data, videoID: videoID) }.value
    }

    /// The last video's signed-in web `player` read, shared: sharper previews and a watch report's addresses both come from it, and
    /// asking twice for the same video in ten minutes costs nothing.
    struct PlayerRead {
        let videoID: String, at: Date, task: Task<Data?, Never>
    }
    /// What it says of the account's watch goes to `AccountPlayback`.
    private static func webPlayer(videoID: String) async -> Data? {
        guard PremiumSession.read() != nil, VideoLink.canonicalURL(videoID) != nil else { return nil }
        let session = session, epoch = PremiumSession.generation
        if let read = session.playerRead, read.videoID == videoID, Date().timeIntervalSince(read.at) < 600 { return await read.task.value }
        let task = Task<Data?, Never> {
            guard epoch == PremiumSession.generation,
                  let data = try? await session.client.data("player", ["videoId": videoID, "contentCheckOk": true, "racyCheckOk": true]) else { return nil }
            let extras = await Task.detached(priority: .utility) { AccountPlayerExtras(playerResponse: data, videoID: videoID) }.value
            AccountPlayback.remember(extras, for: videoID, session: epoch)
            return data
        }
        session.playerRead = PlayerRead(videoID: videoID, at: Date(), task: task)
        let data = await task.value
        // A failure isn't kept, and clears only its own read.
        if data == nil, session.playerRead?.task == task { session.playerRead = nil }
        return data
    }

    // MARK: Watch history paused

    static let historyPausedKey = "youTubeHistoryPaused"
    /// As last read, for Settings to show.
    static var knownHistoryPaused: Bool? { PremiumSession.preferences.object(forKey: historyPausedKey) as? Bool }

    /// Whether the account's YouTube watch history is paused, from its History page, at most once every six hours. Nil when
    /// unknown: signed out, a failed read, or a page that doesn't say. Only reporting needs it, so a development session, which
    /// never reports, never asks.
    static func watchHistoryPaused(refresh: Bool = false) async -> Bool? {
        guard !PremiumSession.watchPingsBlocked, PremiumSession.read() != nil else { return nil }
        let session = session
        if !refresh, let known = session.historyPaused, Date().timeIntervalSince(known.at) < 6 * 3600 { return known.value }
        do {
            let paused = try await session.client.ask("browse", ["browseId": "FEhistory"]) { WatchHistoryState.paused(inHistoryPage: $0) }
            session.historyPaused = (paused, Date())
            if let paused { PremiumSession.preferences.set(paused, forKey: historyPausedKey) } else { PremiumSession.preferences.removeObject(forKey: historyPausedKey) }
            return paused
        } catch {
            // Asked again in ten minutes, not at once: a failure shouldn't mean a request per report.
            let last = session.historyPaused?.value
            session.historyPaused = (last, Date().addingTimeInterval(-6 * 3600 + 600))
            return last
        }
    }
}
