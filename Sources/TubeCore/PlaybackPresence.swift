/// Whether the person is with the video, for what playback does when they leave the watch page.
public enum PlaybackPresence {
    /// Leaving the watch page pauses inline playback, unless the picture is somewhere still up (the Floating Player, full
    /// screen), it's sound alone, or the setting keeps it going. A retry after the network comes back follows the same rule: it
    /// plays only where leaving wouldn't have paused it, and otherwise waits for the person to come back. The setting is read
    /// only if everything else says it would pause.
    public static func leavingPauses(showing: Bool, floating: Bool, fullScreen: Bool, listening: Bool,
                                     continuesWhenLeaving: @autoclosure () -> Bool) -> Bool {
        !showing && !floating && !fullScreen && !listening && !continuesWhenLeaving()
    }
}

/// The watch page's suggestions for the video playing: still to come, found (perhaps none), or the request failed (the page
/// offers Try Again). Kept by video, not by open: a switch or a recovery of the same video keeps them.
public enum RelatedState: Equatable, Sendable {
    case finding
    case found([RelatedVideo])
    case failed

    public var videos: [RelatedVideo] {
        if case .found(let videos) = self { return videos }
        return []
    }
    /// The request has finished, so the panel can say "None" rather than "Finding…".
    public var loaded: Bool { self != .finding }

    /// The request's answer: its videos, less any a resolve already found gone (their pictures are 404s and they'd only fail).
    public static func answer(_ videos: [RelatedVideo]?, gone: Set<String>) -> RelatedState {
        guard let videos else { return .failed }
        return .found(gone.isEmpty ? videos : videos.filter { !gone.contains($0.video.id) })
    }

    /// The item was let go: its list goes; whether the request had finished, or failed, stays until the next video asks.
    public var released: RelatedState {
        if case .found = self { return .found([]) }
        return self
    }
}
