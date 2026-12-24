import AVFoundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// Up Next as the player goes through it.
@MainActor @Suite struct UpNextTests {
    let first = FeedVideo.sample(1, duration: 60), second = FeedVideo.sample(2, duration: 60), third = FeedVideo.sample(3, duration: 60)

    /// A player and its queue.
    @MainActor final class Setup {
        let library = PlaybackLibrary.empty(), reports = WatchReporterTests.Reports()
        private(set) var asked: [String?] = [], finished: [String] = []
        private(set) var model: PlayerModel!
        init(_ queue: [FeedVideo]) {
            model = PlayerModel.quiet(library: library, reports: reports.reporter) { [unowned self] url in
                asked.append(VideoLink.videoID(in: url))
                return .minute()
            }
            model.onWatchFinished = { [unowned self] video, reachedEnd, _ in if reachedEnd { finished.append(video.id) } }
            queue.forEach { library.enqueue($0) }
        }
        func playing(_ video: FeedVideo) async {
            await until({ self.model.currentVideo?.id == video.id && self.model.phase == .playing && self.model.seekTarget == nil }, "it plays")
        }
        /// What plays is over in a moment, wherever it is.
        func end() { model.player.currentItem?.forwardPlaybackEndTime = CMTime(seconds: model.seconds + 0.2, preferredTimescale: 600) }
    }

    @Test func atTheEndOfAVideoTheNextOnePlays() async {
        let setup = Setup([second, third]), model = setup.model!
        model.playbackRate = 2
        model.openVideo(first)
        await setup.playing(first)
        let heard = model.seconds   // a busy Mac tells the reporter late: it counts from there
        await until({ model.seconds > heard + 7 }, "long enough to be a watch")
        #expect(setup.finished.isEmpty)
        let place = model.seconds
        setup.end()
        await setup.playing(second)
        #expect(setup.library.isWatched(first.id) && setup.finished == [first.id], "done, and said once")
        await until({ setup.library.queue.map(\.id) == [third.id] }, "what plays has left Up Next")
        await setup.reports.reporter.settled()
        #expect(setup.reports.kinds == ["playback", "watchtime"] && setup.reports.value(1, "final") == "1")
        #expect(setup.reports.value(1, "et").flatMap(Double.init).map { $0 > place } == true)
        #expect(setup.asked == [first.id, second.id])
        model.stop()
        #expect(setup.finished == [first.id])
    }
}
