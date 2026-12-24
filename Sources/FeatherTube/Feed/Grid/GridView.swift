import AppKit
import QuartzCore
import TubeCore

/// What a page asks its grid to show. Cards are described when they come into view, not all 300 on every change.
@MainActor struct GridContent {
    struct Section { var title: String; var videos: [FeedVideo] }
    var sections: [Section] = []
    var card: (FeedVideo) -> GridCard = { GridCard(video: $0, words: CardWords(title: $0.title)) }
    var shape = GridShape(cardWidth: 1), columns = 1
    /// Videos are being picked out: a click picks, and nothing plays or previews.
    var picks = false
}

/// The feed's cards as one view of recycled layers. It sits in the page's scroll view at its full height, and shows only the rows in
/// view and one beyond each edge. Every place comes from `GridLayout`; a scrolled frame moves nothing and, until a new row arrives,
/// does nothing but place the pinned header.
final class GridView: NSView {
    private(set) var content = GridContent()
    private(set) var layoutMap = GridLayout(metrics: .init(columns: 1, cell: .zero, columnGap: 0, rowGap: 0), sectionCounts: [])
    private(set) var videos: [FeedVideo] = []
    private var indexes: [String: Int] = [:]
    private(set) var cells: [Int: GridCell] = [:]
    private var spare: [GridCell] = []
    private var headers: [Int: CALayer] = [:]
    private(set) var ink: CardInk?, paint: GridPaint?
    private var look: GridLook.Key?
    private let drawings: CardDrawings, pictures: GridPictures
    private var lastTop: CGFloat = 0, movingDown = true, prepared: Range<Int>?
    nonisolated(unsafe) private var scrollWatch: NSObjectProtocol?
    /// The page's scroll offset and the visible height, on every scroll.
    var onScroll: ((GridView) -> Void)?

    private(set) weak var app: AppModel?
    private(set) var pointer: GridPointer?
    private(set) var ring: GridRing?
    private var elements: [String: GridCardElement] = [:]
    /// Where to be once the page is tall enough to be there.
    private var pending: (place: ScrollPlace, tries: Int, done: () -> Void)?
    /// What was at the top before the page began to reflow. Kept until you scroll, so dragging a window's edge back and forth, or
    /// making cards larger and smaller again, ends where it began.
    private var reflowing: ScrollPlace?
    private var placing = false
    /// Where the page is gliding to, until it's there.
    private var glide: (offset: CGFloat, ends: TimeInterval)?
    private let pull = PullGesture()
    private var pinched: CGFloat = 0

    /// Without an app it only draws, for the tests. Without a `page` the arrow keys' ring belongs to another grid.
    init(app: AppModel? = nil, page: PageMemory? = nil, drawings: CardDrawings = .shared, pictures: GridPictures = GridPictures()) {
        self.drawings = drawings; self.pictures = pictures
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        self.app = app
        if let app { pointer = GridPointer(grid: self, app: app); ring = page.map { GridRing(grid: self, app: app, page: $0) } }
    }
    required init?(coder: NSCoder) { nil }
    deinit { if let scrollWatch { NotificationCenter.default.removeObserver(scrollWatch) } }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}

    // MARK: Content

    func show(_ next: GridContent) {
        let reflows = pending == nil && !cells.isEmpty && (next.columns != content.columns || next.shape != content.shape)
        if reflows, reflowing == nil { reflowing = place }
        content = next
        videos = next.sections.flatMap(\.videos)
        let old = indexes
        indexes = Dictionary(videos.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        layoutMap = Self.layout(next)
        // Cards stay with their videos, so one that only moved keeps its picture.
        var kept: [Int: GridCell] = [:]
        for (id, index) in old {
            guard let cell = cells[index] else { continue }
            if let now = indexes[id], kept[now] == nil { kept[now] = cell } else { retire(cell) }
        }
        cells = kept
        for (_, header) in headers { header.removeFromSuperlayer() }
        headers = [:]
        prepared = nil
        elements = elements.filter { indexes[$0.key] != nil }
        still { mount(refill: true); pointer?.decorate(); ring?.place() }
        if reflows, let reflowing { go(to: reflowing) {} }
    }

    /// The page is leaving: no hover, preview or timer outlives it.
    func end() { pointer?.end(); ring?.end(); onScroll = nil; for (_, cell) in cells { cell.clear() }; cells = [:] }

    static func layout(_ content: GridContent) -> GridLayout {
        GridLayout(metrics: .init(columns: content.columns, cell: content.shape.size,
                                         columnGap: content.shape.columnGap, rowGap: content.shape.rowGap,
                                         header: content.sections.filter { !$0.videos.isEmpty }.count > 1 ? GridMetrics.headerHeight : 0),
                          sectionCounts: content.sections.map(\.videos.count))
    }

    func index(of id: String) -> Int? { indexes[id] }
    /// A card's picture, in this view.
    func pictureFrame(_ index: Int) -> CGRect {
        let cell = layoutMap.frame(index)
        return content.shape.picture.offsetBy(dx: cell.minX, dy: cell.minY)
    }

    // MARK: In a scroll view

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let scrollWatch { NotificationCenter.default.removeObserver(scrollWatch) }
        scrollWatch = nil
        guard window != nil else { return }
        needsLayout = true   // it can have been laid out already, when it couldn't go to its place yet
        repaint()
        guard let clip = enclosingScrollView?.contentView else { return }
        pull.watch(enclosingScrollView!, offset: { [weak self] in self?.pageOffset ?? 0 }, pulled: { [weak self] in self?.pointer?.hooks.refresh?() })
        clip.postsBoundsChangedNotifications = true
        // Without a queue it runs in the scroll itself: the row is there in the frame that shows it.
        scrollWatch = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.scrolled() }
        }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); repaint() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); repaint() }
    override func setFrameSize(_ size: NSSize) { super.setFrameSize(size); still { mount() } }
    override func layout() { super.layout(); still { mount() }; goToPending() }

    private func repaint() {
        let next = GridLook.of(effectiveAppearance, scale: window?.backingScaleFactor ?? 2)
        // A new page hears of its appearance three times on its way into the window.
        guard next.key != look else { still { mount() }; return }
        look = next.key; ink = next.ink; paint = next.paint
        for (_, header) in headers { header.removeFromSuperlayer() }
        headers = [:]; prepared = nil
        still { mount(refill: true); pointer?.decorate(); ring?.place() }
    }

    private func scrolled() {
        let top = visible.minY
        guard top != lastTop else { still { mount() }; return }
        if !placing { reflowing = nil }
        movingDown = top > lastTop; lastTop = top
        still { mount(); pointer?.scrolled() }
        onScroll?(self)
    }

    /// The part of this view on screen, clear of the toolbar, in its own coordinates.
    var visible: CGRect { enclosingScrollView?.sight(of: self) ?? .zero }
    /// What that will be once a glide under way ends. A key held down is ahead of the page.
    var resting: CGRect {
        guard let glide, glide.ends > ProcessInfo.processInfo.systemUptime else { return visible }
        return visible.offsetBy(dx: 0, dy: glide.offset - pageOffset)
    }

    private func still(_ change: () -> Void) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    // MARK: Places on the page

    /// The card at a point of this view, or nil in a gap or under the pinned header.
    func item(at point: CGPoint) -> Int? {
        if let pinned = layoutMap.pinnedHeader(at: visible.minY), (pinned.y..<pinned.y + layoutMap.metrics.header).contains(point.y) { return nil }
        return layoutMap.item(at: point)
    }

    /// A rectangle of this view in window points from the top left, as SwiftUI's global frames are.
    func windowFrame(_ rect: CGRect) -> CGRect {
        guard let content = window?.contentView else { return .zero }
        let inside = content.convert(rect, from: self)
        return content.isFlipped ? inside : CGRect(x: inside.minX, y: content.bounds.height - inside.maxY, width: inside.width, height: inside.height)
    }

    /// A card's picture in the window while any of it is on screen: where the flight into the player starts.
    func pictureInWindow(_ id: String) -> CGRect? {
        guard window != nil, let index = indexes[id], case let frame = pictureFrame(index), frame.intersects(visible) else { return nil }
        return windowFrame(frame)
    }

    /// How far the whole page is scrolled, clear of the toolbar.
    var pageOffset: CGFloat { enclosingScrollView?.pageOffset ?? 0 }
    /// The last card is in view or less than a screen below it.
    var endInView: Bool {
        guard let screen = enclosingScrollView?.contentView.bounds.height else { return false }
        return layoutMap.height - visible.maxY < screen
    }

    private func scrollPage(to offset: CGFloat, animated: Bool = false) { glides(to: enclosingScrollView?.scrollPage(to: offset, animated: animated)) }
    func glides(to offset: CGFloat?) { glide = offset.map { ($0, ProcessInfo.processInfo.systemUptime + Motion.fadeSeconds) } }

    func turn(_ turn: PageTurn) { glides(to: enclosingScrollView?.turn(turn, keeping: layoutMap.metrics.header)) }

    /// Scrolls the least that shows a card whole, clear of the pinned header. The first row brings what's above the grid with it.
    func reveal(_ index: Int) {
        let view = resting
        guard let offset = layoutMap.offset(revealing: index, in: view.rows, margin: Space.s12) else { return }
        let first = offset < view.minY && index < layoutMap.metrics.columns
        scrollPage(to: first ? 0 : pageOffset + offset - visible.minY, animated: abs(offset - view.minY) < view.height)
    }

    /// Where the page is: the first card still in view and how far past its top. Nil at the top.
    var place: ScrollPlace? {
        guard pageOffset > 0, let first = layoutMap.items(from: visible.minY, to: visible.maxY).first else { return nil }
        return ScrollPlace(video: videos[first].id, past: visible.minY - layoutMap.frame(first).minY)
    }

    /// Back to a place, once the page has been laid out tall enough. `done` runs once there, or at once if that video has gone.
    func go(to place: ScrollPlace, done: @escaping () -> Void) {
        pending = (place, 0, done)
        goToPending()
    }

    private func goToPending() {
        guard let pending, let scroll = enclosingScrollView, let page = scroll.documentView, window != nil, frame.width > 1 else { return }
        guard let index = indexes[pending.place.video] else {
            if !videos.isEmpty { self.pending = nil; pending.done() }
            return
        }
        let rest = layoutMap.frame(index).minY + min(pending.place.past, layoutMap.metrics.cell.height)
        let offset = pageOffset + rest - visible.minY
        let reachable = page.frame.height + scroll.contentInsets.bottom - scroll.contentView.bounds.height + scroll.contentInsets.top
        if offset > reachable + 1, pending.tries < 20 {
            self.pending?.tries += 1
            DispatchQueue.main.async { [weak self] in self?.goToPending() }
            return
        }
        self.pending = nil
        placing = true
        scrollPage(to: offset)
        placing = false
        pending.done()
    }

    // MARK: Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        guard pointer != nil else { return }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    /// Whether this is what the pointer is on there. Moves are told to every view under the pointer: to a feed hidden by the video
    /// playing over it, and to cards under a panel.
    func receives(_ point: CGPoint) -> Bool { window?.view(under: convert(point, to: nil))?.isDescendant(of: self) == true }
    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
    override func mouseEntered(with event: NSEvent) { pointer?.moved(to: point(event)) }
    override func mouseMoved(with event: NSEvent) { pointer?.moved(to: point(event)) }
    override func mouseExited(with event: NSEvent) { pointer?.left() }
    /// The click that brings a background window forward counts, as a button's does.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { pointer?.down(at: point(event), timestamp: event.timestamp) }
    override func mouseUp(with event: NSEvent) { pointer?.up(at: point(event), command: event.modifierFlags.contains(.command)) }
    /// Pinching steps through the card sizes, as ⌘+ and ⌘− do.
    override func magnify(with event: NSEvent) {
        guard let resize = pointer?.hooks.resize else { super.magnify(with: event); return }
        if event.phase == .began { pinched = 0 }
        pinched += event.magnification
        guard abs(pinched) >= 0.2 else { return }
        resize(pinched > 0 ? 1 : -1)
        pinched = 0
    }
    override func menu(for event: NSEvent) -> NSMenu? { pointer?.menu(at: point(event)) }
    override func mouseDragged(with event: NSEvent) {
        let point = point(event)
        guard let dragged = pointer?.dragged(to: point) else { return }
        DragPayload.begin(.videos(dragged))
        let items = dragged.enumerated().map { number, video in
            let item = NSDraggingItem(pasteboardWriter: DragPayload.pasteboardItem(url: video.url, title: video.title))
            let shift = CGFloat(min(number, 3)) * 6
            let image = DragPayload.image(for: video)
            item.setDraggingFrame(NSRect(x: point.x - 80 + shift, y: point.y - (image == nil ? 10 : 45) + shift, width: 160, height: image == nil ? 20 : 90),
                                  contents: image ?? NSImage(systemSymbolName: "link", accessibilityDescription: nil))
            return item
        }
        let session = beginDraggingSession(with: items, event: event, source: self)
        session.draggingFormation = dragged.count > 1 ? .pile : .none   // a pile shows how many
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .list }
    override func accessibilityLabel() -> String? { "Videos" }
    override func accessibilityChildren() -> [Any]? {
        let cards = videos.map { video -> Any in
            if let made = elements[video.id] { return made }
            let element = GridCardElement(id: video.id, grid: self)
            elements[video.id] = element
            return element
        }
        return cards + subviews.filter { !$0.isHidden && $0 is DiscButton }
    }
    override func accessibilityVisibleChildren() -> [Any]? {
        let shown = layoutMap.items(from: visible.minY, to: visible.maxY)
        return accessibilityChildren().map { Array($0[shown]) }
    }

    // MARK: Recycling

    private func mount(refill: Bool = false) {
        // SwiftUI hands over content and an appearance before there is anywhere to show them.
        guard window != nil, enclosingScrollView != nil, let layer, let ink, let paint else { return }
        let view = visible, row = layoutMap.metrics.cell.height + layoutMap.metrics.rowGap
        // The toolbar is see-through, so what's under it counts as in view.
        let above = (enclosingScrollView?.contentInsets.top ?? 0) + row
        let wanted = layoutMap.items(from: view.minY - above, to: view.maxY + row)
        for (index, cell) in cells where !wanted.contains(index) { retire(cell); cells[index] = nil }
        for index in wanted {
            let known = cells[index]
            guard known == nil || refill else { continue }
            let cell = known ?? take(layer)
            cells[index] = cell
            let frame = layoutMap.frame(index)
            if cell.root.frame != frame { cell.root.frame = frame }
            cell.root.isHidden = false
            cell.show(content.card(videos[index]), shape: content.shape, ink: ink, paint: paint, drawings: drawings)
        }
        placeHeaders(in: view, layer: layer, ink: ink, paint: paint)
        prepare(beyond: wanted, height: view.height, ink: ink)
    }

    private func take(_ layer: CALayer) -> GridCell {
        if let cell = spare.popLast() { return cell }
        let cell = GridCell(pictures: pictures)
        layer.addSublayer(cell.root)
        return cell
    }
    private func retire(_ cell: GridCell) { cell.clear(); spare.append(cell) }

    /// Words for the next screen and pictures for the next three rows, in the direction of travel, away from the main thread.
    private func prepare(beyond shown: Range<Int>, height: CGFloat, ink: CardInk) {
        guard shown != prepared, !videos.isEmpty else { return }
        prepared = shown
        let columns = layoutMap.metrics.columns, rows = max(3, Int((height / max(1, layoutMap.metrics.cell.height)).rounded(.up)))
        func ahead(_ rows: Int) -> Range<Int> {
            movingDown ? min(videos.count, shown.upperBound)..<min(videos.count, shown.upperBound + rows * columns) : max(0, shown.lowerBound - rows * columns)..<shown.lowerBound
        }
        drawings.prepare(ahead(rows).map { content.card(videos[$0]).words }, width: content.shape.textWidth, ink: ink)
        pictures.prefetch(ahead(3).compactMap { Thumbnail.primaryURL(videoID: videos[$0].id, listing: videos[$0].thumbnailURL) },
                          content.shape.pixels)
    }

    // MARK: Section headers

    private func placeHeaders(in view: CGRect, layer: CALayer, ink: CardInk, paint: GridPaint) {
        let height = layoutMap.metrics.header
        guard height > 0 else { return }
        let pinned = layoutMap.pinnedHeader(at: view.minY)
        let titles = content.sections.filter { !$0.videos.isEmpty }
        for section in layoutMap.sections.indices {
            let rest = layoutMap.headerTop(section), isPinned = pinned?.section == section, top = isPinned ? pinned!.y : rest
            guard isPinned || (rest + height > view.minY - 80 && rest < view.maxY) else { headers[section]?.isHidden = true; continue }
            let header = headers[section] ?? {
                let strip = CALayer(), text = CALayer()
                strip.delegate = StillLayers.shared; text.delegate = StillLayers.shared
                strip.zPosition = 10
                if let label = GridLabels.label(titles[section].title, .header, ink: ink) {
                    text.contents = label.image
                    text.frame = CGRect(x: 0, y: GridMetrics.headerAbove + ((GridMetrics.headerLine - label.size.height) / 2).rounded(), width: label.size.width, height: label.size.height)
                }
                strip.addSublayer(text); layer.addSublayer(strip); headers[section] = strip
                return strip
            }()
            header.isHidden = false
            header.frame = CGRect(x: 0, y: top, width: bounds.width, height: height)
            // A ground only over cards: where it belongs, it would hide the top of the ring on the row under it.
            header.backgroundColor = top == rest ? nil : paint.heading
        }
    }
}

extension GridView: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? [.copy, .generic] : [.copy, .link, .generic]
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) { DragPayload.end() }
}

/// Where a page was left: a video, and how far past its top. It survives another number of columns and new videos arriving above.
struct ScrollPlace: Equatable { var video: String; var past: CGFloat }
