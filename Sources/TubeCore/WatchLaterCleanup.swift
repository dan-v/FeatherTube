/// Whether a video just finished leaves Watch Later. "Finished" is the moment `PlaybackState.recordWatch` counts a watch as
/// completed: it reached the end, or it stopped in the outro. Having been watched some other time doesn't count.
public enum WatchLaterCleanup {
    public static func qualifies(enabled: Bool, signedIn: Bool, developmentSession: Bool, inWatchLater: Bool,
                                 reachedEnd: Bool, position: Double, duration: Double?) -> Bool {
        guard enabled, signedIn, !developmentSession, inWatchLater else { return false }
        if reachedEnd { return true }
        guard position.isFinite, let duration, duration.isFinite else { return false }
        return PlaybackState.isNearEnd(position, of: duration)
    }
}
