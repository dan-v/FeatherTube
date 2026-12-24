import AVFoundation
import AppKit
import SwiftUI
import TubeCore

/// The floating player's content: the video, captions and the compact chrome (`CompactChromeView`), which shows the mini picture's
/// controls while the pointer is over it. The panel's own behaviour is here: dragging, resizing, the tucked sliver, a drop, the
/// right-click menu, and the pointer's comings and goings, which arm the hot keys and the peek.
final class FloatingStageView: NSView {
    private enum Interaction {
        case drag(start: NSRect, from: NSPoint, moved: Bool)
        case resize(start: NSRect, from: NSPoint, x: Int, y: Int)
        case scrub
    }
    let videoLayer = AVPlayerLayer()
    let chrome: CompactChromeView
    private let captionHost: NSView
    /// How far the captions stand above the bottom edge: clear of the title and time while the hover bar is up.
    private let captionLift: FloatingCaptionLift
    private let sliverTab = CALayer()
    /// While a video is dragged over the picture: the over-video hover wash and a dashed white edge.
    private let dropWash = FloatingDropWash()
    private var tuckedEdge: FloatingEdge?
    private weak var owner: FloatingPlayer?
    private var interaction: Interaction?
    private var hovered = false
    private(set) var assistive: AssistiveTech?
    private var movedTracking: NSTrackingArea?
    var interacting: Bool { interaction != nil }
    // The chrome's, for the checks.
    var playButton: CompactButton { chrome.playButton }
    var muteButton: CompactButton { chrome.muteButton }
    var captionsButton: CompactButton { chrome.captionsButton }
    var speedButton: CompactPillButton { chrome.speedButton }
    var scrubSession: ScrubSession { chrome.scrubSession }

    init(player: AVPlayer, owner: FloatingPlayer) {
        self.owner = owner
        let lift = FloatingCaptionLift()
        captionLift = lift
        captionHost = PassThroughHost(rootView: FloatingCaptions(model: owner.model, lift: lift))
        chrome = CompactChromeView(model: owner.model, clock: owner.clock)
        super.init(frame: NSRect(x: 0, y: 0, width: 480, height: 270))
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.cornerRadius = Radius.card
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.white.withAlphaComponent(0.10).cgColor
        videoLayer.videoGravity = .resizeAspect
        layer?.addSublayer(videoLayer)
        addSubview(captionHost)
        chrome.host = self
        chrome.frame = bounds
        chrome.autoresizingMask = [.width, .height]
        addSubview(chrome)
        sliverTab.backgroundColor = NSColor.white.withAlphaComponent(0.75).cgColor
        sliverTab.isHidden = true
        layer?.addSublayer(sliverTab)
        dropWash.isHidden = true
        addSubview(dropWash)
        registerForDraggedTypes([.URL, .string])

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Floating Player")
        assistive = AssistiveTech { [weak self] in self?.showChrome() }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        videoLayer.frame = bounds
        captionHost.frame = bounds.insetBy(dx: 8, dy: 0)
        chrome.frame = bounds
        layoutSliverTab()
        dropWash.frame = bounds
        CATransaction.commit()
    }

    /// What the discs do and say, the failure and the notices follow the model (`FloatingPlayer.observePlayback`), never the clock.
    func showPlaybackState() { chrome.showPlaybackState() }

    /// While tucked: a small handle in the strip that's still on screen, in place of the picture that has let go.
    func setTucked(_ edge: FloatingEdge?) {
        tuckedEdge = edge
        captionHost.isHidden = edge != nil
        sliverTab.isHidden = edge == nil
        needsLayout = true
        showChrome()
    }

    private func layoutSliverTab() {
        let long = min(44, bounds.height * 0.3), thick: CGFloat = 3, strip = FloatingGeometry.sliver
        sliverTab.cornerRadius = thick / 2
        switch tuckedEdge {
        case .left: sliverTab.frame = CGRect(x: bounds.width - strip / 2 - thick / 2, y: bounds.midY - long / 2, width: thick, height: long)
        case .right: sliverTab.frame = CGRect(x: strip / 2 - thick / 2, y: bounds.midY - long / 2, width: thick, height: long)
        case .bottom: sliverTab.frame = CGRect(x: bounds.midX - long / 2, y: bounds.height - strip / 2 - thick / 2, width: long, height: thick)
        case nil: break
        }
    }

    // MARK: Hover: the only time anything here tracks or ticks

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        movedTracking = nil
        if hovered { addMovedTracking() }
    }

    private func addMovedTracking() {
        guard movedTracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area); movedTracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        if tuckedEdge != nil { owner?.pointerEnteredSliver() } else { setHovered(true) }
    }
    override func mouseExited(with event: NSEvent) {
        owner?.pointerLeftSliver()
        if interaction == nil { setHovered(false) }
    }
    override func mouseMoved(with event: NSEvent) {
        owner?.evaluatePeek()
        chrome.pointerMoved(to: convert(event.locationInWindow, from: nil))
    }

    func setHovered(_ on: Bool) {
        guard on != hovered else { showChrome(); return }
        hovered = on
        if on {
            addMovedTracking()
        } else {
            owner?.stopWatchingModifiers()
            if let movedTracking { removeTrackingArea(movedTracking) }
            movedTracking = nil
            // Closed or tucked mid-drag: no mouseUp is coming, so the drag ends here without a seek.
            if case .scrub = interaction { interaction = nil }
        }
        showChrome()
        if on { owner?.startWatchingModifiers() }
    }

    private func showChrome() { chrome.setHovered(hovered || tuckedEdge == nil && assistive?.on == true) }

    /// The panel is closing, and takes the controls and their clock with it, whatever kept them up.
    func retire() {
        assistive = nil
        setHovered(false)
    }

    // MARK: Trackpad: a sideways swipe scrubs (on the bar's own track and label), up and down change the volume

    override func scrollWheel(with event: NSEvent) {
        guard tuckedEdge == nil, interaction == nil, let owner, PlayerGestures.scroll(event, model: owner.model, surface: .floating) else {
            super.scrollWheel(with: event); return
        }
        if let swipe = owner.model.gestureScrub, !swipe.lifted, owner.clock.duration > 0, !hovered { setHovered(true) }
        chrome.showGestureScrub()
    }

    /// One tick of the clock, once a second and only while hovered.
    func clockTicked(position: Double, duration: Double) { chrome.clockTicked(position: position, duration: duration) }

    private func press(at point: NSPoint) -> FloatingPress {
        FloatingGeometry.press(at: point, in: bounds.size, scrubs: chrome.scrubs)
    }

    // MARK: Pressing

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let owner else { return nil }
        let menu = MenuEntries.menu(owner.contextMenuEntries())
        return menu
    }

    override func rightMouseDown(with event: NSEvent) {
        owner?.cancelSpring()
        super.rightMouseDown(with: event)
        owner?.settle(animated: true)   // on to where it was going; and the menu took the pointer's events while it was open
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        if tuckedEdge != nil { owner?.untuck(); return }
        owner?.cancelSpring()
        let point = convert(event.locationInWindow, from: nil)
        switch press(at: point) {
        case .resize(let x, let y): interaction = .resize(start: window.frame, from: NSEvent.mouseLocation, x: x, y: y)
        case .scrub:
            interaction = .scrub
            chrome.beginScrub(at: chrome.convert(point, from: self))
        case .move: interaction = .drag(start: window.frame, from: NSEvent.mouseLocation, moved: false)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let interaction, let window, let owner else { return }
        let now = NSEvent.mouseLocation
        switch interaction {
        case .scrub:
            chrome.dragScrub(to: chrome.convert(event.locationInWindow, from: nil))
        case .drag(let start, let from, let moved):
            let dx = now.x - from.x, dy = now.y - from.y
            guard moved || hypot(dx, dy) > 4 else { return }
            self.interaction = .drag(start: start, from: from, moved: true)
            window.setFrameOrigin(NSPoint(x: start.minX + dx, y: start.minY + dy))
        case .resize(let start, let from, let x, let y):
            let visible = window.screen?.visibleFrame ?? start
            let frame = FloatingGeometry.resized(start, dx: now.x - from.x, dy: now.y - from.y, x: x, y: y, aspect: owner.model.videoAspectRatio, in: visible)
            window.setFrame(frame, display: true)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let current = interaction, let window, let owner else { return }
        interaction = nil
        switch current {
        case .scrub:
            chrome.endScrub(at: chrome.convert(event.locationInWindow, from: nil))
            // Let go outside the window, as is easy from its bottom edge: the exit went by during the drag and no other comes.
            owner.settle(animated: true)
        case .drag(_, _, let moved):
            guard !moved else { owner.dropped(frame: window.frame); return }
            owner.settle(animated: true)   // the press stopped it on its way
            PlayerControls(model: owner.model, surface: .floating).clickPicture(event.clickCount) { owner.returnToMain() }
        case .resize:
            owner.resized(to: window.frame)
        }
    }

    #if DEBUG || DEV_HARNESS
    var captionBottom: CGFloat { captionLift.bottom }
    var harnessSummary: String { "hovered=\(hovered) controls=\(chrome.shown) playSymbol=\(playButton.symbol) layerHasPlayer=\(videoLayer.player != nil) ready=\(videoLayer.isReadyForDisplay) trackingAreas=\(trackingAreas.count) captionBottom=\(captionLift.bottom)" }
    #endif
}

extension FloatingStageView: CompactChromeHost {
    func press(at point: NSPoint, in size: NSSize, scrubs: Bool) -> FloatingPress {
        FloatingGeometry.press(at: convert(point, from: chrome), in: bounds.size, scrubs: scrubs)
    }
    func close() { owner?.closeButton() }
    func returnToPlayer() { owner?.returnToMain() }
    func showMenu(_ entries: [MenuEntry], from view: NSView) { owner?.showMenu(entries, from: view) }
    func perform(_ action: PlaybackFailureAction) { owner?.perform(action) }
    /// Above the highest label the bar shows (the title, or the time when the title is hidden), or 8 off the edge without it.
    func chromeMoved() {
        let lift = chrome.captionFloor
        if captionLift.bottom != lift { withAnimation(Motion.settle) { captionLift.bottom = lift } }
    }
}

// MARK: Dropping a video on the picture

extension FloatingStageView {
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let accepts = owner?.acceptsDrop(sender.draggingPasteboard) == true
        dropWash.isHidden = !accepts
        return accepts ? .copy : []
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { dropWash.isHidden ? [] : .copy }
    override func draggingExited(_ sender: NSDraggingInfo?) { dropWash.isHidden = true }
    override func draggingEnded(_ sender: NSDraggingInfo) { dropWash.isHidden = true }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropWash.isHidden = true
        return owner?.receiveDrop(sender.draggingPasteboard) == true
    }
}

private final class FloatingDropWash: NSView {
    private let edge = CAShapeLayer()
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
        edge.fillColor = nil
        edge.strokeColor = NSColor.white.withAlphaComponent(0.6).cgColor
        edge.lineWidth = 1.5
        edge.lineDashPattern = [5, 4]
        layer?.addSublayer(edge)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let inset = bounds.insetBy(dx: Space.s6, dy: Space.s6)
        edge.frame = bounds
        edge.path = CGPath(roundedRect: inset, cornerWidth: Radius.control, cornerHeight: Radius.control, transform: nil)
        CATransaction.commit()
    }
}

@MainActor @Observable
final class FloatingCaptionLift {
    var bottom: CGFloat = 8
}

/// Captions drawn as everywhere else in the app, lifted clear of the hover bar's labels while it's up, and the volume level
/// after a scroll. Nothing here takes the pointer.
private struct FloatingCaptions: View {
    let model: PlayerModel
    let lift: FloatingCaptionLift
    var body: some View {
        GeometryReader { proxy in
            VStack {
                Spacer(minLength: 0)
                CaptionOverlay(captions: model.captions, height: proxy.size.height)
            }.frame(maxWidth: .infinity).padding(.bottom, lift.bottom)
        }
        .overlay(alignment: .top) { VolumeHUD(model: model).padding(.top, 10) }
    }
}

private final class PassThroughHost<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

#if DEBUG || DEV_HARNESS
extension FloatingPlayer {
    /// `floating open|close|return|state|hover on|off|corner NAME|tuck|untuck|dodge`.
    func harnessCommand(_ args: [String]) -> String {
        switch args.first ?? "state" {
        case "open": open()
        case "close": close()
        case "return": returnToMain()
        case "hover": stage?.setHovered(args.dropFirst().first == "on")
        case "corner": if let corner = args.dropFirst().first.flatMap(FloatingCorner.init(rawValue:)) { send(to: corner) }
        case "tuck": tuck()
        case "untuck": untuck()
        case "dodge": dodge()
        case "state": break
        default: return "unknown"
        }
        return harnessState
    }

    var harnessState: String {
        guard let panel, let stage else { return "open=false spot=\(spot.x),\(spot.y) long=\(longSide) inlineLayerAttached=\(model.surfaces.layerAttached) clock=\(clock.isTicking) showing=\(model.showingPlayer) wants=\(model.wantsToPlay) rate=\(model.player.rate) appActive=\(NSApp.isActive)" }
        let screens = NSScreen.screens.map { "\(Int($0.visibleFrame.minX)),\(Int($0.visibleFrame.minY)) \(Int($0.visibleFrame.width))x\(Int($0.visibleFrame.height))" }.joined(separator: " | ")
        return "open=true visible=\(panel.isVisible) frame=\(Int(panel.frame.minX)),\(Int(panel.frame.minY)) \(Int(panel.frame.width))x\(Int(panel.frame.height)) spot=\(spot.x),\(spot.y) long=\(longSide) tucked=\(tuckedEdge?.rawValue ?? "no") peeking=\(peeking) ignores=\(panel.ignoresMouseEvents) alpha=\(panel.alphaValue) hotkey=\(hotKey.isHeld) key=\(panel.isKeyWindow) canKey=\(panel.canBecomeKey) nonactivating=\(panel.styleMask.contains(.nonactivatingPanel)) appActive=\(NSApp.isActive) level=\(panel.level.rawValue) behavior=\(panel.collectionBehavior.rawValue) reduced=\(Motion.reduced) clock=\(clock.isTicking) inlineWantedSurface=\(model.surfaces.pictureNeeded) showing=\(model.showingPlayer) wants=\(model.wantsToPlay) rate=\(model.player.rate) \(stage.harnessSummary) screens=[\(screens)]"
    }
}
#endif
