import Observation
import TubeCore

/// What the watch page says around the video that's in: its description, chapters and heatmap (`info`), and the suggestions. The rest
/// of `info` is asked for once the first frame is up, and the suggestions once the page shows too, so neither competes with a start.
/// By video, not by open: a switch or a recovery of the same video keeps its suggestions.
@MainActor @Observable final class WatchDetails {
    /// Whom it asks. YouTube's answers are kept there, so asking again costs nothing.
    struct Sources {
        var related: @MainActor (String) async throws -> [RelatedVideo] = { try await YouTubeAccount.related(videoID: $0) }
        var marks: @MainActor (String) async -> WatchMarks? = { await YouTubeAccount.watchMarks(videoID: $0) }
        var knownMarks: @MainActor (String) -> WatchMarks? = { YouTubeAccount.cachedWatchMarks(videoID: $0) }
        /// The account's 320 px sheets. Nil signed out.
        var storyboard: @MainActor (String) async -> Storyboard? = { await YouTubeAccount.sharperStoryboard(videoID: $0) }
    }

    private(set) var info: WatchInfo?
    private(set) var related = RelatedState.finding
    /// A stream without its channel's name got it with the marks.
    @ObservationIgnored var channelNamed: ((_ videoID: String, _ title: String) -> Void)?
    /// The watch page has the video, not the Floating Player or the mini picture.
    @ObservationIgnored var visible = false { didSet { askForRelated() } }

    @ObservationIgnored private let sources: Sources
    @ObservationIgnored private var videoID: String?
    /// The stream came without the watch page's marks.
    @ObservationIgnored private var lacksMarks = false
    /// Its previews stop at 160 px (`Stream.answeredInProcess`).
    @ObservationIgnored private var lacksSharpStoryboard = false
    @ObservationIgnored private var hasFirstFrame = false
    /// This video's suggestions are still to be asked for.
    @ObservationIgnored private var wantsRelated = false
    @ObservationIgnored private var relatedTask: Task<Void, Never>?
    @ObservationIgnored private var marksTask: Task<Void, Never>?
    @ObservationIgnored private var storyboardTask: Task<Void, Never>?

    init(_ sources: Sources = Sources()) { self.sources = sources }

    // MARK: What happened

    /// Its item is in. `sameVideo`: another stream of the video that was in already.
    func opened(_ id: String?, _ stream: Stream, info: WatchInfo, sameVideo: Bool) {
        marksTask?.cancel(); storyboardTask?.cancel()
        videoID = id; hasFirstFrame = false
        lacksMarks = stream.lean; lacksSharpStoryboard = stream.answeredInProcess && !stream.isLiveManifest
        self.info = info
        if lacksMarks, let id { add(sources.knownMarks(id), to: id) }
        if !sameVideo { findRelated() }
    }

    /// Its picture is up, or it's ready with nothing to show one. A video only ever in the Floating Player wants its chapters too.
    func firstFrame() {
        hasFirstFrame = true
        askForRelated()
        guard let id = videoID else { return }
        if lacksSharpStoryboard { askForStoryboard(id) }
        if lacksMarks, sources.knownMarks(id) == nil { askForMarks(id) }
    }

    /// Nothing is in, or a file.
    func released() {
        relatedTask?.cancel(); marksTask?.cancel(); storyboardTask?.cancel()
        videoID = nil; hasFirstFrame = false; wantsRelated = false
        info = nil
        if related.released != related { related = related.released }   // its list goes; "loaded" or "failed" stays
    }

    func retryRelated() { if related == .failed { findRelated() } }

    // MARK: Asking

    private func findRelated() {
        relatedTask?.cancel()
        if related != .finding { related = .finding }
        wantsRelated = true
        askForRelated()
    }

    private func askForRelated() {
        guard wantsRelated, hasFirstFrame, visible, let id = videoID else { return }
        wantsRelated = false
        relatedTask = Task { [weak self, sources] in
            let answer = await Result { try await sources.related(id) }
            guard let self, !Task.isCancelled, videoID == id else { return }
            // A suggestion a resolve already found private or removed would only fail (and its pictures are 404s).
            related = .answer(try? answer.get(), gone: UnavailableVideoStore.shared.goneIDs)
        }
    }

    private func askForMarks(_ id: String) {
        marksTask?.cancel()
        marksTask = Task { [weak self, sources] in
            let marks = await sources.marks(id)
            guard let self, !Task.isCancelled, videoID == id else { return }
            add(marks, to: id)
        }
    }

    private func askForStoryboard(_ id: String) {
        storyboardTask?.cancel()
        storyboardTask = Task { [weak self, sources] in
            let board = await sources.storyboard(id)
            guard let self, let board, !Task.isCancelled, videoID == id else { return }
            info?.storyboard = board; lacksSharpStoryboard = false
        }
    }

    /// Without any, the chapters are the description's.
    private func add(_ marks: WatchMarks?, to id: String) {
        info = info?.adding(marks)
        if let title = marks?.channelTitle { channelNamed?(id, title) }
    }
}
