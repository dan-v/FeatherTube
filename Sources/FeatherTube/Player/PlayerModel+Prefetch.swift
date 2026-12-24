import Foundation
import TubeCore

extension PlayerModel {
    func canPrefetch(_ video: FeedVideo, intent: PrefetchPolicy.Intent = .browsing) -> Bool {
        // With streams of its own (the tests), nothing is fetched ahead.
        guard streamLoader == nil, !CommandLine.arguments.contains("--no-prefetch"), video.id != currentVideo?.id else { return false }
        let process = ProcessInfo.processInfo, network = NetworkConditions.shared.current
        let conditions = PrefetchPolicy.Conditions(lowPower: process.isLowPowerModeEnabled, hot: process.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue,
                                                   starved: stalledOnNetwork, expensiveNetwork: network.expensive, constrainedNetwork: network.constrained, slowNetwork: network.slow)
        return PrefetchPolicy.allows(intent, conditions)
    }

    /// Warms the resolver cache for a likely next click. Never changes the current selection.
    @discardableResult
    func prefetch(_ video: FeedVideo, intent: PrefetchPolicy.Intent = .browsing) -> String? {
        guard canPrefetch(video, intent: intent) else { return nil }
        let av1 = allowsAV1(video.url)
        PlaybackPrefetch.start(video.url, height: maxHeight, av1: av1, fromPointer: intent == .browsing)
        return Resolver.playbackCacheKey(video.url, height: maxHeight, av1: av1)
    }

    func prepareForPress(_ video: FeedVideo) -> (@MainActor () -> Void)? {
        guard canPrefetch(video) else { return nil }
        return PlaybackPrefetch.prepareForPress(video.url, height: maxHeight, av1: allowsAV1(video.url))
    }

    /// The pointer left a card. A prefetch a click has joined keeps going.
    func cancelPrefetch(_ video: FeedVideo) {
        PlaybackPrefetch.cancelPointerStarted(video.url)
    }
}
