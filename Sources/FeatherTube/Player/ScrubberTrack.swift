import AppKit
import SwiftUI
import TubeCore

/// Track, hover preview and played fill as layers; the clock moves the fill directly.
struct TrackLayer: NSViewRepresentable {
    let clock: PlaybackClock
    let chapters: VideoChapters
    let sponsors: [SponsorSpan]
    let highlight: Double?
    let loop: ABLoop
    let tint: NSColor
    let hoverFraction: CGFloat?
    let overrideFraction: CGFloat?
    let step: (Double) -> Void

    func makeNSView(context: Context) -> TrackView {
        let view = TrackView()
        view.sinkID = clock.addSink { [weak view] position, duration in
            view?.setProgress(duration > 0 ? CGFloat(min(1, max(0, position / duration))) : 0)
        }
        view.clock = clock
        return view
    }

    func updateNSView(_ view: TrackView, context: Context) {
        view.configure(chapters: chapters, sponsors: sponsors, highlight: highlight, loop: loop, duration: clock.duration, tint: tint,
                       hoverFraction: hoverFraction, overrideFraction: overrideFraction)
        view.step = step
        let duration = clock.duration
        view.setProgress(overrideFraction ?? (duration > 0 ? CGFloat(min(1, max(0, clock.position / duration))) : 0))
    }

    static func dismantleNSView(_ view: TrackView, coordinator: ()) {
        if let id = view.sinkID { view.clock?.removeSink(id) }
    }
}

final class TrackView: NSView {
    /// SponsorBlock's own green, so the marks read the same as in its browser extension.
    static let sponsorColor = NSColor(srgbRed: 0, green: 0.83, blue: 0, alpha: 1)
    var sinkID: UUID?
    weak var clock: PlaybackClock?
    var step: ((Double) -> Void)?
    private let track = CAShapeLayer(), hover = CALayer(), hoverMask = CAShapeLayer()
    private let fill = CALayer(), fillMask = CAShapeLayer()
    // Above the played fill, clipped to the chapter segments' shape.
    private let sponsorMarks = CAShapeLayer(), sponsorMask = CAShapeLayer()
    private var sponsors: [SponsorSpan] = []
    // The looping section, a quiet band on the track (a tick until it has an end).
    private let loopMark = CAShapeLayer(), loopMask = CAShapeLayer()
    private var loop = ABLoop()
    // One tick, standing a little proud of the track so it doesn't read as the loop's mark.
    private let highlightMark = CAShapeLayer()
    private var highlight: Double?
    private var chapters = VideoChapters([], duration: nil)
    private var duration = 0.0, progress: CGFloat = 0
    private var hoverFraction: CGFloat?, overrideFraction: CGFloat?
    private var tint = NSColor.systemRed
    private let gap: CGFloat = 2
    var lineHeight: CGFloat = 4 { didSet { if lineHeight != oldValue { needsLayout = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(track)
        hover.mask = hoverMask; layer?.addSublayer(hover)
        fill.mask = fillMask; layer?.addSublayer(fill)
        loopMark.mask = loopMask; layer?.addSublayer(loopMark)
        sponsorMarks.mask = sponsorMask; layer?.addSublayer(sponsorMarks)
        layer?.addSublayer(highlightMark)
        for sublayer in [track, hover, fill, hoverMask, fillMask, sponsorMarks, sponsorMask, loopMark, loopMask, highlightMark] as [CALayer] { sublayer.actions = ["bounds": NSNull(), "position": NSNull(), "path": NSNull(), "frame": NSNull()] }
        // Unregistered by the system when the view goes.
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displayOptionsChanged),
                                                          name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }
    @objc private func displayOptionsChanged() { needsLayout = true }
    /// With Differentiate Without Colour on, sponsor segments are striped: green beside the red played part is the pair
    /// red-green colour blindness loses, and the stripes tell them apart by shape.
    private var stripesSponsors: Bool { NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }   // SwiftUI owns hover and drag

    func configure(chapters: VideoChapters, sponsors: [SponsorSpan], highlight: Double?, loop: ABLoop, duration: Double, tint: NSColor, hoverFraction: CGFloat?, overrideFraction: CGFloat?) {
        let geometryChanged = chapters.chapters != self.chapters.chapters || duration != self.duration
            || sponsors != self.sponsors || highlight != self.highlight || loop != self.loop
        self.chapters = chapters; self.sponsors = sponsors; self.highlight = highlight; self.loop = loop; self.duration = duration
        self.hoverFraction = hoverFraction; self.overrideFraction = overrideFraction
        if tint != self.tint { self.tint = tint; updateColors() }
        if geometryChanged { needsLayout = true }
        layoutHover()
    }

    /// Called by the clock; touches only one layer's bounds inside an action-free transaction.
    func setProgress(_ fraction: CGFloat) {
        guard fraction != progress || fill.bounds.width == 0 else { return }
        progress = fraction
        CATransaction.begin(); CATransaction.setDisableActions(true)
        fill.frame = CGRect(x: 0, y: 0, width: bounds.width * (overrideFraction ?? fraction), height: bounds.height)
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let path = segmentsPath()
        for shape in [track, hoverMask, fillMask, sponsorMask, loopMask] { shape.frame = bounds; shape.path = path }
        loopMark.frame = bounds
        loopMark.path = loopPath()
        highlightMark.frame = bounds
        highlightMark.path = highlightPath()
        sponsorMarks.frame = bounds
        sponsorMarks.path = sponsorPath(skipping: true)
        sponsorMarks.sublayers?.forEach { $0.removeFromSuperlayer() }
        if sponsors.contains(where: { !$0.skips }) {
            // A segment let through with Undo stays marked, fainter: it will play.
            let kept = CAShapeLayer()
            kept.frame = bounds; kept.path = sponsorPath(skipping: false)
            kept.fillColor = Self.sponsorColor.withAlphaComponent(0.4).cgColor
            kept.actions = ["path": NSNull(), "frame": NSNull()]
            sponsorMarks.addSublayer(kept)
        }
        fill.frame = CGRect(x: 0, y: 0, width: bounds.width * (overrideFraction ?? progress), height: bounds.height)
        layoutHover()
        CATransaction.commit()
        updateColors()
    }

    private func layoutHover() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        hover.frame = CGRect(x: 0, y: 0, width: bounds.width * (hoverFraction ?? 0), height: bounds.height)
        hoverMask.frame = bounds
        CATransaction.commit()
    }

    private func segmentsPath() -> CGPath {
        let height = lineHeight, width = bounds.width
        let y = (bounds.height - height) / 2
        let path = CGMutablePath()
        var ranges: [(CGFloat, CGFloat)] = [(0, width)]
        if duration > 0, !chapters.isEmpty {
            let breaks = chapters.boundaries.map { CGFloat($0 / duration) * width }
            ranges = (0...breaks.count).map { index in
                let start = index == 0 ? 0 : breaks[index - 1] + gap / 2
                let end = index < breaks.count ? breaks[index] - gap / 2 : width
                return (start, max(start, end))
            }
        }
        for (start, end) in ranges where end > start {
            path.addRoundedRect(in: CGRect(x: start, y: y, width: end - start, height: height),
                                cornerWidth: min(height / 2, (end - start) / 2), cornerHeight: height / 2)
        }
        return path
    }

    private func highlightPath() -> CGPath {
        let path = CGMutablePath()
        guard duration > 0, let highlight else { return path }
        let x = CGFloat(min(highlight, duration) / duration) * bounds.width, height: CGFloat = 10
        path.addRoundedRect(in: CGRect(x: x - 1, y: (bounds.height - height) / 2, width: 2, height: height), cornerWidth: 1, cornerHeight: 1)
        return path
    }

    private func loopPath() -> CGPath {
        let path = CGMutablePath()
        guard duration > 0, let start = loop.start else { return path }
        let x = CGFloat(min(start, duration) / duration) * bounds.width
        let end = loop.end.map { CGFloat(min($0, duration) / duration) * bounds.width } ?? x + 2
        path.addRect(CGRect(x: x, y: 0, width: max(2, end - x), height: bounds.height))
        return path
    }

    private func sponsorPath(skipping: Bool) -> CGPath {
        let path = CGMutablePath()
        guard duration > 0 else { return path }
        for span in sponsors where span.skips == skipping {
            let start = CGFloat(span.range.lowerBound / duration) * bounds.width
            let end = CGFloat(min(span.range.upperBound, duration) / duration) * bounds.width
            // At least two points wide, so a short segment is still visible.
            let width = max(2, end - start)
            guard stripesSponsors, width > 6 else { path.addRect(CGRect(x: start, y: 0, width: width, height: bounds.height)); continue }
            var x = start
            while x < start + width {
                path.addRect(CGRect(x: x, y: 0, width: min(2, start + width - x), height: bounds.height))
                x += 4
            }
        }
        return path
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateColors() }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            track.fillColor = NSColor.labelColor.withAlphaComponent(0.28).cgColor
            hover.backgroundColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor
            fill.backgroundColor = tint.cgColor
            sponsorMarks.fillColor = Self.sponsorColor.cgColor
            loopMark.fillColor = NSColor.white.withAlphaComponent(0.55).cgColor
            highlightMark.fillColor = NSColor.labelColor.withAlphaComponent(0.8).cgColor
        }
    }

    // Accessibility reads the live clock on demand instead of a value captured at the last render.
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { "Playback position" }
    override func accessibilityValue() -> Any? {
        guard let clock, clock.duration > 0 else { return "Unavailable" }
        let chapter = chapters.index(at: clock.position).map { ", " + chapters.chapters[$0].title } ?? ""
        let sponsor = sponsors.contains { $0.range.contains(clock.position) } ? ", sponsor segment" : ""
        // Live, how far behind the edge, as the clock beside it says; not a position in a window that slides.
        if clock.isLive { return PlaybackClock.timeText(position: clock.position, duration: clock.duration, live: true) + chapter + sponsor }
        return "\(PlaybackTime.format(clock.position)) of \(PlaybackTime.format(clock.duration))\(chapter)\(sponsor)"
    }
    override func accessibilityPerformIncrement() -> Bool { step?(1); return true }
    override func accessibilityPerformDecrement() -> Bool { step?(-1); return true }
}
