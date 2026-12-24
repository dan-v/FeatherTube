/// Separates the user's desired playback from buffering and asynchronous seek completion.
public struct PlaybackIntent: Equatable, Sendable {
    public private(set) var wantsPlayback = false
    public private(set) var revision: UInt64 = 0
    public init() {}

    /// Every explicit command invalidates work started before that command, even if its value is unchanged.
    @discardableResult
    public mutating func request(_ play: Bool) -> UInt64 {
        revision &+= 1
        wantsPlayback = play
        return revision
    }

    /// Keep the old item's controls truthful while a replacement resolves.
    public mutating func requestSelection(keepingCurrentPlayback: Bool) -> UInt64 {
        keepingCurrentPlayback ? revision : request(true)
    }

    /// A later explicit user command takes precedence over the selection's default autoplay.
    public mutating func acceptSelection(requestedAt revision: UInt64) {
        if self.revision == revision { request(true) }
    }

    public func allowsResume(after revision: UInt64) -> Bool {
        wantsPlayback && self.revision == revision
    }
}
