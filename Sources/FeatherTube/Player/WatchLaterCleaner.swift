import Foundation
import TubeCore

/// **Watch Later cleans itself** in Settings: a video you finish leaves the list as its menu item would take it out, so ⌘Z puts it back.
@MainActor
final class WatchLaterCleaner {
    static let settingKey = "cleansWatchLater"

    private let library: Library, edits: UndoableEdits
    private let enabled: @MainActor () -> Bool
    private let signedIn: @MainActor () -> Bool
    private let developmentSession: @MainActor () -> Bool

    init(library: Library, edits: UndoableEdits,
         enabled: @escaping @MainActor () -> Bool = { UserDefaults.standard.bool(forKey: WatchLaterCleaner.settingKey) },
         signedIn: @escaping @MainActor () -> Bool = { PremiumSession.read() != nil },
         developmentSession: @escaping @MainActor () -> Bool = { PremiumSession.usesLocalSession }) {
        self.library = library; self.edits = edits
        self.enabled = enabled; self.signedIn = signedIn; self.developmentSession = developmentSession
    }

    func finished(_ video: FeedVideo, reachedEnd: Bool, position: Double) {
        guard enabled() else { return }   // the rest reads the session and the disk
        guard WatchLaterCleanup.qualifies(enabled: true, signedIn: signedIn(), developmentSession: developmentSession(),
                                          reachedEnd: reachedEnd, position: position, duration: video.duration) else { return }
        guard !library.wantsInWatchLater(video.id) else { edits.setWatchLater(video, saved: false); return }
        // What's loaded is the top of the list, or nothing: only a video that YouTube says is in it is taken out. Once, though it's
        // finished both at its end and on being left there.
        Task {
            guard await library.watchLater.hasBelow(video.id), enabled(), !library.changingWatchLater.contains(video.id) else { return }
            edits.setWatchLater(video, saved: false)
        }
    }
}
