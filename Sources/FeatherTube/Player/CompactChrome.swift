import AppKit
import Observation
import TubeCore

/// How a small surface wants the compact chrome. The Floating Player's panel drives it (its pointer, hot keys and clock are the
/// panel's) and shows the picture alone at rest; the mini picture's stands alone, with what the picture is doing at rest.
struct CompactChromeStyle {
    let surface: VideoSurface
    /// The chrome follows the pointer itself (hover, presses on the picture and the line), and while it's on screen the model,
    /// with a clock of its own (`setOnScreen`). Otherwise its host does (`setHovered`, `showPlaybackState`, the clock's sink).
    var standalone = false
    /// At rest, a 2 pt progress line along the bottom edge: the clock runs while the chrome is on screen, not only while it's up.
    var restLine = false
    /// At rest and not playing: the picture dimmed, the play disc saying what it's doing (paused, opening, failed, finished)
    /// and the title, so a paused picture still says what it is. Listening: a waveform in a corner.
    var restState = false
    /// How long it stays after the pointer leaves, so passing over the edge doesn't flicker it.
    var leaveDelay = 0.0
    /// VoiceOver and Switch Control keep it up: away, its controls would leave their reach.
    var staysUpForAssistiveTech = false
    /// Mute, captions and speed, bottom right.
    var showsSoundRow = true
    /// A failure over the picture with its way out (the transport goes meanwhile), the notices, the busy ring and the opening
    /// pill. Without them the play disc says what's wrong (`PlayerControls` on `surface`).
    var showsStatus = true
    /// Tooltips: the controls' and, over the picture, the title or what went wrong.
    var helpTags = false
    /// Its own corners, where the host's clip may not reach the layers (a hosted view in SwiftUI).
    var cornerRadius: CGFloat?
    var close = (label: "Close floating player", help: "Close")
    var returning = (label: "Return to the main window", help: "Return to the main window")

    static let floating = CompactChromeStyle(surface: .floating)
    static let mini = CompactChromeStyle(surface: .mini, standalone: true, restLine: true, restState: true, leaveDelay: 0.6, staysUpForAssistiveTech: true,
                                         showsSoundRow: false, showsStatus: false, helpTags: true, cornerRadius: Radius.card,
                                         close: ("Close video", "Close video (⌘.)"), returning: ("Back to the player", "Back to the player"))
}

/// What the compact chrome needs from the surface it's drawn on.
@MainActor
protocol CompactChromeHost: AnyObject {
    /// Where a press at `point` (in the chrome's coordinates, `size` its size) goes; `scrubs`: the progress line is there to take it.
    func press(at point: NSPoint, in size: NSSize, scrubs: Bool) -> FloatingPress
    /// The pointer is dragging, moving or resizing something: a swipe's offset isn't shown meanwhile.
    var interacting: Bool { get }
    func close()
    func returnToPlayer()
    /// The play disc on a failed video, where the surface doesn't say what went wrong itself (the mini picture's).
    func showFailure()
    /// A menu behind a control (speed, captions), opened above `view`.
    func showMenu(_ entries: [MenuEntry], from view: NSView)
    func perform(_ action: PlaybackFailureAction)
    /// The chrome came, went or laid out its labels: what sits above them (captions) follows `captionFloor`.
    func chromeMoved()
}

extension CompactChromeHost {
    /// The line's band along the bottom edge scrubs (`FloatingGeometry.scrubBand`, as a card's preview has it); the rest of the
    /// picture is the picture's.
    func press(at point: NSPoint, in size: NSSize, scrubs: Bool) -> FloatingPress {
        scrubs && point.y >= 0 && point.y < FloatingGeometry.scrubBand && point.x >= 0 && point.x <= size.width ? .scrub : .move
    }
    func showFailure() {}
    func showMenu(_ entries: [MenuEntry], from view: NSView) {}
    func perform(_ action: PlaybackFailureAction) {}
    func chromeMoved() {}
}

/// The small surfaces' chrome, in AppKit (the Floating Player's panel is usually in a background app, where SwiftUI taps and
/// hover can't be relied on), over the picture at the mini picture's metrics (`MiniPictureMetrics`). While it's up, on a scrim:
/// close and return discs in the top corners, −10 / play / +10 (or next) in the middle, the title and time along the bottom,
/// the sound row bottom right, and the progress line along the bottom edge, which seeks. Always, where the style has it, what
/// the picture is doing. What each control does and says is `PlayerControls`'; the clock pushes progress into layers, and
/// nothing here runs while it's down (or, standing alone, off screen).
final class CompactChromeView: NSView {
    private let model: PlayerModel
    let style: CompactChromeStyle
    /// The surface's clock: it runs only while the chrome is up, or on screen with a rest line.
    let clock: PlaybackClock
    weak var host: CompactChromeHost?
    private let scrim = CAGradientLayer()
    private let bar = CompactBar()
    private let track = TrackView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "")
    private let closeButton: CompactButton
    private let returnButton: CompactButton
    private let backButton = CompactButton(symbol: "gobackward.10", size: MiniPictureMetrics.skipDisc, glyph: 14, weight: .medium, label: "Back 10 seconds")
    let playButton = CompactButton(symbol: "pause.fill", size: MiniPictureMetrics.playDisc, glyph: 16, weight: .semibold, label: "Pause")
    private let forwardButton = CompactButton(symbol: "goforward.10", size: MiniPictureMetrics.skipDisc, glyph: 14, weight: .medium, label: "Forward 10 seconds")
    /// Bottom right, the transport's sound and speed: the speaker mutes (a swipe up or down sets the level), the pill opens the speed menu.
    let muteButton = CompactButton(symbol: "speaker.wave.3.fill", size: MiniPictureMetrics.cornerDisc, glyph: 11, weight: .medium, label: "Mute")
    /// Beside the speaker when the video has captions: a click turns them on or off (C over the player), a right-click picks the language.
    let captionsButton = CompactButton(symbol: "captions.bubble", size: MiniPictureMetrics.cornerDisc, glyph: 11, weight: .medium, label: "Turn captions on")
    let speedButton = CompactPillButton(title: "1×", height: MiniPictureMetrics.cornerDisc, padding: Space.s8, font: .monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
                                         fill: .black.withAlphaComponent(0.55), pressedFill: .black.withAlphaComponent(0.7), label: "Playback speed")
    /// What went wrong, with the way out, and what just happened (a sponsor skipped, a resume), with Undo: as on the stage.
    private let failureView = CompactFailureView()
    private let notices = CompactNoticeStack()
    private let busyRing = CompactBusyRing(), opening = CompactOpeningPill(), preview = CompactScrubPreview()
    /// At rest (`restState`, `restLine`).
    private let rest: CompactRestView?
    private let hairline: HairlineView?
    private var busyDelay: Task<Void, Never>?
    private var hoverFraction: CGFloat?, scrubFraction: CGFloat?
    /// The pointer is dragging along the line.
    private var dragging = false
    /// A drag along the line: the model hears that one is under way, and letting go where playback already is doesn't seek.
    let scrubSession: ScrubSession
    private let tint = NSColor(TubeStyle.accent)
    /// The track's line sits on the bottom edge, 4 pt and 6 under the pointer, as the transport's. Where it's pressed is the
    /// host's to say (`FloatingGeometry.press`).
    private static let barHeight: CGFloat = MiniPictureMetrics.scrimHeight, trackHeight: CGFloat = 16
    /// The chrome is up.
    var shown: Bool { bar.shown }
    /// The line is there to press: up, and not gone with the transport for a failure.
    var scrubs: Bool { bar.shown && !track.isHidden }
    /// VoiceOver's ±10 on the line. The Floating Player's moves along the timeline from the clock's position.
    var voiceOverStep: ((Double) -> Void)?

    /// `clock`: the host's (the Floating Player's, which it feeds through `clockTicked`); nil for one of the chrome's own.
    init(model: PlayerModel, clock: PlaybackClock? = nil, style: CompactChromeStyle = .floating) {
        self.model = model; self.style = style
        self.clock = clock ?? PlaybackClock(model: model)
        scrubSession = ScrubSession(model: model)
        closeButton = CompactButton(symbol: "xmark", size: MiniPictureMetrics.cornerDisc, glyph: 11, weight: .medium, label: style.close.label)
        returnButton = CompactButton(symbol: MiniPictureMetrics.returnSymbol, size: MiniPictureMetrics.cornerDisc, glyph: 11, weight: .medium, label: style.returning.label)
        rest = style.restState ? CompactRestView() : nil
        hairline = style.restLine ? HairlineView() : nil
        super.init(frame: NSRect(x: 0, y: 0, width: 480, height: 270))
        wantsLayer = true
        // Drawn on a picture: white on dark in either appearance.
        appearance = NSAppearance(named: .darkAqua)
        if let radius = style.cornerRadius {
            layer?.cornerRadius = radius
            layer?.cornerCurve = .continuous
            layer?.masksToBounds = true
        }
        if let rest { addSubview(rest) }
        if let hairline {
            hairline.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.22).cgColor
            addSubview(hairline)
        }
        if style.showsStatus {
            addSubview(failureView)
            addSubview(notices)
            addSubview(opening)
            addSubview(busyRing)
        }

        scrim.colors = [NSColor.black.withAlphaComponent(0.7).cgColor, NSColor.clear.cgColor]
        scrim.locations = [0, 1]
        scrim.startPoint = CGPoint(x: 0.5, y: 0); scrim.endPoint = CGPoint(x: 0.5, y: 1)   // bottom up, as the view isn't flipped
        bar.wantsLayer = true
        bar.layer?.addSublayer(scrim)
        bar.layer?.opacity = 0
        addSubview(bar)
        bar.addSubview(track)
        track.clock = self.clock
        track.step = { [weak self] direction in
            guard let self else { return }
            if let step = self.voiceOverStep { step(direction); return }
            self.model.seekOnTimeline(min(self.clock.duration, max(0, self.clock.position + direction * 10)))
        }
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.lineBreakMode = .byTruncatingTail
        bar.addSubview(titleLabel)
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        timeLabel.textColor = TubeStyle.onVideo(0.7)
        timeLabel.lineBreakMode = .byTruncatingTail
        bar.addSubview(timeLabel)
        for button in [closeButton, returnButton, backButton, playButton, forwardButton] { bar.addSubview(button) }
        if style.showsSoundRow { for button in [captionsButton, muteButton, speedButton] { bar.addSubview(button) } }
        bar.addSubview(preview)   // over the buttons: it's only there while the pointer is on the line
        preview.resized = { [weak self] in self?.refreshPreview() }
        setHelpTags(tagsShown)
        closeButton.action = { [weak self] in self?.host?.close() }
        returnButton.action = { [weak self] in self?.host?.returnToPlayer() }
        backButton.action = { [weak self] in self?.press(\.back) }
        // +10, or with something queued the next video, as in the mini picture.
        forwardButton.action = { [weak self] in self?.press(\.forward) }
        // Its glyph follows the model (`showPlaybackState`), not the press.
        playButton.action = { [weak self] in self?.press(\.playPause) }
        muteButton.action = { [weak self] in self?.press(\.mute) }
        speedButton.action = { [weak self] in
            guard let self, let menu = self.controls.speed.menu else { return }
            self.host?.showMenu(menu(), from: self.speedButton)
        }
        captionsButton.action = { [weak self] in self?.controls.captions?.perform() }
        captionsButton.menuAction = { [weak self] in
            guard let self, let menu = self.controls.captions?.menu else { return }
            self.host?.showMenu(menu(), from: self.captionsButton)
        }
        if clock == nil {
            // Its own clock: nothing else feeds it. The clock is the chrome's, so the sink goes with it.
            _ = self.clock.addSink { [weak self] position, duration in self?.clockTicked(position: position, duration: duration) }
        }
        if style.standalone { layer?.isHidden = true }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var controls: PlayerControls {
        PlayerControls(model: model, surface: style.surface, showFailure: style.showsStatus ? nil : { [weak self] in self?.host?.showFailure() })
    }

    /// Only its controls take the pointer; the surface underneath has the rest. Standing alone it takes every press on the
    /// picture while on screen: the line's and, elsewhere, the picture's own (`returnToPlayer`).
    override func hitTest(_ point: NSPoint) -> NSView? {
        if style.standalone {
            guard onScreen, frame.contains(point), let hit = super.hitTest(point) else { return nil }
            return hit is CompactControl ? hit : self
        }
        guard let hit = super.hitTest(point), hit !== self else { return nil }
        return hit
    }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        bar.frame = bounds
        rest?.frame = bounds
        hairline?.frame = CGRect(x: 0, y: 0, width: bounds.width, height: MiniPictureMetrics.progress)
        scrim.frame = CGRect(x: 0, y: 0, width: bounds.width, height: min(bounds.height, Self.barHeight))
        layoutTrack()
        // The trio a touch above the middle, clear of the title; the corner discs 8 in.
        let m = MiniPictureMetrics.self, middle = bounds.midY + m.titleInset / 2, gap = m.trioSpacing
        playButton.setFrameOrigin(NSPoint(x: bounds.midX - m.playDisc / 2, y: middle - m.playDisc / 2))
        busyRing.setFrameOrigin(NSPoint(x: bounds.midX - CompactBusyRing.size / 2, y: middle - CompactBusyRing.size / 2))
        backButton.setFrameOrigin(NSPoint(x: bounds.midX - m.playDisc / 2 - gap - m.skipDisc, y: middle - m.skipDisc / 2))
        forwardButton.setFrameOrigin(NSPoint(x: bounds.midX + m.playDisc / 2 + gap, y: middle - m.skipDisc / 2))
        let corner = m.cornerInset + m.cornerDisc
        closeButton.setFrameOrigin(NSPoint(x: m.cornerInset, y: bounds.height - corner))
        returnButton.setFrameOrigin(NSPoint(x: bounds.width - corner, y: bounds.height - corner))
        failureView.frame = bounds
        layoutNotices()
        // Speed at the right edge, the speaker beside it, level with the title line; the labels stop short of them.
        speedButton.setFrameOrigin(NSPoint(x: bounds.width - m.titleInset - speedButton.frame.width, y: m.titleInset + 2))
        muteButton.setFrameOrigin(NSPoint(x: speedButton.frame.minX - Space.s6 - m.cornerDisc, y: m.titleInset + 2))
        captionsButton.setFrameOrigin(NSPoint(x: muteButton.frame.minX - Space.s6 - m.cornerDisc, y: m.titleInset + 2))
        let labelsEnd = style.showsSoundRow ? (captionsButton.isHidden ? muteButton : captionsButton).frame.minX - Space.s8 : bounds.width - m.titleInset
        let labelWidth = max(0, labelsEnd - m.titleInset)
        // Title, then channel and time, along the bottom left above the progress line.
        // The panel drops it when short; the mini picture always has room for it, as it always did.
        titleLabel.isHidden = !style.standalone && bounds.height < 150
        timeLabel.isHidden = labelWidth < 120
        timeLabel.frame = CGRect(x: m.titleInset, y: m.titleInset, width: labelWidth, height: 14)
        titleLabel.frame = CGRect(x: m.titleInset, y: m.titleInset + 14, width: labelWidth, height: 16)
        CATransaction.commit()
        layoutFailure()
        host?.chromeMoved()
    }

    /// Its foot on the bottom edge at either thickness; `TrackView` draws the line in its middle.
    private func layoutTrack() {
        track.lineHeight = hoverFraction != nil || scrubFraction != nil ? 6 : 4
        track.frame = CGRect(x: 0, y: (track.lineHeight - Self.trackHeight) / 2, width: bounds.width, height: Self.trackHeight)
    }

    /// Clear of the corner discs and the title and time while they're up; 8 in otherwise.
    private func layoutFailure() {
        let m = MiniPictureMetrics.self
        failureView.room = bar.shown ? NSEdgeInsets(top: m.cornerInset + m.cornerDisc, left: 0, bottom: labelsTop, right: 0)
                                     : NSEdgeInsets(top: m.cornerInset, left: 0, bottom: m.cornerInset, right: 0)
    }

    /// The top of the highest label the bar shows (the title, or the time when the title is hidden); 0 with neither.
    private var labelsTop: CGFloat { titleLabel.isHidden ? (timeLabel.isHidden ? 0 : timeLabel.frame.maxY) : titleLabel.frame.maxY }

    /// How far above the bottom edge captions stand: clear of the title and time while they're up, 8 off the edge without them.
    var captionFloor: CGFloat {
        let top = titleLabel.isHidden ? (timeLabel.isHidden ? MiniPictureMetrics.titleInset : timeLabel.frame.maxY) : titleLabel.frame.maxY
        return bar.shown ? top + 6 : 8
    }

    /// Top right, 8 in; below the return disc while the hover chrome is up.
    private func layoutNotices() {
        guard style.showsStatus else { return }
        let m = MiniPictureMetrics.self, top = bar.shown ? m.cornerInset + m.cornerDisc + Space.s8 : m.cornerInset
        notices.frame = CGRect(x: m.cornerInset, y: bounds.height - top - 92, width: max(0, bounds.width - 2 * m.cornerInset), height: 92)
        opening.place(at: NSPoint(x: m.cornerInset, y: bounds.height - top - 24), maxWidth: bounds.width - 2 * m.cornerInset)
    }

    /// What the discs do and say, the failure and the notices follow the model (the host re-runs this on every change it
    /// read, or standing alone the chrome does while on screen), never the clock. Failed where the failure is shown, the
    /// transport goes, as on the stage: there's nothing it could do, and the failure says what can.
    func showPlaybackState() {
        let failure = model.playbackFailure
        let hidesTransport = failure != nil && style.showsStatus
        if style.showsStatus { failureView.show(failure, url: model.currentURL) { [weak self] in self?.host?.perform($0) } }
        for button in [backButton, playButton, forwardButton, muteButton, speedButton] { button.isHidden = hidesTransport }
        let controls = controls, state = controls.state
        for (button, spec) in [(backButton, controls.back), (playButton, controls.playPause(in: state)), (forwardButton, controls.forward)] {
            if button === playButton { button.setPlaySymbol(spec.symbol) } else { button.symbol = spec.symbol }
            button.busy = spec.busy
            button.enabled = spec.enabled
            button.setAccessibilityLabel(spec.label)   // what pressing it does, as the window's own buttons say
            if tagsShown { button.toolTip = spec.help }
        }
        if style.showsSoundRow {
            let mute = controls.mute, captions = controls.captions, speed = controls.speed.value ?? ""
            muteButton.symbol = mute.symbol
            muteButton.setAccessibilityLabel(mute.label)
            let hasCaptions = !hidesTransport && captions != nil
            if captionsButton.isHidden == hasCaptions { captionsButton.isHidden = !hasCaptions; needsLayout = true }
            if let captions {
                captionsButton.symbol = captions.symbol
                captionsButton.setAccessibilityLabel(captions.label)
            }
            if speedButton.title != speed { speedButton.title = speed; needsLayout = true }
            speedButton.setAccessibilityValue(speed)
        }
        track.isHidden = hidesTransport
        if style.showsStatus {
            notices.update(PlayerNotice.current(model))
            let pending = model.loading && model.player.currentItem != nil && model.pendingTitle != model.title ? model.pendingTitle : nil
            if opening.title != pending { opening.title = pending; layoutNotices() }
            setBusy(failure == nil && model.waitsForPicture)
        }
        if let rest {
            restPlaying = state == .playing
            rest.show(state: state, disc: controls.playPause(in: state), title: model.title, listening: model.audioOnlyInstalled)
            updateRest(animated: false)
        }
        if tagsShown { toolTip = failure.map { FailureMessage.summary($0) } ?? model.title }
        // Its clock ticks only while the window can be seen.
        if style.standalone, clockVisible != model.playerWindowVisible { clockVisible = model.playerWindowVisible; clock.setVisible(clockVisible) }
    }

    /// After 450 ms, as on the stage: an ordinary start or seek is over by then.
    private func setBusy(_ busy: Bool) {
        guard busy else { busyDelay?.cancel(); busyDelay = nil; busyRing.show(false); return }
        guard busyDelay == nil else { return }
        busyDelay = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            self?.busyRing.show(true)
        }
    }

    // MARK: Up while the pointer is over the surface: the only time anything here tracks its moves

    /// Up or down at once: the Floating Player's panel says when, from its own pointer tracking.
    func setHovered(_ on: Bool) {
        guard on != bar.shown else { return }
        if on {
            if !style.restLine { clock.start() }
            clock.refresh()
        } else {
            if !style.restLine { clock.stop() }
            hoverFraction = nil
            preview.hide()
            // Closed, hidden or tucked mid-drag: no mouseUp is coming, so the drag ends here without a seek.
            if dragging { dragging = false; scrubFraction = nil }
            scrubSession.reset()
        }
        bar.shown = on
        host?.chromeMoved()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.reduced ? 0 : Motion.fadeSeconds
            context.allowsImplicitAnimation = true
            layoutNotices()
        }
        layoutFailure()
        CATransaction.begin(); CATransaction.setAnimationDuration(Motion.reduced ? 0 : Motion.fadeSeconds)
        bar.layer?.opacity = on ? 1 : 0
        CATransaction.commit()
        if style.standalone {
            updateRest(animated: true)
            updateTrackingAreas()
            // Up, the bar's line and labels catch up (at rest the ticks went to the hairline alone); down, the hairline does.
            if on { clock.refresh() } else { refreshHairline() }
        }
    }

    /// A two-finger swipe's scrub (the model follows it), drawn on the line and the label.
    func showGestureScrub() {
        let duration = clock.duration
        if let swipe = model.gestureScrub, !swipe.lifted, duration > 0 {
            scrub(to: CGFloat(min(1, max(0, swipe.target / duration))))
        } else if scrubFraction != nil {
            scrubFraction = nil
            refreshTrack(); clock.refresh(); updateLabel()
        }
    }

    /// One tick of the clock, once a second and only while it runs. At rest only the hairline hears of it.
    func clockTicked(position: Double, duration: Double) {
        let fraction = duration > 0 ? CGFloat(min(1, max(0, position / duration))) : 0
        hairline?.progress = fraction
        guard bar.shown || !style.standalone else { return }
        refreshTrack()
        if scrubFraction == nil { track.setProgress(fraction) }
        updateLabel()
    }

    private func refreshHairline() {
        let duration = clock.duration
        hairline?.progress = duration > 0 ? CGFloat(min(1, max(0, clock.position / duration))) : 0
    }

    private func refreshTrack() {
        track.configure(chapters: model.chapters, sponsors: model.sponsorSpans, highlight: model.communityMarks.highlight, loop: model.loop, duration: clock.duration,
                        tint: tint, hoverFraction: hoverFraction, overrideFraction: scrubFraction)
        layoutTrack()
        refreshPreview()
    }

    /// The frame where the pointer (or a swipe) is, over it and above the title and time, never past the sides.
    private func refreshPreview() {
        // The middle buttons give way to it: the pointer is on the line, and half a button behind a picture reads as a mistake.
        defer { for button in [backButton, playButton, forwardButton] { button.alphaValue = preview.isShowing ? 0 : 1 } }
        guard let fraction = scrubFraction ?? hoverFraction, clock.duration > 0, !clock.isLive,
              let board = model.info?.storyboard else { preview.hide(); return }
        preview.show(board, at: Double(fraction) * clock.duration, videoAspect: model.videoAspectRatio)
        let inset = MiniPictureMetrics.cornerInset, foot = (titleLabel.isHidden ? timeLabel.frame.maxY : titleLabel.frame.maxY) + Space.s6
        let tallest = max(40, min(bounds.height - foot - inset, 110))
        var width = min(176, max(112, bounds.width * 0.32)), height = width / max(0.1, preview.aspect)
        if height > tallest { height = tallest; width = height * preview.aspect }
        preview.frame = CGRect(x: min(max(fraction * bounds.width - width / 2, inset), bounds.width - inset - width), y: foot, width: width, height: height).integral
    }

    /// A disc's press, as `PlayerControls` has it now. A skip's landing shows on the line at once; a play or pause, or the next
    /// video, doesn't ask the clock, which would wait on the player's lock while it changes state.
    private func press(_ control: KeyPath<PlayerControls, ControlSpec>) {
        let spec = controls[keyPath: control]
        guard spec.enabled else { return }
        spec.perform()
        if spec.id == .back10 || spec.id == .forward10 { clock.refresh() }
    }

    private func updateLabel() {
        let duration = clock.duration
        if titleLabel.stringValue != model.title { titleLabel.stringValue = model.title }
        let channel = model.currentVideo?.channelTitle ?? ""
        if let fraction = scrubFraction ?? hoverFraction, duration > 0 {
            let seconds = Double(fraction) * duration
            let chapter = model.chapters.index(at: seconds).map { model.chapters.chapters[$0].title }
            let sponsor = model.sponsorSpans.first { $0.range.contains(seconds) }?.label
            // A swipe also says how far it has moved; live, where the pointer is says how far behind the edge it is.
            let from = model.gestureScrub.flatMap { $0.lifted || host?.interacting == true ? nil : $0.from }
            timeLabel.stringValue = ScrubLabel.text(seconds: seconds, duration: duration, live: clock.isLive, from: from, chapter: chapter, sponsor: sponsor)
        } else {
            let time = PlaybackClock.timeText(position: clock.position, duration: duration, live: clock.isLive)
            timeLabel.stringValue = [channel, time].filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    /// The line lights up where a press would scrub: not over a button, which takes the press itself.
    func pointerMoved(to point: NSPoint) {
        let fraction = host?.press(at: point, in: bounds.size, scrubs: scrubs) == .scrub && bar.hitTest(point) == nil ? fraction(at: point) : nil
        guard fraction != hoverFraction else { return }
        hoverFraction = fraction
        refreshTrack(); updateLabel()
    }

    private func fraction(at point: NSPoint) -> CGFloat { min(1, max(0, point.x / max(1, bounds.width))) }

    // MARK: Scrubbing: a press on the line, a drag along it, the seek on letting go

    private func scrub(to fraction: CGFloat) {
        scrubFraction = fraction
        refreshTrack()
        track.setProgress(fraction)
        updateLabel()
    }

    /// The pointer's drag, as against a swipe's (which the model already follows).
    private func drag(to fraction: CGFloat) {
        if clock.duration > 0 { scrubSession.move(to: Double(fraction) * clock.duration) }
        scrub(to: fraction)
    }

    func beginScrub(at point: NSPoint) {
        dragging = true
        drag(to: fraction(at: point))
    }

    func dragScrub(to point: NSPoint) { drag(to: fraction(at: point)) }

    func endScrub(at point: NSPoint) {
        dragging = false
        scrubFraction = nil
        let duration = clock.duration
        scrubSession.end(at: duration > 0 ? Double(fraction(at: point)) * duration : nil, from: clock.position) { [weak self] in self?.clock.refresh() }
        pointerMoved(to: point)
        refreshTrack(); clock.refresh()
    }

    // MARK: Standing alone (the mini picture): on screen or not, the pointer, the model and its own clock

    /// The surface is showing. Off screen nothing here runs or can be reached: no tracking, observation or clock, no presses and
    /// nothing for VoiceOver. It hides with its layer, not `isHidden`, which has AppKit look for the next key view and SwiftUI walk
    /// its focus items (`PlayerContainer.shown`).
    private(set) var onScreen = false
    /// One showing: what was armed for an earlier one (an observation, the catching up) stops at the next.
    private var showing = 0
    private var clockVisible = false
    private var restPlaying = true
    private var pointerInside = false
    private var assistive = false
    private var assistiveObservations: [NSKeyValueObservation] = []
    private var leaving: DispatchWorkItem?
    private enum Press { case scrub, picture }
    private var pressing: Press?

    /// Tooltips only while it can be seen: AppKit's tooltip rects ignore a hidden layer and `hitTest`, so a hidden mini's
    /// would pop up over whatever the window shows there.
    private var tagsShown: Bool { style.helpTags && (!style.standalone || onScreen) }
    private func setHelpTags(_ on: Bool) {
        guard style.helpTags else { return }
        closeButton.toolTip = on ? style.close.help : nil
        returnButton.toolTip = on ? style.returning.help : nil
        track.toolTip = on ? "Click or drag to seek" : nil
        if !on { for button in [backButton, playButton, forwardButton] { button.toolTip = nil }; toolTip = nil }
    }

    /// A press on the picture or the line counts on the first click, as the discs' do, when the window isn't key.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setOnScreen(_ on: Bool) {
        guard style.standalone, on != onScreen else { return }
        onScreen = on
        showing &+= 1
        setHelpTags(on)
        if on {
            // A turn later: showing it is part of a Back, whose first frame shouldn't pay for the chrome catching up.
            // The layer stays hidden until then, so the last showing's state (another video, perhaps) never flashes.
            let mine = showing
            DispatchQueue.main.async { [weak self] in
                guard let self, self.onScreen, self.showing == mine else { return }
                if self.style.restLine { self.clock.start() }
                self.observe(mine)
                CATransaction.begin(); CATransaction.setDisableActions(true)
                self.layer?.isHidden = false
                CATransaction.commit()
                self.watchAssistiveTech()
                self.updateTrackingAreas()
            }
        } else {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            layer?.isHidden = true
            CATransaction.commit()
            leaving?.cancel(); leaving = nil
            pointerInside = false; pressing = nil; assistive = false
            assistiveObservations = []
            setHovered(false)
            clock.stop(); clockVisible = false
            updateTrackingAreas()
        }
    }

    /// The model's changes, while on screen. Observation, not a timer: nothing runs until something changes.
    private func observe(_ mine: Int) {
        guard onScreen, showing == mine else { return }
        withObservationTracking { showPlaybackState() } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe(mine) }
        }
    }

    private func watchAssistiveTech() {
        guard style.staysUpForAssistiveTech else { return }
        assistiveObservations = [
            NSWorkspace.shared.observe(\.isVoiceOverEnabled) { [weak self] _, _ in Task { @MainActor [weak self] in self?.assistiveTechChanged() } },
            NSWorkspace.shared.observe(\.isSwitchControlEnabled) { [weak self] _, _ in Task { @MainActor [weak self] in self?.assistiveTechChanged() } },
        ]
        assistiveTechChanged()
    }

    private func assistiveTechChanged() {
        guard onScreen else { return }
        assistive = NSWorkspace.shared.isVoiceOverEnabled || NSWorkspace.shared.isSwitchControlEnabled
        settle()
    }

    /// Up while the pointer is here (and for `leaveDelay` after it goes), a drag is under way, or assistive tech needs it.
    private func settle() {
        let up = pointerInside || pressing == .scrub || assistive
        if up { leaving?.cancel(); leaving = nil; setHovered(true); return }
        guard bar.shown, leaving == nil else { return }
        guard style.leaveDelay > 0 else { setHovered(false); return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.leaving = nil
            if !self.pointerInside && self.pressing != .scrub && !self.assistive { self.setHovered(false) }
        }
        leaving = work
        DispatchQueue.main.asyncAfter(deadline: .now() + style.leaveDelay, execute: work)
    }

    /// At rest and not playing: the picture dimmed with the disc and title. Fades as the chrome comes and goes.
    private func updateRest(animated: Bool) {
        guard let rest else { return }
        CATransaction.begin()
        if animated && !Motion.reduced { CATransaction.setAnimationDuration(Motion.fadeSeconds) } else { CATransaction.setDisableActions(true) }
        rest.setAtRest(!bar.shown, playing: restPlaying)
        hairline?.layer?.opacity = bar.shown ? 0 : 1
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard style.standalone else { return }
        trackingAreas.forEach(removeTrackingArea)
        guard onScreen else { return }
        // In the active app only, as the window's own hover is.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
        if bar.shown { addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInActiveApp, .inVisibleRect], owner: self)) }
    }

    override func mouseEntered(with event: NSEvent) {
        guard style.standalone, onScreen else { return super.mouseEntered(with: event) }
        pointerInside = true
        settle()
    }

    override func mouseExited(with event: NSEvent) {
        guard style.standalone, onScreen else { return super.mouseExited(with: event) }
        pointerInside = false
        settle()
    }

    override func mouseMoved(with event: NSEvent) {
        guard style.standalone, onScreen else { return super.mouseMoved(with: event) }
        pointerMoved(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseDown(with event: NSEvent) {
        guard style.standalone, onScreen else { return super.mouseDown(with: event) }
        // A press is the pointer being here, entry event or not.
        pointerInside = true
        settle()
        let point = convert(event.locationInWindow, from: nil)
        if host?.press(at: point, in: bounds.size, scrubs: scrubs) == .scrub { pressing = .scrub; beginScrub(at: point) } else { pressing = .picture }
    }

    override func mouseDragged(with event: NSEvent) {
        guard style.standalone, pressing == .scrub else { return super.mouseDragged(with: event) }
        // Anywhere, outside the picture and the window too: the press that began here has the pointer until it lets go.
        dragScrub(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        guard style.standalone, let press = pressing else { return super.mouseUp(with: event) }
        pressing = nil
        let point = convert(event.locationInWindow, from: nil)
        switch press {
        case .scrub:
            endScrub(at: point)
            // Let go outside: the exit went by during the drag, and no other comes.
            pointerInside = bounds.contains(point)
            settle()
        case .picture:
            if bounds.contains(point) { host?.returnToPlayer() }
        }
    }

    override func accessibilityChildren() -> [Any]? { style.standalone && !onScreen ? [] : super.accessibilityChildren() }

    // For the checks.
    /// At rest, the disc's glyph (empty while it turns), or nil with no disc.
    var restDisc: String? { rest?.disc }
}

/// Only its buttons take the pointer; the surface underneath handles the rest.
private final class CompactBar: NSView {
    var shown = false
    override var isFlipped: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard shown, let hit = super.hitTest(point), hit is CompactControl else { return nil }
        return hit
    }
}

/// At rest and not playing (paused, opening, failed, finished), the picture dimmed and one disc that says which, with the title
/// along the bottom; listening, a waveform in a corner. Nothing here takes the pointer or is read out: the chrome's controls say it.
private final class CompactRestView: NSView {
    private let dim = CALayer(), scrim = CAGradientLayer()
    private let content = NSView()
    private let discView = CompactButton(symbol: "play.fill", size: MiniPictureMetrics.playDisc, glyph: 16, weight: .semibold, label: "")
    private let title = NSTextField(labelWithString: "")
    private let badge = CompactButton(symbol: "waveform", size: 23, glyph: 11, weight: .medium, label: "")
    private var badgeLow = true
    private(set) var disc: String?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        content.wantsLayer = true
        dim.backgroundColor = NSColor.black.withAlphaComponent(0.2).cgColor
        scrim.colors = [NSColor.black.withAlphaComponent(0.7).cgColor, NSColor.clear.cgColor]
        scrim.startPoint = CGPoint(x: 0.5, y: 0); scrim.endPoint = CGPoint(x: 0.5, y: 1)
        content.layer?.addSublayer(dim)
        content.layer?.addSublayer(scrim)
        content.addSubview(discView)
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.textColor = .white
        title.lineBreakMode = .byTruncatingTail
        content.addSubview(title)
        addSubview(content)
        addSubview(badge)
        content.layer?.opacity = 0
        badge.layer?.opacity = 0
        for view in [discView, badge] { view.setAccessibilityElement(false) }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func accessibilityChildren() -> [Any]? { [] }

    func show(state: PlayState, disc spec: ControlSpec, title text: String, listening: Bool) {
        disc = state == .playing ? nil : spec.symbol
        discView.setPlaySymbol(spec.symbol.isEmpty ? "play.fill" : spec.symbol)
        discView.busy = spec.busy
        if title.stringValue != text { title.stringValue = text }
        badge.isHidden = !listening
        if badgeLow != (state == .playing) { badgeLow = state == .playing; needsLayout = true }
    }

    /// `atRest`: the chrome is down. The dimmed picture only when not playing; the waveform whenever listening.
    func setAtRest(_ atRest: Bool, playing: Bool) {
        content.layer?.opacity = atRest && !playing ? 1 : 0
        badge.layer?.opacity = atRest ? 1 : 0
    }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let m = MiniPictureMetrics.self
        content.frame = bounds
        dim.frame = bounds
        scrim.frame = CGRect(x: 0, y: 0, width: bounds.width, height: min(bounds.height, m.scrimHeight))
        discView.setFrameOrigin(NSPoint(x: bounds.midX - m.playDisc / 2, y: bounds.midY - m.playDisc / 2))
        title.frame = CGRect(x: m.titleInset, y: m.titleInset, width: max(0, bounds.width - 2 * m.titleInset), height: 16)
        // Playing, bottom left; otherwise top left, clear of the title.
        badge.setFrameOrigin(NSPoint(x: m.cornerInset, y: badgeLow ? m.cornerInset : bounds.height - m.cornerInset - badge.frame.height))
        CATransaction.commit()
    }
}

/// How far through the video, along the bottom edge at rest: a layer the clock moves, so nothing else redraws for it.
final class HairlineView: NSView {
    private let fill = CALayer()
    var progress: CGFloat = 0 { didSet { if progress != oldValue { needsLayout = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        fill.backgroundColor = NSColor(TubeStyle.accent).cgColor
        // Only the width animates (the layer's implicit ease), so each second's step creeps rather than ticks.
        fill.actions = ["position": NSNull(), "anchorPoint": NSNull()]
        layer?.addSublayer(fill)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        fill.anchorPoint = .zero
        fill.position = .zero
        fill.bounds = CGRect(x: 0, y: 0, width: bounds.width * progress, height: bounds.height)
    }
}
