import Foundation

/// Why one source of a video's streams had none to give.
public struct SourceFailure: Error, Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        /// Something about this video only: a status, no formats to choose from.
        case video(String)
        /// It's a live stream: no account's files, and the cookieless answer has its manifest.
        case live
        /// Someone is waiting, and the player script isn't ready yet.
        case notReady
        case offline
        /// No answer in time: its own trouble, or the connection's (`MediaEngine.resolve` tells which).
        case timedOut
        /// An answer that can't be read, or that isn't one.
        case broken(String)
        /// Read as signed out: the session, not the client.
        case signedOut
        /// Its formats stream only through SABR.
        case sabr
        /// Every format is encrypted.
        case drm
        /// Its files answer 403, from their start or partway: they want a proof-of-origin token, say.
        case forbidden
    }
    public let reason: Reason
    public init(_ reason: Reason) { self.reason = reason }
    /// One of its requests failed: `what` was wrong if it wasn't the network's doing.
    public init(request error: any Error, _ what: String = "error") {
        self.init(FailureMessage.saysOffline(error) ? .offline : (error as? URLError)?.code == .timedOut ? .timedOut : .broken(what))
    }

    /// A short name for the startup log.
    public var label: String {
        switch reason {
        case .video(let why), .broken(let why): why
        case .live: "live"
        case .notReady: "not_ready"
        case .offline: "offline"
        case .timedOut: "timed_out"
        case .signedOut: "logged_out"
        case .sabr: "sabr"
        case .drm: "drm"
        case .forbidden: "forbidden"
        }
    }

    /// Says something about the source rather than this video or this moment.
    public var blamesSource: Bool {
        switch reason {
        case .video, .live, .notReady, .offline: false
        case .timedOut, .broken, .signedOut, .sabr, .drm, .forbidden: true
        }
    }
}

/// Whether a source is worth asking: it's left alone for a while when its answers stop being good.
public struct SourceHealth: Sendable {
    /// Errors in a row, the last of them and when it was.
    private var errors = 0, error: SourceFailure?, erroredAt = Date.distantPast
    /// SABR-only or encrypted answers in a row.
    private var unplayable = 0
    private var off: (failure: SourceFailure, since: Date, until: Date)?
    public init() {}

    /// Why it isn't asked now; nil when it is. Errors and refused files from before the network last changed (`networkSince`) were as
    /// likely its own.
    public func offReason(now: Date, networkSince: Date = .distantPast) -> String? {
        turnedOff(now, networkSince) ?? (errors >= 3 && errorsCount(now, networkSince) ? error?.label : nil)
    }
    private func turnedOff(_ now: Date, _ networkSince: Date) -> String? {
        guard let off, now < off.until, off.failure.reason != .forbidden || off.since >= networkSince else { return nil }
        return off.failure.label
    }
    private func errorsCount(_ now: Date, _ networkSince: Date) -> Bool { now.timeIntervalSince(erroredAt) <= 10 * 60 && erroredAt >= networkSince }

    public mutating func answered() { errors = 0; unplayable = 0 }

    /// Three errors in a row, or an answer read as signed out (the helper's path finds out about the session and refreshes it):
    /// ten minutes. SABR or encryption twice (two videos: the session's experiment, not one video's), or files that want a
    /// token: half an hour.
    public mutating func failed(_ failure: SourceFailure, now: Date, networkSince: Date = .distantPast) {
        switch failure.reason {
        case .video, .live: errors = 0
        case .notReady, .offline: break
        case .timedOut, .broken:
            if !errorsCount(now, networkSince) { errors = 0 }
            errors += 1; error = failure; erroredAt = now
        case .signedOut: turnOff(failure, for: 10 * 60, now, networkSince)
        case .sabr, .drm:
            unplayable += 1
            if unplayable >= 2 { unplayable = 0; turnOff(failure, for: 30 * 60, now, networkSince) }
        case .forbidden: turnOff(failure, for: 30 * 60, now, networkSince)
        }
    }

    private mutating func turnOff(_ failure: SourceFailure, for seconds: TimeInterval, _ now: Date, _ networkSince: Date) {
        guard turnedOff(now, networkSince) == nil else { return }
        off = (failure, now, now.addingTimeInterval(seconds))
    }
}
