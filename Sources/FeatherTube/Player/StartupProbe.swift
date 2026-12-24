import AVFoundation
import TubeCore

/// `--measure-inline-motion`, for scripts/bench-motion.py: when the picture on the stage is first seen moving, and what the player
/// fetched to get there, added to the start's own trace. Without the flag it does nothing.
@MainActor final class StartupProbe {
    static var isOn: Bool { PremiumSession.devFlag("--measure-inline-motion") }
    private let trace: StartupTrace, player: AVPlayer

    init(_ trace: StartupTrace, player: AVPlayer) { self.trace = trace; self.player = player }

    /// Right after the trace begins. Off the stage there's no motion to wait for.
    func begin(onStage: Bool) {
        trace.awaitsInlineMotion = Self.isOn && onStage
        if trace.awaitsInlineMotion { trace.details["inline_motion_requested"] = true }
    }

    /// Looks at the pictures the stage displays until one differs from the last with the clock further on, for two seconds at most.
    func sampleMotion(of displayed: () -> CVReadOnlyPixelBuffer?, whileVisible: () -> Bool) async {
        guard trace.awaitsInlineMotion, let item = trace.item, player.currentItem === item else { return }
        // Another open, or Stop, takes the item from the trace.
        func isCurrent() -> Bool { trace.item === item && player.currentItem === item }
        trace.record("stage_uncovered")
        let deadline = ContinuousClock.now + .seconds(2)
        var previous: CVReadOnlyPixelBuffer?
        var previousTime = CMTime.invalid
        while !Task.isCancelled, isCurrent(), whileVisible(), ContinuousClock.now < deadline {
            if let buffer = displayed() {
                let time = player.currentTime()
                if previous == nil { trace.record("inline_buffer_sampled") }
                if let previous, buffer !== previous, time > previousTime {
                    trace.awaitsInlineMotion = false
                    trace.record("inline_motion")
                    return
                }
                previous = buffer
                previousTime = time
            }
            do { try await Task.sleep(for: .milliseconds(8)) } catch { break }
        }
        if isCurrent(), trace.awaitsInlineMotion {
            trace.details["inline_motion_unobserved_reason"] =
                if ContinuousClock.now >= deadline { previous == nil ? "no_displayed_buffer" : "no_advancing_buffer" }
                else if !whileVisible() { "stage_hidden" }
                else { "sampling_cancelled" }
            trace.awaitsInlineMotion = false
            trace.record("inline_motion_unobserved")
        }
    }

    /// What the player fetches for this item, and when it judges it can keep up. AVMetrics reports each request once it's done.
    func follow(_ item: AVPlayerItem) {
        guard trace.awaitsInlineMotion else { return }
        let metrics = item.allMetrics()
        IndexedMedia.lazyPlaylistObserver = { [weak trace, weak item] name, asked, read in
            guard let trace, let item, trace.item === item else { return }
            let now = Date()
            trace.noteRequest("lazy \(name) \(read ? "read" : "404")", bytes: 0, sent: asked, answered: now, done: now)
        }
        Task { [weak trace, weak item] in
            do {
                for try await event in metrics {
                    guard let trace, let item, trace.item === item else { return }
                    if let segment = event as? AVMetricHLSMediaSegmentRequestEvent, let request = segment.mediaResourceRequestEvent {
                        let kind = (segment.isMapSegment ? "init " : "") + (segment.mediaType == .audio ? "audio" : "video") + " " + segment.indexFileURL.lastPathComponent
                        trace.noteRequest(kind, bytes: segment.byteRange.length, sent: request.requestStartTime,
                                          answered: request.responseStartTime, done: request.responseEndTime)
                    } else if let playlist = event as? AVMetricHLSPlaylistRequestEvent, let request = playlist.mediaResourceRequestEvent {
                        trace.noteRequest(playlist.isMultivariantPlaylist ? "master" : "playlist " + (request.url?.lastPathComponent ?? "?"), bytes: 0,
                                          sent: request.requestStartTime, answered: request.responseStartTime, done: request.responseEndTime)
                    } else if event is AVMetricPlayerItemInitialLikelyToKeepUpEvent {
                        trace.noteEvent("initial_likely_to_keep_up", at: event.date)
                    } else if let rate = event as? AVMetricPlayerItemRateChangeEvent {
                        trace.noteEvent(String(format: "rate %.1f", rate.rate), at: event.date)
                    }
                }
            } catch {}
        }
    }
}
