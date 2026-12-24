import AppKit
import TubeCore

/// The small players' controls over the picture, at the mini picture's metrics (`MiniPictureMetrics`). While they're up, on a scrim:
/// close and return discs in the top corners, −10 / play / +10 (or next) in the middle, the title and time along the bottom, and
/// the progress line along the bottom edge, which seeks. `FloatingChromeView` and `MiniChromeView` say when that is, and add what's
/// only theirs. In AppKit, since the Floating Player's panel is usually in a background app, where SwiftUI taps and hover can't be
/// relied on. What each control does and says is `PlayerControls`'; the clock pushes progress into layers, and nothing here runs
/// while they're down.
class CompactChromeView: NSView {
    let controls: PlayerControls, clock: PlaybackClock
    var model: PlayerModel { controls.model }
    /// Everything that comes and goes with the pointer.
    let bar = CompactBar()
    private let scrim = CAGradientLayer()
    let track = TrackView()
    let titleLabel = NSTextField(labelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "")
    // What each says comes with the model's state (`showPlaybackState`).
    let closeButton = CompactButton(symbol: "xmark", size: MiniPictureMetrics.cornerDisc, glyph: 11, weight: .medium, label: "")
    let returnButton = CompactButton(symbol: MiniPictureMetrics.returnSymbol, size: MiniPictureMetrics.cornerDisc, glyph: 11, weight: .medium, label: "")
    let backButton = CompactButton(symbol: "gobackward.10", size: MiniPictureMetrics.skipDisc, glyph: 14, weight: .medium, label: "")
    let playButton = CompactButton(symbol: "pause.fill", size: MiniPictureMetrics.playDisc, glyph: 16, weight: .semibold, label: "")
    /// +10, or with something queued the next video.
    let forwardButton = CompactButton(symbol: "goforward.10", size: MiniPictureMetrics.skipDisc, glyph: 14, weight: .medium, label: "")
    /// Over the buttons: it's only there while the pointer is on the line.
    let preview = CompactScrubPreview()
    private var hoverFraction: CGFloat?, scrubFraction: CGFloat?
    /// The pointer is dragging along the line.
    private var dragging = false
    /// A drag along the line: the model hears that one is under way, and letting go where playback already is doesn't seek.
    let scrubSession: ScrubSession
    /// The line sits on the bottom edge, 4 pt and 6 under the pointer, as the transport's.
    private static let trackHeight: CGFloat = 16
    var shown: Bool { bar.shown }
    /// The line is there to press: up, and not gone with the transport for a failure.
    var scrubs: Bool { bar.shown && !track.isHidden }

    init(controls: PlayerControls, clock: PlaybackClock) {
        self.controls = controls; self.clock = clock
        scrubSession = ScrubSession(model: controls.model)
        super.init(frame: NSRect(x: 0, y: 0, width: 480, height: 270))
        wantsLayer = true
        // Drawn on a picture: white on dark in either appearance.
        appearance = NSAppearance(named: .darkAqua)
        scrim.colors = [NSColor.black.withAlphaComponent(0.7).cgColor, NSColor.clear.cgColor]
        scrim.locations = [0, 1]
        scrim.startPoint = CGPoint(x: 0.5, y: 0); scrim.endPoint = CGPoint(x: 0.5, y: 1)   // bottom up, as the view isn't flipped
        bar.wantsLayer = true
        bar.layer?.addSublayer(scrim)
        bar.layer?.opacity = 0
        addSubview(bar)
        track.clock = clock
        track.skip = { [weak self] seconds in self?.model.skip(by: seconds); self?.clock.refresh() }
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.lineBreakMode = .byTruncatingTail
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        timeLabel.textColor = TubeStyle.onVideo(0.7)
        timeLabel.lineBreakMode = .byTruncatingTail
        for view in [track, titleLabel, timeLabel, closeButton, returnButton, backButton, playButton, forwardButton, preview] { bar.addSubview(view) }
        preview.resized = { [weak self] in self?.refreshPreview() }
        backButton.action = { [weak self] in self?.press(\.back) }
        // Its glyph follows the model (`showPlaybackState`), not the press.
        playButton.action = { [weak self] in self?.press(\.playPause) }
        forwardButton.action = { [weak self] in self?.press(\.forward) }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Where the title and time end.
    var labelsEnd: CGFloat { bounds.width - MiniPictureMetrics.titleInset }
    /// The top of the highest label there is (the title, or the time when the title is hidden); 0 with neither.
    var labelsTop: CGFloat { titleLabel.isHidden ? (timeLabel.isHidden ? 0 : timeLabel.frame.maxY) : titleLabel.frame.maxY }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let m = MiniPictureMetrics.self
        bar.frame = bounds
        scrim.frame = CGRect(x: 0, y: 0, width: bounds.width, height: min(bounds.height, m.scrimHeight))
        layoutTrack()
        // The trio a touch above the middle, clear of the title; the corner discs 8 in.
        let middle = bounds.midY + m.titleInset / 2, gap = m.trioSpacing, corner = m.cornerInset + m.cornerDisc
        playButton.setFrameOrigin(NSPoint(x: bounds.midX - m.playDisc / 2, y: middle - m.playDisc / 2))
        backButton.setFrameOrigin(NSPoint(x: bounds.midX - m.playDisc / 2 - gap - m.skipDisc, y: middle - m.skipDisc / 2))
        forwardButton.setFrameOrigin(NSPoint(x: bounds.midX + m.playDisc / 2 + gap, y: middle - m.skipDisc / 2))
        closeButton.setFrameOrigin(NSPoint(x: m.cornerInset, y: bounds.height - corner))
        returnButton.setFrameOrigin(NSPoint(x: bounds.width - corner, y: bounds.height - corner))
        // Title, then channel and time, along the bottom left above the progress line.
        let width = max(0, labelsEnd - m.titleInset)
        timeLabel.isHidden = width < 120
        timeLabel.frame = CGRect(x: m.titleInset, y: m.titleInset, width: width, height: 14)
        titleLabel.frame = CGRect(x: m.titleInset, y: m.titleInset + 14, width: width, height: 16)
        CATransaction.commit()
    }

    /// Its foot on the bottom edge at either thickness; `TrackView` draws the line in its middle.
    private func layoutTrack() {
        track.lineHeight = hoverFraction != nil || scrubFraction != nil ? 6 : 4
        track.frame = CGRect(x: 0, y: (track.lineHeight - Self.trackHeight) / 2, width: bounds.width, height: Self.trackHeight)
    }

    // MARK: What the model says

    /// What the discs do and say follows the model: run again on every change to what it read, never by the clock.
    func showPlaybackState() {
        for (button, spec) in [(backButton, controls.back), (playButton, controls.playPause), (forwardButton, controls.forward)] {
            if button === playButton { button.setPlaySymbol(spec.symbol) } else { button.symbol = spec.symbol }
            button.busy = spec.busy
            button.enabled = spec.enabled
            say(spec.words, on: button)
        }
        say(controls.closing, on: closeButton); say(controls.returning, on: returnButton)
        tag(track, "Click or drag to seek")
    }

    /// What pressing it does, for VoiceOver and as a tooltip, as the window's own buttons say it.
    func say(_ words: (label: String, help: String), on control: CompactControl) {
        control.setAccessibilityLabel(words.label)
        tag(control, words.help)
    }

    func tag(_ view: NSView, _ help: String?) { if view.toolTip != help { view.toolTip = help } }

    /// A control's press, as `PlayerControls` has it now. A skip's landing shows on the line at once; a play or pause, or the next
    /// video, doesn't ask the clock, which would wait on the player's lock while it changes state.
    func press(_ control: KeyPath<PlayerControls, ControlSpec>) {
        let spec = controls[keyPath: control]
        guard spec.enabled else { return }
        spec.perform()
        if spec.id == .back10 || spec.id == .forward10 { clock.refresh() }
    }

    // MARK: Up or down

    /// Up or down at once: when is the surface's to say, from its own tracking of the pointer.
    func setShown(_ on: Bool) {
        guard on != shown else { return }
        if !on {
            hoverFraction = nil
            preview.hide()
            // Closed, hidden or tucked mid-drag: no mouseUp is coming, so the drag ends here without a seek.
            if dragging { dragging = false; scrubFraction = nil }
            scrubSession.reset()
        }
        bar.shown = on
        fade { bar.layer?.opacity = on ? 1 : 0 }
    }

    /// What `change` does to a view's layer eases in, or is there at once under Reduce Motion. Such a layer animates only when
    /// AppKit is told that it may: in a plain transaction it jumps.
    func fade(_ animated: Bool = true, _ change: () -> Void) {
        NSAnimationContext.runAnimationGroup { context in
            context.allowsImplicitAnimation = animated && !Motion.reduced
            context.duration = context.allowsImplicitAnimation ? Motion.fadeSeconds : 0
            change()
        }
    }

    /// One tick of the clock, once a second and only while it runs.
    func clockTicked(position: Double, duration: Double) {
        refreshTrack()
        if scrubFraction == nil { track.setProgress(Self.fraction(position, of: duration)) }
        updateLabel()
    }

    /// How far through; 0 with no length yet.
    static func fraction(_ position: Double, of duration: Double) -> CGFloat { duration > 0 ? CGFloat(min(1, max(0, position / duration))) : 0 }

    private func refreshTrack() {
        track.configure(chapters: model.chapters, sponsors: model.sponsorSpans, highlight: model.communityMarks.highlight, loop: model.loopOnTimeline, duration: clock.duration,
                        hoverFraction: hoverFraction, overrideFraction: scrubFraction)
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
        let inset = MiniPictureMetrics.cornerInset, foot = max(labelsTop, timeLabel.frame.maxY) + Space.s6
        let tallest = max(40, min(bounds.height - foot - inset, 110))
        var width = min(176, max(112, bounds.width * 0.32)), height = width / max(0.1, preview.aspect)
        if height > tallest { height = tallest; width = height * preview.aspect }
        preview.frame = CGRect(x: min(max(fraction * bounds.width - width / 2, inset), bounds.width - inset - width), y: foot, width: width, height: height).integral
    }

    private func updateLabel() {
        let duration = clock.duration
        if titleLabel.stringValue != model.title { titleLabel.stringValue = model.title }
        if let fraction = scrubFraction ?? hoverFraction, duration > 0 {
            let seconds = Double(fraction) * duration
            let chapter = model.chapters.index(at: seconds).map { model.chapters.chapters[$0].title }
            let sponsor = model.sponsorSpans.first { $0.range.contains(seconds) }?.label
            // A swipe also says how far it has moved; live, where the pointer is says how far behind the edge it is.
            let from = model.gestureScrub.flatMap { $0.lifted || dragging ? nil : $0.from }
            timeLabel.stringValue = ScrubLabel.text(seconds: seconds, duration: duration, live: clock.isLive, from: from, chapter: chapter, sponsor: sponsor)
        } else {
            let time = PlaybackClock.timeText(position: clock.position, duration: duration, live: clock.isLive)
            timeLabel.stringValue = [model.currentVideo?.channelTitle ?? "", time].filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    // MARK: Scrubbing: a press on the line, a drag along it, the seek on letting go

    /// A press here is the line's, not the picture's: anywhere in its band along the bottom edge, as on a card's preview.
    func scrubs(at point: NSPoint) -> Bool {
        scrubs && point.y >= 0 && point.y < FloatingGeometry.scrubBand && point.x >= 0 && point.x <= bounds.width
    }

    /// The line lights up where a press would scrub: not over a button, which takes the press itself.
    func pointerMoved(to point: NSPoint) {
        let fraction = scrubs(at: point) && bar.hitTest(point) == nil ? fraction(at: point) : nil
        guard fraction != hoverFraction else { return }
        hoverFraction = fraction
        refreshTrack(); updateLabel()
    }

    private func fraction(at point: NSPoint) -> CGFloat { min(1, max(0, point.x / max(1, bounds.width))) }

    private func scrub(to fraction: CGFloat) {
        scrubFraction = fraction
        refreshTrack()
        track.setProgress(fraction)
        updateLabel()
    }

    func beginScrub(at point: NSPoint) {
        dragging = true
        dragScrub(to: point)
    }

    func dragScrub(to point: NSPoint) {
        let fraction = fraction(at: point)
        if clock.duration > 0 { scrubSession.move(to: Double(fraction) * clock.duration) }
        scrub(to: fraction)
    }

    func endScrub(at point: NSPoint) {
        dragging = false
        scrubFraction = nil
        let duration = clock.duration
        scrubSession.end(at: duration > 0 ? Double(fraction(at: point)) * duration : nil, from: clock.position) { [weak self] in self?.clock.refresh() }
        pointerMoved(to: point)
        refreshTrack(); clock.refresh()
    }

    /// A two-finger swipe's scrub, which the model already follows, drawn on the line and the label.
    func showGestureScrub() {
        if let swipe = model.gestureScrub, !swipe.lifted, clock.duration > 0 {
            scrub(to: Self.fraction(swipe.target, of: clock.duration))
        } else if scrubFraction != nil {
            scrubFraction = nil
            refreshTrack(); clock.refresh(); updateLabel()
        }
    }
}

/// Only its buttons take the pointer; the surface underneath handles the rest.
final class CompactBar: NSView {
    var shown = false
    override var isFlipped: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard shown, let hit = super.hitTest(point), hit is CompactControl else { return nil }
        return hit
    }
}
