import AppKit
import TubeCore
import SwiftUI

/// The keys on the video surface, inline and in fullscreen, each with its brief confirmation on the picture.
@MainActor
enum PlayerKeyboard {
    static func handle(_ event: NSEvent, model: PlayerModel) -> Bool {
        guard model.hasSelection, !model.overlayOpen() else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control])
        // Held down: taken, so nothing else hears it, but done once.
        if event.isARepeat, !repeats(event) { return modifiers.isEmpty || modifiers == .option && [123, 124].contains(event.keyCode) }
        // ⌥← and ⌥→ move by chapter, the way they move by word in text.
        if modifiers == .option, [123, 124].contains(event.keyCode) {
            let forward = event.keyCode == 124
            if model.jumpChapter(forward: forward) { model.flash(forward ? "forward.end.fill" : "backward.end.fill", model.chapterTitleAtPlayhead, edge: forward ? .trailing : .leading) }
            else { NSSound.beep() }
            return true
        }
        guard modifiers.isEmpty else { return false }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        // What the keys do is what the buttons do (`PlayerControls`); the confirmations are the keys' own.
        let controls = PlayerControls(model: model, surface: model.fullScreenMode ? .fullScreen : .stage)
        // ⇧N, as on YouTube: the next video in the queue.
        if event.modifierFlags.contains(.shift), key == "n" {
            if !controls.perform(.next) { NSSound.beep() }
            return true
        }
        switch event.keyCode {
        case 49: togglePlayback(controls)
        case 123: model.skip(by: -5); model.flash("gobackward.5", edge: .leading)
        case 124: model.skip(by: 5); model.flash("goforward.5", edge: .trailing)
        case 126: model.changeVolume(by: 0.05); flashVolume(model)
        case 125: model.changeVolume(by: -0.05); flashVolume(model)
        case 115: model.goToStart(); model.flash("backward.end.fill", edge: .leading)   // Home
        case 119: model.goToEnd()                                                       // End: the live edge
        case 53:
            if model.fullScreenMode { model.toggleFullScreen() }
            else { model.leaveWatchPage?() }
        default:
            switch key {
            case "k": togglePlayback(controls)
            case "j":
                if event.modifierFlags.contains(.shift) { model.rewindWithCaptions() }
                else { controls.perform(.back10); model.flash("gobackward.10", edge: .leading) }
            case "l": controls.perform(.forward10); model.flash("goforward.10", edge: .trailing)
            case "m": controls.perform(.mute)   // with the volume over the picture
            case "f": controls.perform(.fullScreen)
            case "i": controls.perform(.floatingPlayer)
            case "c": controls.perform(.captions)
            case "r": model.markLoop()
            case "h": model.jumpToHighlight()
            case "a":
                model.setAudioOnly(!model.audioOnly)
                model.flash(model.audioOnly ? "waveform" : "play.rectangle", model.audioOnly ? "Audio only" : "Video")
            case ">": model.stepPlaybackRate(1); model.flash("gauge.with.dots.needle.67percent", "\(model.playbackRate.formatted())×")
            case "<": model.stepPlaybackRate(-1); model.flash("gauge.with.dots.needle.33percent", "\(model.playbackRate.formatted())×")
            case "?": if !model.fullScreenMode { model.showShortcuts() } else { return false }
            // The grid's too. Full screen covers what they open.
            case "u": if !model.fullScreenMode { model.toggleUpNext() } else { return false }
            case "/": if !model.fullScreenMode { model.focusSearch() } else { return false }
            case ",": model.stepFrame(-1)
            case ".": model.stepFrame(1)
            case "0", "1", "2", "3", "4", "5", "6", "7", "8", "9": model.seek(toFraction: Double(Int(key)!) / 10)
            default: return false
            }
        }
        return true
    }

    /// The keys worth holding down: skips, the volume and frame steps. Space held would flip between play and pause, F in and out of full screen.
    static func repeats(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        return [123, 124, 125, 126].contains(event.keyCode) || ["j", "l", ",", "."].contains(event.charactersIgnoringModifiers?.lowercased())
    }

    /// The watch page's own keys wherever focus is on it (the description, comments, chapters, the related list), as on
    /// the web, not only on the video surface. Typing always wins, and the arrows keep scrolling and moving through
    /// lists unless the video itself has focus; that path is the surface's own `keyDown`.
    private static var pageMonitor: Any?
    #if DEV_HARNESS
    private static var pretendKey: Bool { DevHarness.pretendFrontmost }
    #else
    private static let pretendKey = false
    #endif

    static func installWatchPageKeys(_ model: PlayerModel) {
        guard pageMonitor == nil else { return }
        pageMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak model] event in
            guard let model, model.showingPlayer, !model.fullScreenMode,
                  let window = event.window, MainWindow.isMain(window), window.isKeyWindow || pretendKey,
                  window.attachedSheet == nil else { return event }
            let responder = window.firstResponder
            if responder is PlayerContainer { return event }
            if let text = responder as? NSTextView, text.isEditable || text.isFieldEditor { return event }
            if responder is NSTextField { return event }
            // Arrows scroll and move selection everywhere else on the page; ⌥ arrows are still chapters.
            let arrows: Set<UInt16> = [123, 124, 125, 126]
            if arrows.contains(event.keyCode), !event.modifierFlags.contains(.option) { return event }
            // With Full Keyboard Access a focused control takes Space itself.
            if event.keyCode == GridKey.Code.space, responder is NSControl { return event }
            return handle(event, model: model) ? nil : event
        }
    }

    private static func togglePlayback(_ controls: PlayerControls) {
        guard controls.perform(.playPause) else { return }   // nothing to confirm: it did nothing
        controls.model.flash(controls.model.wantsToPlay ? "play.fill" : "pause.fill")
    }

    private static func flashVolume(_ model: PlayerModel) { model.showVolumeHUD() }
}

/// Trackpad gestures on the picture, read by `TrackpadGesture`. A two-finger swipe sideways scrubs: the scrubber and its
/// storyboard preview follow the fingers, and the seek happens once, on lifting. Up and down change the volume in full screen
/// and the Floating Player, where nothing else scrolls; inline they stay the watch page's. Pinching out enters full screen
/// (where pinching fills the screen and back, `VideoFullscreen`).
@MainActor
enum PlayerGestures {
    enum Surface { case inline, fullScreen, floating }
    private static var gesture = TrackpadGesture(allowsVolume: false)
    private static var pinch: CGFloat = 0

    private static func phase(_ event: NSEvent) -> TrackpadGesture.Phase? {
        let phase = event.phase
        if phase.contains(.began) { return .began }
        if phase.contains(.changed) { return .changed }
        if phase.contains(.ended) { return .ended }
        if phase.contains(.cancelled) { return .cancelled }
        return nil
    }

    /// True when the event was the player's; false hands it on (to the page).
    static func scroll(_ event: NSEvent, model: PlayerModel, surface: Surface = .inline) -> Bool {
        guard model.hasSelection else { return false }
        let span = PlaybackClock.span(model.player.currentItem), duration = span.length   // a live stream's window too, from its start
        gesture.allowsVolume = surface != .inline
        // In the fingers' own direction, whatever the scrolling direction setting: right and up are positive.
        let device = event.isDirectionInvertedFromDevice ? -1.0 : 1.0
        let output = gesture.handle(phase: phase(event), momentum: !event.momentumPhase.isEmpty, precise: event.hasPreciseScrollingDeltas,
                                    dx: -Double(event.scrollingDeltaX) * device, dy: Double(event.scrollingDeltaY) * device,
                                    position: (model.seekTarget ?? model.player.currentTime().seconds) - span.start, duration: duration.isFinite ? duration : 0,
                                    volume: model.muted ? 0 : model.volume)
        switch output {
        case .pass: return false
        case .consumed: return true
        case .scrub(let target, let from):
            model.gestureScrub = .init(target: target, from: from)
            model.videoInteraction?()
        case .commit(let target):
            model.gestureScrub?.lifted = true
            model.seekOnTimeline(target) { [weak model] _ in
                if model?.gestureScrub?.lifted == true { model?.gestureScrub = nil }
            }
        case .cancel:
            model.gestureScrub = nil
        case .volume(let level):
            // Muted, a swipe down to nothing keeps the level it'll come back at.
            if !(model.muted && level <= 0) { model.volume = level }
            model.showVolumeHUD()
        }
        return true
    }

    /// Inline, pinching out takes the picture full screen.
    static func magnify(_ event: NSEvent, model: PlayerModel) {
        if event.phase.contains(.began) { pinch = 0 }
        pinch += event.magnification
        guard event.phase.contains(.ended) else { return }
        if pinch > 0.25, !model.fullScreenMode, !model.audioOnlyInstalled { model.toggleFullScreen() }
        pinch = 0
    }
}
