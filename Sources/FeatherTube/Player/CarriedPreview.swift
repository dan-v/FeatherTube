import AVFoundation
import IOSurface
import QuartzCore

/// A clicked card's preview, playing on over the stage while the full-quality item gets ready, so the picture never stops.
/// AVPlayer can't take another player's item, so the two run side by side: the full one waits at a moment just ahead, starts on
/// the host clock as the preview gets there, and is uncovered showing the same frame. `PlayerModel.carried` owns it.
@MainActor final class CarriedPreview {
    let player: AVPlayer
    /// What the preview showed at the click: under the video until a new layer has its first frame.
    let picture: IOSurface?
    /// The preview's own playlists, for as long as it plays.
    private var resources: ManifestServer.Served?
    /// The picture, for the stage to put over its own.
    let layer = CALayer()
    /// A scrub's seek still on its way: where the preview will be, which the player doesn't say yet.
    private var landing: Double?
    private var task: Task<Void, Never>?
    /// Nothing more to wait for in the full player but its first frame. The sound is that one's from here.
    private(set) var handedOver = false { didSet { if handedOver { player.isMuted = true } } }
    /// The hero is flying with this preview's picture: it plays on until that has landed.
    private var flying = false
    private var finished = false

    init(player: AVPlayer, picture: IOSurface? = nil, resources: ManifestServer.Served? = nil, landing: Double? = nil) {
        self.player = player; self.picture = picture; self.resources = resources; self.landing = landing
        layer.contentsGravity = .resizeAspect
        layer.contents = picture
        layer.addSublayer(videoLayer(.resizeAspect))
        if let landing {
            let tolerance = CMTime(seconds: 1, preferredTimescale: 600)
            player.seek(to: CMTime(seconds: landing, preferredTimescale: 600), toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] _ in
                Task { @MainActor in self?.landing = nil }
            }
        }
    }

    var seconds: Double { landing ?? player.currentTime().seconds }
    private var moving: Bool { landing == nil && player.timeControlStatus == .playing && player.rate > 0 }

    /// Another layer on the same player costs a composite, not a second decode.
    func videoLayer(_ gravity: AVLayerVideoGravity) -> AVPlayerLayer {
        let video = AVPlayerLayer(player: player)
        video.videoGravity = gravity
        video.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        return video
    }

    func play(at rate: Float) { if player.rate != rate { player.playImmediately(atRate: rate) } }
    func pause() { player.pause() }

    // MARK: Handing over

    /// How far ahead the full player gets ready, by attempt. Buffered, a seek and a preroll take about 0.1 s; a slow first read is
    /// still ahead of the second attempt, and the last ones are for a slow connection.
    private static let leads = [0.35, 0.35, 0.8, 1.6]

    /// Brings `main`, with its item in and paused, to where the preview is, playing in step with it or paused on its frame.
    /// `rate` is asked again at each step: nil when it should be paused. `done` says it's there, once, unless something else
    /// took the player meanwhile (`end`, another item, a seek).
    func handOver(to main: AVPlayer, rate: @escaping () -> Float?, done: @escaping () -> Void) {
        guard let item = main.currentItem else { return }
        task?.cancel(); handedOver = false
        // Loading starts from here, not from the video's beginning.
        main.seek(to: CMTime(seconds: seconds, preferredTimescale: 90_000))
        task = Task { [weak self] in
            defer { main.automaticallyWaitsToMinimizeStalling = true }   // off only for a start by the clock
            await Self.settled(item)
            guard item.status == .readyToPlay else { return }   // failed: `PlayerModel.failCurrent` says what happens
            for lead in Self.leads {
                guard let self, main.currentItem === item, !Task.isCancelled else { return }
                if await self.align(main, lead: lead, rate: rate) {
                    guard !Task.isCancelled, main.currentItem === item else { return }
                    self.handedOver = true; done()
                    return
                }
            }
            // The preview itself has stalled or ended, or the full one can't get ahead of it: it plays from there as soon as it can.
            guard let self, !Task.isCancelled, main.currentItem === item else { return }
            await Self.seek(main, to: self.seconds)
            guard !Task.isCancelled, main.currentItem === item else { return }
            if let rate = rate() { main.playImmediately(atRate: rate) }
            self.handedOver = true; done()
        }
    }

    /// One attempt. False: the preview got there first, isn't moving, or play and pause changed meanwhile.
    private func align(_ main: AVPlayer, lead: Double, rate: () -> Float?) async -> Bool {
        guard let speed = rate() else {
            await Self.seek(main, to: seconds)
            return rate() == nil
        }
        let target = seconds + lead * Double(speed), time = CMTime(seconds: target, preferredTimescale: 90_000)
        await Self.seek(main, to: target)
        guard !Task.isCancelled, rate() == speed, main.rate == 0, main.status == .readyToPlay, main.currentItem?.status == .readyToPlay,
              await main.preroll(atRate: speed), !Task.isCancelled, rate() == speed, moving, let timebase = player.currentItem?.timebase else { return false }
        let clock = CMClockGetHostTimeClock(), now = CMClockGetTime(clock), start = CMSyncConvertTime(time, from: timebase, to: clock)
        let wait = (start - now).seconds
        guard wait > 0.01, wait < lead * 2 + 1 else { return false }
        main.automaticallyWaitsToMinimizeStalling = false
        main.setRate(speed, time: time, atHostTime: start)
        try? await Task.sleep(for: .seconds(wait))
        return main.rate == speed && rate() == speed
    }

    /// Ready, failed, or nobody waits any more.
    private static func settled(_ item: AVPlayerItem) async {
        let changes = AsyncStream<Void> { stream in
            let observation = item.observe(\.status, options: [.initial, .new]) { item, _ in if item.status != .unknown { stream.finish() } }
            stream.onTermination = { _ in observation.invalidate() }
        }
        for await _ in changes {}
    }

    private static func seek(_ main: AVPlayer, to seconds: Double) async {
        await main.seek(to: CMTime(seconds: seconds, preferredTimescale: 90_000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Moved elsewhere by hand: the preview's last picture stays up, still, until the full player shows the new place.
    func hold() {
        task?.cancel(); handedOver = true
        player.pause()
    }

    // MARK: Leaving

    /// The full player shows the same moment: this fades off it, silent, and stops once nothing shows it.
    func finish() {
        guard !finished else { return }
        finished = true
        task?.cancel()
        CATransaction.begin()
        CATransaction.setCompletionBlock { [self] in MainActor.assumeIsolated { layer.removeFromSuperlayer(); if !flying { stop() } } }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1; fade.toValue = 0; fade.duration = Motion.layerFade
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.opacity = 0
        layer.add(fade, forKey: "finish")
        CATransaction.commit()
    }

    func flightBegan() { flying = true }
    func flightEnded() {
        flying = false
        if finished { stop() }
    }

    /// At once: another video, a failure, the page left.
    func stop() {
        finished = true
        task?.cancel()
        layer.removeFromSuperlayer()
        player.pause(); player.replaceCurrentItem(with: nil)
        resources = nil
    }
}
