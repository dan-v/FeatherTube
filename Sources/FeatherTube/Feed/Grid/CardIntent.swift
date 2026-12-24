import AppKit
import TubeCore

/// What resting the pointer on a card sets off: its stream is resolved early and quietly, then its preview plays, so by the time the
/// click lands the video is usually in hand. Passing over cards starts nothing.
@MainActor final class CardIntent {
    let app: AppModel
    /// The previews this grid started are its own; nobody else's are stopped by it.
    let owner = UUID()
    private(set) var video: FeedVideo?
    private(set) var enteredAt: TimeInterval?
    private var wait: Task<Void, Never>?
    private var watching = 0
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    init(app: AppModel) {
        self.app = app
        for (name, mine) in [(NSApplication.didResignActiveNotification, false), (NSWindow.didResignKeyNotification, true)] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let window = note.object as? NSWindow
                MainActor.assumeIsolated { if !mine || MainWindow.isMain(window) { self?.stop() } }
            })
        }
    }
    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    private var previews: Bool { UserDefaults.standard.object(forKey: HoverPreview.settingKey) as? Bool ?? true }
    private var clear: Bool { !app.showingPalette && !app.showingShortcuts && !app.showingQueue && !app.managingSubscriptions }

    /// Hover work is for the window you're using: never behind another app or a panel.
    private static var pointerOwnsMainWindow: Bool {
        #if DEV_HARNESS
        if DevHarness.pretendFrontmost { return true }
        #endif
        return NSApp.isActive && MainWindow.isMain(NSApp.keyWindow)
    }

    /// `plays` is off for a list's small pictures: only the stream is got ready.
    func enter(_ video: FeedVideo, plays: Bool = true) {
        if self.video?.id != video.id { leave(); enteredAt = ProcessInfo.processInfo.systemUptime }
        self.video = video
        watch()
        wait?.cancel()
        wait = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Motion.dwellResolve))
            guard !Task.isCancelled, let self, Self.pointerOwnsMainWindow, self.clear else { return }
            // A preview never plays beside a video; its stream is still got ready.
            // With previews on, the preview is built now, hidden, and revealed at its own dwell: preparing it overlaps the wait.
            if plays && self.previews && !Motion.reduced && !self.app.playback.isPlaying { self.preview(after: Double(Motion.dwellPreview - Motion.dwellResolve) / 1000) }
            else { self.app.playback.prefetch(video) }
        }
    }

    func leave() { stop(); video = nil; enteredAt = nil; watching += 1 }

    /// Ends the work and keeps the card: the pointer is still on it.
    func stop() {
        wait?.cancel(); wait = nil
        app.hoverPreview.stop(owner: owner)
        if let video { app.playback.cancelPrefetch(video) }
    }

    func preview(after delay: TimeInterval = 0) {
        guard let video, previews, clear, !app.playback.isBusy, app.playback.canPrefetch(video), Self.pointerOwnsMainWindow,
              app.hoverPreview.owner != owner, let key = app.playback.prefetch(video) else { return }
        app.hoverPreview.start(owner: owner, cachedStream: Resolver.cachedPlayback(key), cacheKey: key, revealAfter: delay)
    }

    private var state: (UUID, Bool, Int) { (app.playback.selectionID, app.playback.isPlaying, app.session.revision) }

    /// Another video chosen, playback starting, a panel opening or the account changing: the preview has no business going on.
    private func watch() {
        watching += 1
        let turn = watching
        let before = state
        withObservationTracking { _ = state; _ = clear } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.watching == turn, self.video != nil else { return }
                let now = self.state
                if now.0 != before.0 || (now.1 && !before.1) || now.2 != before.2 || !self.clear { self.stop() }
                self.watch()
            }
        }
    }
}
