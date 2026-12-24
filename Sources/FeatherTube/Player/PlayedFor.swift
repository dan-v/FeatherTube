/// Does something once, after so much playing. The time runs only while `playing`, and nothing waits meanwhile: a video left
/// paused all night costs nothing.
@MainActor final class PlayedFor {
    private(set) var left: Duration
    private let act: () -> Void
    private var began: ContinuousClock.Instant?
    private var wait: Task<Void, Never>?

    init(_ time: Duration, act: @escaping () -> Void) { left = time; self.act = act }
    deinit { wait?.cancel() }

    var playing = false {
        didSet {
            guard playing != oldValue, left > .zero else { return }
            if let began { left -= ContinuousClock.now - began }
            began = playing ? .now : nil
            wait?.cancel()
            wait = !playing ? nil : Task { [weak self, left] in
                try? await Task.sleep(for: left)
                guard !Task.isCancelled, let self else { return }
                self.left = .zero
                self.act()
            }
        }
    }
}
