import Foundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// What a change of words, channel or filter does to the Search page, before anything is asked of YouTube.
@MainActor @Suite struct SearchSessionTests {
    let search = SearchSession(), week = SearchFilter(uploaded: .week)

    /// Starts a search and, unless it came back by itself, answers it.
    private func answer(_ query: String, with videos: [FeedVideo]) {
        guard !search.start(query, in: nil, filter: nil) else { return }
        search.page.replace(with: FeedPage(videos: videos, more: nil), read: Date()); search.page.paginationInitialized = true
    }

    @Test func aFilterBelongsToItsWordsAndNeverToAChannel() {
        _ = search.start("cats", in: nil, filter: week)
        _ = search.start("cats", in: nil, filter: nil)
        #expect(search.filter == week)
        _ = search.start("cats", in: .sample(1), filter: week)
        #expect(search.filter == SearchFilter() && search.channel == .sample(1))
        _ = search.start("cats", in: nil, filter: week)
        _ = search.start("dogs", in: nil, filter: nil)
        #expect(search.filter == SearchFilter() && search.channel == nil)
    }

    @Test func onlyAnsweredSearchesComeBackAndOnlyTheLastFive() {
        #expect(!search.start("unanswered", in: nil, filter: nil))
        answer("none found", with: [])
        for number in 1...5 { answer("query \(number)", with: [.sample(number)]) }
        #expect(!search.start("unanswered", in: nil, filter: nil) && search.page.videos.isEmpty)
        #expect(!search.start("none found", in: nil, filter: nil), "the sixth back")
        search.page.replace(with: FeedPage(videos: [], more: nil), read: Date()); search.page.paginationInitialized = true
        answer("query 6", with: [.sample(6)])
        #expect(search.start("none found", in: nil, filter: nil), "nothing is an answer")
        #expect(search.start("query 5", in: nil, filter: nil) && search.page.videos == [.sample(5)])
        #expect(!search.start("query 5", in: nil, filter: nil), "the same words again are asked again")
        #expect(!search.start("query 5", in: nil, filter: week), "another filter is another search")
    }

    @Test func aNewSignInIsAskedTheSameWordsAgainAndAnotherAccountIsnt() {
        answer("cats", with: [.sample(1)]); answer("dogs", with: [])
        #expect(!search.needsAsking)
        search.forgetAnswers()
        #expect(search.query == "dogs" && search.needsAsking)
        #expect(!search.start("cats", in: nil, filter: week))
        search.forget()
        #expect(search.key == SearchSession().key && !search.needsAsking)
        #expect(!search.start("dogs", in: nil, filter: nil))
    }

    @Test func channelsAndPlaylistsComeBackWithTheirSearchAndAreAskedForAgainOnlyAfterAFailure() async {
        let extras = Answer<SearchExtras>()
        search.fetchExtras = { _ in try await extras() }
        answer("cats", with: [.sample(1)])
        await until({ extras.isWaiting })
        extras.give(.parse([:]))
        await until({ search.extras?.query == "cats" })
        answer("dogs", with: [.sample(2)])
        #expect(search.extras == nil)
        await until({ extras.isWaiting })
        await extras.failLate()
        _ = search.start("dogs", in: nil, filter: nil)
        await until({ extras.asked == 3 }, "the same words again, since the last answer was a failure")
        extras.give(.parse([:]))
        await until({ search.extras?.query == "dogs" })
        #expect(search.start("cats", in: nil, filter: nil) && search.extras?.query == "cats")
        #expect(search.start("dogs", in: nil, filter: nil) && search.extras?.query == "dogs")
        _ = search.start("birds", in: .sample(1), filter: nil)
        await settled()
        #expect(extras.asked == 3, "what came back has its own, and a channel's search has none")
    }
}
