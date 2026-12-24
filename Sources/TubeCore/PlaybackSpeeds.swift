import Foundation

/// The usual playback speed, and the channels with one of their own ("Remember for this channel" in the speed menu), as saved.
public struct PlaybackSpeeds {
    /// Up to 4×: measured, the indexed HLS items run at 3× and 4× (adaptive quality steps down to keep up), with audio.
    public static let options: [Float] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4]
    public private(set) var channels: [String: Float]
    private let defaults: UserDefaults

    public init(_ defaults: UserDefaults = .standard) {
        self.defaults = defaults
        channels = ((defaults.dictionary(forKey: PreferenceKey.channelRates) as? [String: NSNumber]) ?? [:])
            .compactMapValues { Self.options.contains($0.floatValue) ? $0.floatValue : nil }
    }

    public var usual: Float {
        let rate = defaults.float(forKey: PreferenceKey.playbackRate)
        return Self.options.contains(rate) ? rate : 1
    }
    public func remembers(_ channel: String?) -> Bool { channel.map { !$0.isEmpty && channels[$0] != nil } ?? false }
    public func speed(for channel: String?) -> Float { channel.flatMap { channels[$0] } ?? usual }

    /// Nil forgets it.
    public mutating func remember(_ rate: Float?, for channel: String) {
        channels[channel] = rate
        defaults.set(channels, forKey: PreferenceKey.channelRates)
    }
    /// Picked while watching: a channel with a remembered speed keeps its own; for any other it's the new usual speed.
    public mutating func chose(_ rate: Float, for channel: String?) {
        if let channel, remembers(channel) { remember(rate, for: channel) } else { defaults.set(rate, forKey: PreferenceKey.playbackRate) }
    }

    /// The next speed up or down, staying at either end.
    public static func step(from rate: Float, _ direction: Int) -> Float {
        let index = options.firstIndex(of: rate) ?? options.firstIndex(of: 1)!
        return options[min(options.count - 1, max(0, index + direction))]
    }
}
