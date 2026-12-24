import Foundation

/// Why a video is being opened. Raw values are what the startup log records (scripts/startup-report.py reads them).
public enum OpenTrigger: String, Sendable {
    /// A person asked for it: a click, a link, a key.
    case user
    /// The queue advanced at the end of a video.
    case queue
    /// The same video again with another quality, audio track or Audio Only setting.
    case quality, audio, listening
    /// Opening again to recover: the network came back, or the codec failed.
    case networkRecovery = "network_recovery", codecFallback = "codec_fallback"

    public var isRecovery: Bool { self == .networkRecovery || self == .codecFallback }

    /// A person's open and the queue's carry the start they asked for (a link's time, a scrubbed preview's) until the video is in.
    public var keepsOpeningStart: Bool { self == .user || self == .queue }
}

/// What an open does, decided before anything resolves: only move to a link's time, or resolve, and then
/// what the resolve takes over from the video playing now.
public enum OpenPlan: Equatable, Sendable {
    /// A link to the video already playing, with a time: it only moves there.
    case seekInPlace(Double)
    case resolve(Resolve)

    public struct Resolve: Equatable, Sendable {
        /// Carries on the installed item (a quality, audio or Audio Only switch, a recovery of it): the
        /// position, play or pause and the frame stay, and the stream already resolved can be reused.
        public var switching: Bool
        /// Another video: the per-video choices (quality, audio track, the loop) start afresh.
        public var newVideo: Bool
        /// Another video was asked for, so its recoveries are all to come. Trying one again over the Floating Player's isn't asking:
        /// forgotten each time, a video that can't play would be tried for ever.
        public var forgetsRecoveries: Bool
        /// The playing item goes at once, rather than its frame and details staying up while the next one resolves.
        public var releasesItem: Bool
        /// The Floating Player plays on while another video resolves: what it has is kept, for if that click fails.
        public var keepsFloatingSelection: Bool
        /// How the play/pause intent answers to this open (`PlaybackIntent`).
        public var revision: Revision
    }

    public enum Revision: Equatable, Sendable {
        /// A recovery continues the intent as it was, a pause since the failure included. An open tried again answers to what it did
        /// the first time.
        case unchanged
        /// A new selection: it autoplays once ready, the old item's controls staying truthful while it plays on (`requestSelection`).
        case selection(keepingCurrentPlayback: Bool)
    }

    /// - Parameters:
    ///   - continuing: the caller carries on the installed item (a switch or a recovery of it), rather than a person's open.
    ///   - switchUnderway: a switch of the current video is already preparing; an open of the same video carries it on.
    ///   - sameVideoReady: the video asked for is the one installed, ready, neither over nor failed, and no other open is under way.
    ///   - linkTime: the time the open asks for (its start, or the link's).
    public static func make(trigger: OpenTrigger, continuing: Bool, switchUnderway: Bool, url: URL, currentURL: URL?, hasItem: Bool,
                            sameVideoReady: Bool, linkTime: Double?, floatingOpen: Bool) -> OpenPlan {
        if trigger == .user, sameVideoReady, let linkTime { return .seekInPlace(linkTime) }
        let newVideo = url != currentURL
        // Switching videos clears the old one at once; the Floating Player keeps playing until the switch, so its window never goes blank.
        let releasesItem = hasItem && newVideo && !floatingOpen
        return .resolve(Resolve(
            switching: (continuing || switchUnderway) && !newVideo,
            newVideo: newVideo,
            forgetsRecoveries: newVideo && !trigger.isRecovery,
            releasesItem: releasesItem,
            keepsFloatingSelection: newVideo && floatingOpen && hasItem && currentURL != nil,
            revision: trigger.isRecovery ? .unchanged : .selection(keepingCurrentPlayback: hasItem && !releasesItem)))
    }

    /// Where a reopen starts. Nothing of this video has played yet (a recovery before its first item): the start the open asked for
    /// still holds (a link's time, a scrubbed preview's). Once its item is in, the switch carries on from where that is instead.
    public static func reopenStart(_ url: URL, currentURL: URL?, hasItem: Bool, openingStart: (url: URL, seconds: Double)?) -> Double? {
        guard !hasItem || url != currentURL, let openingStart, openingStart.url == url else { return nil }
        return openingStart.seconds
    }
}
