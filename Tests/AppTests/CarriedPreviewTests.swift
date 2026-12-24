import AVFoundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// A clicked card's preview plays on until the full video is in step with it. Both play the same file here, so their clocks compare.
@MainActor @Suite struct CarriedPreviewTests {
    let video = FeedVideo.sample(1, duration: 60), other = FeedVideo.sample(2, duration: 60)

    func preview(at seconds: Double) async -> CarriedPreview {
        let player = AVPlayer(url: TestMedia.minute)
        player.isMuted = true
        await player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        player.playImmediately(atRate: 1)
        await until({ player.timeControlStatus == .playing && player.currentTime().seconds > seconds }, "the preview plays")
        return CarriedPreview(player: player)
    }
    func clock(_ player: AVPlayer, at host: CMTime) -> Double? {
        player.currentItem?.timebase.map { CMSyncConvertTime(host, from: CMClockGetHostTimeClock(), to: $0).seconds }
    }
    func click(_ video: FeedVideo, _ preview: CarriedPreview, in model: PlayerModel) {
        model.openVideo(video, startAt: preview.seconds, preview: preview)
    }
    func settled(_ model: PlayerModel) async {
        await until({ model.carried == nil && model.seekTarget == nil && !model.loading }, "the full video has taken over")
    }

    /// Where it stands once it has stopped: a player's clock runs on for a moment after `pause()` returns, up to 0.1 s on a busy Mac.
    func still(_ preview: CarriedPreview) async -> Double {
        var last = Double.nan
        while preview.seconds != last {
            last = preview.seconds
            try? await Task.sleep(for: .milliseconds(50))
        }
        return last
    }

    @Test func itNeverStopsAndTheFullVideoJoinsInStep() async {
        let answer = Answer<FeatherTube.Stream>(), model = PlayerModel.quiet { _ in try await answer() }
        let preview = await preview(at: 10), clicked = preview.seconds
        click(video, preview, in: model)
        await until({ answer.isWaiting })
        await until({ preview.seconds > clicked + 0.2 }, "it plays on")
        #expect(preview.player.timeControlStatus == .playing && model.carried === preview)
        #expect(!model.waitsForPicture, "the picture is there: no spinner over it")
        answer.give(.minute())
        // The full player's rate is set a moment ahead: until then its clock stands still, waiting for the preview's to catch up. By the
        // time it's seen running on a busy Mac the preview may be gone, so what's kept is where the preview's clock started from.
        var gap: Double?, began: Double?, last = preview.seconds
        await until({
            let host = CMClockGetTime(CMClockGetHostTimeClock())
            if preview.player.currentItem != nil {
                let now = preview.seconds
                #expect(now >= last && preview.player.timeControlStatus == .playing, "it doesn't stop or go back")
                last = now
                began = clock(preview.player, at: host).map { $0 - host.seconds }
            }
            if let began, let running = model.player.currentItem?.timebase, CMTimebaseGetRate(running) > 0, let full = clock(model.player, at: host) {
                gap = full - host.seconds - began
            }
            return model.carried == nil && gap != nil
        }, "handed over in step")
        #expect(abs(gap ?? 9) < 0.01, "apart by \(gap ?? .nan) s")
        #expect(model.player.automaticallyWaitsToMinimizeStalling && preview.player.isMuted && model.isPlaying)
        await until({ preview.player.currentItem == nil }, "and the preview is let go")
        model.stop()
    }

    @Test func pausedBeforeTheVideoIsInItStaysThere() async {
        let answer = Answer<FeatherTube.Stream>(), model = PlayerModel.quiet { _ in try await answer() }
        let preview = await preview(at: 10)
        click(video, preview, in: model)
        await until({ answer.isWaiting })
        model.togglePlayback()
        #expect(preview.player.rate == 0 && !model.wantsToPlay)
        let paused = await still(preview)
        answer.give(.minute())
        await settled(model)
        #expect(model.player.rate == 0 && !model.wantsToPlay && abs(model.seconds - paused) < 0.05, "at \(model.seconds), paused at \(paused)")
        model.togglePlayback()
        await until({ model.player.rate > 0 && model.seconds > paused })
        model.stop()
    }

    @Test func aVideoThatFailsTakesItsPreviewWithIt() async {
        let model = PlayerModel.quiet { _ in throw Refused() }
        let preview = await preview(at: 10)
        click(video, preview, in: model)
        await until({ model.phase == .failed })
        #expect(model.carried == nil && preview.player.currentItem == nil)
        model.stop()
    }

    @Test func anotherVideosClickStopsIt() async {
        let answers = Answer<FeatherTube.Stream>(), model = PlayerModel.quiet { _ in try await answers() }
        let first = await preview(at: 10), second = await preview(at: 20)
        click(video, first, in: model)
        click(other, second, in: model)
        #expect(first.player.currentItem == nil && model.carried === second && second.player.rate > 0)
        await until({ answers.asked == 2 }); answers.fail(); answers.give(.minute())
        await settled(model)
        #expect(model.currentVideo?.id == other.id && model.seconds > 20 && model.wantsToPlay)
        model.stop()
    }

    @Test func leavingThePageStopsItAndKeepsThePlace() async {
        let model = PlayerModel.quiet { _ in .minute() }, start = ContinuousClock.now
        let preview = await preview(at: 30)
        click(video, preview, in: model)
        await until({ model.player.currentItem != nil })
        model.showingPlayer = false
        #expect(model.carried == nil && preview.player.currentItem == nil && !model.wantsToPlay)
        await until({ model.seekTarget == nil && model.player.currentItem?.status == .readyToPlay })
        #expect(model.isOn(from: 30, since: start) && model.player.rate == 0)
        model.stop()
    }

    @Test func aSkipMeanwhileGoesWhereItSays() async {
        let model = PlayerModel.quiet { _ in .minute() }, start = ContinuousClock.now
        let preview = await preview(at: 10)
        click(video, preview, in: model)
        await until({ model.player.currentItem != nil })
        model.seek(to: 45)
        await settled(model)
        await until({ model.player.rate > 0 && model.player.timeControlStatus == .playing })
        #expect(model.isOn(from: 45, since: start) && model.player.automaticallyWaitsToMinimizeStalling)
        model.stop()
    }

    /// Moved, and then the item fails before it has shown anything: what replaces it goes where you moved to, not back to the preview.
    @Test func aSkipOutlivesTheItemItWasMadeIn() async {
        let model = PlayerModel.quiet { _ in .minute() }, start = ContinuousClock.now
        model.surfaces.layerAttached = true   // so nothing has shown until it says so
        let preview = await preview(at: 10)
        click(video, preview, in: model)
        await until({ model.player.currentItem != nil })
        model.seek(to: 45)
        let item = model.player.currentItem
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: item)
        await until({ model.player.currentItem !== item && !model.loading && model.player.currentItem?.status == .readyToPlay && model.seekTarget == nil })
        #expect(model.isOn(from: 45, since: start))
        model.firstFrameReady()
        await settled(model)
        model.stop()
    }

    /// M, while the sound is still the preview's.
    @Test func mutingMutesWhatIsHeard() async {
        let answer = Answer<FeatherTube.Stream>(), model = PlayerModel.quiet { _ in try await answer() }
        let preview = await preview(at: 10)
        model.muted = false; preview.player.isMuted = false
        click(video, preview, in: model)
        await until({ answer.isWaiting })
        model.muted = true
        #expect(preview.player.isMuted)
        answer.give(.minute())
        await settled(model)
        #expect(preview.player.isMuted && model.player.isMuted)
        model.stop()
    }

    /// The preview stalled: the video plays from there as soon as it can, rather than waiting for a clock that isn't moving.
    @Test func aStalledPreviewIsPlayedOnFrom() async {
        let model = PlayerModel.quiet { _ in .minute() }, start = ContinuousClock.now
        let preview = await preview(at: 10)
        click(video, preview, in: model)
        preview.player.pause()
        await settled(model)
        await until({ model.player.rate > 0 })
        #expect(model.isOn(from: preview.seconds, since: start) || preview.player.currentItem == nil)
        model.stop()
    }
}
