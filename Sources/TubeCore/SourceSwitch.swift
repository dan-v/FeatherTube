/// The stream choices for the video playing, and a switch between them: the quality, audio track and Audio Only a person
/// wants, what the installed item was made with, and where a switch to the wanted ones is (preparing the new stream, then
/// holding the old frame until the new one shows the right moment). The app projects these onto the menus and the pill.
public struct SourceSwitch: Equatable, Sendable {
    /// One stream's choices: a fixed quality (nil is Auto), an audio track (nil is the stream's own), sound only.
    public struct Choice: Equatable, Sendable {
        public var quality: Int?
        public var audio: String?
        public var listening = false
        public init(quality: Int? = nil, audio: String? = nil, listening: Bool = false) {
            self.quality = quality; self.audio = audio; self.listening = listening
        }
    }

    /// What the person chose: quality and audio for this video, Audio Only from now on and for the queue.
    public var wanted = Choice()
    /// What the installed item was made with. Quality and audio are what a failed switch rolls back to; `listening` is
    /// whether the item playing has no picture, which differs from the wish while a switch is on its way.
    public private(set) var installed = Choice()
    /// A switch of this video is resolving or preparing; the current stream plays on until the new one takes over.
    public private(set) var preparing = false
    /// The new stream is in but doesn't show the right moment yet: its first frame and the seek to where the old one was.
    public private(set) var holding = false
    /// The old frame covers it meanwhile. With none to show (from Audio Only, or before a first frame) the stage says it's loading.
    public private(set) var covered = false

    public init() {}

    /// An open takes the player: a switch of this video prepares, anything else doesn't.
    public mutating func open(switching: Bool) { preparing = switching }

    /// Another video: its quality and audio start from the defaults. Audio Only is kept: it's for the queue too.
    public mutating func newVideo() { wanted.quality = nil; wanted.audio = nil }

    /// An open failed: nothing is preparing any more.
    public mutating func openFailed() { preparing = false }

    /// A switch that failed: the menus go back to what's playing.
    public mutating func rollBack() {
        wanted.quality = installed.quality; wanted.audio = installed.audio; wanted.listening = installed.listening
    }

    /// The new stream is ready and goes in: its choices become the installed ones, and a switch waits for it to settle (`cover`).
    /// A hold already up (a switch of the video before, in the Floating Player) stays until it settles.
    public mutating func adopt(switching: Bool) {
        installed.quality = wanted.quality; installed.audio = wanted.audio
        preparing = false
        if switching { holding = true }
    }

    /// Whether a still of the old frame is up over the stream that went in.
    public mutating func cover(_ captured: Bool) { covered = holding && captured }

    /// The item that went in plays sound alone, or not. A stream with no separate audio can't: the wish goes too.
    public mutating func install(listening: Bool) {
        if wanted.listening && !listening { wanted.listening = false }
        installed.listening = listening
    }

    /// A file from disk went in: never sound only.
    public mutating func installedFile() { wanted.listening = false; installed.listening = false }

    /// The new stream shows the right moment: its first frame, and the seek to where the old one was (or the item failed).
    /// True when that let a held frame go.
    public mutating func settle(hasFirstFrame: Bool, seeking: Bool, itemFailed: Bool) -> Bool {
        guard holding, hasFirstFrame, !seeking || itemFailed else { return false }
        holding = false; covered = false
        return true
    }

    /// The held still gave up waiting, or the playing item failed: play and pause answer again. True if one was held.
    public mutating func dropHold() -> Bool {
        defer { holding = false; covered = false }
        return holding
    }

    /// The item is let go (another video, Stop): no switch, no hold. Its quality goes with it; Audio Only says what played
    /// until the next item goes in.
    public mutating func released() {
        preparing = false; holding = false; covered = false
        installed.quality = nil
    }

    /// Stop: the next video starts at the default quality.
    public mutating func stopped() { wanted.quality = nil }
}
