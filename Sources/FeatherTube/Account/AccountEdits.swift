import Foundation
import TubeCore

/// The two lists the app changes on YouTube.
extension YouTubeAccount {
    static func changeSubscription(channelID: String, subscribe: Bool) async throws {
        guard Channel.isValidID(channelID) else { throw AppFailure(message: "This channel has no valid YouTube channel ID.") }
        try await client.ask(subscribe ? "subscription/subscribe" : "subscription/unsubscribe",
                             ["channelIds": [channelID], "params": subscribe ? "EgIIAhgA" : "CgIIAhgA"], as: .change) { _ in }
    }

    static func setWatchLater(videoID: String, saved: Bool) async throws {
        let started = Date()
        defer { FeedDiagnostics.recordDuration("watch_later_write", since: started) }
        guard VideoLink.canonicalURL(videoID) != nil else { throw AppFailure(message: "Invalid video ID.") }
        guard !saved else {
            guard try await edit(WatchLaterEdit.payload(videoID: videoID, saved: true)) else {
                throw AppFailure(message: "YouTube didn’t add this video to Watch Later. The list may be full.")
            }
            return
        }
        // By video ID in one request, as YouTube's thumbnail toggle removes it.
        let epoch = PremiumSession.generation
        do {
            if try await edit(WatchLaterEdit.payload(videoID: videoID, saved: false)) { return }
        } catch let refusal where refusal is AppFailure || refusal is HTTPFailure {
            // Refused by a body or a status. A cancellation, a sign-out or no network isn't a refusal, and the old way wouldn't do
            // better: those go to the caller.
            try PremiumSession.check(epoch)
        }
        FeedDiagnostics.record("watch_later_remove_by_id_refused")
        try await removeEntry(of: videoID, epoch)
    }

    /// False when the answer's status says it failed.
    private static func edit(_ payload: [String: Any]) async throws -> Bool {
        try await client.ask("browse/edit_playlist", payload, as: .change) { ($0["status"] as? String).map { $0 == "STATUS_SUCCEEDED" } ?? true }
    }

    /// The old way: pages the list, up to thirty of them, for the entry's own ID. One that isn't there is already removed.
    private static func removeEntry(of videoID: String, _ epoch: UUID) async throws {
        var payload: [String: Any] = ["browseId": "VLWL"], visited = Set<String>()
        for _ in 0..<30 {
            try PremiumSession.check(epoch)
            let (entry, page) = try await client.ask("browse", payload, as: .change) { (entryID(of: videoID, in: $0), AccountList.parse($0)) }
            if let entry {
                guard try await edit(["playlistId": "WL", "actions": [["action": "ACTION_REMOVE_VIDEO", "setVideoId": entry]]]) else { break }
                return
            }
            // Listed without an ID of its own, or in a form the reader doesn't know: YouTube refused, and it's still there.
            guard page.recognized, !page.videos.contains(where: { $0.id == videoID }) else { break }
            guard let next = page.continuation else { return }
            // Back at a page it has read: this isn't the list's end.
            guard visited.insert(next).inserted else { break }
            payload = ["continuation": next]
        }
        throw AppFailure(message: "YouTube didn’t remove this video from Watch Later. Refresh the list and try again.")
    }

    nonisolated private static func entryID(of videoID: String, in page: [String: Any]) -> String? {
        JSONTree.first(in: page) { object in
            guard let entry = object["playlistVideoRenderer"] as? [String: Any], entry["videoId"] as? String == videoID else { return nil }
            return entry["setVideoId"] as? String
        }
    }
}
