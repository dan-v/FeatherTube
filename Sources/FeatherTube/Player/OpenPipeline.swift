import Foundation
import TubeCore

/// One open's claim on the player. Every open gets a new one (a switch and a recovery too), and so do Stop
/// and a file going in; work that comes back for an older ticket changes nothing (`OpenPipeline.isCurrent`).
struct OpenTicket: Equatable {
    fileprivate let id = UUID()
    /// For views that start over with each open (`PlayerModel.selectionID`).
    var selectionID: UUID { id }
}

/// The open in flight and what's kept about opens between them: its ticket, its task and resolver, the video it asked for, a
/// person's start until it's in, the Floating Player's selection a failed click gives back, and the last open that failed.
/// `PlayerModel` runs each open's steps (resolve, prepare, install, or handle the failure), which change its own state; this
/// owns what says which open those steps belong to, and stops it.
@MainActor @Observable final class OpenPipeline {
    /// The current open's (observed: views keyed on `selectionID` start over with it).
    private(set) var ticket = OpenTicket()
    /// The video the latest open asked for (the current one until another resolves).
    @ObservationIgnored var requestedURL: URL?
    /// The start a person's open asked for, until its video is installed (`PlayerModel.reopen`).
    @ObservationIgnored var openingStart: (url: URL, seconds: Double)?
    /// What was chosen for the playing video when a click on another one took the selection while it plays on (the Floating
    /// Player): given back if that click fails, so its quality, audio and Audio Only menus keep working.
    @ObservationIgnored var keptSelection: (url: URL, quality: Int?, audio: String?)?
    /// The open that failed last, for Try Again.
    @ObservationIgnored var failedSelection: (URL, FeedVideo?)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var resolver: Resolver?

    func isCurrent(_ ticket: OpenTicket) -> Bool { ticket == self.ticket }

    /// Stops the open in flight (its task, and its resolver's helper) and starts a new ticket.
    func cancel() {
        ticket = OpenTicket()
        task?.cancel(); resolver?.cancel(); resolver = nil
    }

    /// A resolver for this open, the pipeline's until the open ends, so cancelling stops it.
    func makeResolver() -> Resolver {
        let resolver = Resolver()
        resolver.qualityOfService = .userInitiated   // someone is waiting on this one
        resolver.nativeFirst = true                  // signed in, when the account's sources miss
        self.resolver = resolver
        return resolver
    }

    /// Runs the open's work up to its first suspension now, before SwiftUI renders the watch page, so the resolve (or the
    /// prefetched stream's preparation) starts this turn instead of after the render.
    func start(_ work: @escaping @MainActor () async -> Void) {
        let ticket = ticket, started = Task.immediate { await work() }
        if isCurrent(ticket) { task = started }   // one that failed without a wait can have started the next by now
    }

    /// The current open got to its end: its resolver is done.
    func finished() { resolver = nil }
}

/// What an open asked for, carried from its start to the moment its stream is ready. `revision`: the play or pause it answers to
/// (`PlayerState.request`).
struct OpenSelection {
    let url: URL, video: FeedVideo?, av1: Bool, linkStart: Double?, switching: Bool, revision: UInt64?, ticket: OpenTicket
}

/// One open, fixed when it starts and handed to each step of its load.
struct OpenRequest {
    let selection: OpenSelection, trigger: OpenTrigger, height: Int, resolver: Resolver
    /// Up Next's own step, also when it's tried again (`trigger` then says why).
    let fromQueue: Bool
    /// Gives back the prefetched stream claimed for this open once its load ends, however it ends.
    let releasePrefetch: (@MainActor () -> Void)?
    var url: URL { selection.url }
    var video: FeedVideo? { selection.video }
    var av1: Bool { selection.av1 }
    var linkStart: Double? { selection.linkStart }
    var switching: Bool { selection.switching }
    var revision: UInt64? { selection.revision }
    var ticket: OpenTicket { selection.ticket }
}

/// What a load has learned so far. Its failure handling and its end still need it after a step throws.
struct OpenProgress {
    /// The resolved stream's video codec, empty until it resolves.
    var codec = ""
}
