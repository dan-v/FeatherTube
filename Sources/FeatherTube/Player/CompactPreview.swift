import AppKit
import TubeCore

/// The frame under the pointer while it's on the compact chrome's progress line, as the transport's scrubber shows it: YouTube's
/// storyboard, with the time on it. Nothing is asked for until the line is first pointed at.
final class CompactScrubPreview: NSView {
    private let picture = CALayer(), chip = CALayer()
    private let time = NSTextField(labelWithString: "")
    private var board: Storyboard?, tile: Storyboard.Tile?
    private var sheet: (url: URL, image: CGImage)?
    private var loading: (url: URL, task: Task<Void, Never>)?
    /// Width over height: the sheet's own frames once one is in, the video's until then.
    private(set) var aspect: CGFloat = 16 / 9
    var resized: (() -> Void)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        layer?.cornerRadius = Radius.control
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
        picture.contentsGravity = .resizeAspectFill
        chip.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
        for sublayer in [picture, chip] { sublayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]; layer?.addSublayer(sublayer) }
        time.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        time.textColor = .white
        addSubview(time)
        isHidden = true
        setAccessibilityElement(false)   // the line itself says the time
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ board: Storyboard, at seconds: Double, videoAspect: CGFloat) {
        guard let tile = board.tile(at: seconds) else { hide(); return }
        if board != self.board { self.board = board; sheet = nil; self.tile = nil; aspect = videoAspect; picture.contents = nil }
        let text = PlaybackTime.format(seconds)
        if time.stringValue != text { time.stringValue = text; needsLayout = true }
        reveal(true)
        guard tile != self.tile else { return }
        self.tile = tile
        if sheet?.url == tile.sheet { draw() } else { load(tile.sheet, of: board) }
    }

    func hide() {
        guard !isHidden, !hiding else { return }
        reveal(false)
        loading?.task.cancel(); loading = nil
        tile = nil   // the sheet stays: the next hover starts from it
    }

    /// A quick fade in and out rather than a snap (none with Reduce Motion). A show during the fade out turns it back.
    private var hiding = false, fades = 0
    /// Showing, or fading in; not once it has started to fade out.
    var isShowing: Bool { !isHidden && !hiding }
    private func reveal(_ shown: Bool) {
        guard shown ? (isHidden || hiding) : !isHidden else { return }
        fades &+= 1; let fade = fades
        hiding = !shown
        let duration = Motion.reduced ? 0 : (shown ? Motion.fastSeconds : 0.1)
        if shown, isHidden { alphaValue = 0; isHidden = false }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            animator().alphaValue = shown ? 1 : 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.fades == fade, !shown else { return }
                self.isHidden = true; self.hiding = false
            }
        })
    }

    /// The last sheet's picture stays while another loads.
    private func load(_ url: URL, of board: Storyboard) {
        guard loading?.url != url else { return }
        loading?.task.cancel()
        loading = (url, Task { @MainActor [weak self] in
            let image = await board.load(url)
            guard let self, !Task.isCancelled, self.board == board else { return }
            self.loading = nil
            guard let image else { return }
            self.sheet = (url, image)
            let frame = CGSize(width: image.width / board.columns, height: image.height / board.rows)
            if frame.width > 0, frame.height > 0, abs(self.aspect - frame.width / frame.height) > 0.01 { self.aspect = frame.width / frame.height; self.resized?() }
            self.draw()
            await board.loadNeighbours(of: url)
        })
    }

    private func draw() {
        guard let board, let tile, let sheet, sheet.url == tile.sheet else { return }
        picture.contents = board.frame(tile, in: sheet.image)
    }

    override func layout() {
        super.layout()
        picture.frame = bounds
        time.sizeToFit()
        let size = time.frame.size
        chip.frame = CGRect(x: ((bounds.width - size.width) / 2 - 4).rounded(), y: 4, width: size.width + 8, height: size.height + 2)
        chip.cornerRadius = Radius.chip
        time.setFrameOrigin(NSPoint(x: chip.frame.minX + 4, y: chip.frame.minY + 1))
    }
}

extension Storyboard {
    /// One frame cut from its sheet (no copy).
    func frame(_ tile: Tile, in sheet: CGImage) -> CGImage? {
        let width = sheet.width / columns, height = sheet.height / rows
        return sheet.cropping(to: CGRect(x: tile.column * width, y: tile.row * height, width: width, height: height))
    }

    func load(_ sheet: URL) async -> CGImage? { await loadArtwork(sheet, pixels: 1280) }
    /// Into the image cache, so a slow drag onto one never waits.
    func loadNeighbours(of sheet: URL) async {
        guard let index = sheets.firstIndex(where: { $0.url == sheet }) else { return }
        for neighbour in [index + 1, index - 1] where sheets.indices.contains(neighbour) { _ = await load(sheets[neighbour].url) }
    }
}

/// Waiting for the network, over the picture: a ring where the play disc is, so it reads the same with the controls up or away. Core
/// Animation turns it, and only while it shows.
final class CompactBusyRing: NSView {
    private let disc = CAShapeLayer(), arc = CAShapeLayer()
    static let size: CGFloat = 46

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.size, height: Self.size))
        wantsLayer = true
        disc.path = CGPath(ellipseIn: bounds, transform: nil)
        disc.fillColor = NSColor.black.withAlphaComponent(0.55).cgColor
        arc.frame = bounds
        arc.path = CGPath(ellipseIn: bounds.insetBy(dx: 2.5, dy: 2.5), transform: nil)
        arc.fillColor = nil
        arc.strokeColor = NSColor.white.cgColor
        arc.lineWidth = 2.5
        arc.lineCap = .round
        arc.strokeEnd = 0.28
        layer?.addSublayer(disc); layer?.addSublayer(arc)
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.busyIndicator)
        setAccessibilityLabel("Loading")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Turning it is the whole message, so Reduce Motion only slows it.
    func show(_ on: Bool) {
        guard on == isHidden else { return }
        isHidden = !on
        guard on else { arc.removeAnimation(forKey: "turn"); return }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0; turn.toValue = -2 * Double.pi
        turn.duration = Motion.reduced ? 3 : 0.9
        turn.repeatCount = .infinity
        arc.add(turn, forKey: "turn")
    }
}

/// "Opening ‹title›…" while another video loads behind the one still playing, as the stage says it.
final class CompactOpeningPill: NSView {
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 100, height: 24))
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = NSColor.white.withAlphaComponent(0.92)
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var title: String? {
        didSet {
            guard title != oldValue else { return }
            isHidden = title == nil
            if let title { label.stringValue = "Opening " + title + "…" }
        }
    }

    func place(at origin: NSPoint, maxWidth: CGFloat) {
        label.sizeToFit()
        let width = min(ceil(label.frame.width), max(40, maxWidth - 20)), height = label.frame.height
        frame = NSRect(x: origin.x, y: origin.y, width: width + 20, height: 24)
        label.frame = NSRect(x: 10, y: ((24 - height) / 2).rounded(), width: width, height: height)
    }
}
