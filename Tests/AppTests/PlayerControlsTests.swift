import AppKit
import AVFoundation
import Observation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

extension PlayerModel {
    /// Paused on the minute of silence, at `start`.
    static func paused(at start: Double = 30) async -> PlayerModel {
        let model = PlayerModel.quiet()
        model.openFile(TestMedia.minute, as: .sample(1, duration: 60), startAt: start)
        await until({ model.player.currentItem?.status == .readyToPlay && model.seekTarget == nil && model.player.currentItem?.duration.seconds == 60 }, "the file is ready")
        if model.wantsToPlay { model.togglePlayback() }
        return model
    }
}

/// What the buttons, keys and menus say and do, the same on every surface: the watch page, full screen, the mini picture and the
/// Floating Player.
@MainActor @Suite struct PlayerControlsTests {
    /// A new control has to choose its surfaces here too.
    @Test func whichControlsEachSurfaceOffers() {
        let window: Set<ControlID> = [.playPause, .back10, .forward10, .mute, .captions, .speed, .quality, .audioLanguage, .floatingPlayer, .fullScreen]
        let expected: [VideoSurface: Set<ControlID>] = [
            .stage: window, .fullScreen: window,
            .mini: [.playPause, .back10, .forward10, .next, .close, .returnToPlayer],
            .floating: [.playPause, .back10, .forward10, .next, .mute, .captions, .speed, .close, .returnToPlayer],
        ]
        for surface in VideoSurface.allCases { #expect(PlayerControls.offered(on: surface) == expected[surface], "\(surface)") }
        #expect(Set(expected.values.joined()) == Set(ControlID.allCases))
    }

    @Test func whatThePlayDiscSays() {
        let model = PlayerModel.quiet(), keys = "Play / Pause (Space or K)"
        let discs: [(VideoSurface, PlayState, symbol: String, label: String, help: String)] = [
            (.stage, .playing, "pause.fill", "Pause", keys), (.stage, .paused, "play.fill", "Play", keys),
            (.stage, .failed(retryable: true), "arrow.clockwise", "Try again", "Try again"),
            (.fullScreen, .playing, "pause.fill", "Pause", keys), (.fullScreen, .paused, "play.fill", "Play", keys),
            (.floating, .playing, "pause.fill", "Pause", "Pause"), (.floating, .paused, "play.fill", "Play", "Play"),
            (.mini, .playing, "pause.fill", "Pause", "Pause"), (.mini, .paused, "play.fill", "Play", "Play"),
            (.mini, .opening, "", "Play", "Play"), (.mini, .ended, "arrow.counterclockwise", "Replay", "Replay"),
            // The mini picture shows the cause and goes to the watch page, where the failure is explained.
            (.mini, .failed(retryable: false), "exclamationmark.triangle", "Play", "Play"),
        ]
        for (surface, state, symbol, label, help) in discs {
            let disc = PlayerControls(model: model, surface: surface).playPause(in: state)
            #expect(disc.symbol == symbol && disc.label == label && disc.help == help && disc.busy == (state == .opening), "\(surface) \(state)")
        }
    }

    @Test func tenSecondsBackAndForwardNeedAVideoToMoveIn() async {
        let model = await PlayerModel.paused()
        for surface in VideoSurface.allCases {
            let controls = PlayerControls(model: model, surface: surface)
            #expect(controls.back.enabled && controls.forward.enabled && controls.state == .paused, "\(surface)")
        }
        let stage = PlayerControls(model: model, surface: .stage)
        #expect(stage.back.symbol == "gobackward.10" && stage.back.help == "Back 10 seconds (J)")
        #expect(stage.forward.id == .forward10 && stage.forward.help == "Forward 10 seconds (L)")
        model.stop()
        let answer = Answer<FeatherTube.Stream>(), opening = PlayerModel.quiet { _ in try await answer() }
        opening.openVideo(.sample(1))
        for surface in VideoSurface.allCases {
            let controls = PlayerControls(model: opening, surface: surface)
            #expect(!controls.back.enabled && !controls.forward.enabled, "still opening, on \(surface)")
        }
        await until({ answer.isWaiting }); answer.fail()
        opening.stop()
    }

    @Test func muteShowsTheVolumeOnEverySurface() async {
        let model = PlayerModel.quiet()
        for surface in [VideoSurface.stage, .fullScreen, .floating] {
            let muted = model.muted
            #expect(!model.volumeShows, "a view that comes later doesn't show it for a change it wasn't there for")
            PlayerControls(model: model, surface: surface).mute.perform()
            #expect(model.muted != muted && model.volumeShows, "\(surface)")
            await until({ !model.volumeShows })
        }
        model.muted = true
        let sound = PlayerControls(model: model, surface: .floating)
        #expect(sound.mute.symbol == model.speakerSymbol && sound.mute.label == "Unmute")
        #expect(sound.speed.value == SpeedMenu.label(model.playbackRate))
    }

    /// A tooltip names a key only where the surface takes it.
    @Test func theTooltipsNameTheKeysThatWork() {
        let model = PlayerModel.quiet(), stage = PlayerControls(model: model), floating = PlayerControls(model: model, surface: .floating)
        #expect(stage.mute.help == "Unmute (M)" && stage.speed.help == "Playback speed (Shift-< / Shift->)")
        #expect(stage.floatingPlayer.help == "Open Floating Player (I)" && stage.fullScreen.help == "Full screen (F)")
        #expect(floating.mute.help == "Unmute" && floating.speed.help == "Playback speed" && floating.back.help == "Back 10 seconds")
        #expect(floating.closing.label == "Close Floating Player" && PlayerControls(model: model, surface: .mini).closing.help == "Close video (⌘.)")
    }

    /// The disc, ⇧N, the menus and the media key all ask the app, once each.
    @Test func thereIsOneWayToTheNextVideo() {
        let library = PlaybackLibrary.empty(), model = PlayerModel.quiet(library: library)
        var asked = 0
        model.playNextInQueue = { asked += 1; return true }
        #expect(PlayerControls(model: model, surface: .mini).forward.id == .forward10, "nothing queued")
        library.enqueue(.sample(2))
        let mini = PlayerControls(model: model, surface: .mini).forward
        #expect(mini.id == .next && mini.symbol == "forward.end.fill" && mini.help == "Next: Video 2")
        mini.perform()
        #expect(asked == 1)
        #expect(PlayerControls(model: model).perform(.next) && asked == 2)
        #expect(PlayerControls(model: model, surface: .stage).forward.id == .forward10)
        let floating = PlayerControls(model: model, surface: .floating).forward
        #expect(floating.id == .next && floating.label == "Next video")
        floating.perform()
        #expect(asked == 3)
        model.playNextInQueue = nil
        #expect(!PlayerControls(model: model).perform(.next))
        withExtendedLifetime(library) {}
    }

    /// No button, key, hot key or menu item tries again what trying again can't help: they all go through `togglePlayback`.
    @Test func aRemovedVideoIsNotTriedAgain() async throws {
        let model = await PlayerModel.paused()
        func fail(_ message: String) async throws -> AVPlayerItem {
            let item = try #require(model.player.currentItem)
            NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, userInfo: [
                AVPlayerItemFailedToPlayToEndTimeErrorKey: NSError(domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: message])])
            await until({ model.phase == .failed && model.playbackFailure == FailureMessage.summary(message) })
            return item
        }
        let removed = try await fail("This video has been removed by the uploader"), address = model.currentURL
        #expect(FailureMessage.Kind(message: model.playbackFailure ?? "") == .removed && !model.failureRetryable)
        model.togglePlayback()
        for surface in VideoSurface.allCases { #expect(!PlayerControls(model: model, surface: surface).perform(.playPause), "\(surface)") }
        try await Task.sleep(for: .milliseconds(20))
        #expect(model.phase == .failed && model.player.currentItem === removed && model.currentURL == address)
        let odd = try await fail("Something odd happened")
        #expect(model.failureRetryable)
        model.togglePlayback()
        await until({ model.player.currentItem !== odd && model.playbackFailure == nil && model.player.currentItem?.status == .readyToPlay })
        model.stop()
    }

    /// One rule wherever the picture is: play or pause, said where there's a mark for it, and a double click that leaves it as it was.
    @Test func aClickOnThePicture() async throws {
        let model = await PlayerModel.paused()
        for surface in [VideoSurface.stage, .fullScreen, .floating] {
            let controls = PlayerControls(model: model, surface: surface), marked = model.bezel
            var doubled = 0
            controls.clickPicture(1) { doubled += 1 }
            #expect(model.wantsToPlay && (model.bezel != marked) == surface.marksPicture, "\(surface)")
            let mark = model.bezel
            controls.clickPicture(2) { doubled += 1 }
            #expect(!model.wantsToPlay && doubled == 1 && model.bezel == mark, "\(surface): paused again, and said nothing of it")
        }
        let item = try #require(model.player.currentItem), marked = model.bezel
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, userInfo: [
            AVPlayerItemFailedToPlayToEndTimeErrorKey: NSError(domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Something odd happened"])])
        await until({ model.playbackFailure != nil })
        for surface in [VideoSurface.stage, .fullScreen, .floating] {
            var doubled = 0
            let controls = PlayerControls(model: model, surface: surface)
            controls.clickPicture(1) { doubled += 1 }; controls.clickPicture(2) { doubled += 1 }
            #expect(model.playbackFailure != nil && model.player.currentItem === item && model.bezel == marked && doubled == 1, "\(surface): its own buttons are the way on")
        }
        model.stop()
    }

    @Test func comingBackToAVideoThatIsStillOpeningPlaysIt() async {
        let answer = Answer<FeatherTube.Stream>(), model = PlayerModel.quiet { _ in try await answer() }
        model.openVideo(.sample(1))
        #expect(model.loading && model.player.currentItem == nil && model.wantsToPlay)
        model.showingPlayer = false
        #expect(!model.wantsToPlay)
        model.showingPlayer = true
        #expect(model.wantsToPlay)
        await until({ answer.isWaiting }); answer.fail()
        model.stop()
    }

    /// AVFoundation can say a file ended or failed after another has replaced it.
    @Test func whatAReplacedVideoSaysIsIgnored() async throws {
        let queue = PlaybackLibrary.empty(), model = PlayerModel.quiet(library: queue)
        queue.enqueue(.sample(2))
        model.continuesQueue = true
        let other = TestMedia.folder.appending(path: "another-\(UUID()).caf")
        try FileManager.default.copyItem(at: TestMedia.minute, to: other)
        model.openFile(TestMedia.minute)
        await until({ model.player.currentItem?.status == .readyToPlay })
        let replaced = try #require(model.player.currentItem)
        // Paused just short of its end, so that its end, if it got through, would count and move the queue on.
        model.togglePlayback()
        model.seek(to: 59.7)
        await until({ model.seekTarget == nil && replaced.currentTime().seconds > 59.5 })
        model.openFile(other)
        await until({ model.player.currentItem !== replaced && model.player.currentItem?.status == .readyToPlay })
        #expect(model.wantsToPlay)
        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: replaced)
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: replaced,
                                        userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: URLError(.networkConnectionLost)])
        try await Task.sleep(for: .milliseconds(50))   // past the observers' hop to the main actor
        #expect(model.phase != .ended && model.phase != .failed && model.playbackFailure == nil && model.error == nil)
        #expect(model.currentURL == other && !model.loading && queue.queue == [.sample(2)])
        model.stop()
    }
}
