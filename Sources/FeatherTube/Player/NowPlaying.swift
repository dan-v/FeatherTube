import AppKit
import MediaPlayer
import TubeCore

/// Media keys, AirPods and Control Center. Published on state changes only: the system extrapolates the
/// elapsed time from the rate, so no timer runs.
@MainActor
final class NowPlaying {
    private weak var model: PlayerModel?
    private var published: String?
    private var artworkVideoID: String?
    private var artwork: MPMediaItemArtwork?
    private var pending: DispatchWorkItem?

    init(model: PlayerModel) {
        self.model = model
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in self?.perform { if !$0.wantsToPlay { $0.togglePlayback() } } ?? .commandFailed }
        center.pauseCommand.addTarget { [weak self] _ in self?.perform { if $0.wantsToPlay { $0.togglePlayback() } } ?? .commandFailed }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in self?.perform { $0.togglePlayback() } ?? .commandFailed }
        center.skipForwardCommand.preferredIntervals = [10]
        center.skipBackwardCommand.preferredIntervals = [10]
        center.skipForwardCommand.addTarget { [weak self] _ in self?.perform { $0.skip(by: 10) } ?? .commandFailed }
        center.skipBackwardCommand.addTarget { [weak self] _ in self?.perform { $0.skip(by: -10) } ?? .commandFailed }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            return self?.perform { $0.seek(to: event.positionTime) } ?? .commandFailed
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            // Only with a video selected, as the other commands (after Close Video it would start one out of nowhere), and as the
            // queue's own step: full screen and the Floating Player stay.
            guard let model = self?.model, model.hasSelection else { return .noActionableNowPlayingItem }
            return PlayerControls(model: model).perform(.next) ? .success : .noSuchContent
        }
        center.previousTrackCommand.isEnabled = false
    }

    private func perform(_ action: (PlayerModel) -> Void) -> MPRemoteCommandHandlerStatus {
        guard let model, model.hasSelection else { return .noActionableNowPlayingItem }
        action(model)
        return .success
    }

    /// Cheap when nothing visible to the system changed. Publishing reads the player's clock, which can block the main
    /// thread for 10-20 ms just after a pause (measured with `sample`), so it waits out the transition that caused it.
    func update(force: Bool = false) {
        guard let model else { return }
        guard model.hasSelection, let video = model.currentVideo else {
            pending?.cancel(); pending = nil
            let info = MPNowPlayingInfoCenter.default()
            if published != nil {
                info.nowPlayingInfo = nil; info.playbackState = .stopped; published = nil
                MPRemoteCommandCenter.shared().nextTrackCommand.isEnabled = false
                Self.transport(enabled: false)
            }
            return
        }
        let itemDuration = model.player.currentItem?.duration.seconds ?? .nan   // NaN until it loads
        let duration = itemDuration.isFinite && itemDuration > 0 ? itemDuration : video.duration.flatMap { $0.isFinite ? $0 : nil } ?? 0
        let rate = model.isPlaying ? Double(model.playbackRate) : 0
        let signature = "\(video.id)|\(video.title)|\(video.channelTitle)|\(rate)|\(Int(duration))|\(model.library?.nextVideo?.id ?? "")|\(model.audioOnlyInstalled)"
        guard force || signature != published else { return }
        published = signature
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.publish() }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    /// Off with no video, so the Play key goes to whatever else can play (Music) rather than here, where it would do nothing.
    private static func transport(enabled: Bool) {
        let center = MPRemoteCommandCenter.shared()
        for command in [center.playCommand, center.pauseCommand, center.togglePlayPauseCommand, center.skipForwardCommand,
                        center.skipBackwardCommand, center.changePlaybackPositionCommand] where command.isEnabled != enabled {
            command.isEnabled = enabled
        }
    }

    private func publish() {
        pending = nil
        guard let model, model.hasSelection, let video = model.currentVideo else { return }
        Self.transport(enabled: true)
        let info = MPNowPlayingInfoCenter.default()
        let time = model.player.currentTime().seconds
        let itemDuration = model.player.currentItem?.duration.seconds ?? .nan
        let duration = itemDuration.isFinite && itemDuration > 0 ? itemDuration : video.duration.flatMap { $0.isFinite ? $0 : nil } ?? 0
        let rate = model.isPlaying ? Double(model.playbackRate) : 0
        MPRemoteCommandCenter.shared().nextTrackCommand.isEnabled = model.library?.nextVideo != nil
        var values: [String: Any] = [
            MPMediaItemPropertyTitle: video.title,
            MPMediaItemPropertyArtist: video.channelTitle,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: time.isFinite ? max(0, time) : 0,
            MPNowPlayingInfoPropertyPlaybackRate: rate,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(model.playbackRate),
            MPNowPlayingInfoPropertyMediaType: (model.audioOnlyInstalled ? MPNowPlayingInfoMediaType.audio : .video).rawValue
        ]
        if duration.isFinite, duration > 0 { values[MPMediaItemPropertyPlaybackDuration] = duration }
        if artworkVideoID == video.id, let artwork { values[MPMediaItemPropertyArtwork] = artwork }
        info.nowPlayingInfo = values
        info.playbackState = model.isPlaying ? .playing : .paused
        loadArtwork(for: video.id)
    }

    /// The system asks for the picture on a queue of its own. Written inside this class the closure would belong to the main actor, and
    /// being called anywhere else would end the app.
    nonisolated static func artwork(_ image: NSImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
    }

    private func loadArtwork(for id: String) {
        guard artworkVideoID != id else { return }
        artworkVideoID = id; artwork = nil
        guard let url = URL(string: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg") else { return }
        Task { [weak self] in
            let image = (try? await URLSession.shared.data(from: url)).flatMap { NSImage(data: $0.0) }
            guard let self, self.artworkVideoID == id else { return }
            guard let image else { self.artworkVideoID = nil; return }   // asked for again the next time something changes
            self.artwork = Self.artwork(image)
            self.update(force: true)
        }
    }
}
