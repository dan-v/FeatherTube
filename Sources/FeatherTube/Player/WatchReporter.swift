import Foundation
import TubeCore

/// Tells YouTube about real watching, signed in, with **Add videos I watch to my YouTube history** on in Settings (the default), so
/// the account's history, resume positions and recommendations follow what you watch here, as they would on YouTube's own
/// players. Signed out it does nothing at all. Nothing runs on a timer: requests leave at a pause, a stop or the end. With the
/// account's watch history paused on YouTube, nothing is sent. Every failure is silent, and what it would have said isn't retried.
@MainActor
final class WatchReporter {
    static let settingKey = WatchHistorySetting.key

    /// On unless turned off; whoever set the old off-by-default setting keeps that choice. Registered, not written, so a reset
    /// or a never-touched preference keeps following the default.
    static func registerDefault(_ defaults: UserDefaults = .standard) {
        let previous = defaults.object(forKey: WatchHistorySetting.previousKey) as? Bool
        defaults.register(defaults: [settingKey: WatchHistorySetting.initialValue(previous: previous)])
    }

    /// The tracking addresses cost one read, made only when there's something to report, and at most once per watch.
    private final class Lookup {
        var task: Task<WatchTracking?, Never>?
    }
    private struct Watch {
        let videoID: String, session: UUID, duration: Double?, began: Date
        let cpn = WatchReport.newCPN()
        let lookup = Lookup()
        var ledger = WatchLedger()
        /// `over`: its end has been told, or the setting was found off. What plays of the video after that is another watch.
        var playing = false, over = false
    }

    private let tracking: @MainActor (String) async -> WatchTracking?
    private let send: @MainActor (URL) async -> Void
    private let enabled: @MainActor () -> Bool
    private let signedIn: @MainActor () -> Bool
    private let historyPaused: @MainActor () async -> Bool?
    private let developmentSession: @MainActor () -> Bool
    private let session: @MainActor () -> UUID
    private let now: @MainActor () -> Date
    private var watch: Watch?
    private var lastSend: Task<Void, Never>?
    /// How often the setting was found off. A report from before that isn't sent, even if it's on again by its turn.
    private var timesOff = 0
    /// Reports handed over and not done with yet: quitting gives them a moment.
    private(set) var unsent = 0

    init(tracking: @escaping @MainActor (String) async -> WatchTracking? = { await YouTubeAccount.watchTracking(videoID: $0) },
         send: @escaping @MainActor (URL) async -> Void = { await YouTubeAccount.sendWatchPing($0) },
         enabled: @escaping @MainActor () -> Bool = { UserDefaults.standard.bool(forKey: WatchReporter.settingKey) },
         signedIn: @escaping @MainActor () -> Bool = { PremiumSession.read() != nil },
         historyPaused: @escaping @MainActor () async -> Bool? = { await YouTubeAccount.watchHistoryPaused() },
         developmentSession: @escaping @MainActor () -> Bool = { PremiumSession.watchPingsBlocked },
         session: @escaping @MainActor () -> UUID = { PremiumSession.generation },
         now: @escaping @MainActor () -> Date = { Date() }) {
        self.tracking = tracking; self.send = send; self.enabled = enabled; self.signedIn = signedIn; self.historyPaused = historyPaused
        self.developmentSession = developmentSession; self.session = session; self.now = now
    }

    /// Off costs one preference read. `wanted` false is the person's pause rather than a stall or a seek. Also to be called when the
    /// setting is switched: off, what it knew goes, with what's waiting to be sent; on again, another watch begins from here.
    func sync(playing: Bool, wanted: Bool, position: @autoclosure () -> Double) {
        guard enabled() else {
            timesOff += 1
            watch?.ledger = WatchLedger(); watch?.playing = false; watch?.over = true
            return
        }
        guard watch != nil else { return }
        if playing != watch?.playing {
            if playing, let last = watch, last.over { watch = Watch(videoID: last.videoID, session: session(), duration: last.duration, began: now()) }
            watch?.playing = playing
            watch?.ledger.playing(playing, at: position())
        }
        if !playing && !wanted { report(leaving: false) }
    }

    /// A new item is about to go in. A quality switch or a recovery goes on being the same watch, and so does Try Again on a video that
    /// never ended. A live stream (no duration) and its recording are two: neither's times mean anything in the other.
    func itemChanging(to videoID: String?, duration: Double? = nil, continuing: Bool, position: @autoclosure () -> Double) {
        sync(playing: false, wanted: true, position: position())
        if continuing || (videoID != nil && watch?.videoID == videoID && watch?.over == false && (watch?.duration == nil) == (duration == nil)) { return }
        report(leaving: true)
        watch = videoID.map { Watch(videoID: $0, session: session(), duration: duration, began: now()) }
    }

    /// The video's end, or it's about to start over.
    func ended(position: @autoclosure () -> Double) {
        sync(playing: false, wanted: true, position: position())
        report(leaving: true)
        watch?.over = true
    }

    func released(position: @autoclosure () -> Double) {
        sync(playing: false, wanted: true, position: position())
        report(leaving: true)
        watch = nil
    }

    /// For checks: everything already handed over has been sent.
    func settled() async { await lastSend?.value }

    private func allowed(_ expected: UUID, _ offs: Int) -> Bool {
        enabled() && offs == timesOff && signedIn() && !developmentSession() && session() == expected
    }

    private func report(leaving: Bool) {
        guard let current = watch, allowed(current.session, timesOff), let report = watch?.ledger.report(leaving: leaving) else { return }
        let previous = lastSend, lookup = current.lookup, id = current.videoID, cpn = current.cpn, expected = current.session, offs = timesOff
        let moment = WatchReport.Moment(length: current.duration, elapsed: now().timeIntervalSince(current.began), leaving: leaving)
        // In order, one at a time, and each checks again: the setting or the account can change while they wait.
        unsent += 1
        lastSend = Task { [weak self] in
            defer { self?.unsent -= 1 }
            await previous?.value
            guard let self, self.allowed(expected, offs) else { return }
            // Paused on YouTube: the account asked for nothing to be added, so nothing is said. Unknown goes ahead; YouTube
            // itself keeps a paused history out.
            guard await self.historyPaused() != true, self.allowed(expected, offs) else { return }
            let loader = self.tracking
            if lookup.task == nil { lookup.task = Task { @MainActor in await loader(id) } }
            guard let tracking = await lookup.task?.value else { return }
            for url in report.urls(tracking: tracking, cpn: cpn, at: moment) {
                guard self.allowed(expected, offs) else { return }
                await self.send(url)
            }
        }
    }
}
