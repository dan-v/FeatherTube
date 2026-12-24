@testable import TubeCore

extension FeedVideo {
    /// Video number `n`, with a real-looking ID.
    static func sample(_ n: Int, title: String? = nil, channel: Int = 1, duration: Double? = 600, timestamp: Double? = nil,
                       resolution: Double? = nil, live: Bool? = nil) -> FeedVideo {
        FeedVideo(id: "v" + String(repeating: "0", count: 10 - String(n).count) + String(n), title: title ?? "Video \(n)",
                  channelID: "UC" + String(repeating: "0", count: 22 - String(channel).count) + String(channel), channelTitle: "Channel \(channel)",
                  duration: duration, timestamp: timestamp, timestampResolution: resolution, live: live)
    }
}

extension PlaybackState {
    /// At the end of the queue. False when it's full, or not a video.
    @discardableResult mutating func enqueue(_ video: FeedVideo) -> Bool { apply(.insert(video, at: queue.count)) }
}

/// The same made-up order every run (SplitMix64).
struct Repeatable: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
