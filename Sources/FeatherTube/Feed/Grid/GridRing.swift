import AppKit
import QuartzCore
import TubeCore

/// The keyboard's ring: one layer, moved to its card. The page scrolls the least that shows the card, and a rest on it gets its stream
/// ready as a hover does. It watches the selection itself, so an arrow press redraws nothing else.
@MainActor final class GridRing {
    private unowned let grid: GridView
    private let app: AppModel
    private let ring = GridPaint.ringLayer()
    private var shown: String?, rest: Task<Void, Never>?, ended = false

    init(grid: GridView, app: AppModel) {
        self.grid = grid; self.app = app
        ring.zPosition = 6; ring.isHidden = true
        grid.layer?.addSublayer(ring)
        watch()
    }

    private func watch() {
        withObservationTracking { _ = (app.keyboardSelection, app.keyboardActive) } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, !self.ended else { return }
                self.watch(); self.follow()
            }
        }
    }

    /// The ring moved: the page follows it.
    private func follow() {
        let now = app.keyboardActive ? app.keyboardSelection : nil
        place()
        guard now != shown else { return }
        shown = now
        rest?.cancel()
        guard let now, let index = grid.index(of: now) else { return }
        grid.reveal(index)
        guard !grid.content.picks else { return }
        let video = grid.videos[index]
        rest = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard let self, self.app.keyboardActive, self.app.keyboardSelection == now, self.app.canFocusGrid else { return }
            self.app.playback.prefetch(video)
        }
    }

    /// Around the ringed card's picture, wherever the page has it now.
    func place() {
        let index = app.keyboardActive ? app.keyboardSelection.flatMap(grid.index(of:)) : nil
        ring.isHidden = index == nil
        guard let index, let paint = grid.paint else { return }
        ring.borderColor = paint.ring
        ring.frame = GridPaint.ringFrame(around: grid.pictureFrame(index))
    }

    func end() { ended = true; rest?.cancel() }
}
