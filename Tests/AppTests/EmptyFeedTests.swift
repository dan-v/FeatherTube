import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// What a page with no cards says, and what it offers.
@Suite struct EmptyFeedTests {
    func message(_ state: EmptyFeed) throws -> EmptyFeed.Message {
        guard case .message(let message) = state else { Issue.record("\(state)"); throw Refused() }
        return message
    }

    /// A failure before the cards of a request that hasn't said so yet, and only then that there's nothing.
    @Test func oneStateAtATime() throws {
        let failure = EmptyFeed.Failure(message: "The Internet connection appears to be offline.", needsAccount: false)
        #expect(EmptyFeed.page(.latest, loading: true) == .loading)
        #expect(EmptyFeed.page(.channel("UCnobody"), loading: true, unknownChannel: true) == .loading, "it may still be found")
        let failed = try message(.page(.latest, loading: true, failure: failure))
        #expect(failed.symbol == "wifi.slash" && failed.detail == FailureMessage.unreachable && failed.actions == [.tryAgain])
    }

    @Test func anExpiredSessionOffersSignInFirst() throws {
        let rejected = EmptyFeed.Failure(message: SessionRejected().localizedDescription, needsAccount: true)
        #expect(try message(.page(.home, failure: rejected)).actions == [.signInAgain, .tryAgain])
    }

    @Test func anEmptySearchOffersWhatCouldHelp() throws {
        #expect(try message(.page(.search(), search: .init(query: "cats"))) == .init(symbol: "magnifyingglass", title: "No results for “cats”", detail: "Check the spelling, or try other words."))
        #expect(try message(.page(.search(), search: .init(query: "cats", filtered: true))).actions == [.clearFilters])
        #expect(try message(.page(.search(), search: .init(query: "cats", inChannel: true, filtered: true))).actions.isEmpty, "a channel's search has no filters")
    }

    /// Only a page the app reads by itself offers to be read.
    @Test func eachEmptyPageIsItsOwn() throws {
        for route in [Route.latest, .home, .channel("UCsomeone")] { #expect(try message(.page(route)).actions == [.load], "\(route)") }
        for route in [Route.history, .watchLater, .playlist("PLmadeup")] { #expect(try message(.page(route)).actions.isEmpty, "\(route)") }
        #expect(try message(.page(.channel("UCnobody"), unknownChannel: true)).title == "Channel not found")
        #expect(try message(.page(.history, historyQuery: "cats")).title == "No matching videos")
        #expect(try message(.page(.history)).detail != message(.page(.history, localHistory: false)).detail)
    }

    /// A channel's tab said it had no streams for the moment before they were asked for.
    @Test func aChannelsListIsEmptyOnlyOnceRead() throws {
        func list(loading: Bool, failure: String? = nil) -> EmptyFeed { .list(loading: loading, failure: failure, failed: "Couldn’t load live streams", none: EmptyFeed.noStreams) }
        #expect(list(loading: true) == .loading && list(loading: false) == .message(EmptyFeed.noStreams))
        #expect(try message(list(loading: false, failure: "Something")).title == "Couldn’t load live streams")
    }
}
