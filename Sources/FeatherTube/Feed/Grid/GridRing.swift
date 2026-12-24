import AppKit
import QuartzCore
import TubeCore

/// The keyboard's ring: one layer, moved to its card. The page scrolls the least that shows the card, and a rest on it gets its stream
/// ready as a hover does. It watches the app's value itself, so an arrow press redraws nothing else.
@MainActor final class GridRing {
    private unowned let grid: GridView
    private let app: AppModel, page: PageMemory
    private let ring = GridPaint.ringLayer()
    private var shown: String?, rest: Task<Void, Never>?, ended = false

    init(grid: GridView, app: AppModel, page: PageMemory) {
        self.grid = grid; self.app = app; self.page = page
        ring.zPosition = 6; ring.isHidden = true
        grid.layer?.addSublayer(ring)
        app.ringedVideo = { [weak self] in self?.card }
        watch()
    }

    private func watch() {
        withObservationTracking { _ = app.ringed } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, !self.ended else { return }
                self.watch(); self.follow()
            }
        }
    }
    /// Escape, a click and another list put the ring away; a card that's dismissed hands it on.
    private func follow() {
        guard app.ringed != shown else { return }
        if let index = app.ringed.flatMap(grid.index(of:)) { put(on: index) } else { shown = nil; rest?.cancel(); place() }
    }

    /// The ringed card while it's in sight: no key acts on one you can't see.
    var card: FeedVideo? {
        app.ringed.flatMap(grid.index(of:)).flatMap { grid.layoutMap.shows($0, in: grid.resting.rows) ? grid.videos[$0] : nil }
    }

    /// An arrow: on from the card they were last on, or from the first in view when that isn't.
    func move(_ direction: GridKey.Direction) {
        let map = grid.layoutMap, view = grid.resting.rows, last = page.ring, card = last.flatMap { grid.index(of: $0.card) }
        // The card has gone (dismissed): the one that took its place.
        if let last, card == nil, case let index = min(last.index, map.count - 1), map.shows(index, in: view) { put(on: index) }
        else if let next = map.move(direction, from: card, in: view) { put(on: next) }
    }

    /// On a card, and the page with it: now, since a key held down moves again before anything is drawn.
    func put(on index: Int) {
        let video = grid.videos[index]
        page.ring = .init(card: video.id, index: index)
        if app.ringed != video.id { app.ringed = video.id }
        place()
        grid.reveal(index)
        guard shown != video.id else { return }
        shown = video.id
        rest?.cancel()
        guard !grid.content.picks else { return }
        rest = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard let self, self.app.ringed == video.id, self.app.canFocusGrid else { return }
            self.app.playback.prefetch(video)
        }
    }

    /// A clicked card has no ring, but the arrows go on from it.
    func start(from card: String) {
        if let index = grid.index(of: card) { page.ring = .init(card: card, index: index) }
    }

    /// A card is about to be dismissed: the one that takes its place takes over from it.
    func leave(_ card: String) {
        let next = GridFocus.selection(after: card, in: grid.videos.map(\.id), current: page.ring?.card)
        if let next { start(from: next) } else { page.ring = nil }
        if app.ringed == card { app.ringed = next }
    }

    /// Around the ringed card's picture, wherever the page has it now.
    func place() {
        if let last = page.ring { start(from: last.card) }   // by its number in the list as it is now
        let index = app.ringed.flatMap(grid.index(of:))
        ring.isHidden = index == nil
        guard let index, let paint = grid.paint else { return }
        ring.borderColor = paint.ring
        GridPaint.put(ring, around: grid.pictureFrame(index), radius: grid.content.shape.radius)
    }

    func end() { ended = true; rest?.cancel() }
}
