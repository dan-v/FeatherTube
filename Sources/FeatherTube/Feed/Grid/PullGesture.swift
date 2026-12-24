import AppKit

/// Pulling a page down past its top. Only a scroll that began at the top counts, so a flick that arrives there and bounces doesn't,
/// and each pull counts once.
@MainActor final class PullGesture {
    static let distance: CGFloat = 64
    private var began = false
    nonisolated(unsafe) private var watches: [NSObjectProtocol] = []

    func watch(_ scroll: NSScrollView, offset: @escaping @MainActor () -> CGFloat, pulled: @escaping @MainActor () -> Void) {
        stop()
        func on(_ name: Notification.Name, _ run: @escaping @MainActor () -> Void) {
            watches.append(NotificationCenter.default.addObserver(forName: name, object: scroll, queue: nil) { _ in MainActor.assumeIsolated(run) })
        }
        on(NSScrollView.willStartLiveScrollNotification) { [weak self] in self?.began = offset() <= 0.5 }
        on(NSScrollView.didLiveScrollNotification) { [weak self] in
            guard let self, self.began, offset() <= -Self.distance else { return }
            self.began = false
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            pulled()
        }
        on(NSScrollView.didEndLiveScrollNotification) { [weak self] in self?.began = false }
    }
    private func stop() { watches.forEach(NotificationCenter.default.removeObserver); watches = [] }
    deinit { watches.forEach(NotificationCenter.default.removeObserver) }
}
