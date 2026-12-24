import Foundation
import Observation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

@MainActor @Suite struct PlaybackLibraryTests {
    let folder = TestMedia.folder.appending(path: "\(UUID())")
    let first = FeedVideo.sample(1), second = FeedVideo.sample(2)

    func open() -> PlaybackLibrary { PlaybackLibrary(store: HistoryStore(folder: folder)) }
    /// What the next launch finds.
    func reopened(_ library: PlaybackLibrary) -> PlaybackLibrary { library.flush(); return open() }

    /// The facts cards read are kept change by change; they must be what working them out from everything gives.
    func expectFactsHold(_ library: PlaybackLibrary, _ what: Comment = "", sourceLocation: SourceLocation = #_sourceLocation) {
        let state = library.state, watched = state.history.filter { state.isWatched($0.id) }
        let resumable = state.history.filter { !state.isWatched($0.id) && state.resumePosition(for: $0.id) != nil }
        #expect(library.watchedIDs == Set(watched.map(\.id)), what, sourceLocation: sourceLocation)
        #expect(library.resumableIDs == resumable.map(\.id), what, sourceLocation: sourceLocation)
        let bars = resumable.compactMap { record in
            WatchProgress.fraction(seconds: state.resumePosition(for: record.id), duration: record.video.duration, watched: false).map { (record.id, $0) }
        }
        #expect(library.progress == Dictionary(uniqueKeysWithValues: bars), what, sourceLocation: sourceLocation)
        #expect(library.queue == state.queue && library.queuedIDs == Set(state.queue.map(\.id)), what, sourceLocation: sourceLocation)
        #expect(library.dismissedIDs == Set(state.dismissed), what, sourceLocation: sourceLocation)
    }

    @Test func aRemovalWhileItPlaysStands() {
        let library = open()
        library.beginWatchSession(videoID: first.id)
        library.recordWatch(first, seconds: 40)
        library.markWatched(second)
        library.removeWatchRecord(id: first.id)
        library.recordWatch(first, seconds: 45)
        library.removeWatchRecord(id: second.id)
        library.recordWatch(first, seconds: 600, completed: true)
        #expect(library.history.isEmpty, "pausing, finishing and quitting don't undo it")
        #expect(reopened(library).history.isEmpty)
        library.beginWatchSession(videoID: first.id)
        library.recordWatch(first, seconds: 10)
        #expect(library.resumePosition(for: first.id) == 10, "playing it again starts afresh")
        library.removeWatchRecord(id: first.id)
        library.recordWatch(first, seconds: 20)
        #expect(library.history.isEmpty)
        library.markWatched(first)
        #expect(library.isWatched(first.id), "marking it watched puts it back")
    }

    @Test func aRemovalTakenBackWhileItPlaysGoesOnSaving() throws {
        let library = open()
        library.beginWatchSession(videoID: first.id)
        library.recordWatch(first, seconds: 40)
        let before = try #require(library.state.record(for: first.id))
        library.removeWatchRecord(id: first.id)
        library.restoreWatch(before, id: first.id)
        library.recordWatch(first, seconds: 45)
        #expect(reopened(library).resumePosition(for: first.id) == 45)
        library.restoreWatch(nil, id: first.id)
        library.recordWatch(first, seconds: 50)
        #expect(library.history.isEmpty, "removed again by a redo")
    }

    @Test func whatWasRefusedIsPassedOverForAnHour() {
        let library = open()
        library.enqueue(first); library.enqueue(second)
        library.noteRefused(id: first.id)
        #expect(library.nextVideo == second && library.queue == [first, second], "it keeps its place")
        library.noteRefused(id: second.id)
        #expect(library.nextVideo == nil)
        library.noteRefused(id: first.id, at: Date() - 3601)
        #expect(library.nextVideo == first, "a premiere may have started")
        library.noteRefused(id: first.id)
        library.apply(.insert(first, at: 0))
        #expect(library.nextVideo == first, "Play Next asks for it again")
        library.noteRefused(id: first.id)
        library.confirmQueuedPlayback(id: first.id); library.enqueue(first)
        #expect(library.nextVideo == first, "it has played since")
    }

    @Test func aCardsBarFollowsItsRecord() {
        let library = open()
        library.recordWatch(first, seconds: 150)
        #expect(library.progress[first.id] == 0.25 && library.resumableIDs == [first.id])
        library.recordWatch(first, seconds: 152)
        #expect(library.progress[first.id] == 0.25, "a few seconds more is the same 1 % step")
        library.markWatched(first)
        #expect(library.progress[first.id] == nil && library.isWatched(first.id) && library.resumableIDs.isEmpty)
        library.markUnwatched(id: first.id)
        #expect(!library.isWatched(first.id) && library.history.count == 1)
    }

    /// Every edit there is, in a made-up order: the facts hold after each, and the next launch has the same.
    @Test func factsAndTheFileFollowEveryEdit() async {
        var random = SeededRandom(state: 7)
        let library = open()
        for step in 0..<600 {
            let video = FeedVideo.sample(Int.random(in: 1...25, using: &random)), before = library.state.record(for: video.id)
            switch Int.random(in: 0..<14, using: &random) {
            case 0...4: library.recordWatch(video, seconds: .random(in: 0...600, using: &random), settled: .random(using: &random))
            case 5: library.markWatched(video)
            case 6: library.markUnwatched(id: video.id)
            case 7: library.removeWatchRecord(id: video.id); if Bool.random(using: &random) { library.restoreWatch(before, id: video.id) }
            case 8: library.enqueue(video)
            case 9: library.apply(.insert(video, at: 0))
            case 10: library.apply(.move(id: video.id, to: .random(in: 0...5, using: &random)))
            case 11: library.confirmQueuedPlayback(id: video.id)
            case 12: library.dismiss([video.id])
            default: library.undismiss([video.id])
            }
            expectFactsHold(library, "step \(step)")
            await Task.yield()   // the other tests share this thread
        }
        let next = reopened(library)
        #expect(next.state.history == library.state.history)
        #expect(next.queue == library.queue && next.state.dismissed == library.state.dismissed)
        expectFactsHold(next)
    }

    /// Saving a position as a video plays redraws nothing that looks the same.
    @Test func aPositionSavedChangesNothingOnScreen() {
        let library = open()
        library.recordWatch(second, seconds: 300)
        library.recordWatch(first, seconds: 100)
        nonisolated(unsafe) var redrawn = false
        withObservationTracking { _ = (library.history, library.watchedIDs, library.resumableIDs, library.progress, library.queue) } onChange: { redrawn = true }
        library.recordWatch(first, seconds: 101)
        #expect(!redrawn)
        library.recordWatch(second, seconds: 301)
        #expect(redrawn, "its place in History did change")
    }

    @Test func aStoreThatCannotBeReadIsSaidAndKept() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: HistoryStore.fileName), damaged = Data("damaged".utf8)
        try damaged.write(to: file)
        let library = open(), personal = PersonalLibrary(store: library.store)
        #expect(library.error != nil && library.unreadableFile == file)
        library.recordWatch(first, seconds: 30); library.flush()
        #expect(try Data(contentsOf: file) == damaged)
        personal.retryLoading(with: library)
        #expect(library.unreadableFile == file, "still damaged")
        // Put right while the app runs: what was watched meanwhile joins it, and saving goes on.
        try FileManager.default.removeItem(at: file)
        personal.retryLoading(with: library)
        #expect(library.unreadableFile == nil && library.error == nil && library.resumePosition(for: first.id) == 30)
        library.recordWatch(second, seconds: 40)
        #expect(reopened(library).history.count == 2)
    }
}

/// The same numbers every run.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
