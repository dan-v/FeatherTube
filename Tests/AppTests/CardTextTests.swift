import AppKit
import Testing
@testable import FeatherTube

@MainActor @Suite struct CardTextTests {
    let ink = CardInk(appearance: NSAppearance(named: .darkAqua)!, scale: 2)

    @Test func aShortTitleTakesOneLineAndALongOneTwo() throws {
        let short = try #require(CardText.draw(CardWords(title: "Short", channel: "Channel"), width: 300, ink: ink))
        let long = try #require(CardText.draw(CardWords(title: String(repeating: "many words ", count: 20), channel: "Channel"), width: 300, ink: ink))
        #expect(long.metaTop - short.metaTop == CardText.titleLine)
        #expect(short.image.width == 600 && short.image.height == Int(CardText.height * 2))
    }

    @Test func onlyTheChannelGivesUpRoom() throws {
        let name = "A Channel With A Very Long Name Indeed, Longer Than The Card"
        let alone = try #require(CardText.draw(CardWords(title: "T", channel: name), width: 300, ink: ink))
        let crowded = try #require(CardText.draw(CardWords(title: "T", channel: name, facts: ["1.2M views", "3 weeks ago"], queued: true, members: true), width: 300, ink: ink))
        #expect(alone.channelWidth <= 300 - CardText.avatarInset + 1)
        #expect(crowded.channelWidth < alone.channelWidth)
    }

    @Test func nothingToDrawIsNotACrash() {
        #expect(CardText.draw(CardWords(title: ""), width: 300, ink: ink) != nil)
        #expect(CardText.draw(CardWords(title: "T"), width: 0, ink: ink) == nil)
        #expect(CardText.draw(CardWords(title: "Supercalifragilisticexpialidocious", channel: "C", facts: ["x"]), width: 12, ink: ink) != nil)
    }

    /// Not a limit, a number to watch: printed so a slower way of drawing shows up in the log.
    @Test func timing() {
        let words = (0..<400).map { CardWords(title: "Video number \($0) with a title long enough to need the second line of the card", channel: "Channel \($0 % 40)", facts: ["\($0)K views", "3 days ago"]) }
        let start = ContinuousClock.now
        for word in words { _ = CardText.draw(word, width: 320, ink: ink) }
        print("CARDTEXT µs each:", (ContinuousClock.now - start) / 400)
    }
}
