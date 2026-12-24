import AppKit
import TubeCore
import SwiftUI

/// The keys on the video surface, inline and in full screen (`PlayerKey`), each with its brief confirmation on the picture.
@MainActor
enum PlayerKeyboard {
    /// True when the key was the player's.
    static func handle(_ event: NSEvent, model: PlayerModel) -> Bool {
        guard model.hasSelection, !model.overlayOpen(), let key = PlayerKey(event), !(model.fullScreenMode && key.opensInWindow) else { return false }
        // Held down: taken, so nothing else hears it, but done once.
        if !event.isARepeat || key.repeats { perform(key, model: model) }
        return true
    }

    private static func perform(_ key: PlayerKey, model: PlayerModel) {
        // What the keys do is what the buttons do (`PlayerControls`); the confirmations are the keys' own.
        let controls = PlayerControls(model: model, surface: model.fullScreenMode ? .fullScreen : .stage)
        switch key {
        case .playPause: controls.togglePlayback()
        case .skip(let seconds):
            model.skip(by: seconds)
            model.flash((seconds < 0 ? "gobackward." : "goforward.") + "\(Int(abs(seconds)))", edge: seconds < 0 ? .leading : .trailing)
        case .volume(let up): model.changeVolume(by: up ? 0.05 : -0.05); model.showVolume()
        case .chapter(let forward):
            guard model.jumpChapter(forward: forward) else { NSSound.beep(); return }
            model.flash(forward ? "forward.end.fill" : "backward.end.fill", model.chapterTitleAtPlayhead, edge: forward ? .trailing : .leading)
        case .start: model.goToStart(); model.flash("backward.end.fill", edge: .leading)
        case .end: model.goToEnd()   // the live edge
        case .rewindWithCaptions: model.rewindWithCaptions()
        case .mute: controls.perform(.mute)   // with the volume over the picture
        case .captions: controls.perform(.captions)
        // Nothing queued, or sound alone with no picture to show: a beep, or the key would seem not to work.
        case .next: if !controls.perform(.next) { NSSound.beep() }
        case .fullScreen: if !controls.perform(.fullScreen) { NSSound.beep() }
        case .floatingPlayer: if !controls.perform(.floatingPlayer) { NSSound.beep() }
        case .audioOnly:
            model.setAudioOnly(!model.audioOnly)
            model.flash(model.audioOnly ? "waveform" : "play.rectangle", model.audioOnly ? "Audio Only" : "Video")
        case .loop: model.markLoop()
        case .highlight: model.jumpToHighlight()
        case .speed(let step):
            model.stepPlaybackRate(step)
            model.flash(step > 0 ? "gauge.with.dots.needle.67percent" : "gauge.with.dots.needle.33percent", SpeedMenu.label(model.playbackRate))
        case .frame(let step): model.stepFrame(step)
        case .tenth(let tenth): model.seek(toFraction: Double(tenth) / 10)
        case .leave: if model.fullScreenMode { model.toggleFullScreen() } else { model.leaveWatchPage?() }
        case .shortcuts: model.showShortcuts()
        case .upNext: model.toggleUpNext()
        case .search: model.focusSearch()
        }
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
            switch PlayerKey(event) {
            case .skip(-5), .skip(5), .volume: return event
            default: break
            }
            // With Full Keyboard Access a focused control takes Space itself.
            if event.keyCode == GridKey.Code.space, responder is NSControl { return event }
            return handle(event, model: model) ? nil : event
        }
    }

}

extension PlayerKey {
    init?(_ event: NSEvent) {
        let flags = event.modifierFlags
        guard let key = Self.action(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers, shift: flags.contains(.shift),
                                    option: flags.contains(.option), commandLike: !flags.isDisjoint(with: [.command, .control])) else { return nil }
        self = key
    }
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
            model.showVolume()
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
