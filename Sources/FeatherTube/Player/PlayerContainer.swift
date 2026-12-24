import AVFoundation
import AppKit

final class PlayerContainer: NSView {
    let videoLayer = AVPlayerLayer()
    /// A clicked preview playing on over the video until that has caught up (`PlayerModel.carried`), which takes it off by itself.
    var carried: CarriedPreview? {
        didSet {
            guard carried !== oldValue, let carried else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            carried.layer.frame = bounds
            layer?.addSublayer(carried.layer)
            CATransaction.commit()
        }
    }
    var windowChanged: ((NSWindow?) -> Void)?
    var clicked: ((Int) -> Void)?
    var pressedKey: ((NSEvent) -> Bool)?
    var pointerMoved: (() -> Void)?
    /// Trackpad gestures over the picture (`PlayerGestures`); a scroll it doesn't take goes on to the page.
    var scrolled: ((NSEvent) -> Bool)?
    var pinched: ((NSEvent) -> Void)?
    /// Hides the backing layer, as `isHidden` does, and leaves the view alone. Setting `isHidden` makes AppKit look for the
    /// next key view, which has SwiftUI update its whole graph and walk its focus items: 12 ms of every Back.
    var shown = true {
        didSet {
            guard shown != oldValue else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            layer?.isHidden = !shown
            CATransaction.commit()
        }
    }
    override var acceptsFirstResponder: Bool { shown }
    override var canBecomeKeyView: Bool { shown && super.canBecomeKeyView }
    override func hitTest(_ point: NSPoint) -> NSView? { shown ? super.hitTest(point) : nil }

    // AppKit-level movement tracking: SwiftUI hover does not see the pointer over this view.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with event: NSEvent) { if shown { pointerMoved?() } }
    override func scrollWheel(with event: NSEvent) {
        if shown, scrolled?(event) == true { return }
        super.scrollWheel(with: event)
    }
    override func magnify(with event: NSEvent) {
        if shown, let pinched { pinched(event) } else { super.magnify(with: event) }
    }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Video player")
        setAccessibilityHelp("Space or K plays and pauses. J and L seek ten seconds. Shift-J rewinds with temporary captions. 0 to 9 jump through the video. Shift-< and Shift-> change speed. C toggles captions. A switches to audio only and back. R marks a section to loop. F toggles fullscreen. I opens Floating Player.")
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        // The stage's own corners, on the layer as well: a SwiftUI clip shape isn't promised to reach a hosted view's layers.
        layer?.cornerRadius = WatchLayout.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        videoLayer.videoGravity = .resizeAspect
        layer?.addSublayer(videoLayer)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .vertical)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    }

    override func isAccessibilityFocused() -> Bool { window?.firstResponder === self }
    override func setAccessibilityFocused(_ focused: Bool) {
        if focused { window?.makeFirstResponder(self) }
        else if window?.firstResponder === self { window?.makeFirstResponder(nil) }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        pointerMoved?()
        clicked?(event.clickCount)
    }

    override func keyDown(with event: NSEvent) {
        pointerMoved?()
        if pressedKey?(event) != true { super.keyDown(with: event) }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.frame = bounds
        carried?.layer.frame = bounds
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowChanged?(window)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
