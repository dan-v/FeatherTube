import AppKit
import Observation
import SwiftUI
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// The chrome over the Floating Player and the mini picture, in windows that are never shown.
@MainActor @Suite struct FloatingPlayerTests {
    static func window(_ width: CGFloat, _ height: CGFloat) -> NSWindow {
        let window = NSPanel(contentRect: NSRect(x: 100, y: 100, width: width, height: height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }
    static func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, in window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    /// The Floating Player over the minute of silence, 8 pt to the second, with the pointer on it.
    @MainActor final class Floating {
        let model: PlayerModel, player: FloatingPlayer, stage: FloatingStageView
        let window = FloatingPlayerTests.window(480, 270)
        init() async {
            model = await .paused()
            player = FloatingPlayer(model: model, showMain: {})
            stage = FloatingStageView(player: model.player, owner: player)
            window.contentView = stage
            stage.setHovered(true)
            await until({ player.clock.duration == 60 }, "the clock knows the length")
        }
        func press(_ x: CGFloat, _ y: CGFloat) { stage.mouseDown(with: mouse(.leftMouseDown, x, y, in: window)) }
        func drag(_ x: CGFloat, _ y: CGFloat) { stage.mouseDragged(with: mouse(.leftMouseDragged, x, y, in: window)) }
        func release(_ x: CGFloat, _ y: CGFloat) { stage.mouseUp(with: mouse(.leftMouseUp, x, y, in: window)) }
        func close() { stage.setHovered(false); window.contentView = nil; model.stop() }
    }

    /// From the window's very bottom edge, where a press could have been a resize.
    @Test func theProgressLineSeeks() async {
        let floating = await Floating(), frame = floating.window.frame
        for (y, x) in [(0.5, 120), (2, 240), (5, 360), (11, 60), (23, 300)] as [(CGFloat, CGFloat)] {
            floating.press(x - 20, y); floating.drag(x, y)
            #expect(floating.stage.scrubSession.dragging)
            floating.release(x, y)
            #expect(!floating.stage.scrubSession.dragging && floating.window.frame == frame, "\(y) pt up")
            #expect(abs(floating.player.clock.position - Double(x) / 8) < 0.1, "the line waits where it was let go")
            await until({ abs(floating.model.seconds - Double(x) / 8) < 0.3 })
        }
        await until({ floating.model.seekTarget == nil })
        floating.player.clock.refresh()
        let here = CGFloat(floating.player.clock.position * 8)
        floating.press(here, 2); floating.release(here, 2)
        #expect(floating.model.seekTarget == nil && floating.stage.scrubSession.pending == nil, "a click where it is already doesn't seek")
        floating.close()
    }

    /// Another video, or the line going away: a seek still on its way no longer holds it.
    @Test func aScrubThatIsResetLetsGoOfTheLine() async {
        let model = await PlayerModel.paused(), scrub = ScrubSession(model: model)
        var landed = 0
        scrub.move(to: 10)
        #expect(scrub.dragging && scrub.override == 10)
        scrub.end(at: 10, from: 30) { landed += 1 }
        #expect(!scrub.dragging && scrub.pending == 10 && scrub.override == 10)
        scrub.reset()
        #expect(scrub.pending == nil && scrub.override == nil)
        await until({ model.seekTarget == nil })
        #expect(landed == 0 && scrub.pending == nil)
        scrub.move(to: 20)
        scrub.reset()
        #expect(!scrub.dragging)
        model.stop()
    }

    @Test func theCaptionsButtonIsThereWhenThereAreSome() async throws {
        let floating = await Floating(), model = floating.model, button = floating.stage.captionsButton
        floating.stage.showPlaybackState()
        #expect(button.isHidden)
        let file = TestMedia.folder.appending(path: "\(UUID()).vtt")
        try Data("WEBVTT\n\n00:00.000 --> 01:00.000\nFloating\n".utf8).write(to: file)
        model.captions.setTracks([CaptionTrack(id: "en", label: "English", url: file)])
        model.captions.select(nil)
        floating.stage.showPlaybackState()
        #expect(!button.isHidden && button.symbol == "captions.bubble" && CaptionMenu.entries(model.captions).count == 2)
        let spec = PlayerControls(model: model, surface: .floating).captions
        #expect(spec?.symbol == "captions.bubble" && spec?.label == "Turn captions on")
        #expect(button.accessibilityPerformPress())
        await until({ model.captions.selected == "en" })
        floating.stage.showPlaybackState()
        #expect(button.symbol == "captions.bubble.fill")
        #expect(button.accessibilityPerformPress() && model.captions.selected == nil)
        floating.close()
    }

    /// The panel shows its state again on every change to what `showPlaybackState` read.
    @Test func itsButtonsFollowThePlayer() async {
        final class Flag: @unchecked Sendable { var raised = false }
        let floating = await Floating(), model = floating.model, stage = floating.stage, changed = Flag()
        withObservationTracking { stage.showPlaybackState() } onChange: { changed.raised = true }
        #expect(stage.muteButton.symbol == model.speakerSymbol && stage.speedButton.title == SpeedMenu.label(model.playbackRate))
        let before = stage.playButton.symbol
        model.togglePlayback()
        #expect(changed.raised)
        stage.showPlaybackState()
        #expect(stage.playButton.symbol != before && stage.playButton.accessibilityLabel() == "Pause")
        model.togglePlayback()
        stage.setHovered(false)
        #expect(!stage.trackingAreas.contains { $0.options.contains(.mouseMoved) } && stage.trackingAreas.count <= 1 && !floating.player.clock.isRunning,
                "away from the pointer nothing tracks it and the clock has stopped")
        floating.close()
    }

    /// Neither can hover. Tucked, there's nothing to reach; closing, the clock goes with them.
    @Test func theControlsStayUpForVoiceOver() async throws {
        let floating = await Floating(), stage = floating.stage, clock = floating.player.clock, assistive = try #require(stage.assistive)
        stage.setHovered(false)
        #expect(!stage.chrome.shown && !clock.isRunning)
        assistive.on = true
        #expect(stage.chrome.shown && clock.isRunning)
        stage.setHovered(true); stage.setHovered(false)
        #expect(stage.chrome.shown, "the pointer coming and going doesn't take them away")
        stage.setTucked(.left)
        #expect(!stage.chrome.shown && !clock.isRunning)
        stage.setTucked(nil)
        #expect(stage.chrome.shown)
        stage.retire()
        #expect(!stage.chrome.shown && !clock.isRunning)
        floating.close()
    }

    /// VoiceOver's steps along the line are the ±10 buttons': ten seconds back into a sponsor segment would only be skipped forward again.
    @Test func voiceOverStepsAsTheButtonsDo() async throws {
        let video = FeedVideo.sample(9_015), model = PlayerModel.quiet { _ in .minute() }
        SponsorBlock.cache[video.id] = [try JSONDecoder().decode(SponsorSegment.self, from: Data(#"{"category":"sponsor","actionType":"skip","segment":[15,28]}"#.utf8))]
        defer { SponsorBlock.cache[video.id] = nil }
        model.sponsorBlockEnabled = true
        model.openVideo(video)
        await until({ model.player.currentItem?.status == .readyToPlay && model.sponsorSpans.contains { $0.skips } })
        if model.wantsToPlay { model.togglePlayback() }
        let player = FloatingPlayer(model: model, showMain: {}), stage = FloatingStageView(player: model.player, owner: player)
        let window = Self.window(900, 200)
        window.contentView = NSHostingView(rootView: TransportControls(model: model))
        window.contentView?.layoutSubtreeIfNeeded()
        stage.setHovered(true)
        await until({ player.clock.duration == 60 })
        func track(in view: NSView?) -> TrackView? { view as? TrackView ?? view?.subviews.lazy.compactMap { track(in: $0) }.first }
        for track in [stage.chrome.track, try #require(track(in: window.contentView))] {
            model.seek(to: 30)
            await until({ model.seekTarget == nil && abs(model.seconds - 30) < 0.1 })
            player.clock.refresh()
            #expect(track.accessibilityPerformDecrement() && abs((model.seekTarget ?? 0) - 7) < 0.2, "past the segment, which counts for nothing")
            await until({ model.seekTarget == nil })
            #expect(track.accessibilityPerformIncrement() && abs((model.seekTarget ?? 0) - 17) < 0.2)
            await until({ model.seekTarget == nil })
        }
        stage.setHovered(false); window.contentView = nil; model.stop()
    }

    /// They were meant to, and jumped.
    @Test func theControlsFade() async throws {
        func fading(_ view: NSView) -> Int { view.subviews.map(fading).reduce(view.layer?.animationKeys()?.contains("opacity") == true ? 1 : 0, +) }
        let floating = await Floating(), app = AppModel.quiet(playback: floating.model), slot = MiniChromeSlot(app: app)
        #expect(fading(floating.stage.chrome) == (Motion.reduced ? 0 : 1))
        slot.setShown(true)
        await until({ slot.chrome?.clock.isRunning == true })
        let mini = try #require(slot.chrome)
        #expect(fading(mini) == 0, "as it comes on screen everything is there already")
        mini.setShown(true)
        #expect(fading(mini) == (Motion.reduced ? 0 : 4), "the controls in; the line, the disc and the waveform's corner out")
        slot.setShown(false)
        floating.close()
    }

    @Test func itsButtonsSayWhatTheyDo() async {
        let floating = await Floating(), chrome = floating.stage.chrome
        floating.stage.showPlaybackState()
        #expect(chrome.closeButton.toolTip == "Close" && chrome.closeButton.accessibilityLabel() == "Close Floating Player")
        #expect(chrome.returnButton.toolTip == "Return to the main window" && chrome.muteButton.toolTip == "Unmute" && chrome.playButton.toolTip == "Play")
        #expect(chrome.toolTip == nil, "the title is in the bar")
        floating.close()
    }

    /// Hidden, it isn't built and takes nothing; shown, it seeks from its bottom edge, and a drag let go outside the window counts.
    @Test func theMiniPicturesChrome() async throws {
        let model = await PlayerModel.paused(), app = AppModel.quiet(playback: model), window = Self.window(320, 180)
        let slot = MiniChromeSlot(app: app), middle = NSPoint(x: 60, y: 120)
        slot.frame = NSRect(x: 0, y: 0, width: 320, height: 180)
        window.contentView = NSView(frame: slot.frame)
        window.contentView?.addSubview(slot)
        #expect(slot.hitTest(middle) == nil && slot.chrome == nil)
        slot.setShown(true)
        #expect(slot.chrome == nil, "built a turn after the picture shows, not in the frame that shows it")
        await until({ slot.chrome?.clock.isRunning == true && slot.chrome?.clock.duration == 60 })
        let chrome = try #require(slot.chrome)
        let top = app.watchTopRequest, expanded = app.expandedPlayer
        #expect(chrome.restDisc == "play.fill" && slot.hitTest(middle) === chrome)
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent { Self.mouse(type, x, y, in: window) }

        chrome.mouseDown(with: mouse(.leftMouseDown, 80, 2))
        #expect(chrome.scrubSession.dragging && chrome.shown)
        chrome.mouseUp(with: mouse(.leftMouseUp, 80, 2))
        #expect(!chrome.scrubSession.dragging)
        await until({ abs(model.seconds - 15) < 0.3 && model.seekTarget == nil })

        chrome.mouseDown(with: mouse(.leftMouseDown, 160, 2))
        chrome.mouseDragged(with: mouse(.leftMouseDragged, 100, 1))
        chrome.mouseExited(with: NSEvent.enterExitEvent(with: .mouseExited, location: NSPoint(x: 100, y: -1), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!)
        chrome.mouseDragged(with: mouse(.leftMouseDragged, -40, -30))
        #expect(chrome.shown && chrome.scrubSession.dragging)
        chrome.mouseUp(with: mouse(.leftMouseUp, -40, -30))
        await until({ model.seconds < 0.3 && model.seekTarget == nil })
        #expect(app.watchTopRequest == top)

        chrome.mouseDown(with: mouse(.leftMouseDown, middle.x, middle.y))
        chrome.mouseUp(with: mouse(.leftMouseUp, middle.x, middle.y))
        #expect(expanded ? app.watchTopRequest == top + 1 : model.showingPlayer, "a click goes back to the player")
        #expect(!chrome.scrubSession.dragging && model.seekTarget == nil)
        #expect(chrome.toolTip == model.title && chrome.closeButton.toolTip == "Close video (⌘.)")
        slot.setShown(false)
        #expect(!chrome.clock.isRunning && !chrome.shown && slot.hitTest(middle) == nil && chrome.trackingAreas.isEmpty)
        #expect(chrome.toolTip == nil && chrome.closeButton.toolTip == nil && chrome.playButton.toolTip == nil, "they'd pop up over what's under it")
        #expect(slot.accessibilityChildren()?.isEmpty != false)
        window.contentView = nil
        model.stop()
    }
}
