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
            let (entry, next) = try await client.ask("browse", payload, as: .change) { (entryID(of: videoID, in: $0), continuation(in: $0)) }
            if let entry {
                try await client.ask("browse/edit_playlist", ["playlistId": "WL", "actions": [["action": "ACTION_REMOVE_VIDEO", "setVideoId": entry]]], as: .change) { _ in }
                return
            }
            guard let next, visited.insert(next).inserted else { return }
            payload = ["continuation": next]
        }
        throw AppFailure(message: "Could not locate this item in Watch Later. Refresh the playlist and try again.")
    }

    nonisolated private static func entryID(of videoID: String, in page: [String: Any]) -> String? {
        JSONTree.first(in: page) { object in
            guard let entry = object["playlistVideoRenderer"] as? [String: Any], entry["videoId"] as? String == videoID else { return nil }
            return entry["setVideoId"] as? String
        }
    }
    nonisolated private static func continuation(in page: [String: Any]) -> String? {
        JSONTree.first(in: page) { object in
            let endpoint = (object["continuationItemRenderer"] as? [String: Any])?["continuationEndpoint"] as? [String: Any]
            return (endpoint?["continuationCommand"] as? [String: Any])?["token"] as? String
        }
    }
}
