import Foundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// Play All and Shuffle, which read the whole playlist before anything starts.
@MainActor @Suite struct PlayPlaylistTests {
    let feeds = FakeFeeds(), rest = Answer<FeedPage>()
    let other = FeedVideo.sample(50), queued = FeedVideo.sample(60)

    /// Another video playing and one queued, a playlist of four on screen, and Play All pressed: two are read and two still to come.
    func pressed() async -> (app: AppModel, press: Task<Void, Never>) {
        // Nothing ever opens: what's being opened says which was chosen.
        let app = AppModel.quiet(feeds: feeds, playback: .quiet { _ in try await Task.sleep(for: .seconds(3_600)); throw Refused() })
        feeds.playlist = { [rest] in FeedPage(videos: [.sample(1), .sample(2)], more: { try await rest() }) }
        app.library.openPlaylist(Playlist(id: "PLone", title: "One"))
        await until({ app.library.hasMore(app.library.selectedPage) && !app.library.refreshing })
        app.playbackLibrary.enqueue(queued)
        app.playback.openVideo(other, revealPlayer: false)
        let press = Task { await app.playPlaylist(app.library.selectedPage) }
        await until({ rest.isWaiting })
        return (app, press)
    }
    func answer(_ press: Task<Void, Never>) async {
        rest.give(FeedPage(videos: [.sample(3), .sample(4)], more: nil))
        await press.value
    }

    @Test func itPlaysFromTheFirstWithTheRestAheadOfTheQueue() async {
        let (app, press) = await pressed()
        #expect(app.playback.currentVideo == other, "nothing until it's all read")
        await answer(press)
        #expect(app.playback.currentVideo == .sample(1))
        #expect(app.playbackLibrary.queue == [.sample(2), .sample(3), .sample(4), queued])
        app.stop()
    }

    @Test func whatsChosenMeanwhileStands() async {
        let choices: [(String, FeedVideo?, (AppModel) -> Void)] = [
            ("a card", .sample(70), { $0.play(.sample(70)) }), ("a link", nil, { $0.open(.watch(FeedVideo.sample(70).id)) }),
            ("next", queued, { _ = $0.playback.playNextInQueue?() }), ("closing the player", nil, { $0.playback.stop() }),
        ]
        for (name, playing, choose) in choices {
            let (app, press) = await pressed()
            choose(app)
            await answer(press)
            #expect(app.playback.currentVideo == playing, "\(name)")
            #expect(app.playbackLibrary.queue == [queued], "\(name)")
            app.stop()
        }
    }

    /// The video before it ended, and Up Next went on.
    @Test func whatUpNextDoesByItselfIsNoChoice() async {
        let (app, press) = await pressed()
        app.playback.openVideo(queued, revealPlayer: false, trigger: .queue)
        await answer(press)
        #expect(app.playback.currentVideo == .sample(1))
        app.stop()
    }

    /// The page left and come back to while the first press still reads.
    @Test func theLastPressIsTheOneThatCounts() async {
        let (app, first) = await pressed()
        let second = Task { await app.playPlaylist(app.library.selectedPage, startingAt: FeedVideo.sample(2).id) }
        await Task.yield()
        await answer(first)
        await second.value
        #expect(app.playback.currentVideo == .sample(2))
        app.stop()
    }
}
