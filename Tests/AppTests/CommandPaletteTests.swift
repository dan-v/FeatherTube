import AppKit
import SwiftUI
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// What ⌘K lists for what's typed, first the one Return takes.
@MainActor @Suite struct CommandPaletteTests {
    final class Closed { var count = 0 }
    let closed = Closed()

    func contents(channels: [String] = [], videos: [FeedVideo] = []) -> PaletteContents {
        PaletteContents(channels: channels.enumerated().map { Channel(id: Channel.sample($0).id, title: $1) }, videos: videos,
                        commands: AppCommand.allCases.map { PaletteCommand($0.name, "", {}) })
    }
    func items(_ typed: String, scope: PaletteScope? = nil, in contents: PaletteContents) -> [PaletteItem] {
        contents.results(for: typed, scope: scope, videos: PaletteVideoIndex(contents))
    }
    func titles(_ typed: String, in contents: PaletteContents) -> [String] { items(typed, in: contents).map(\.title) }
    func followed(_ typed: String, in contents: PaletteContents) -> [PaletteItem] { items(typed, scope: .channels, in: contents) }

    @Test func wordsNoCommandStartsWithAreSearchedFor() {
        for words in ["cars", "music", "rust", "lofi"] { #expect(titles(words, in: contents()) == ["Search YouTube for “\(words)”"]) }
        #expect(titles("larg", in: contents()).first == "Larger Cards")
    }

    /// Someone you don't follow: their handle opens their channel, with a search below it.
    @Test func aHandleYouDontFollowOpensItsChannel() throws {
        let items = followed("mkbhd", in: contents(channels: ["Hank Green"]))
        #expect(items.map(\.title) == ["Open @mkbhd", "Search YouTube for “mkbhd”"])
        guard case .link(let link) = try #require(items.first).kind else { Issue.record("not a link"); return }
        #expect(Navigator.channelLink(link)?.link == "https://www.youtube.com/@mkbhd", "the lookup the app has")
        #expect(followed("hank", in: contents(channels: ["Hank Green"])).map(\.title) == ["Hank Green", "Open @hank", "Search YouTube for “hank”"])
        #expect(followed("green tea", in: contents()).map(\.title) == ["Search YouTube for “green tea”"], "no handle has a space")
        #expect(followed("hgn", in: contents(channels: ["Hank Green"])).map(\.title) == ["Open @hgn", "Hank Green", "Search YouTube for “hgn”"])
        #expect(titles("youtube.com/@mkbhd", in: contents()) == ["Open Channel", "Search YouTube for “@mkbhd”"])
    }

    func press(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = .command, held: Bool = false) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                         characters: characters, charactersIgnoringModifiers: characters, isARepeat: held, keyCode: code)!
    }
    var palette: CommandPalette {
        CommandPalette(contents: contents(), playVideo: { _ in }, queueVideo: { _ in true }, openInFloatingPlayer: { _ in },
                       toggleWatchLater: { _ in true }, isInWatchLater: { _ in false }, isQueued: { _ in false }, copyLink: { _ in },
                       openChannel: { _ in }, openLink: { _ in }, search: { _ in }, used: { _ in }, close: { [closed] in closed.count += 1 })
    }

    /// ⌘W with no video selected closed the whole window.
    @Test func closingWithNoVideoSelectedClosesOnlyThePalette() {
        #expect(palette.handleKey(press(13, "w")) && closed.count == 1)
    }

    /// Held, ⌘W would save a video and take it out again, and Return run whatever comes first the moment the list opens.
    @Test func aKeyHeldDownDoesItsOneThingOnce() {
        let palette = palette
        for (code, characters, flags) in [(13, "w", .command), (37, "l", .command), (36, "\r", .command), (36, "\r", .option), (36, "\r", []), (53, "\u{1B}", [])]
            as [(UInt16, String, NSEvent.ModifierFlags)] {
            #expect(palette.handleKey(press(code, characters, flags, held: true)), "\(characters) is taken")
        }
        #expect(closed.count == 0)
        #expect(!palette.handleKey(press(9, "v", held: true)) && !palette.handleKey(press(125, "", [], held: true)), "the rest is the field's")
    }

    /// Opened over ⌘K, which keeps the keys: ⌘W saved a video nobody could see, and Return played it.
    @Test func underTheShortcutsNoKeyActsOnTheRow() async {
        var covered = true, palette = palette
        palette.isCovered = { covered }
        for (code, characters) in [(13, "w"), (37, "l"), (36, "\r")] as [(UInt16, String)] { #expect(!palette.handleKey(press(code, characters))) }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: palette)
        defer { window.close() }
        await until({ window.contentView?.layoutSubtreeIfNeeded(); return window.firstResponder is NSTextView }, "the field has the keys")
        window.sendEvent(PageKeysTests.press(36, "\r", in: window))
        #expect(closed.count == 0)
        covered = false
        window.sendEvent(PageKeysTests.press(36, "\r", in: window))
        #expect(closed.count == 1)
    }

    /// A title corrected, or a video replaced, in the middle of a list as long as before: its new name wasn't found until the list grew.
    @Test func aVideoChangedInPlaceIsFoundByItsNewTitle() {
        func video(_ n: Int, _ title: String) -> FeedVideo { FeedVideo(id: "video00000\(n)", title: title, channelID: "", channelTitle: "Someone", duration: nil, timestamp: nil) }
        let finder = PaletteFinder(), first = video(1, "First"), last = video(3, "Last")
        func found(_ middle: String) -> [String] {
            finder.find(in: contents(videos: [first, video(2, middle), last]), for: "zebra", scope: nil).map(\.title)
        }
        #expect(found("Quiet") == ["Search YouTube for “zebra”"])
        #expect(found("Zebra") == ["Zebra", "Search YouTube for “zebra”"])
    }

    /// Return can come before what was just typed is drawn.
    @Test func aKeyActsOnWhatsTypedNow() {
        let finder = PaletteFinder(), contents = contents(channels: ["Hank Green", "Green Tea"])
        _ = finder.find(in: contents, for: "green tea", scope: .channels)
        #expect(finder.results(in: contents, for: "hank", scope: .channels).first?.title == "Hank Green")
    }

    @Test func eachHeadingIsSaidOnce() {
        let sections = items("", in: contents(channels: ["A"])).map(\.section)
        #expect(sections == sections.reduce(into: []) { if !$0.contains($1) || $0.last == $1 { $0.append($1) } })
    }
}
