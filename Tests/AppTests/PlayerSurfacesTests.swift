import Testing
@testable import TestSupport
@testable import FeatherTube

/// Where the picture is and what that asks of the layers, with no player and no window.
@MainActor @Suite struct PlayerSurfacesTests {
    let surfaces = PlayerSurfaces(), page: FakePage, player = Player()

    /// What the player would say, and what it's told.
    final class Player { var listening = false, still = false, told: [String] = [] }

    init() {
        page = FakePage(surfaces)
        surfaces.restsAfter = .milliseconds(40)
        surfaces.listening = { [player] in player.listening }
        surfaces.pictureIsStill = { [player] in player.still }
        surfaces.goesElsewhere = { [player] in player.told.append("elsewhere") }
        surfaces.settled = { [player] in player.told.append("settled") }
    }
    func settle() async { try? await Task.sleep(for: .milliseconds(120)) }

    /// Every combination: hidden or listening nothing is decoded, unless a window of its own shows the picture and can be seen.
    @Test func whenALayerIsNeeded() {
        for bits in 0..<64 {
            func bit(_ n: Int) -> Bool { bits >> n & 1 == 1 }
            let visible = bit(0), listening = bit(1), floating = bit(2), tucked = bit(3), fullScreen = bit(4), covered = bit(5)
            player.listening = listening
            surfaces.windowChanged(visible: visible)
            surfaces.floatingOpen = floating; surfaces.floatingRests = tucked; surfaces.fullScreen = fullScreen
            surfaces.fullScreenChanged(visible: !covered)
            let needed = floating ? !tucked : fullScreen ? !covered : visible && !listening
            #expect(surfaces.pictureNeeded == needed, "\(bits)")
            #expect(surfaces.pageLayer == (needed && !floating ? .live : .off), "\(bits): the Floating Player has the one layer")
            #expect(page.layers.last == surfaces.pageLayer, "\(bits): the page followed")
        }
    }

    /// Covered by another app it lets go; leaving it, or full screen again, starts from seen.
    @Test func fullScreenLetsGoWhileCovered() {
        surfaces.fullScreen = true
        #expect(surfaces.pictureNeeded && !surfaces.fullScreenCovered, "it opens covered, and its picture has to be there")
        surfaces.fullScreenChanged(visible: false)
        #expect(!surfaces.pictureNeeded && page.layers.last == .off && player.told.last == "settled")
        surfaces.fullScreenChanged(visible: true)
        #expect(surfaces.pictureNeeded && page.layers.last == .live)
        surfaces.fullScreenChanged(visible: false)
        surfaces.fullScreen = false
        #expect(surfaces.pictureNeeded && !surfaces.fullScreenCovered && page.layers.last == .live, "back on the page")
        surfaces.fullScreenChanged(visible: false)
        #expect(!surfaces.fullScreenCovered, "a last word from a window that's going")
    }

    @Test func theMiniPictureLetsGoWithTheWindow() {
        #expect(surfaces.miniLayerNeeded(shown: true, moves: true))
        #expect(!surfaces.miniLayerNeeded(shown: false, moves: true) && !surfaces.miniLayerNeeded(shown: true, moves: false))
        surfaces.windowChanged(visible: false)
        #expect(!surfaces.miniLayerNeeded(shown: true, moves: true))
        surfaces.windowChanged(visible: true); player.listening = true
        #expect(!surfaces.miniLayerNeeded(shown: true, moves: true), "sound alone")
    }

    @Test func aStillPictureRestsAndWakes() async {
        surfaces.restLater(pictureIsStill: false)
        await settle()
        #expect(!surfaces.pictureRests && page.layers.isEmpty)
        player.still = true
        surfaces.restLater(pictureIsStill: true)
        #expect(!surfaces.pictureRests, "not at once")
        await until({ surfaces.pictureRests })
        #expect(surfaces.pageLayer == .resting && page.layers == [.resting])
        surfaces.stir()
        #expect(!surfaces.pictureRests && page.layers == [.resting, .live], "touched")
        await until({ surfaces.pictureRests })
        player.still = false
        surfaces.restLater(pictureIsStill: false)
        #expect(!surfaces.pictureRests && page.layers.last == .live, "playing")
        await settle()
        #expect(!surfaces.pictureRests)
    }

    @Test func aTouchStartsTheWaitOver() async {
        surfaces.restsAfter = .milliseconds(400)
        player.still = true
        let start = ContinuousClock.now
        surfaces.stir()
        try? await Task.sleep(for: .milliseconds(200))
        surfaces.stir()
        await until({ surfaces.pictureRests })
        #expect(ContinuousClock.now - start >= .milliseconds(600))
    }

    @Test func aPictureInItsOwnWindowNeverRests() async {
        player.still = true
        for own in [\PlayerSurfaces.fullScreen, \.floatingOpen] {
            surfaces.stir()
            await until({ surfaces.pictureRests })
            surfaces[keyPath: own] = true
            #expect(!surfaces.pictureRests)
            await settle()
            #expect(!surfaces.pictureRests)
            surfaces[keyPath: own] = false
        }
    }

    /// The preview playing over the page hands its place on before the page's layer lets go.
    @Test func anotherWindowTakesThePictureBeforeAnythingElse() {
        surfaces.floatingOpen = true
        #expect(player.told == ["elsewhere", "settled"] && surfaces.elsewhere)
        surfaces.floatingOpen = false
        #expect(player.told == ["elsewhere", "settled", "settled"])
        surfaces.fullScreen = true
        #expect(player.told.suffix(2) == ["elsewhere", "settled"])
        surfaces.windowChanged(visible: true)
        #expect(player.told.count == 5, "it was visible")
    }

    @Test func whatLeavingThePageDoes() {
        surfaces.pageShows = true
        #expect(surfaces.watchedOnPage && !surfaces.leavingPauses(continuesWhenLeaving: false))
        surfaces.pageShows = false
        #expect(surfaces.leavingPauses(continuesWhenLeaving: false) && !surfaces.leavingPauses(continuesWhenLeaving: true))
        surfaces.floatingOpen = true
        #expect(!surfaces.leavingPauses(continuesWhenLeaving: false))
        surfaces.pageShows = true
        #expect(!surfaces.watchedOnPage, "it's watched in the Floating Player")
        surfaces.pageShows = false; surfaces.floatingOpen = false; surfaces.fullScreen = true
        #expect(!surfaces.leavingPauses(continuesWhenLeaving: false))
        surfaces.fullScreen = false; player.listening = true
        #expect(!surfaces.leavingPauses(continuesWhenLeaving: false), "sound alone is for browsing")
    }

    @Test func fullScreenIsLeftOnce() {
        surfaces.leaveFullScreen()
        #expect(page.toggles == 0)
        surfaces.fullScreen = true
        surfaces.leaveFullScreen()
        #expect(page.toggles == 1 && !surfaces.fullScreen)
    }

    /// SwiftUI makes the new view before it takes the old one down.
    @Test func aViewThatGoesDoesntTakeTheNewOneWithIt() {
        let next = FakePage(surfaces)
        surfaces.remove(page)
        #expect(surfaces.host === next)
        surfaces.remove(next)
        #expect(surfaces.host == nil)
    }
}
