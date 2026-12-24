import AVFoundation
import AppKit
import QuartzCore
import SwiftUI
import TubeCore

/// Video fullscreen with its own animation. A borderless window covering the screen holds a second player
/// layer on the same AVPlayer; the video starts exactly over the inline player and grows to fill the
/// screen while the backdrop fades to black, and on exit settles back into the player's current spot. The
/// main window never changes layout, and every frame of the motion is a Core Animation spring on the GPU
/// (no window resizing, no relayout), so it runs at the display's full refresh rate.
@MainActor
final class VideoFullscreen: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var stage: FullscreenStageView?
    /// The fullscreen picture while it's up.
    var videoLayer: AVPlayerLayer? { stage?.videoLayer }
    private weak var inline: PlayerContainer?
    private var keyMonitor: Any?
    private var gestureMonitor: Any?
    private var readyObservation: NSKeyValueObservation?
    private var savedPresentation: NSApplication.PresentationOptions = []
    private var visibilityObserver: NSObjectProtocol?
    private var exiting = false
    private weak var model: PlayerModel?
    private weak var returnWindow: NSWindow?
    private let state = FullscreenState()
    /// The inline player's key handling, reused for the fullscreen window (Space, J/L, arrows, Esc…).
    var handleKey: ((NSEvent) -> Bool)?

    var isActive: Bool { window != nil }

    /// `app`: the end screen's suggestions and what playing one does, as on the stage.
    func enter(model: PlayerModel, app: AppModel, from inline: PlayerContainer) {
        guard window == nil, let mainWindow = inline.window, let screen = mainWindow.screen ?? NSScreen.main else { return }
        self.model = model; self.inline = inline
        returnWindow = mainWindow
        exiting = false
        model.surfaces.fullScreenStageUp = true

        let stage = FullscreenStageView(player: model.player)
        stage.aspect = model.videoAspectRatio; stage.housing = screen.safeAreaInsets.top
        stage.clicked = { [weak model] count in
            guard let model else { return }
            PlayerControls(model: model, surface: .fullScreen).clickPicture(count) { model.toggleFullScreen() }
        }
        stage.pointerMoved = { [weak self, weak model] in
            model?.pointerOverPicture()
            self?.state.pointerMoved()
        }
        self.stage = stage

        let window = FullscreenWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        window.title = model.currentVideo?.title ?? "Video"
        window.delegate = self
        window.contentView = NSHostingView(rootView: FullscreenPlayerView(model: model, stage: stage, state: state).environment(app))
        window.setFrame(screen.frame, display: false)
        self.window = window
        state.presented = false; state.filled = false; state.controls.pointerOnControls = false   // the last visit's

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak window] event in
            guard let self, let window, event.window === window else { return event }
            self.state.pointerMoved()
            return self.handleKey?(event) == true ? nil : event
        }
        // A sideways swipe scrubs and up and down change the volume (nothing here scrolls); a pinch fills the screen and back,
        // and a pinch in from fitting leaves full screen.
        gestureMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { [weak self, weak window] event in
            guard let self, let window, event.window === window, let model = self.model else { return event }
            if event.type == .magnify { self.pinched(event); return nil }
            return PlayerGestures.scroll(event, model: model, surface: .fullScreen) ? nil : event
        }

        // Start once the new layer has a picture, so the video never flashes black as it lifts off.
        var started = false
        let start: @MainActor @Sendable () -> Void = { [weak self, weak window, weak stage] in
            guard !started, let self, let window, let stage, self.window === window, !self.exiting else { return }
            started = true
            self.readyObservation = nil
            // Lay the window out first: measured before layout, the stage had no size and the zoom had nothing to animate.
            window.contentView?.layoutSubtreeIfNeeded()
            if stage.bounds.isEmpty, let content = window.contentView { stage.frame = content.bounds }
            stage.place(at: self.inlineVideoRect(in: window))
            window.orderFront(nil)
            window.makeKey()
            window.makeFirstResponder(stage)
            window.displayIfNeeded()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            inline.videoLayer.opacity = 0   // the picture is "lifted out" of the player
            CATransaction.commit()
            // Begin once the window server is actually showing the window (video still in the player's spot);
            // an animation started earlier ran while the window wasn't visible yet and looked like a jump.
            var begun = false
            let begin: @MainActor @Sendable () -> Void = { [weak self] in
                guard !begun, let self, self.window === window, !self.exiting else { return }
                begun = true
                self.beginZoomIn(stage)
            }
            // From then on it says whether anyone can see the picture: another app over the whole of it, or this one hidden.
            visibilityObserver = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    let visible = window.occlusionState.contains(.visible)
                    if begun { self?.model?.surfaces.fullScreenChanged(visible: visible) } else if visible { begin() }
                }
            }
            if window.occlusionState.contains(.visible) { DispatchQueue.main.async { begin() } }
            else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { begin() } }
        }
        readyObservation = stage.videoLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { layer, _ in
            guard layer.isReadyForDisplay else { return }
            Task { @MainActor in start() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { start() }
    }

    private var pinchStart = 0.0, pinchSum = 0.0

    /// Follows the fingers between fitting and filling the screen, then settles on the nearer one; pinching in from fitting
    /// leaves full screen. Under Reduce Motion the picture doesn't follow: it changes once, when the fingers lift.
    private func pinched(_ event: NSEvent) {
        guard let stage, let model, state.presented, !exiting else { return }
        if event.phase.contains(.began) { pinchStart = stage.fill; pinchSum = 0 }
        pinchSum += Double(event.magnification)
        let canFill = stage.fillScale > 1.01
        guard event.phase.contains(.ended) || event.phase.contains(.cancelled) else {
            if canFill, !Motion.reduced { stage.setFill(PinchFill.live(from: pinchStart, pinch: pinchSum), animated: false) }
            return
        }
        let cancelled = event.phase.contains(.cancelled)
        settlePinch(cancelled ? 0 : pinchSum, from: pinchStart, stage: stage, model: model)   // cancelled: back where it began
        pinchSum = 0
    }

    private func settlePinch(_ pinch: Double, from start: Double, stage: FullscreenStageView, model: PlayerModel) {
        var outcome = PinchFill.settle(from: start, pinch: pinch)
        if outcome == .fill, stage.fillScale <= 1.01 { outcome = .fit }
        switch outcome {
        case .fit: stage.setFill(0, animated: true)
        case .fill: stage.setFill(1, animated: true)
        case .leaveFullScreen: model.toggleFullScreen()
        }
        withAnimation(Motion.settle) { state.filled = outcome == .fill }
    }

    private func beginZoomIn(_ stage: FullscreenStageView) {
        stage.zoom(toFull: true) { [weak self] in
            // An exit that began mid-zoom replaced this animation; don't bring controls back over it.
            guard let self, !self.exiting else { return }
            // Menu bar and Dock tuck away only after the zoom has landed, so they never delay or fight it.
            self.savedPresentation = NSApp.presentationOptions
            NSApp.presentationOptions = [.autoHideDock, .autoHideMenuBar]
            withAnimation(Motion.fade) { self.state.presented = true }
            self.state.pointerMoved()
            #if DEBUG || DEV_HARNESS
            DevHarness.fullScreenControls = { [weak self] args in
                guard let self else { return "gone" }
                self.state.controls.pointerOnControls = args.first == "hold"
                if args.first == "hide" { self.state.controls.pointerLeft() } else { self.state.pointerMoved() }
                return "ok fullscreen visible=\(self.state.controls.visible) filled=\(self.state.filled)"
            }
            #endif
        }
    }

    func exit() {
        guard let window, let stage, !exiting else { return }
        exiting = true
        withAnimation(Motion.exit) { state.presented = false }
        stage.aspect = model?.videoAspectRatio ?? stage.aspect
        // Back to wherever the player is now (the window may have moved or resized meanwhile).
        let target = inlineVideoRect(in: window)
        // Held strongly: closing the video from full screen dismantles the player view that owns this, and the window, the Dock
        // and menu bar, the monitors and `fullScreenStageUp` must still be put back when the zoom ends.
        stage.zoom(toFull: false, target: target) { self.finish() }
    }

    func windowWillClose(_ notification: Notification) { finish() }

    /// The video's rectangle inside the inline player, in the fullscreen window's coordinates.
    private func inlineVideoRect(in window: NSWindow) -> CGRect {
        guard let inline, let mainWindow = inline.window else { return window.contentView?.bounds ?? .zero }
        let onScreen = mainWindow.convertToScreen(inline.convert(inline.bounds, to: nil))
        let local = window.convertFromScreen(onScreen)
        return FullscreenStageView.fit(aspect: model?.videoAspectRatio ?? 16 / 9, in: local)
    }

    /// The fullscreen window leaves and the inline picture, identical underneath, comes back.
    private func finish() {
        guard let window else { return }
        self.window = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let gestureMonitor { NSEvent.removeMonitor(gestureMonitor) }
        keyMonitor = nil; gestureMonitor = nil; readyObservation = nil
        #if DEBUG || DEV_HARNESS
        DevHarness.fullScreenControls = nil
        #endif
        CATransaction.begin(); CATransaction.setDisableActions(true)
        inline?.videoLayer.opacity = 1
        CATransaction.commit()
        NSApp.presentationOptions = savedPresentation
        savedPresentation = []
        if let visibilityObserver { NotificationCenter.default.removeObserver(visibilityObserver) }
        visibilityObserver = nil
        window.delegate = nil
        window.orderOut(nil)
        stage?.videoLayer.player = nil; stage = nil
        window.contentView = nil
        window.close()   // remove the retired borderless window from AppKit and accessibility
        returnWindow?.makeKeyAndOrderFront(nil)
        #if DEV_HARNESS
        // The harness runs in the background, where the line above sends the window behind the active app.
        if !NSApp.isActive { returnWindow?.orderFrontRegardless() }
        #endif
        exiting = false
        if model?.fullScreenMode == true { model?.surfaces.fullScreen = false }
        model?.surfaces.fullScreenStageUp = false
    }
}

/// Borderless windows can't become key by default; this one takes keys for the player.
private final class FullscreenWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// The black backdrop and the video, animated as layers.
final class FullscreenStageView: NSView {
    let videoLayer = AVPlayerLayer()
    private let backdrop = CALayer()
    var aspect: CGFloat = 16 / 9
    /// The strip at the screen's top that the camera sits in. None on most screens.
    var housing: CGFloat = 0 { didSet { needsLayout = true } }
    var clicked: ((Int) -> Void)?
    var pointerMoved: (() -> Void)?
    private var animating = false
    /// 0 fits the screen, 1 fills it (cropping), and anything between while a pinch follows the fingers.
    private(set) var fill = 0.0
    override var acceptsFirstResponder: Bool { true }

    init(player: AVPlayer) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        backdrop.backgroundColor = NSColor.black.cgColor
        backdrop.opacity = 0
        videoLayer.player = player
        videoLayer.videoGravity = .resizeAspect
        layer?.addSublayer(backdrop)
        layer?.addSublayer(videoLayer)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Video player, full screen")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    nonisolated static func fit(aspect: CGFloat, in rect: CGRect) -> CGRect {
        guard aspect > 0, rect.width > 0, rect.height > 0 else { return rect }
        let width = min(rect.width, rect.height * aspect), height = width / aspect
        return CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
    }

    /// In the middle of the screen, or below the camera when a tall picture would run under it.
    nonisolated static func full(aspect: CGFloat, in bounds: CGRect, housing: CGFloat) -> CGRect {
        let middle = fit(aspect: aspect, in: bounds)
        guard bounds.maxY - middle.maxY < housing else { return middle }
        return fit(aspect: aspect, in: CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height - housing))
    }

    private var fullRect: CGRect { Self.full(aspect: aspect, in: bounds, housing: housing) }
    var fillScale: CGFloat { PinchFill.fillScale(of: fullRect.size, in: bounds.size) }
    /// Filling covers the whole screen, from its middle, wherever the fitted picture sat.
    private var fillTransform: CATransform3D {
        let amount = CGFloat(fill), scale = 1 + (fillScale - 1) * amount
        return CATransform3DScale(CATransform3DMakeTranslation((bounds.midX - fullRect.midX) * amount, (bounds.midY - fullRect.midY) * amount, 0), scale, scale, 1)
    }

    /// Animated, it settles on a critically damped spring (no overshoot past
    /// either edge); under Reduce Motion it changes at once.
    func setFill(_ amount: Double, animated: Bool) {
        fill = min(1, max(0, amount))
        guard !animating else { return }
        let to = fillTransform
        CATransaction.begin()
        if animated && !Motion.reduced {
            let spring = Motion.zoomOut.animation("transform")
            spring.fromValue = NSValue(caTransform3D: videoLayer.presentation()?.transform ?? videoLayer.transform)
            spring.toValue = NSValue(caTransform3D: to)
            videoLayer.add(spring, forKey: "fill")
        } else { CATransaction.setDisableActions(true) }
        videoLayer.transform = to
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        guard !animating else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        backdrop.frame = bounds
        videoLayer.bounds = CGRect(origin: .zero, size: fullRect.size)
        videoLayer.position = CGPoint(x: fullRect.midX, y: fullRect.midY)
        if fill > 0 { videoLayer.transform = fillTransform }   // a new screen size or aspect: the fill's scale follows
        CATransaction.commit()
    }

    /// The transform that shows the full-size video at `rect` instead.
    private func transform(to rect: CGRect) -> CATransform3D {
        let full = fullRect
        guard full.width > 0 else { return CATransform3DIdentity }
        let scale = rect.width / full.width
        return CATransform3DScale(CATransform3DMakeTranslation(rect.midX - full.midX, rect.midY - full.midY, 0), scale, scale, 1)
    }

    /// Starts the video exactly at `rect` (the inline player's picture), backdrop clear.
    func place(at rect: CGRect) {
        layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        videoLayer.transform = transform(to: rect)
        backdrop.opacity = 0
        CATransaction.commit()
    }

    /// A spring to full size or back to `target`. Neither overshoots: a picture larger than the screen, even briefly, is cropped.
    func zoom(toFull: Bool, target: CGRect = .zero, completion: @escaping () -> Void) {
        if Motion.reduced {
            if !toFull { fill = 0 }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            videoLayer.transform = toFull ? CATransform3DIdentity : transform(to: target)
            backdrop.opacity = toFull ? 1 : 0
            CATransaction.commit(); needsLayout = true; completion(); return
        }
        animating = true
        if !toFull { fill = 0 }   // leaving: from however it's filled, straight back to the player's spot
        videoLayer.removeAnimation(forKey: "fill")
        let from = videoLayer.presentation()?.transform ?? videoLayer.transform
        let to = toFull ? CATransform3DIdentity : transform(to: target)
        let spring = (toFull ? Motion.zoomIn : Motion.zoomOut).animation("transform")
        spring.fromValue = NSValue(caTransform3D: from)
        spring.toValue = NSValue(caTransform3D: to)

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = backdrop.presentation()?.opacity ?? backdrop.opacity
        fade.toValue = toFull ? 1 : 0
        fade.duration = toFull ? Motion.fadeSeconds : min(Motion.fadeSeconds, spring.duration * 0.8)
        fade.timingFunction = CAMediaTimingFunction(name: toFull ? .easeOut : .easeIn)

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            self?.animating = false
            self?.needsLayout = true
            completion()
        }
        videoLayer.transform = to
        backdrop.opacity = toFull ? 1 : 0
        videoLayer.add(spring, forKey: "zoom")
        backdrop.add(fade, forKey: "fade")
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with event: NSEvent) { pointerMoved?() }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        pointerMoved?()
        guard !animating else { return }
        clicked?(event.clickCount)
    }
}

/// Whether the controls are up and when the pointer last moved.
@MainActor @Observable
private final class FullscreenState {
    /// False while the video is still zooming in or out: no controls or captions over the motion.
    var presented = false
    /// Pinched to fill the screen: the picture's edges are the screen's, so captions sit by the screen's bottom edge.
    var filled = false
    let controls = ControlsAutoHide()
    func pointerMoved() { controls.poke() }
}

/// The fullscreen window's content: the animated video, then captions and controls once it has landed.
private struct FullscreenPlayerView: View {
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    private var voiceOverEnabled: Bool { voiceOver || switchControl }
    let model: PlayerModel
    let stage: FullscreenStageView
    let state: FullscreenState
    @State private var transportVisibility = TransportVisibility()

    var body: some View {
        GeometryReader { proxy in
            // Within the picture, clear of a letterbox bar, and above the controls while they're up.
            let picture = state.filled ? proxy.size.height : min(proxy.size.height, proxy.size.width / max(0.1, model.videoAspectRatio))
            let bar = max(0, (proxy.size.height - picture) / 2)
            ZStack {
                ExistingView(view: stage)
                if state.presented {
                    // The transport goes while failed, as on the stage; the way out is here instead (Esc and F still work).
                    // The end screen as on the stage, with room for its suggestions on any screen.
                    VideoOverlays(model: model, back: { ("Exit Full Screen", { model.toggleFullScreen() }) }, titleSpinner: true,
                                  corners: EdgeInsets(top: 40, leading: 24, bottom: 0, trailing: 24),
                                  // At the top of the picture, not in a letterbox bar, and clear of the camera.
                                  hudTop: max(bar, stage.housing) + 24) {
                        CaptionOverlay(captions: model.captions, height: picture)
                            .frame(maxWidth: max(200, (state.filled ? proxy.size.width : min(proxy.size.width, picture * model.videoAspectRatio)) * 0.9))
                            .padding(.bottom, showing ? max(124, bar + 24) : bar + 24)
                            .animation(Motion.settle, value: showing)
                            .allowsHitTesting(false)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    } transport: {
                        TransportControls(model: model, fullscreen: true, visibility: transportVisibility)
                            .padding(.top, 36)
                            .background(LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom).allowsHitTesting(false))
                            .onHover { state.controls.pointerOnControls = $0 }
                            .onChange(of: transportShown, initial: true) { _, shown in transportVisibility.shown = shown }
                            .opacity(transportShown ? 1 : 0).allowsHitTesting(transportShown).accessibilityHidden(!transportShown)
                            .animation(Motion.fade, value: transportShown)
                    }
                    .transition(.opacity)
                }
            }
        }
        .ignoresSafeArea()
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            if let window = stage.window, let screen = window.screen ?? NSScreen.main { stage.housing = screen.safeAreaInsets.top; window.setFrame(screen.frame, display: true) }
        }
        // A swipe's scrub shows on the controls' scrubber, so they come up with it.
        .onChange(of: model.gestureScrub != nil) { _, swiping in if swiping { state.pointerMoved() } }
        .onChange(of: model.videoAspectRatio) { _, ratio in stage.aspect = ratio; stage.needsLayout = true }
        .onChange(of: model.title) { _, title in stage.window?.title = title }   // Up Next has moved on
        .onChange(of: model.wantsToPlay, initial: true) { _, wants in state.controls.holdsOpen = !wants; state.controls.poke() }
        .onAppear { state.controls.hidesCursor = true }
        .onDisappear { state.controls.stop(); NSCursor.setHiddenUntilMouseMoves(false) }
    }

    private var showing: Bool { state.controls.visible || voiceOverEnabled || model.keyboardControlsActive }
    /// Nothing it could do while failed: the failure says what can, as on the stage.
    private var transportShown: Bool { showing && model.playbackFailure == nil }
}

/// Hosts an AppKit view created elsewhere (the fullscreen stage).
private struct ExistingView: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
