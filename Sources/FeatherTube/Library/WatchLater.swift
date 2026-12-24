import Foundation
import Observation
import TubeCore

/// Watch Later, and the changes to it on their way to YouTube: one at a time for each video, followed by the newest wish if that has
/// changed meanwhile (a ⌘Z before YouTube answered).
@MainActor @Observable
final class WatchLater {
    enum Event {
        /// YouTube took a change, and the list has it.
        case changed
        /// A read was refused because of changes made meanwhile, and the last of them is done.
        case readAgain
        case failed(any Error)
    }
    @ObservationIgnored var tell: (Event) -> Void = { _ in }

    /// One change asked for, and whether it came to nothing: YouTube refused it, or the one it was waiting for. There's nothing to undo then.
    @MainActor final class Change {
        let video: FeedVideo, saved: Bool
        fileprivate(set) var failed = false
        fileprivate init(_ video: FeedVideo, saved: Bool) { self.video = video; self.saved = saved }
    }

    @ObservationIgnored let page = Page()
    private(set) var changing = Set<String>()
    /// For each video, the change on its way and those asked for since: the last is the newest wish.
    @ObservationIgnored private var asked: [String: [Change]] = [:]
    /// Moves as a change begins and as it ends: a read begun during one is out of date after it, too.
    @ObservationIgnored private(set) var revision: UInt64 = 0
    /// Until the account changes: what was on its way for the last one is nobody's.
    @ObservationIgnored private var epoch = UUID()
    @ObservationIgnored private var rereads = false
    @ObservationIgnored private let account: any LibraryAccount
    @ObservationIgnored private let requests: FeedRequests
    @ObservationIgnored private let now: () -> Date

    init(account: any LibraryAccount, requests: FeedRequests, now: @escaping () -> Date = Date.init) {
        self.account = account; self.requests = requests; self.now = now
    }

    func contains(_ id: String) -> Bool { page.videos.contains { $0.id == id } }
    /// In the list as asked: the newest wish while one is on its way, otherwise as YouTube last said.
    func wants(_ id: String) -> Bool { asked[id]?.last?.saved ?? contains(id) }

    /// Whether a read begun at `revision` still says what's in the list.
    func isCurrent(_ revision: UInt64) -> Bool { revision == self.revision && changing.isEmpty }
    /// A read that isn't: the list is read again once the changes are done.
    func overtaken() { rereads = true; readAgainIfSettled() }

    @discardableResult func set(_ video: FeedVideo, saved: Bool) -> Change {
        let change = Change(video, saved: saved)
        guard VideoLink.canonicalURL(video.id) != nil else { change.failed = true; return change }
        asked[video.id, default: []].append(change)
        if !changing.contains(video.id) { send(change) }
        return change
    }

    private func send(_ change: Change) {
        let video = change.video, saved = change.saved
        revision &+= 1
        changing.insert(video.id)
        let epoch = epoch
        Task {
            do {
                try await account.setWatchLater(videoID: video.id, saved: saved)
                guard epoch == self.epoch else { return }
                if !saved { page.videos.removeAll { $0.id == video.id } }
                else if let index = page.videos.firstIndex(where: { $0.id == video.id }) { page.videos[index] = video }
                else { page.videos.insert(video, at: 0) }
                if saved { looked?.found.insert(video.id) } else { looked?.found.remove(video.id) }
                page.read = nil
                tell(.changed)
            } catch {
                guard epoch == self.epoch else { return }
                // What was waiting goes with it.
                asked[video.id]?.forEach { $0.failed = true }
                tell(.failed(error))
            }
            revision &+= 1; changing.remove(video.id)
            // Asked otherwise while this was on its way: that's the answer now.
            if let wish = asked.removeValue(forKey: video.id)?.last, !wish.failed, wish.saved != saved { asked[video.id] = [wish]; send(wish) }
            readAgainIfSettled()
        }
    }

    private func readAgainIfSettled() {
        guard rereads, changing.isEmpty else { return }
        rereads = false; page.read = nil
        tell(.readAgain)
    }

    /// Another account, or a restore: what was on its way no longer counts here.
    func reset() {
        epoch = UUID(); revision &+= 1
        changing.removeAll(); asked.removeAll(); rereads = false; looked = nil
    }

    // MARK: Below what's loaded

    /// How far the list has been read for `hasBelow`: every page once, however many videos are looked for. After an hour it's read again,
    /// since videos are saved on a phone, too.
    private struct Looked { let began: Date; var found = Set<String>(), pages = 0, next: (@MainActor () async throws -> FeedPage)? }
    @ObservationIgnored private var looked: Looked?
    @ObservationIgnored private var looking: Task<Bool, Never>?

    /// Whether a video that isn't among those loaded is in the list all the same, read as far as it takes and behind everything else
    /// YouTube is asked for. False when that can't be said: no answer, thirty pages without it, or a change made meanwhile.
    func hasBelow(_ id: String) async -> Bool {
        let last = looking
        let task = Task {
            _ = await last?.value
            return await RequestDemand.$current.withValue(RequestDemand(.background)) { await find(id) }
        }
        looking = task
        return await task.value
    }

    private func find(_ id: String) async -> Bool {
        guard changing.isEmpty else { return false }
        let revision = revision
        if looked.map({ now().timeIntervalSince($0.began) > 3_600 || $0.began > now() }) ?? true {
            looked = Looked(began: now(), next: { [requests] in try await requests.makeResolver().watchLaterPage() })
        }
        while let read = looked, !read.found.contains(id), read.pages < 30, let next = read.next {
            let page: FeedPage
            do { page = try await next() } catch {
                // Its next page may have been too old to ask for: the next look starts over.
                if isCurrent(revision) { looked = nil; FailureLog.note("Looking through Watch Later", error) }
                return false
            }
            guard isCurrent(revision) else { return false }
            looked?.found.formUnion(page.videos.map(\.id)); looked?.pages += 1; looked?.next = page.more
        }
        return looked?.found.contains(id) == true
    }
}
