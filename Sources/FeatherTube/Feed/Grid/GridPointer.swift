import AppKit
import AVFoundation
import QuartzCore
import TubeCore

/// What the page does with a card, beyond what every page does.
@MainActor struct GridHooks {
    /// Shows the rest of a channel's day.
    var expand: (FeedVideo) -> Void = { _ in }
    /// Picks a video out or puts it back, while picking.
    var toggle: (FeedVideo) -> Void = { _ in }
    /// ⌘-click starts picking, where the page allows it.
    var beginPicking: ((FeedVideo) -> Void)?
    /// What's picked, in the page's order: dragging one of them drags them all.
    var picked: () -> [FeedVideo] = { [] }
    /// A pull past the top asks for what's new, and a pinch for larger (1) or smaller (-1) cards.
    var refresh: (() -> Void)?
    var resize: ((Int) -> Void)?
}

/// The pointer over the grid: hover, its preview and buttons, presses, drags and menus. There is one of each decoration, moved to the
/// card under the pointer, so resting cards carry nothing for it.
@MainActor final class GridPointer {
    enum Part: Equatable { case card, more, channel }
    private struct Press { let id: String, part: Part, at: NSPoint; var preparedAt: TimeInterval?; var release: (() -> Void)? }

    private unowned let grid: GridView
    private let app: AppModel
    let intent: CardIntent
    var hooks = GridHooks()
    private(set) var hovered: String?
    private var press: Press?
    private var settle: Task<Void, Never>?
    private let wash = CALayer(), lift = CALayer(), edge = CALayer(), stack = CALayer()
    private let menuDisc = DiscButton(symbol: "ellipsis"), muteDisc = DiscButton(symbol: "speaker.slash.fill")
    private var preview: HoverPreviewView?

    init(grid: GridView, app: AppModel) {
        self.grid = grid; self.app = app; intent = CardIntent(app: app)
        for layer in [wash, lift, edge, stack] { layer.delegate = StillLayers.shared; layer.isHidden = true }
        wash.cornerRadius = Radius.control; wash.cornerCurve = .continuous; wash.zPosition = -2
        lift.cornerCurve = .continuous
        lift.shadowRadius = Elevation.lift.radius; lift.shadowOffset = CGSize(width: 0, height: Elevation.lift.y); lift.zPosition = -1
        edge.cornerCurve = .continuous; edge.borderWidth = Elevation.lift.edgeWidth; edge.zPosition = 3
        stack.zPosition = 4
        grid.layer?.addSublayer(wash); grid.layer?.addSublayer(lift); grid.layer?.addSublayer(edge); grid.layer?.addSublayer(stack)
        for disc in [menuDisc, muteDisc] { disc.isHidden = true; disc.layer?.zPosition = 5; grid.addSubview(disc) }
        menuDisc.toolTip = "Actions"
        menuDisc.pressed = { [weak self] in self?.openMenu() }
        muteDisc.pressed = { [weak self] in
            guard let self else { return }
            self.app.hoverPreview.toggleMute(owner: self.intent.owner)
        }
        watchPreview()
    }

    // MARK: Hover

    func moved(to point: CGPoint) {
        settle?.cancel()
        guard grid.receives(point) else { hover(nil); return }
        hover(grid.item(at: point))
        scrub(at: point)
    }
    func left() { settle?.cancel(); hover(nil) }

    /// A card sliding under a resting pointer isn't intent: hover ends with the first movement, and starts over once the page is still.
    func scrolled() {
        if hovered != nil { hover(nil) }
        settle?.cancel()
        settle = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            self?.lookAgain()
        }
    }

    /// Where the pointer is now, without waiting for it to move.
    func lookAgain() {
        guard let window = grid.window, window.isVisible else { return }
        let point = grid.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard NSApp.isActive, grid.visible.contains(point) else { return }
        moved(to: point)
    }

    /// `hover` in the development harness, and the tests: as if the pointer rested on this card.
    func hover(_ index: Int?) {
        let video = index.map { grid.videos[$0] }
        guard video?.id != hovered else { return }
        if let paint = grid.paint { hovered.flatMap(grid.index(of:)).flatMap { grid.cells[$0] }?.point(false, paint: paint) }
        hovered = video?.id
        app.hoveredCard = video?.id
        grid.toolTip = video?.title
        if let video, grid.content.picks == false { intent.enter(video, plays: grid.content.shape.kind != .row) } else { intent.leave() }
        decorate(animated: true)
    }

    /// Puts the decorations on the hovered card, wherever it is now, or away. Called again when the page changes under it.
    func decorate(animated: Bool = false) {
        guard let paint = grid.paint else { return }
        let index = hovered.flatMap(grid.index(of:)), shows = index != nil && !grid.content.picks
        if hovered != nil, index == nil { hover(nil); return }
        let shape = grid.content.shape
        // A card lifts; a row has a wash behind all of it. A list row's picture is too small for a button.
        lift.isHidden = !shows || shape.kind == .beside; edge.isHidden = lift.isHidden
        menuDisc.isHidden = !shows || shape.kind == .row; wash.isHidden = !shows || shape.kind == .card
        stack.isHidden = true
        guard shows, let index else { showPreview(); return }
        let frame = grid.pictureFrame(index)
        if shape.kind != .card {
            wash.frame = grid.layoutMap.frame(index).insetBy(dx: shape.kind == .row ? -Space.s8 : -Space.s6, dy: shape.kind == .row ? 0 : -Space.s6)
            wash.backgroundColor = paint.wash
            grid.cells[index]?.point(true, paint: paint)
        }
        lift.frame = frame; edge.frame = frame
        lift.cornerRadius = shape.radius; edge.cornerRadius = shape.radius
        lift.backgroundColor = paint.canvas; edge.borderColor = paint.edge
        lift.shadowOpacity = paint.shadowOpacity
        lift.shadowPath = CGPath(roundedRect: lift.bounds, cornerWidth: shape.radius, cornerHeight: shape.radius, transform: nil)
        var right = frame.maxX - Space.chipInset
        if let cell = grid.cells[index], let more = cell.card?.more, let ink = grid.ink, let label = GridLabels.label("+\(more)", .stack, ink: ink) {
            stack.contents = label.image
            stack.frame = CGRect(x: right - label.size.width, y: frame.minY + Space.chipInset, width: label.size.width, height: label.size.height)
            stack.isHidden = false
            right -= label.size.width + Space.s4
        }
        menuDisc.frame = CGRect(x: right - DiscButton.size, y: frame.minY + Space.chipInset, width: DiscButton.size, height: DiscButton.size)
        menuDisc.setAccessibilityLabel("Video actions for " + grid.videos[index].title)
        if animated, !Motion.reduced {
            for layer in [wash, lift, edge, menuDisc.layer!] {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0; fade.toValue = 1; fade.duration = Motion.fastSeconds
                layer.add(fade, forKey: "hover")
            }
        }
        showPreview()
    }

    // MARK: Preview

    private func watchPreview() {
        withObservationTracking { let preview = app.hoverPreview; _ = (preview.owner, preview.revealed, preview.player, preview.muted) } onChange: { [weak self] in
            Task { @MainActor in self?.showPreview(); self?.watchPreview() }
        }
    }

    private func showPreview() {
        let state = app.hoverPreview
        guard state.owner == intent.owner, state.revealed, let player = state.player, let index = hovered.flatMap(grid.index(of:)) else {
            if let preview { preview.show(nil); preview.removeFromSuperview(); self.preview = nil }
            muteDisc.isHidden = true
            return
        }
        let view = preview ?? {
            let view = HoverPreviewView()
            view.layer?.cornerRadius = grid.content.shape.radius; view.layer?.cornerCurve = .continuous; view.layer?.masksToBounds = true
            view.layer?.zPosition = 2
            grid.addSubview(view, positioned: .below, relativeTo: menuDisc)
            preview = view
            return view
        }()
        let frame = grid.pictureFrame(index)
        view.frame = frame
        view.duration = state.duration
        view.show(player)
        state.previewView = view
        muteDisc.frame = CGRect(x: frame.minX + Space.chipInset, y: frame.minY + Space.chipInset, width: DiscButton.size, height: DiscButton.size)
        muteDisc.set(symbol: state.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
        muteDisc.toolTip = state.muted ? "Unmute Preview" : "Mute Preview"
        muteDisc.setAccessibilityLabel(muteDisc.toolTip)
        muteDisc.isHidden = false
    }

    /// The preview's bottom band scrubs it.
    private func scrub(at point: CGPoint) {
        let state = app.hoverPreview
        guard state.owner == intent.owner, state.revealed, let index = hovered.flatMap(grid.index(of:)) else { return }
        let frame = grid.pictureFrame(index)
        if let fraction = PreviewScrub.fraction(x: point.x - frame.minX, y: point.y - frame.minY, width: frame.width, height: frame.height) {
            state.scrub(owner: intent.owner, to: fraction)
        } else {
            state.endScrub(owner: intent.owner)
        }
    }

    // MARK: Clicks, drags and menus

    func part(at point: CGPoint) -> (index: Int, part: Part)? {
        guard let index = grid.item(at: point) else { return nil }
        guard !grid.content.picks, let cell = grid.cells[index] else { return (index, .card) }
        let origin = grid.layoutMap.frame(index).origin, inside = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        if cell.moreFrame?.contains(inside) == true { return (index, .more) }
        if cell.channelFrame?.contains(inside) == true { return (index, .channel) }
        return (index, .card)
    }

    func down(at point: CGPoint, timestamp: TimeInterval) {
        cancelPress()
        guard let hit = part(at: point) else { return }
        let video = grid.videos[hit.index]
        press = Press(id: video.id, part: hit.part, at: point)
        guard hit.part == .card, !grid.content.picks else { return }
        if let release = app.playback.prepareForPress(video) { press?.release = release; press?.preparedAt = timestamp }
        grid.cells[hit.index]?.press(true)
    }

    /// Whether the press became a drag, which the view then starts with these.
    func dragged(to point: CGPoint) -> [FeedVideo]? {
        guard let press, press.part == .card, hypot(point.x - press.at.x, point.y - press.at.y) >= 4, let index = grid.index(of: press.id) else { return nil }
        cancelPress()
        intent.stop()
        let video = grid.videos[index], picked = hooks.picked()
        return picked.contains { $0.id == video.id } ? picked : [video]
    }

    func up(at point: CGPoint, command: Bool) {
        defer { cancelPress() }
        guard let press, let hit = part(at: point), grid.videos[hit.index].id == press.id, hit.part == press.part else { return }
        let video = grid.videos[hit.index]
        switch hit.part {
        case _ where grid.content.picks: hooks.toggle(video)
        case .more: hooks.expand(video)
        case .channel: app.channelAction(for: video)?()
        case .card:
            if command, let begin = hooks.beginPicking { intent.leave(); begin(video) } else { play(video, preparedAt: press.preparedAt) }
        }
    }

    func play(_ video: FeedVideo, preparedAt: TimeInterval? = nil) {
        grid.ring?.start(from: video.id)
        app.ringed = nil
        // VoiceOver can press a card while the pointer rests on another, whose preview is of that one.
        let hovering = intent.video?.id == video.id
        app.play(video, previewOwner: hovering ? intent.owner : nil, feedHoverEnteredAt: hovering ? intent.enteredAt : nil,
                 pressPreparationAt: preparedAt, fromFeedCard: true)
        intent.stop()   // playback has claimed what it wanted of it by now
    }

    func cancelPress() {
        guard let press else { return }
        press.release?()
        grid.index(of: press.id).flatMap { grid.cells[$0] }?.press(false)
        self.press = nil
    }

    func menu(at point: CGPoint) -> NSMenu? {
        grid.item(at: point).map { VideoActions.menu(for: grid.videos[$0], app: app, showsKeys: !app.expandedPlayer) }
    }

    private func openMenu() {
        guard let video = hovered.flatMap(grid.index(of:)).map({ grid.videos[$0] }) else { return }
        let frame = grid.windowFrame(menuDisc.frame)
        // After the click has finished, so the disc doesn't stay pressed for as long as the menu is open.
        DispatchQueue.main.async { [app] in VideoActions.popUp(for: video, app: app, showsKeys: false, below: frame) }
    }

    /// The grid is going: nothing of its hover outlives it.
    func end() { settle?.cancel(); cancelPress(); hover(nil); intent.leave() }
}

/// A 26 pt disc on a picture with a white glyph, a little lighter under the pointer.
final class DiscButton: NSButton {
    static let size: CGFloat = 26
    var pressed: (() -> Void)?
    private var symbol = ""

    init(symbol: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.size, height: Self.size))
        isBordered = false; imagePosition = .imageOnly; title = ""; focusRingType = .none
        contentTintColor = .white
        wantsLayer = true
        layer?.cornerRadius = Self.size / 2
        shade(false)
        target = self; action = #selector(press)
        set(symbol: symbol)
    }
    required init?(coder: NSCoder) { nil }

    func set(symbol: String) {
        guard symbol != self.symbol else { return }
        self.symbol = symbol
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
    }
    @objc private func press() { pressed?() }
    private func shade(_ hovering: Bool) { layer?.backgroundColor = hovering ? CGColor(gray: 0.23, alpha: 0.61) : CGColor(gray: 0, alpha: 0.55) }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { false }   // the keys stay with the grid
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { shade(true) }
    override func mouseExited(with event: NSEvent) { shade(false) }
}
