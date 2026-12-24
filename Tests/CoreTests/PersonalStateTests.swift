import Foundation
import Testing
@testable import TubeCore

@Suite struct PersonalStateTests {
    let one = Channel(id: "UC" + String(repeating: "a", count: 22), title: "One"), two = Channel(id: "UC" + String(repeating: "b", count: 22), title: "Two")

    func hiding(_ channels: Channel...) -> PersonalState { var state = PersonalState(); state.hiddenChannels = channels; return state }
    func read(_ json: String) throws -> PersonalState { try JSONDecoder().decode(PersonalState.self, from: Data(json.utf8)) }

    @Test func comesBackAsSaved() throws {
        let back = try JSONDecoder().decode(PersonalState.self, from: JSONEncoder().encode(hiding(one, two)))
        #expect(back.hiddenChannels == [one, two])
    }

    @Test func dropsRepeatsAndWhatIsntAChannel() {
        var state = hiding(one, one, Channel(id: "invalid", title: "Bad"), two)
        state.validate()
        #expect(state.hiddenChannels == [one, two])
    }

    /// Skip Intro and the rules before it went: a file or backup that has them still reads, and they aren't written back.
    @Test func aFileWithChannelRulesStillReads() throws {
        let state = try read(#"{"hiddenChannels":[{"id":"\#(one.id)","title":"One"}],"channelRules":{"\#(two.id)":{"introSkip":15,"notifies":true}},"favorites":[]}"#)
        #expect(state.hiddenChannels.map(\.id) == [one.id])
        #expect(!String(decoding: try JSONEncoder().encode(state), as: UTF8.self).contains("channelRules"))
    }

    /// Without its one list it isn't this file, and mustn't be saved over.
    @Test func aFileWithoutHiddenChannelsIsRefused() { #expect(throws: (any Error).self) { try read("{}") } }

    @Test func mergingTwiceChangesNothingMore() {
        var state = hiding(one)
        state.merge(hiding(two, one)); state.merge(hiding(two, one))
        #expect(state.hiddenChannels == [one, two])
    }
}
