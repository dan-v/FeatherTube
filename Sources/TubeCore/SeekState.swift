/// A seek on its way, and where the last one that couldn't finish was going. AVPlayer answers each seek later, and a newer
/// seek, another item or none supersede it; a ticket says which seek an answer is for, so only the latest one's counts.
public struct SeekState: Equatable, Sendable {
    /// One seek, from its start to the player's answer.
    public struct Ticket: Equatable, Sendable {
        fileprivate let id: UInt64
        public let target: Double
        /// The play/pause command when it started (`PlaybackIntent.revision`): playing on after it is that command's to allow.
        public let command: UInt64
    }

    /// Where the seek on its way is going; nil when none is.
    public private(set) var target: Double?
    /// Where the last seek was going when the player gave up on it (a failing item ends one early): the item replacing it lands there.
    public private(set) var interrupted: Double?
    private var latest: UInt64 = 0

    public init() {}

    public var seeking: Bool { target != nil }

    public mutating func begin(target: Double, command: UInt64) -> Ticket {
        latest &+= 1
        self.target = target
        return Ticket(id: latest, target: target, command: command)
    }

    /// The player's answer to a seek. False, changing nothing, when a later seek, an install or a release superseded it.
    public mutating func complete(_ ticket: Ticket, finished: Bool) -> Bool {
        guard ticket.id == latest else { return false }
        target = nil
        interrupted = finished ? nil : ticket.target
        return true
    }

    /// Where playback is for a switch to carry on from: a seek on its way, else one that couldn't finish, else the playhead
    /// (read only when neither says).
    public func carryPosition(current: @autoclosure () -> Double) -> Double { target ?? interrupted ?? current() }

    /// A new item went in: nothing on its way, nothing interrupted.
    public mutating func itemInstalled() { latest &+= 1; target = nil; interrupted = nil }

    /// The item was let go: no seek of it will be answered. Where an interrupted one was going stays until the next item.
    public mutating func itemReleased() { latest &+= 1; target = nil }
}
