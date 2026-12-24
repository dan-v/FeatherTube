import Foundation
import Observation
import TubeCore

/// What resolves have learned about videos YouTube no longer serves (`UnavailableVideos`), kept in a small cache file.
/// Recorded from failures that already happened, so it never makes a request; the feeds read `goneIDs` as a set lookup.
@MainActor @Observable
final class UnavailableVideoStore {
    static let shared = UnavailableVideoStore()

    /// Gone (`UnavailableVideos.Reason`), not yet due for a re-check: left out of Latest, Home, channels, search and related.
    private(set) var goneIDs: Set<String> = []
    @ObservationIgnored private var known: UnavailableVideos
    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private var now: () -> Date

    init(fileURL: URL = AppFolders.caches.appendingPathComponent("unavailable-videos.json"), now: @escaping () -> Date = Date.init) {
        self.fileURL = fileURL
        self.now = now
        var loaded = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode(UnavailableVideos.self, from: $0) } ?? UnavailableVideos()
        loaded.prune(now: now())
        known = loaded
        goneIDs = loaded.goneIDs(now: now())
    }

    func reason(for videoID: String) -> UnavailableVideos.Reason? { known.reason(for: videoID, now: now()) }

    /// Private, removed, or restricted: nothing a look-ahead resolve could warm.
    func isKnownUnplayable(_ videoID: String) -> Bool { known.reason(for: videoID, now: now()) != nil }

    /// A resolve of this video failed; keeps what the failure says about the video, if anything.
    func noteFailure(_ error: Error, url: URL) {
        guard !(error is CancellationError), let videoID = VideoLink.videoID(in: url),
              let reason = UnavailableVideos.reason(forFailure: error.localizedDescription) else { return }
        guard known.record(videoID, reason, now: now()) else { return }
        publishAndSave()
    }

    /// A resolve of this video succeeded: whatever was known no longer holds.
    func noteResolved(_ url: URL) {
        guard !known.entries.isEmpty, let videoID = VideoLink.videoID(in: url), known.clear(videoID) else { return }
        publishAndSave()
    }

    private func publishAndSave() {
        let gone = known.goneIDs(now: now())
        if gone != goneIDs { goneIDs = gone }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try AppFolders.writePrivate(try JSONEncoder().encode(known), to: fileURL)
        } catch {
            // A cache: losing it means a gone video shows until the next resolve finds it again.
        }
    }
}
