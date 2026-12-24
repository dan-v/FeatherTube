import AppKit
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// Each player keeps its settings where it was told to, and answers its own window's keys.
@MainActor @Suite struct PlayerSettingsTests {
    @Test func theyAreKeptWhereThePlayerWasTold() {
        let preferences = FakePreferences(), model = PlayerModel.quiet(preferences: preferences)
        #expect(model.maxHeight == 1080 && model.volume == 1 && model.playbackRate == 1 && model.continuesQueue && !model.sponsorBlockEnabled && model.skipCategories == ["sponsor"])
        model.maxHeight = 720; model.volume = 0.5; model.playbackRate = 1.5; model.continuesQueue = false
        model.sponsorBlockEnabled = true; model.skipCategories = ["intro", "sponsor"]
        let again = PlayerModel.quiet(preferences: preferences)
        #expect(again.maxHeight == 720 && again.volume == 0.5 && again.playbackRate == 1.5 && !again.continuesQueue && again.sponsorBlockEnabled && again.skipCategories == ["intro", "sponsor"])
        #expect(again.player.volume == 0.5 && again.player.defaultRate == 1.5)
        #expect(PlayerModel.quiet().maxHeight == 1080, "another's are its own")
    }

    /// Settings' Restore writes the preferences with the player open. It kept its own, and one more category chosen saved the old
    /// set over the restored one.
    @Test func aRestoreReachesAnOpenPlayer() {
        let preferences = FakePreferences(), model = PlayerModel.quiet(preferences: preferences)
        model.openFile(TestMedia.minute, as: .sample(1, duration: 60))   // a file, so SponsorBlock isn't asked
        for (key, value) in ["maxHeight": 1440, "volume": 0.5, "sponsorBlockEnabled": true, "skipCategories": ["intro", "outro"],
                             "continuesQueue": false, "playbackRate": 1.5, "channelRates": ["UCother": 2.0]] as [String: Any] {
            preferences.set(value, forKey: key)
        }
        model.reloadPreferences()
        #expect(model.maxHeight == 1440 && model.volume == 0.5 && model.sponsorBlockEnabled && model.skipCategories == ["intro", "outro"])
        #expect(!model.continuesQueue && model.playbackRate == 1.5 && model.player.defaultRate == 1.5 && model.channelRate(for: "UCother") == 2)
        #expect(model.muted, "a volume restored isn't one raised")
        model.skipCategories.insert("sponsor"); model.setChannelRate(1.25, for: "UCthird")
        #expect(preferences.stringArray(forKey: "skipCategories") == ["intro", "outro", "sponsor"])
        #expect((preferences.dictionary(forKey: "channelRates") ?? [:]).keys.sorted() == ["UCother", "UCthird"])
        model.stop()
    }

    @Test func aVolumeOutOfRangeIsBroughtIn() {
        let preferences = FakePreferences()
        preferences.set(3.0, forKey: "volume")
        #expect(PlayerModel.quiet(preferences: preferences).volume == 1)
    }

    /// The closures were the keyboard's own, so the last window made answered for them all.
    @Test func theKeysAskTheirOwnApp() async throws {
        let one = AppModel.quiet(playback: await .paused()), two = AppModel.quiet(playback: await .paused())
        let help = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0, windowNumber: 0, context: nil,
                                                 characters: "?", charactersIgnoringModifiers: "?", isARepeat: false, keyCode: 44))
        #expect(PlayerKeyboard.handle(help, model: one.playback))
        #expect(one.showingShortcuts && !two.showingShortcuts)
        #expect(!PlayerKeyboard.handle(help, model: one.playback), "the cheat sheet has the keys")
        #expect(PlayerKeyboard.handle(help, model: two.playback) && two.showingShortcuts)
        one.playback.stop(); two.playback.stop()
    }

    /// U and / do on the watch page what they do on a grid; full screen covers what they open.
    @Test func upNextAndSearchAnswerTheirLettersWhileWatching() async throws {
        let app = AppModel.quiet(playback: await .paused())
        var searched = 0
        app.playback.focusSearch = { searched += 1 }
        #expect(PlayerKeyboard.handle(PageKeysTests.press(32, "u"), model: app.playback) && app.showingQueue)
        #expect(PlayerKeyboard.handle(PageKeysTests.press(44, "/"), model: app.playback) && searched == 1)
        app.playback.surfaces.fullScreen = true
        #expect(!PlayerKeyboard.handle(PageKeysTests.press(32, "u"), model: app.playback) && app.showingQueue)
        #expect(!PlayerKeyboard.handle(PageKeysTests.press(44, "/"), model: app.playback) && searched == 1)
        app.playback.stop()
    }

    /// Held, Page Down scrolled one page and Tab moved one control: the player took every repeat of any key, its own or not.
    @Test func aHeldKeyThatIsntTheVideosGoesOnToThePage() async {
        let model = await PlayerModel.paused()
        for (code, key) in [(121, "\u{F72D}"), (116, "\u{F72C}"), (48, "\t")] as [(UInt16, String)] {
            #expect(!PlayerKeyboard.handle(PageKeysTests.press(code, key, held: true), model: model), "\(code)")
        }
        #expect(PlayerKeyboard.handle(PageKeysTests.press(49, " ", held: true), model: model) && !model.wantsToPlay, "Space held is the video's, and done once")
        let volume = model.volume
        #expect(PlayerKeyboard.handle(PageKeysTests.press(125, held: true), model: model) && model.volume < volume, "the volume goes on down")
        model.stop()
    }

    /// Full screen with sound alone has nothing to show.
    @Test func fullScreenAndTheFloatingPlayerNeedAPicture() async {
        let model = PlayerModel.quiet { _ in .minute() }, page = FakePage(model.surfaces), controls = PlayerControls(model: model)
        model.setAudioOnly(true)
        model.openVideo(.sample(1))
        await until({ model.audioOnlyInstalled })
        #expect(!controls.perform(.fullScreen) && !controls.perform(.floatingPlayer) && page.toggles == 0)
        #expect(!controls.fullScreen.enabled && !controls.floatingPlayer.enabled)
        model.setAudioOnly(false)
        await until({ !model.audioOnlyInstalled })
        #expect(controls.perform(.fullScreen) && page.toggles == 1)
        model.stop()
    }
}
