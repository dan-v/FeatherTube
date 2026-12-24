import Foundation
import TubeCore

/// Metadata that arrives with the playback resolution, and for a lean one from the `next` request the suggestions make anyway.
struct WatchInfo {
    let viewCount: Int?
    let published: Date?
    private(set) var chapters: VideoChapters
    var heatmap: Heatmap? = nil
    var storyboard: Storyboard? = nil

    init(viewCount: Int?, published: Date?, description: String, chapters: VideoChapters, duration: Double?,
         heatmap: Heatmap? = nil, storyboard: Storyboard? = nil) {
        self.viewCount = viewCount; self.published = published; self.chapters = chapters
        self.heatmap = heatmap; self.storyboard = storyboard
        self.plainDescription = description; self.duration = duration
    }
    /// What a stream says of its video. `listedAt`: when its card says it was published, for a stream that doesn't.
    init(_ stream: Stream, listedAt: Double?) {
        self.init(viewCount: stream.view_count, published: (stream.timestamp ?? listedAt).map { Date(timeIntervalSince1970: $0) },
                  description: stream.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                  chapters: VideoChapters((stream.chapters ?? []).map { ($0.start_time, $0.title ?? "") }, duration: stream.duration),
                  duration: stream.duration, heatmap: stream.heat, storyboard: stream.storyboard)
    }
    let plainDescription: String
    let duration: Double?

    /// Adds what a lean resolve left out; anything already here stays. A description's own timestamps are the last resort.
    func adding(_ marks: WatchMarks?) -> WatchInfo {
        var copy = self
        if copy.chapters.isEmpty {
            let found = marks?.chapters.isEmpty == false ? marks!.chapters : WatchMarks.chapters(inDescription: plainDescription)
            copy.chapters = VideoChapters(found.map { (start: $0.start, title: $0.title) }, duration: duration)
        }
        if copy.heatmap == nil, let marks { copy.heatmap = Heatmap(marks.heat, duration: duration) }
        return copy
    }
}
