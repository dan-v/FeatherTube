import AppKit
import TubeCore

/// **Watch Later cleans itself** in Settings: a video you finish leaves the list through the same path as its menu item, and ⌘Z puts it back.
@MainActor
final class WatchLaterCleaner {
    static let settingKey = "cleansWatchLater"

    private let isInWatchLater: @MainActor (String) -> Bool
    private let setWatchLater: @MainActor (FeedVideo, Bool) -> Void
    private let undoManager: @MainActor () -> UndoManager?
    private let enabled: @MainActor () -> Bool
    private let signedIn: @MainActor () -> Bool
    private let developmentSession: @MainActor () -> Bool

    init(isInWatchLater: @escaping @MainActor (String) -> Bool, setWatchLater: @escaping @MainActor (FeedVideo, Bool) -> Void, undoManager: @escaping @MainActor () -> UndoManager?,
         enabled: @escaping @MainActor () -> Bool = { UserDefaults.standard.bool(forKey: WatchLaterCleaner.settingKey) },
         signedIn: @escaping @MainActor () -> Bool = { PremiumSession.read() != nil },
         developmentSession: @escaping @MainActor () -> Bool = { PremiumSession.usesLocalSession }) {
        self.isInWatchLater = isInWatchLater; self.setWatchLater = setWatchLater; self.undoManager = undoManager
        self.enabled = enabled; self.signedIn = signedIn; self.developmentSession = developmentSession
    }

    func finished(_ video: FeedVideo, reachedEnd: Bool, position: Double) {
        guard enabled() else { return }   // the rest reads the session and the disk
        guard WatchLaterCleanup.qualifies(enabled: true, signedIn: signedIn(), developmentSession: developmentSession(), inWatchLater: isInWatchLater(video.id),
                                          reachedEnd: reachedEnd, position: position, duration: video.duration) else { return }
        setWatchLater(video, false)
        undoManager()?.registerUndo(withTarget: self) { cleaner in
            // Still listed means the removal failed, and there's nothing to put back.
            if !cleaner.isInWatchLater(video.id) { cleaner.setWatchLater(video, true) }
        }
        undoManager()?.setActionName("Remove from Watch Later")
    }
}
