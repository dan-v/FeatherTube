import Foundation
import Testing
import TubeCore

@Suite struct KeyboardFirstTests {
    @Test func keyboardFirst() {
        func key(_ characters: String?, code: UInt16 = 0, shift: Bool = false, command: Bool = false) -> GridKey? {
            GridKey.action(keyCode: code, characters: characters, shift: shift, commandLike: command)
        }
        // Movement: arrows and h j k l agree.
        #expect(key(nil, code: GridKey.Code.left) == .move(.left) && key("h") == .move(.left))
        #expect(key(nil, code: GridKey.Code.down) == .move(.down) && key("j") == .move(.down))
        #expect(key(nil, code: GridKey.Code.up) == .move(.up) && key("k") == .move(.up))
        #expect(key(nil, code: GridKey.Code.right) == .move(.right) && key("l") == .move(.right))
        #expect(key("J", shift: true) == .move(.down), "caps lock or shift doesn't change a movement key")
        // Actions.
        #expect(key("\r", code: GridKey.Code.returnKey) == .play && key(nil, code: GridKey.Code.enter) == .play && key("o") == .play)
        #expect(key("q") == .queue && key("Q", shift: true) == .playNext, "⇧Q plays next")
        #expect(key("w") == .watchLater && key("e") == .watched)
        #expect(key("x") == .dismiss && key("d") == .dismiss, "X is Dismiss; D still works")
        #expect(key("c") == .openChannel && key("y") == .copyLink && key("u") == .toggleUpNext)
        #expect(key("m") == .menu, "M opens the selected card's menu")
        #expect(key("/") == .search && key("?", shift: true) == .shortcuts && key("/", shift: true) == .search, "? on any layout; / searches even where it needs Shift")
        #expect(key(nil, code: GridKey.Code.escape) == .clearSelection)
        // What the grid leaves alone.
        #expect(key("q", command: true) == nil && key(nil, code: GridKey.Code.left, command: true) == nil, "menu shortcuts are never the grid's")
        #expect(key("z") == nil && key("") == nil && key(nil) == nil && key("ab") == nil && key(" ") == nil)

        // The catalog documents every grid action, and no key means two things in one group.
        let everyKey: [GridKey] = [.move(.up), .play, .queue, .playNext, .watchLater, .watched, .dismiss, .openChannel, .copyLink, .menu,
                                   .toggleUpNext, .search, .shortcuts, .clearSelection]
        for action in everyKey { #expect(ShortcutCatalog.keys(ShortcutCatalog.id(for: action)) != nil, "\(action) is in the cheat sheet") }
        var ids = Set<String>()
        for group in ShortcutCatalog.groups {
            #expect(!group.entries.isEmpty)
            var keys = Set<String>()
            for entry in group.entries {
                #expect(ids.insert(entry.id).inserted, "\(entry.id) is listed once")
                #expect(keys.insert(entry.keys).inserted, "\(entry.keys) means one thing in \(group.title)")
            }
        }
        #expect(ShortcutCatalog.keys("dismiss") == "X" && ShortcutCatalog.keys("upNext") == "U  or  ⌘U" && ShortcutCatalog.keys("nope") == nil)

        // Card bars.
        #expect(WatchProgress.fraction(seconds: nil, duration: nil, watched: true) == 1, "watched fills the bar, length or not")
        #expect(WatchProgress.fraction(seconds: 300, duration: 600, watched: false) == 0.5)
        #expect(WatchProgress.fraction(seconds: 301.2, duration: 600, watched: false) == 0.5, "quantised to 1 %, so small moves don't redraw")
        #expect(WatchProgress.fraction(seconds: 6, duration: 3_600, watched: false) == WatchProgress.minimumFraction, "a short watch still shows")
        #expect(WatchProgress.fraction(seconds: 900, duration: 600, watched: false) == 1, "never past the end")
        #expect(WatchProgress.fraction(seconds: 30, duration: nil, watched: false) == nil && WatchProgress.fraction(seconds: 0, duration: 60, watched: false) == nil
                     && WatchProgress.fraction(seconds: 30, duration: .infinity, watched: false) == nil && WatchProgress.fraction(seconds: .nan, duration: 60, watched: false) == nil)

        // The preview's scrub band.
        #expect(PreviewScrub.fraction(x: 140, y: 150, width: 280, height: 158) == 0.5)
        #expect(PreviewScrub.fraction(x: 140, y: 100, width: 280, height: 158) == nil, "above the band, the pointer just rests")
        #expect(PreviewScrub.fraction(x: -5, y: 158, width: 280, height: 158) == 0 && PreviewScrub.fraction(x: 300, y: 140, width: 280, height: 158) == 1, "clamped to the picture")
        #expect(PreviewScrub.fraction(x: 10, y: 159, width: 280, height: 158) == nil && PreviewScrub.fraction(x: 10, y: 10, width: 0, height: 0) == nil)
        #expect(PreviewScrub.seconds(0.5, duration: 600) == 300 && PreviewScrub.seconds(1, duration: 600) == 599, "a second short of the end")
        #expect(PreviewScrub.seconds(0.5, duration: .nan) == nil && PreviewScrub.seconds(0.5, duration: 0.5) == nil)

        // A saved frame's name: the title made safe, and the moment.
        #expect(FrameFile.name(title: "Why A/B: tests?", seconds: 754.6) == "Why A B tests at 12m34s")
        #expect(FrameFile.name(title: "..hidden", seconds: 3723) == "hidden at 1h02m03s" && FrameFile.name(title: " ", seconds: .nan) == "Frame at 0m00s")
        #expect(FrameFile.name(title: String(repeating: "x", count: 300), seconds: 5).count == 120 + " at 0m05s".count)

        // Keys act on the card that shows it: the ring while the keyboard drives, else the one under the pointer; never a remembered one.
        #expect(GridKey.target(selection: "a", active: true, hovered: "b") == "a")
        #expect(GridKey.target(selection: "a", active: false, hovered: "b") == "b")
        #expect(GridKey.target(selection: "a", active: false, hovered: nil) == nil)

        // Latest's line.

        // A dismissed card (or one taken out of Up Next) hands the selection to the card that takes its place.
        let cards = ["1", "2", "3"]
        #expect(GridFocus.selection(after: "2", in: cards, current: "2") == "3")
        #expect(GridFocus.selection(after: "3", in: cards, current: "3") == "2", "the last card hands back to the one before")
        #expect(GridFocus.selection(after: "1", in: ["1"], current: "1") == nil, "an emptied list selects nothing")
        #expect(GridFocus.selection(after: "1", in: cards, current: nil) == "2", "acting from the pointer with nothing selected selects the next")
        #expect(GridFocus.selection(after: "1", in: cards, current: "3") == "3", "a selection elsewhere stays")
        #expect(GridFocus.selection(after: "9", in: cards, current: "2") == "2", "a card that isn't shown changes nothing")
    }
}
