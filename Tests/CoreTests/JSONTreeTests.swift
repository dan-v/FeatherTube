import Foundation
import Testing
@testable import TubeCore

/// Searching an answer, on the small stack tests (and the app's background reads) run with.
@Suite struct JSONTreeTests {
    /// `inner`, as deep as JSON may nest.
    func buried(_ inner: Any) -> [String: Any] {
        var deep = inner
        for level in 0..<500 { deep = level.isMultiple(of: 2) ? ["x": deep] : [deep] }
        return ["contents": deep]
    }

    @Test func readsInDocumentOrder() {
        let answer: [Any] = [["id": 1, "in": [["id": 2]]], ["id": 3]]
        var seen: [Int] = []
        JSONTree.walk(answer) { seen.append($0["id"] as! Int); return .descend }
        #expect(seen == [1, 2, 3])
    }

    @Test func skipsWhatItIsToldTo() {
        let answer: [Any] = [["id": 1, "in": [["id": 2]]], ["id": 3], ["id": 4]]
        var seen: [Int] = []
        JSONTree.walk(answer) {
            let id = $0["id"] as! Int
            seen.append(id)
            return id == 1 ? .skip : id == 3 ? .stop : .descend
        }
        #expect(seen == [1, 3])
    }

    @Test func theDeepestAnswerIsStillRead() {
        let token = ["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": "next"]]]]
        #expect(BrowseFeed.parse(buried(token)).continuation == "next")
        #expect(SearchResults.parse(buried(token)).continuation == "next")
        #expect(AccountIdentity.parse(buried(["activeAccountHeaderRenderer": ["accountName": ["simpleText": "Someone"]]]))?.name == "Someone")
        #expect(ChannelAbout.parse(buried(["aboutChannelViewModel": ["country": "Norway"]]))?.country == "Norway")
        #expect(Lockups.firstImageSource(in: buried(["sources": [["url": "a"], ["url": "b"]]])) == "b")
        #expect(PaidContent.isMembershipOrPremiumOffer(buried(["offerId": "sponsors_only_video"])))
        #expect(!PaidContent.isMembershipOrPremiumOffer(buried(["offerId": "rental"])))
        #expect(WatchHistoryState.paused(inHistoryPage: buried(["browseFeedActionsRenderer": buried(["buttonRenderer": ["title": "Pause watch history"]])])) == false)
    }
}
