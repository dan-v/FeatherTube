import AVFoundation
import Observation
import TubeCore

/// Only the visible transport observes playback progress; browsing has no UI clock.
/// Ticks go straight to layer-backed sinks; SwiftUI hears only about rare changes
/// (duration, chapter) and, while the pointer is on the scrubber, the live position.
@MainActor @Observable
final class PlaybackClock {
    @ObservationIgnored private(set) var position = 0.0
    /// A live stream's is the end of its seekable window (AVPlayer's live timeline starts near 0 when the stream loads, so
    /// times stay absolute and every seek works unchanged). The window grows every second; this observed value moves in
    /// `liveStep` steps so SwiftUI doesn't redraw the scrubber each tick, while sinks get the exact edge.
    private(set) var duration = 0.0
    /// Playing a live stream (an indefinite item with a seekable window).
    private(set) var isLive = false
    private static let liveStep = 5.0
    private(set) var livePosition = 0.0
    private(set) var chapterIndex: Int?
    @ObservationIgnored var chapters = VideoChapters([], duration: nil) { didSet { updateChapter() } }
    @ObservationIgnored private var live = false
    @ObservationIgnored private var sinks: [UUID: (Double, Double) -> Void] = [:]
    @ObservationIgnored private let player: AVPlayer
    @ObservationIgnored private weak var model: PlayerModel?
    @ObservationIgnored private var visible = true
    @ObservationIgnored private var periodic: Any?
    @ObservationIgnored private var itemObservation: NSKeyValueObservation?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var durationObservation: NSKeyValueObservation?
    @ObservationIgnored private var jumpObservation: NSObjectProtocol?
    @ObservationIgnored private var active = false

    /// Started and not stopped: it follows the player (it ticks only while also visible and playing).
    var isRunning: Bool { active }
    var isTicking: Bool { periodic != nil }

    init(model: PlayerModel) {
        self.player = model.player; self.model = model; self.visible = model.playerWindowVisible
    }

    func setVisible(_ visible: Bool) {
        guard visible != self.visible else { return }
        self.visible = visible
        updateTimer()
        if visible { refresh() }
    }

    func start() {
        guard !active else { return }
        active = true
        itemObservation = player.observe(\.currentItem, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.bindItem() }
        }
        statusObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.updateTimer(); self?.refreshAfterStatusChange() }
        }
        jumpObservation = NotificationCenter.default.addObserver(forName: AVPlayerItem.timeJumpedNotification, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            Task { @MainActor [weak self] in
                guard let self, item === self.player.currentItem else { return }
                self.refresh()
            }
        }
        bindItem(); updateTimer(); refresh()
    }

    private func bindItem() {
        guard active else { return }
        // The duration settles as a video starts, while AVPlayer holds its lock to bring the audio output up (about 0.5 s
        // on AirPods): asking the time from the main thread then froze it for ~375 ms. Asked off the main thread instead.
        durationObservation = player.currentItem?.observe(\.duration, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.refreshAfterStatusChange() }
        }
        refresh()
    }

    private func updateTimer() {
        let needed = active && visible && player.timeControlStatus == .playing
        if needed && periodic == nil {
            periodic = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 600), queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.active, self.visible else { return }
                    self.refresh()
                }
            }
        } else if !needed, let periodic { player.removeTimeObserver(periodic); self.periodic = nil }
    }

    /// Just after playing or pausing, asking the player the time waits on its lock while it changes state: 50 ms measured on
    /// the main thread as a video resumed, which held up the frames of Show. Not on the main thread, then.
    private func refreshAfterStatusChange() {
        guard active else { return }
        let player = player
        DispatchQueue.global(qos: .userInitiated).async {
            let time = player.currentTime().seconds, span = Self.span(player.currentItem)
            DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in
                guard let self, self.active else { return }
                self.apply(time: (self.model?.seekTarget ?? time) - span.start, length: span.length, live: span.live)
            } }
        }
    }

    /// A seek on its way is where you are, here as everywhere: the player still gives the old time, and the line would go back to it.
    func refresh() {
        guard active else { return }
        let span = Self.span(player.currentItem)
        apply(time: (model?.seekTarget ?? player.currentTime().seconds) - span.start, length: span.length, live: span.live)
    }

    /// "1:23 / 18:39", or live "LIVE" at the edge and "−2:05 behind live" before it. Empty with no length yet.
    nonisolated static func timeText(position: Double, duration: Double, live: Bool) -> String {
        PlaybackTime.clock(position: position, duration: duration, live: live)
    }

    /// The timeline every scrubber shows: a recording from 0 to its length; a live stream its seekable window, which starts hours
    /// back and moves on as the stream does, so `start` is where the scrubbers' 0 is (`PlayerModel.seekOnTimeline`).
    nonisolated static func span(_ item: AVPlayerItem?) -> (start: Double, length: Double, live: Bool) {
        guard let item else { return (0, 0, false) }
        if item.duration.isIndefinite, let window = item.seekableTimeRanges.last?.timeRangeValue,
           case let (start, end) = (window.start.seconds, window.end.seconds), start.isFinite, end.isFinite, end > start {
            return (start, end - start, true)
        }
        return (0, item.duration.seconds, false)
    }

    private func apply(time: Double, length: Double, live isLive: Bool) {
        let newDuration = length.isFinite ? max(0, length) : 0
        position = time.isFinite ? max(0, time) : 0
        if self.isLive != isLive { self.isLive = isLive }
        if duration != newDuration && (!isLive || duration == 0 || abs(newDuration - duration) >= Self.liveStep || newDuration < duration) { duration = newDuration }
        if live && livePosition != position { livePosition = position }
        let shown = isLive ? newDuration : duration
        for sink in sinks.values { sink(position, shown) }
        updateChapter()
    }

    func addSink(_ sink: @escaping (Double, Double) -> Void) -> UUID {
        let id = UUID()
        sinks[id] = sink
        sink(position, duration)
        return id
    }
    func removeSink(_ id: UUID) { sinks.removeValue(forKey: id) }

    func setLive(_ on: Bool) {
        live = on
        if on && livePosition != position { livePosition = position }
    }

    private func updateChapter() {
        let index = chapters.index(at: position)
        if chapterIndex != index { chapterIndex = index }
    }

    func stop() {
        active = false
        if let periodic { player.removeTimeObserver(periodic); self.periodic = nil }
        itemObservation = nil; statusObservation = nil; durationObservation = nil
        if let jumpObservation { NotificationCenter.default.removeObserver(jumpObservation); self.jumpObservation = nil }
    }
}
