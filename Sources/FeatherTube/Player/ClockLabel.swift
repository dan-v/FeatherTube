import AppKit
import SwiftUI
import TubeCore

/// "1:23 / 18:39" updated in place by the clock. Its width is fixed per duration, so ticks never relayout.
struct ClockLabel: NSViewRepresentable {
    let clock: PlaybackClock
    let override: Double?
    /// The LIVE pill is beside it (`LivePill`), so at the edge this says nothing and behind it only how far.
    var besideLivePill = false

    func makeNSView(context: Context) -> ClockText {
        let field = ClockText(labelWithString: "")
        field.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        field.textColor = .secondaryLabelColor
        field.lineBreakMode = .byClipping
        field.setAccessibilityElement(false)
        field.sinkID = clock.addSink { [weak field] position, duration in field?.show(position, duration) }
        field.clock = clock
        return field
    }

    func updateNSView(_ field: ClockText, context: Context) {
        field.override = override
        field.besideLivePill = besideLivePill
        field.show(clock.position, clock.duration)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ClockText, context: Context) -> CGSize? {
        // Widest possible text for this duration: every digit is a zero in a monospaced-digit font.
        let total = clock.duration > 0 ? PlaybackTime.format(clock.duration) : "–:––"
        let template = clock.isLive ? "−" + String(total.map { $0.isNumber ? "0" : $0 }) + (besideLivePill ? "" : " behind live")
            : String(total.map { $0.isNumber ? "0" : $0 }) + " / " + total
        let size = (template as NSString).size(withAttributes: [.font: nsView.font as Any])
        return CGSize(width: ceil(size.width) + 2, height: ceil(size.height))
    }

    static func dismantleNSView(_ field: ClockText, coordinator: ()) {
        if let id = field.sinkID { field.clock?.removeSink(id) }
    }
}

final class ClockText: NSTextField {
    var sinkID: UUID?
    weak var clock: PlaybackClock?
    var override: Double?
    var besideLivePill = false
    private var shown = ""
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }

    func show(_ position: Double, _ duration: Double) {
        var text = duration > 0 ? PlaybackClock.timeText(position: override ?? position, duration: duration, live: clock?.isLive == true) : "–:–– / –:––"
        if besideLivePill, clock?.isLive == true { text = text == "LIVE" ? "" : text.replacingOccurrences(of: " behind live", with: "") }
        guard text != shown else { return }
        shown = text
        stringValue = text
    }
}

/// A live stream's LIVE, as YouTube draws it: a red dot at the edge, grey behind it, and a click (or End) goes to the edge. AppKit,
/// moved by the clock's sink, so the second-by-second edge never redraws SwiftUI.
struct LivePill: NSViewRepresentable {
    let clock: PlaybackClock
    let goLive: () -> Void

    func makeNSView(context: Context) -> LivePillView {
        let view = LivePillView()
        view.sinkID = clock.addSink { [weak view] position, duration in view?.behind = duration - position >= 15 }
        view.clock = clock
        return view
    }
    func updateNSView(_ view: LivePillView, context: Context) { view.goLive = goLive }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LivePillView, context: Context) -> CGSize? { nsView.fittingSize }
    static func dismantleNSView(_ view: LivePillView, coordinator: ()) { if let id = view.sinkID { view.clock?.removeSink(id) } }
}

final class LivePillView: NSView {
    var sinkID: UUID?
    weak var clock: PlaybackClock?
    var goLive: () -> Void = {}
    var behind = false { didSet { if behind != oldValue { restyle(); window?.invalidateCursorRects(for: self) } } }
    private let dot = CALayer(), label = NSTextField(labelWithString: "LIVE")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        dot.cornerRadius = 3.5
        layer?.addSublayer(dot)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        restyle()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var fittingSize: NSSize { label.sizeToFit(); return NSSize(width: 7 + 5 + ceil(label.frame.width) + 2, height: max(16, ceil(label.frame.height))) }
    override func layout() {
        super.layout()
        label.sizeToFit()
        dot.frame = CGRect(x: 0, y: (bounds.height - 7) / 2, width: 7, height: 7)
        label.setFrameOrigin(NSPoint(x: 12, y: ((bounds.height - label.frame.height) / 2).rounded()))
    }
    private func restyle() {
        dot.backgroundColor = (behind ? NSColor.secondaryLabelColor : NSColor(TubeStyle.progress)).cgColor
        label.textColor = behind ? .secondaryLabelColor : .labelColor
        toolTip = behind ? "Go to live (End)" : "Live"
        setAccessibilityLabel(behind ? "Go to live" : "Live")
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }
    override func mouseDown(with event: NSEvent) { if behind { goLive() } }
    override func accessibilityPerformPress() -> Bool { goLive(); return true }
    override func resetCursorRects() { if behind { addCursorRect(bounds, cursor: .pointingHand) } }
}
