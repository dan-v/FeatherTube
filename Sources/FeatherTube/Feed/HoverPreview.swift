import AppKit
import AVFoundation
import Observation
import IOSurface
import SwiftUI
import TubeCore

/// One inline preview at a time. This player never participates in transport, history or Now Playing.
@MainActor @Observable
final class HoverPreview {
    static let settingKey = "hoverVideoPreviews"
    struct Handoff {
        let seconds: Double
        let picture: IOSurface?
        /// The preview itself, playing on, when the stage takes it over (`PlayerModel.carried`).
        var carried: CarriedPreview? = nil
    }

    @ObservationIgnored weak var previewView: HoverPreviewView?
    private(set) var owner: UUID?
    private(set) var player: AVPlayer?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// A preview ends two minutes in: plenty to judge a video by, and a pointer left on a card (the screen asleep, you gone)
    /// doesn't stream and decode a whole hour.
    @ObservationIgnored private var limit: Task<Void, Never>?
    static let longest: Duration = .seconds(120)
    private(set) var muted = true
    @ObservationIgnored private var resources: ManifestServer.Served?
    @ObservationIgnored private var status: NSKeyValueObservation?
    @ObservationIgnored private var playing: NSKeyValueObservation?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    /// Keeps the progress line in step: every change of playing, waiting or paused re-syncs it (`HoverPreviewView.syncProgress`).
    @ObservationIgnored private var progressSync: NSKeyValueObservation?
    /// The video's length, from its stream, for the progress line and scrubbing.
    @ObservationIgnored private(set) var duration: Double = 0
    /// Scrubbing in the picture's bottom band: the target still to seek to, and whether a seek is under way. One at a time,
    /// the latest target kept, so pointer moves never pile up seeks.
    @ObservationIgnored private var pendingSeek: Double?
    @ObservationIgnored private var seeking = false

    /// Why the last preview ended (the harness's `previewstate`).
    @ObservationIgnored private(set) var lastEnd = "none"

    /// Whether the preview is showing yet. It is built and starts playing, hidden, while the pointer settles; it appears at `revealAt`.
    private(set) var revealed = false

    func start(owner: UUID, cachedStream: Stream?, cacheKey: String, revealAfter delay: TimeInterval = 0) {
        stop()
        self.owner = owner
        limit = Task { [weak self] in
            try? await Task.sleep(for: Self.longest)
            guard !Task.isCancelled, let self, self.owner == owner else { return }
            self.stop(owner: owner); self.lastEnd = "time limit"
        }
        let revealAt = ProcessInfo.processInfo.systemUptime + delay
        task = Task { [weak self] in
            let stream = if let cachedStream { cachedStream }
                else { (try? await PlaybackPrefetch.join(cacheKey)) ?? Resolver.cachedPlayback(cacheKey) }
            guard !Task.isCancelled, let self, self.owner == owner else { return }
            guard let stream, let rendition = Self.previewRendition(for: stream),
                  let url = rendition.url, let audio = stream.listeningAudio else {
                self.stop(); self.lastEnd = stream == nil ? "no stream" : "no rendition"; return
            }
            let video = MediaFormat(url: url, vcodec: rendition.vcodec, acodec: "none", format_id: rendition.format_id)
            var preview = stream
            preview.width = rendition.width
            preview.height = rendition.height
            preview.fps = rendition.fps
            let prepared: PreparedMedia
            do {
                prepared = try await IndexedMedia.prepare(video: video, audio: audio, stream: preview, adaptive: false)
            } catch {
                if !Task.isCancelled { self.stop(owner: owner); self.lastEnd = "prepare failed: \(error.localizedDescription)" }
                return
            }
            guard !Task.isCancelled, self.owner == owner else { return }
            let item = prepared.item
            item.preferredForwardBufferDuration = 2
            self.resources = prepared.resources
            self.duration = stream.duration ?? 0
            let player = AVPlayer(playerItem: item)
            player.isMuted = true
            player.allowsExternalPlayback = false
            player.preventsDisplaySleepDuringVideoPlayback = false
            self.player = player
            self.endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self, weak item] _ in
                MainActor.assumeIsolated {
                    guard let self, let item, self.player?.currentItem === item else { return }
                    self.stop(owner: owner); self.lastEnd = "reached end"
                }
            }
            self.status = item.observe(\.status, options: [.initial, .new]) { [weak self, weak item] _, _ in
                Task { @MainActor in
                    guard let self, let item, self.player?.currentItem === item, item.status == .failed else { return }
                    self.stop(owner: owner); self.lastEnd = "item failed: \(item.error?.localizedDescription ?? "-")"
                }
            }
            self.progressSync = player.observe(\.timeControlStatus, options: [.new]) { [weak self, weak player] _, _ in
                Task { @MainActor in
                    guard let self, let player, self.player === player, !self.seeking else { return }
                    self.previewView?.syncProgress()
                }
            }
            // Playing starts at once, hidden, so buffering overlaps the rest of the dwell; it shows at `revealAt` already
            // moving. (Turning off AVPlayer's stall waiting instead left it at rate 0 after the first, early stall.)
            player.playImmediately(atRate: 1)
            let wait = revealAt - ProcessInfo.processInfo.systemUptime
            if wait > 0 {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled, self.owner == owner, self.player === player else { return }
            }
            // Appear in motion: a first frame held still for half a second while the rest buffers reads as stuck,
            // and the thumbnail is the better picture until then.
            if player.timeControlStatus != .playing {
                // `.initial` too: playback can start between the check above and this observation.
                self.playing = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self, weak player] _, _ in
                    Task { @MainActor in
                        guard let self, let player, self.player === player, self.owner == owner,
                              player.timeControlStatus == .playing else { return }
                        self.playing = nil
                        self.revealed = true
                    }
                }
                return
            }
            self.revealed = true
        }
    }

    /// Where the preview is: the point asked for while a scrub's seek is still on its way (the player still says where it was).
    /// Scrubbed, even to the start, it's where you chose, so the click plays from there whatever the video would resume at.
    /// `carrying`: the player goes with it, still playing, and is no longer this preview's to stop.
    func handoff(owner: UUID, capturePicture: Bool = true, carrying: Bool = false) -> Handoff? {
        guard self.owner == owner, revealed, let player else { return nil }
        let seconds = pendingSeek ?? (seeking ? seekingTo : nil) ?? player.currentTime().seconds
        guard seconds.isFinite, seconds >= (scrubbed ? 0 : 0.2) else { return nil }
        let picture = capturePicture || carrying ? previewView?.still(for: player) : nil
        guard carrying else { return Handoff(seconds: seconds, picture: picture) }
        let landing = pendingSeek != nil || seeking ? seconds : nil, resources = resources
        letGo(); lastEnd = "carried on"
        return Handoff(seconds: seconds, picture: picture, carried: CarriedPreview(player: player, picture: picture, resources: resources, landing: landing))
    }

    /// Whether this preview was scrubbed: its point is a choice, so it wins over a resume position.
    func wasScrubbed(owner: UUID) -> Bool { self.owner == owner && scrubbed }
    @ObservationIgnored private var seekingTo: Double?
    @ObservationIgnored private var scrubbed = false

    func toggleMute(owner: UUID) {
        guard self.owner == owner, let player else { return }
        muted.toggle()
        player.isMuted = muted
    }

    func stop(owner: UUID? = nil) {
        guard owner == nil || owner == self.owner else { return }
        if self.owner != nil { lastEnd = "stopped" }
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        letGo()
    }

    /// Forgets the preview without stopping its player.
    private func letGo() {
        task?.cancel()
        task = nil
        limit?.cancel(); limit = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        status = nil
        playing = nil
        progressSync = nil
        pendingSeek = nil
        seeking = false; seekingTo = nil; scrubbed = false
        duration = 0
        player = nil
        previewView = nil
        resources = nil
        revealed = false
        muted = true
        self.owner = nil
    }

    /// The pointer in the picture's bottom band (`PreviewScrub`): the preview jumps there, and a click then plays the video
    /// from that point, since the click hands the preview's position over (`handoff`).
    func scrub(owner: UUID, to fraction: Double) {
        guard self.owner == owner, revealed, let player, let seconds = PreviewScrub.seconds(fraction, duration: duration) else { return }
        previewView?.showProgress(fraction, scrubbing: true)
        pendingSeek = seconds; scrubbed = true
        if !seeking { seekNext(player) }
    }

    /// The pointer left the band: the line goes back to its resting height and follows playback again.
    func endScrub(owner: UUID) {
        guard self.owner == owner else { return }
        previewView?.setScrubbing(false)
    }

    private func seekNext(_ player: AVPlayer) {
        guard let target = pendingSeek else { seeking = false; previewView?.syncProgress(); return }
        pendingSeek = nil
        seeking = true; seekingTo = target
        let tolerance = CMTime(seconds: 1, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self, weak player] _ in
            Task { @MainActor in
                guard let self, let player, self.player === player else { return }
                self.seekNext(player)
            }
        }
    }

    static func previewRendition(for stream: Stream) -> AdaptiveVideoFormat? {
        guard let duration = stream.duration, duration.isFinite, duration > 0 else { return nil }
        return (stream.formatSummaries ?? []).filter { format in
            guard let width = format.width, let height = format.height, width > 0, height > 0,
                  min(width, height) <= 360, let fps = format.fps, fps > 0, fps <= 30 else { return false }
            guard let url = format.url, IndexedMedia.permitted(url), format.protocol == url.scheme else { return false }
            return format.ext == "mp4"
                && format.has_drm != true && format.acodec == "none" && format.vcodec?.hasPrefix("avc1") == true
        }.max {
            min($0.width ?? 0, $0.height ?? 0) < min($1.width ?? 0, $1.height ?? 0)
        }
    }
}

/// The picture, and along its bottom edge a progress line: red over a dark track, 3 pt (5 while scrubbing).
/// The line moves by one linear Core Animation from where playback is to the end, so the render server draws it; it's
/// re-synced only when something changes (shown, playing or waiting, a seek, a new size), never per frame.
final class HoverPreviewView: NSView {
    private let video = AVPlayerLayer()
    private let track = CALayer()
    private let bar = CALayer()
    private var ready: NSKeyValueObservation?
    private var scrubbing = false
    var duration: Double = 0
    static let lineHeight: CGFloat = 3, scrubHeight: CGFloat = 5

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        video.videoGravity = .resizeAspectFill
        layer?.addSublayer(video)
        track.backgroundColor = NSColor.black.withAlphaComponent(0.45).cgColor
        bar.backgroundColor = NSColor(TubeStyle.progress).cgColor
        bar.anchorPoint = .zero
        track.addSublayer(bar)
        track.isHidden = true
        layer?.addSublayer(track)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        video.frame = bounds
        layoutLine()
        CATransaction.commit()
        syncProgress()
    }

    private func layoutLine() {
        let height = scrubbing ? Self.scrubHeight : Self.lineHeight
        // The layer isn't flipped: y 0 is the picture's bottom edge.
        track.frame = CGRect(x: 0, y: 0, width: bounds.width, height: height)
        bar.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: height)
        bar.position = .zero
    }

    /// From where playback is now, one linear move to the end at the preview's rate; still while it waits or is paused.
    func syncProgress() {
        guard let player = video.player, duration > 0, !video.isHidden else { track.isHidden = true; return }
        let now = player.currentTime().seconds
        guard now.isFinite else { return }
        let fraction = min(1, max(0, now / duration))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        track.isHidden = false
        bar.removeAnimation(forKey: "progress")
        bar.transform = CATransform3DMakeScale(fraction, 1, 1)
        CATransaction.commit()
        let rate = Double(player.rate)
        guard player.timeControlStatus == .playing, rate > 0, fraction < 1 else { return }
        let move = CABasicAnimation(keyPath: "transform.scale.x")
        move.fromValue = fraction
        move.toValue = 1
        move.duration = (duration - now) / rate
        move.timingFunction = CAMediaTimingFunction(name: .linear)
        move.fillMode = .forwards
        move.isRemovedOnCompletion = false
        bar.add(move, forKey: "progress")
    }

    /// While scrubbing: the line at the pointer, at once, without waiting for the seek.
    func showProgress(_ fraction: Double, scrubbing: Bool) {
        setScrubbing(scrubbing)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        track.isHidden = false
        bar.removeAnimation(forKey: "progress")
        bar.transform = CATransform3DMakeScale(min(1, max(0, fraction)), 1, 1)
        CATransaction.commit()
    }

    func setScrubbing(_ on: Bool) {
        guard on != scrubbing else { return }
        scrubbing = on
        CATransaction.begin()
        CATransaction.setAnimationDuration(Motion.fastSeconds)
        layoutLine()
        CATransaction.commit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func still(for player: AVPlayer) -> IOSurface? {
        video.player === player && !video.isHidden ? video.displayedSurface : nil
    }

    func show(_ player: AVPlayer?) {
        guard video.player !== player else { return }
        ready = nil
        video.isHidden = true
        video.player = player
        guard let player else { track.isHidden = true; return }
        ready = video.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self, weak player] _, _ in
            Task { @MainActor in
                guard let self, let player, self.video.player === player else { return }
                let ready = self.video.isReadyForDisplay
                guard ready == self.video.isHidden else { return }
                self.video.isHidden = !ready
                self.syncProgress()
                // Dissolve from the thumbnail rather than cutting to video.
                if ready, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    let fade = CABasicAnimation(keyPath: "opacity")
                    fade.fromValue = 0
                    fade.toValue = 1
                    fade.duration = Motion.fadeSeconds
                    fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    self.video.add(fade, forKey: "reveal")
                }
            }
        }
    }
}
