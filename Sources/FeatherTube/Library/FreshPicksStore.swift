import Foundation
import TubeCore

/// Reads what "Fresh for you" is picked from (`FreshPicks`): YouTube's suggestions beside up to twelve videos you watched here,
/// asked for without cookies or an account, so they describe the videos and not you. A video's suggestions are kept for a day,
/// one small file each under Caches, so a refresh costs only what you've watched since.
@MainActor
enum FreshPicksStore {
    struct Inputs {
        var history: [WatchRecord]
        var followed: Set<String>
        /// Watched (anything in History) or dismissed.
        var excluded: Set<String>
        var hiddenChannels: Set<String>
    }

    private static let keptFor: TimeInterval = 86_400
    private static let folder = AppFolders.caches.appendingPathComponent("FreshPicks", isDirectory: true)

    /// The picks as of now, best first. Background work at the pacer, which decides how many reads are out at once.
    static func build(_ inputs: Inputs) async throws -> [FeedVideo] {
        let now = Date()
        prune(now: now)
        let seeds = FreshPicks.seeds(history: inputs.history, now: now)
        var suggestions: [String: [FeedVideo]] = [:]
        for seed in seeds { suggestions[seed.videoID] = kept(seed.videoID) }
        let missing = seeds.map(\.videoID).filter { suggestions[$0] == nil }
        await RequestDemand.$current.withValue(RequestDemand(.background)) {
            await withTaskGroup(of: (id: String, videos: [FeedVideo]?).self) { group in
                for id in missing { group.addTask { (id, try? await YouTubeAccount.publicRelated(videoID: id).map(\.video)) } }
                // One that can't be read is left out rather than failing the rest.
                for await read in group {
                    guard let videos = read.videos else { continue }
                    suggestions[read.id] = videos
                    keep(videos, for: read.id)
                }
            }
        }
        // Nothing at all is a failure, so the row on screen stays.
        guard !suggestions.isEmpty || seeds.isEmpty else { throw URLError(.cannotLoadFromNetwork) }
        return FreshPicks.rank(seeds.compactMap { seed in suggestions[seed.videoID].map { (seed: seed, related: $0) } },
                               followed: inputs.followed, excluded: inputs.excluded,
                               hiddenChannels: inputs.hiddenChannels, now: now).map(\.video)
    }

    private static func file(_ videoID: String) -> URL { folder.appendingPathComponent(videoID + ".json") }

    private static func kept(_ videoID: String) -> [FeedVideo]? {
        (try? Data(contentsOf: file(videoID))).flatMap { try? JSONDecoder().decode([FeedVideo].self, from: $0) }
    }

    private static func keep(_ videos: [FeedVideo], for videoID: String) {
        guard let data = try? JSONEncoder().encode(videos) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? AppFolders.writePrivate(data, to: file(videoID))
    }

    /// Suggestions older than a day are of no further use.
    private static func prune(now: Date) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files {
            let age = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map(now.timeIntervalSince)
            // A date in the future (a clock set back) counts as old.
            if age.map({ $0 < 0 || $0 >= keptFor }) ?? true { try? FileManager.default.removeItem(at: file) }
        }
    }
}
