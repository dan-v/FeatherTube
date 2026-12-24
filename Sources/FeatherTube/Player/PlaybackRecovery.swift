import AVFoundation
import TubeCore

/// What the player keeps for recovering from failures and stalls: the recoveries this video has had (`RecoveryLedger`), the
/// videos whose AV1 failed, the item that failed last, and what's waiting (`RecoveryWait`) with its handles: a stall's patience,
/// or the network listener. PlayerModel decides each failure's route (`FailureRoute`) and carries it out; the waiting is here.
@MainActor final class PlaybackRecovery {
    /// In seconds: a video recovers once per `window` (`RecoveryLedger`), a stall lasts `patience` before the network is listened
    /// for, and a connection that's back has `settle` to stay, longer after a stall, which AVPlayer may still end by itself.
    struct Waits { var window = 120.0, patience = 2.0, settle = 1.0, stallSettle = 5.0 }
    private let waits: Waits
    private let network: NetworkWait.PathSource
    /// `NetworkConditions.since`.
    private let networkSince: () -> Date
    init(waits: Waits = Waits(), network: @escaping NetworkWait.PathSource = NetworkWait.system, networkSince: @escaping () -> Date = { NetworkConditions.shared.since }) {
        self.waits = waits; self.network = network; self.networkSince = networkSince
    }

    private var ledger = RecoveryLedger()
    /// Videos whose AV1 stream failed this session; they use H.264 from then on.
    private var av1Failed: Set<String> = []
    /// The item that failed last, or whose addresses ran out: an open's failure while it's still in must not leave a spinner for good.
    weak var failedItem: AVPlayerItem?
    /// When the item playing went in.
    var installedAt = Date.distantPast

    /// `RecoveryWait`, with what each state holds: the patience's task, or the listener (letting go of it stops listening).
    private enum Waiting {
        case none
        case patience(Task<Void, Never>)
        case listening(NetworkWait, stall: Bool)
    }
    private var waiting = Waiting.none

    var wait: RecoveryWait {
        switch waiting {
        case .none: .none
        case .patience: .stallPatience
        case .listening(_, let stall): .listening(stall: stall)
        }
    }

    /// Ends whatever waits (a patience stops), and waits for `next` instead.
    private func replaceWaiting(with next: Waiting) {
        if case .patience(let task) = waiting { task.cancel() }
        waiting = next
    }

    // MARK: Recoveries

    func canClaim(_ key: String) -> Bool { ledger.canClaim(key, now: Date(), window: waits.window) }
    func claim(_ key: String) -> Bool { ledger.claim(key, now: Date(), window: waits.window) }
    /// A reused stream was resolved afresh: that's this window's recovery.
    func noteRecovery(_ key: String) { ledger.note(key, now: Date()) }
    /// Another video: none of the last one's recoveries count.
    func forgetRecoveries() { ledger.reset() }

    func allowsAV1(videoID: String?) -> Bool { !av1Failed.contains(videoID ?? "") }
    /// The stream was AV1 and this video hasn't fallen back to H.264 yet.
    func canRetryWithoutAV1(codec: String, url: URL) -> Bool {
        guard codec.hasPrefix("av01"), let id = VideoLink.videoID(in: url) else { return false }
        return !av1Failed.contains(id)
    }
    func noteAV1Failed(_ url: URL) { if let id = VideoLink.videoID(in: url) { av1Failed.insert(id) } }

    // MARK: Waiting

    /// Listens for the network for `key`'s video. `retry` (the reopen) runs once a recovery can be claimed: when the connection
    /// is back and has settled, or at once if a failure finds it up. `show` puts a failure on screen, once, if the path is
    /// down or the recovery can't be claimed yet. A stall's retry first asks `stillStalled`: AVPlayer may have carried on by itself.
    func listen(for key: String, stalled: Bool, stillStalled: @escaping () -> Bool, show: (() -> Void)?, retry: @escaping () -> Void) {
        var pendingShow = show
        let showOnce = { pendingShow?(); pendingShow = nil }
        let tryAgain = {
            // AVPlayer may have picked up again on its own, or been paused.
            if stalled && !stillStalled() { self.replaceWaiting(with: .none); return }
            guard self.claim(key) else { showOnce(); return }
            retry()
        }
        // Wi-Fi to Ethernet, or a VPN: what was buffered hides it for some seconds, so a stall can come after the change it's from.
        let since = networkSince(), missed = stalled && since > installedAt && Date().timeIntervalSince(since) < 60
        replaceWaiting(with: .listening(NetworkWait(path: network, missed: missed, delay: { [weak self, waits] in
            (self?.ledger ?? RecoveryLedger()).retryDelay(key, now: Date(), window: waits.window, settle: stalled ? waits.stallSettle : waits.settle)
        }, online: {
            if !stalled { tryAgain() }
        }, offline: {
            showOnce()
        }, returned: {
            tryAgain()
        }), stall: stalled))
    }

    /// Whether playback is stalled on the network changed or was re-checked (`RecoveryWait.stallChanged`). A stall on a stream
    /// that outlasts the patience calls `patienceEnded`, which listens (`listen(…, stalled: true)`) if it's still stalled.
    func stallChanged(stalled: Bool, streaming: Bool, stillStalled: @escaping () -> Bool, listen: @escaping () -> Void) {
        let next = wait.stallChanged(stalled: stalled, streaming: streaming)
        guard next != wait else { return }
        switch next {
        case .stallPatience:
            replaceWaiting(with: .patience(Task { [weak self, waits] in
                try? await Task.sleep(for: .seconds(waits.patience))
                guard let self, !Task.isCancelled else { return }
                let after = self.wait.patienceEnded(stillStalled: stillStalled())
                self.waiting = .none
                if after == .listening(stall: true) { listen() }
            }))
        default: replaceWaiting(with: .none)
        }
    }

    /// The open it was for is over (another open, Stop, a file): nothing waits.
    func cancelWait() { replaceWaiting(with: .none) }

    // MARK: Reading a failure

    static func isDecodeFailure(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == AVFoundationErrorDomain && [AVError.decoderNotFound.rawValue, AVError.decoderTemporarilyUnavailable.rawValue, AVError.fileFormatNotRecognized.rawValue].contains(ns.code) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error { return isDecodeFailure(underlying) }
        return false
    }

    /// AVFoundation often says only that it ran out of variants; what actually went wrong is in the item's log.
    static func lostConnection(_ underlying: Error?, message: String, errors: [AVPlayerItemErrorLogEvent]) -> Bool {
        if let underlying, FailureMessage.isConnectionFailure(underlying) { return true }
        if FailureMessage.isConnectionMessage(message) { return true }
        return errors.contains { FailureMessage.isUnreachable(domain: $0.errorDomain, code: $0.errorStatusCode) }
    }

    /// A recovery resolves the failed video afresh; every other video's stream stays cached (only a session change clears them
    /// all). The reopen may ask at the chosen or the default height, with or without AV1, so each goes.
    static func evict(_ url: URL, heights: Set<Int>) {
        for height in heights {
            for av1 in [true, false] { Resolver.evictPlayback(url, height: height, av1: av1) }
        }
    }
}
