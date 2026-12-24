import TubeCore

/// Where the video is shown. Each draws the controls its own way (SwiftUI on the window's stage and in full screen and the mini
/// picture, AppKit in the Floating Player); what they do and say comes from `PlayerControls`.
enum VideoSurface: CaseIterable {
    case stage, fullScreen, mini, floating

    /// The play disc says a video is still opening (a spinner) or has finished (replay): the mini picture's, which is often the
    /// only thing on screen about the video. The transport and the Floating Player's say play or pause.
    var showsOpening: Bool { self == .mini }
    var showsEnded: Bool { self == .mini }
    /// Its help text names the keys: the window's stage and full screen take them.
    var namesKeys: Bool { self == .stage || self == .fullScreen }
    /// It draws the mark that confirms a key or a click (`PlayerBezel`).
    var marksPicture: Bool { self == .stage || self == .fullScreen }
}

enum ControlID: CaseIterable {
    case playPause, back10, forward10, next, mute, captions, speed, quality, audioLanguage, floatingPlayer, fullScreen, close, returnToPlayer
}

/// One control as a surface draws it: its glyph, what it says, whether it can be pressed, and what pressing it does.
struct ControlSpec {
    let id: ControlID
    /// An SF Symbol name; empty when `busy`.
    var symbol: String
    /// What pressing it does, for VoiceOver.
    var label: String
    /// The tooltip.
    var help: String
    var enabled = true
    /// A spinner in place of the glyph: the video is still opening.
    var busy = false
    /// What it's set to, for VoiceOver and the speed pill's words ("Muted", "1.5×").
    var value: String? = nil
    let perform: () -> Void
    /// The choices behind it (speed, the captions' languages), as menu entries any renderer can draw.
    var menu: (() -> [MenuEntry])? = nil
    var words: (label: String, help: String) { (label, help) }
}

/// What each video control does and says, decided once for every surface. Specs are computed when read, so a view that draws
/// one observes only what that control depends on (the play disc: the failure and whether it's meant to play), never the clock.
@MainActor
struct PlayerControls {
    let model: PlayerModel
    var surface: VideoSurface = .stage
    /// The mini picture: its disc on a failed video goes to the watch page, where the failure says what can be done.
    var showFailure: (() -> Void)? = nil

    /// The parity table: which controls each surface offers. The one place a "works here, not there" is decided.
    static func offered(on surface: VideoSurface) -> Set<ControlID> {
        switch surface {
        case .stage, .fullScreen: [.playPause, .back10, .forward10, .mute, .captions, .speed, .quality, .audioLanguage, .floatingPlayer, .fullScreen]
        case .mini: [.playPause, .back10, .forward10, .next, .close, .returnToPlayer]
        case .floating: [.playPause, .back10, .forward10, .next, .mute, .captions, .speed, .close, .returnToPlayer]
        }
    }

    /// A tooltip, with the key where the surface takes it.
    private func help(_ words: String, _ key: String) -> String { surface.namesKeys ? "\(words) (\(key))" : words }

    // MARK: Play and pause

    /// What the play disc shows on this surface.
    var state: PlayState {
        let failure = model.playbackFailure
        return PlayState(failed: failure != nil, retryable: failure.map { FailureMessage.Kind(message: $0).retryable } ?? true,
                         opening: surface.showsOpening && model.loading,
                         ended: surface.showsEnded && model.phase == .ended, wantsToPlay: model.wantsToPlay)
    }

    var playPause: ControlSpec { playPause(in: state) }

    /// The disc for `state`, which a surface may hold back from the model (the mini picture follows it only while shown).
    func playPause(in state: PlayState) -> ControlSpec {
        let model = model
        if case .failed = state, surface == .mini {
            // Its own glyph for the cause; the press goes to where the failure is explained.
            let kind = FailureMessage.Kind(message: model.playbackFailure ?? "")
            return ControlSpec(id: .playPause, symbol: kind.symbol, label: "Play", help: "Play", perform: showFailure ?? {})
        }
        let label = state.label
        let help = surface.namesKeys && state.press == .toggle ? "Play / Pause (Space or K)" : label
        return ControlSpec(id: .playPause, symbol: state.symbol ?? "", label: label, help: help, enabled: state.press != PlayState.Press.none,
                           busy: state == .opening, perform: model.togglePlayback)
    }

    // MARK: Back and forward

    /// ±10 has something to seek in: the player has an item. One rule on every surface: a video still opening has none until it's
    /// resolved, and `phase` (which a view observes) says so; otherwise they work, the next video opening
    /// behind this one included.
    private var canSkip: Bool { model.phase != .idle && model.phase != .resolving && model.player.currentItem != nil }

    var back: ControlSpec {
        let model = model
        return ControlSpec(id: .back10, symbol: "gobackward.10", label: "Back 10 seconds", help: help("Back 10 seconds", "J"),
                           enabled: canSkip) { model.skip(by: -10) }
    }

    /// The queue's next video, where this surface offers it in place of +10.
    var next: FeedVideo? { Self.offered(on: surface).contains(.next) ? model.library?.nextVideo : nil }

    /// +10, or with something queued where the surface offers it, the next video (`perform(.next)`).
    var forward: ControlSpec {
        let model = model
        if let next {
            return ControlSpec(id: .next, symbol: "forward.end.fill", label: "Next video", help: "Next: \(next.title)") { _ = model.playNextInQueue?() }
        }
        return ControlSpec(id: .forward10, symbol: "goforward.10", label: "Forward 10 seconds", help: help("Forward 10 seconds", "L"),
                           enabled: canSkip) { model.skip(by: 10) }
    }

    // MARK: Sound, speed and captions

    /// Mutes or unmutes, with the volume over the picture to say so, as M does: on the stage too, where the button used not to.
    var mute: ControlSpec {
        let model = model, muted = model.muted, label = muted ? "Unmute" : "Mute"
        return ControlSpec(id: .mute, symbol: model.speakerSymbol, label: label, help: help(label, "M"),
                           value: muted ? "Muted" : "Sound on") { PlayerControls(model: model).perform(.mute) }
    }

    /// The speed pill: its words are the rate, its menu the rates (`SpeedMenu`).
    var speed: ControlSpec {
        let model = model
        return ControlSpec(id: .speed, symbol: "", label: "Playback speed", help: help("Playback speed", "Shift-< / Shift->"), value: SpeedMenu.label(model.playbackRate),
                           perform: {}, menu: { SpeedMenu.entries(model) })
    }

    /// The captions button, when the video has captions: a press turns them on or off (C), the menu picks the track
    /// (`CaptionMenu`).
    var captions: ControlSpec? { Self.captions(model.captions, on: surface) }

    static func captions(_ captions: CaptionPlayback, on surface: VideoSurface = .stage) -> ControlSpec? {
        guard CaptionMenu.available(captions) else { return nil }
        let on = captions.selected != nil
        return ControlSpec(id: .captions, symbol: on ? "captions.bubble.fill" : "captions.bubble", label: on ? "Turn captions off" : "Turn captions on",
                           help: captions.error ?? (on ? "Captions off" : "Captions on") + (surface.namesKeys ? " (C) — hold for languages" : " — right-click for languages"),
                           perform: { captions.toggle() }, menu: { CaptionMenu.entries(captions) })
    }

    // MARK: Where it plays

    /// Sound alone has no picture for either.
    var floatingPlayer: ControlSpec {
        let model = model
        return ControlSpec(id: .floatingPlayer, symbol: "macwindow", label: "Open Floating Player", help: help("Open Floating Player", "I"),
                           enabled: !model.audioOnlyInstalled) { PlayerControls(model: model).perform(.floatingPlayer) }
    }

    var fullScreen: ControlSpec {
        let model = model, on = model.fullScreenMode, label = on ? "Exit full screen" : "Full screen"
        return ControlSpec(id: .fullScreen, symbol: on ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", label: label, help: help(label, "F"),
                           enabled: !model.audioOnlyInstalled) { PlayerControls(model: model).perform(.fullScreen) }
    }

    /// What the small surfaces' corner discs say. What they do is their own: one closes a window too, the other goes back through
    /// the app's pages.
    var closing: (label: String, help: String) { surface == .floating ? ("Close Floating Player", "Close") : ("Close video", "Close video (⌘.)") }
    var returning: (label: String, help: String) {
        let label = surface == .floating ? "Return to the main window" : "Back to the video"
        return (label, label)
    }

    // MARK: The picture

    /// Space, K and a click: plays or pauses, and marks the picture with which where the surface draws the mark. Nothing is marked
    /// when nothing happened (a video that's gone).
    func togglePlayback() {
        guard perform(.playPause), surface.marksPicture else { return }
        model.flash(model.wantsToPlay ? "play.fill" : "pause.fill")
    }

    /// A click on the picture. Two do `double`, and the second's toggle puts back what the first did. Failed, a click does nothing:
    /// the failure's own buttons are the way on, and one that misses them shouldn't start the video again.
    func clickPicture(_ count: Int, double: () -> Void) {
        let failed = model.playbackFailure != nil
        if count == 2 {
            if !failed { perform(.playPause) }
            double()
        } else if !failed { togglePlayback() }
    }

    // MARK: Keys, hot keys and menus

    /// What a key, a hot key, a menu item or a media key for the control does: what its button does, wherever that is. False
    /// when nothing happened (a failure trying again can't help, nothing queued, no picture to float), so a key can beep or
    /// leave out its confirmation.
    @discardableResult
    func perform(_ id: ControlID) -> Bool {
        switch id {
        case .playPause:
            guard state.press != .none else { return false }
            model.togglePlayback()
        case .back10: model.skip(by: -10)
        case .forward10: model.skip(by: 10)
        // One way to the next video for the ⏭ discs, ⇧N, the Playback and menu-bar menus and the media key (set by the app).
        case .next: return model.playNextInQueue?() ?? false
        case .mute: model.muted.toggle(); model.showVolume()
        case .captions: model.captions.toggle()
        case .floatingPlayer:
            guard !model.audioOnlyInstalled else { return false }
            model.toggleFloatingPlayer()
        case .fullScreen:
            guard model.fullScreenMode || !model.audioOnlyInstalled else { return false }
            model.toggleFullScreen()
        case .close: model.stop()
        // Menus, or the surface's own (the mini picture's return goes through the app's navigation).
        case .speed, .quality, .audioLanguage, .returnToPlayer: return false
        }
        return true
    }
}
