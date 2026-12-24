import AppKit
import Observation
import TubeCore

/// The mini picture's controls, and what it's doing at rest: how far through it is, along the bottom edge, and while it isn't playing
/// the picture dimmed under a disc that says why. It follows the pointer itself, and while it's on screen the model, with a clock of
/// its own.
final class MiniChromeView: CompactChromeView {
    private weak var app: AppModel?
    private let rest = MiniRestView(), hairline = HairlineView()
    private var playing = true

    init(app: AppModel) {
        self.app = app
        let model = app.playback
        // The disc on a failed video goes to the watch page, where the failure says what can be done.
        super.init(controls: PlayerControls(model: model, surface: .mini, showFailure: { [weak app] in app?.showPlayer() }), clock: PlaybackClock(model: model))
        // Its own corners: SwiftUI's clip may not reach a hosted view's layers.
        layer?.cornerRadius = Radius.card
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        hairline.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.22).cgColor
        for view in [rest, hairline] { addSubview(view, positioned: .below, relativeTo: bar) }
        closeButton.action = { [weak app] in app?.playback.stop() }
        returnButton.action = { [weak app] in app?.returnToPlayer() }
        _ = clock.addSink { [weak self] position, duration in self?.clockTicked(position: position, duration: duration) }
        layer?.isHidden = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        rest.frame = bounds
        hairline.frame = CGRect(x: 0, y: 0, width: bounds.width, height: MiniPictureMetrics.progress)
        CATransaction.commit()
    }

    // MARK: On screen or not

    /// The mini picture is showing. Off screen nothing here runs or can be reached: no tracking, observation or clock, no presses and
    /// nothing for VoiceOver. It hides with its layer, not `isHidden`, which has AppKit look for the next key view and SwiftUI walk
    /// its focus items (`PlayerContainer.shown`).
    private(set) var onScreen = false
    /// One showing: what was armed for an earlier one (an observation, the catching up) stops at the next.
    private var showing = 0
    private(set) var assistive: AssistiveTech?

    func setOnScreen(_ on: Bool) {
        guard on != onScreen else { return }
        onScreen = on
        showing &+= 1
        if on {
            // A turn later: showing it is part of a Back, whose first frame shouldn't pay for the controls catching up.
            // The layer stays hidden until then, so the last showing's state (another video, perhaps) never flashes.
            let mine = showing
            DispatchQueue.main.async { [weak self] in
                guard let self, self.onScreen, self.showing == mine else { return }
                self.clock.start()
                self.observe(mine)
                self.setLayerHidden(false)
                self.assistive = AssistiveTech { [weak self] in self?.settle() }
                self.settle()
                self.updateTrackingAreas()
            }
        } else {
            setLayerHidden(true)
            // AppKit's tooltip rects ignore a hidden layer and `hitTest`, so they'd pop up over whatever the window shows here.
            for view in [closeButton, returnButton, backButton, playButton, forwardButton, track, self] { tag(view, nil) }
            leaving?.cancel(); leaving = nil
            pointerInside = false; pressing = nil; assistive = nil
            setShown(false)
            clock.stop()
            updateTrackingAreas()
        }
    }

    private func setLayerHidden(_ hidden: Bool) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer?.isHidden = hidden
        CATransaction.commit()
    }

    override func accessibilityChildren() -> [Any]? { onScreen ? super.accessibilityChildren() : [] }

    /// The model's changes, while on screen. Observation, not a timer: nothing runs until something changes.
    private func observe(_ mine: Int) {
        guard onScreen, showing == mine else { return }
        withObservationTracking { showPlaybackState() } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe(mine) }
        }
    }

    override func showPlaybackState() {
        super.showPlaybackState()
        let state = controls.state
        playing = state == .playing
        rest.show(state: state, disc: controls.playPause(in: state), title: model.title, listening: model.audioOnlyInstalled)
        updateRest(animated: false)
        // Too small for much of the title, and with no room to say what went wrong.
        tag(self, model.playbackFailure.map { FailureMessage.summary($0) } ?? model.title)
        // Its clock ticks only while the window can be seen.
        clock.setVisible(model.playerWindowVisible)
    }

    // MARK: Up while the pointer is here, and a moment after

    private var pointerInside = false
    private enum Press { case scrub, picture }
    private var pressing: Press?
    private var leaving: DispatchWorkItem?

    /// Something keeps them up: the pointer here, a drag along the line, or assistive tech.
    private var wanted: Bool { pointerInside || pressing == .scrub || assistive?.on == true }
    /// Up while they're wanted, and for 0.6 s after, so passing over the edge doesn't flicker them.
    private func settle() {
        if wanted { leaving?.cancel(); leaving = nil; setShown(true); return }
        guard shown, leaving == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.leaving = nil
            if !self.wanted { self.setShown(false) }
        }
        leaving = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    override func setShown(_ on: Bool) {
        guard on != shown else { return }
        super.setShown(on)
        updateRest(animated: true)
        updateTrackingAreas()
        // The line and the labels catch up: at rest the ticks went to the hairline alone.
        if on { clock.refresh() }
    }

    /// Fades as the controls come and go.
    private func updateRest(animated: Bool) {
        CATransaction.begin()
        if animated && !Motion.reduced { CATransaction.setAnimationDuration(Motion.fadeSeconds) } else { CATransaction.setDisableActions(true) }
        rest.setAtRest(!shown, playing: playing)
        hairline.layer?.opacity = shown ? 0 : 1
        CATransaction.commit()
    }

    /// At rest only the hairline hears of it.
    override func clockTicked(position: Double, duration: Double) {
        hairline.progress = Self.fraction(position, of: duration)
        if shown { super.clockTicked(position: position, duration: duration) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        guard onScreen else { return }
        // In the active app only, as the window's own hover is.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
        if shown { addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInActiveApp, .inVisibleRect], owner: self)) }
    }

    override func mouseEntered(with event: NSEvent) {
        guard onScreen else { return }
        pointerInside = true
        settle()
    }

    override func mouseExited(with event: NSEvent) {
        pointerInside = false
        settle()
    }

    override func mouseMoved(with event: NSEvent) { pointerMoved(to: convert(event.locationInWindow, from: nil)) }

    // MARK: Pressing

    /// Every press on the picture, while it's on screen: a control's, the line's or, elsewhere, the picture's own.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard onScreen, frame.contains(point), let hit = super.hitTest(point) else { return nil }
        return hit is CompactControl ? hit : self
    }

    /// It counts on the first click, as the discs' do, when the window isn't key.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        // A press is the pointer being here, entry event or not.
        pointerInside = true
        settle()
        let point = convert(event.locationInWindow, from: nil)
        if scrubs(at: point) { pressing = .scrub; beginScrub(at: point) } else { pressing = .picture }
    }

    /// Anywhere, outside the picture and the window too: the press that began here has the pointer until it lets go.
    override func mouseDragged(with event: NSEvent) {
        if pressing == .scrub { dragScrub(to: convert(event.locationInWindow, from: nil)) }
    }

    override func mouseUp(with event: NSEvent) {
        guard let press = pressing else { return }
        pressing = nil
        let point = convert(event.locationInWindow, from: nil)
        switch press {
        case .scrub:
            endScrub(at: point)
            // Let go outside: the exit went by during the drag, and no other comes.
            pointerInside = bounds.contains(point)
            settle()
        case .picture:
            if bounds.contains(point) { app?.returnToPlayer() }
        }
    }

    // For the checks.
    /// At rest, the disc's glyph (empty while it turns), or nil with no disc.
    var restDisc: String? { rest.disc }
}

/// At rest and not playing (paused, opening, failed, finished), the picture dimmed and one disc that says which, with the title
/// along the bottom; listening, a waveform in a corner. Nothing here takes the pointer or is read out: the chrome's controls say it.
private final class MiniRestView: NSView {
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
private final class HairlineView: NSView {
    private let fill = CALayer()
    var progress: CGFloat = 0 { didSet { if progress != oldValue { needsLayout = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        fill.backgroundColor = NSColor(TubeStyle.progress).cgColor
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
