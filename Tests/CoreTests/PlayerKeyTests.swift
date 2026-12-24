import Testing
import TubeCore

/// What each key means to the video, and what goes on to the page.
@Suite struct PlayerKeyTests {
    typealias Code = GridKey.Code
    func key(_ characters: String?, code: UInt16 = 0, shift: Bool = false, option: Bool = false, command: Bool = false) -> PlayerKey? {
        PlayerKey.action(keyCode: code, characters: characters, shift: shift, option: option, commandLike: command)
    }

    @Test func eachKeyMeansOneThing() {
        let keys: [(PlayerKey?, PlayerKey)] = [
            (key(" ", code: Code.space), .playPause), (key("k"), .playPause),
            (key(nil, code: Code.left), .skip(-5)), (key(nil, code: Code.right), .skip(5)), (key("j"), .skip(-10)), (key("l"), .skip(10)),
            (key(nil, code: Code.up), .volume(up: true)), (key(nil, code: Code.down), .volume(up: false)),
            (key(nil, code: Code.left, option: true), .chapter(forward: false)), (key(nil, code: Code.right, option: true), .chapter(forward: true)),
            (key(nil, code: Code.home), .start), (key(nil, code: Code.end), .end), (key("\u{1B}", code: Code.escape), .leave),
            (key("J", shift: true), .rewindWithCaptions), (key("N", shift: true), .next),
            (key("m"), .mute), (key("c"), .captions), (key("f"), .fullScreen), (key("i"), .floatingPlayer), (key("a"), .audioOnly),
            (key("r"), .loop), (key("h"), .highlight), (key(">", shift: true), .speed(1)), (key("<", shift: true), .speed(-1)),
            (key("."), .frame(1)), (key(","), .frame(-1)), (key("0"), .tenth(0)), (key("7"), .tenth(7)),
            (key("?", shift: true), .shortcuts), (key("u"), .upNext), (key("/"), .search), (key("/", shift: true), .search),
        ]
        for (found, expected) in keys { #expect(found == expected) }
        #expect(key("K", shift: true) == .playPause && key("L", shift: true) == .skip(10), "Caps Lock changes nothing")
    }

    /// Scrolling, moving the focus and menus are the page's and the system's.
    @Test func theRestGoesOn() {
        #expect(key("\u{F72D}", code: Code.pageDown) == nil && key("\u{F72C}", code: Code.pageUp) == nil && key("\t", code: Code.tab) == nil)
        #expect(key("k", command: true) == nil && key(nil, code: Code.left, command: true) == nil && key("k", option: true) == nil)
        #expect(key("n") == nil && key("z") == nil && key("") == nil && key(nil) == nil && key("ab") == nil && key("½") == nil && key("٣") == nil)
    }

    /// Held, Space would flip between play and pause, F in and out of full screen.
    @Test func onlySkipsTheVolumeAndFramesRepeat() {
        for held in [PlayerKey.skip(-5), .skip(10), .volume(up: true), .volume(up: false), .frame(1), .frame(-1)] { #expect(held.repeats, "\(held)") }
        for once in [PlayerKey.playPause, .fullScreen, .floatingPlayer, .mute, .next, .chapter(forward: true), .tenth(3), .speed(1), .leave] { #expect(!once.repeats, "\(once)") }
    }

    @Test func fullScreenCoversWhatOpensInTheWindow() {
        #expect(PlayerKey.shortcuts.opensInWindow && PlayerKey.upNext.opensInWindow && PlayerKey.search.opensInWindow)
        #expect(!PlayerKey.fullScreen.opensInWindow && !PlayerKey.leave.opensInWindow && !PlayerKey.captions.opensInWindow)
    }
}
