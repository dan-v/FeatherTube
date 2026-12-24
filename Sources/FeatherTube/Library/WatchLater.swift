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

    @ObservationIgnored let page = Page()
    private(set) var changing = Set<String>()
    /// The newest wish for each video with a change on its way.
    @ObservationIgnored private var wishes: [String: (video: FeedVideo, saved: Bool)] = [:]
    /// Moves as a change begins and as it ends: a read begun during one is out of date after it, too.
    @ObservationIgnored private(set) var revision: UInt64 = 0
    /// Until the account changes: what was on its way for the last one is nobody's.
    @ObservationIgnored private var epoch = UUID()
    @ObservationIgnored private var rereads = false
    @ObservationIgnored private let account: any LibraryAccount

    init(account: any LibraryAccount) { self.account = account }

    func contains(_ id: String) -> Bool { page.videos.contains { $0.id == id } }
    /// In the list as asked: the newest wish while one is on its way, otherwise as YouTube last said.
    func wants(_ id: String) -> Bool { wishes[id]?.saved ?? contains(id) }

    /// Whether a read begun at `revision` still says what's in the list.
    func isCurrent(_ revision: UInt64) -> Bool { revision == self.revision && changing.isEmpty }
    /// A read that isn't: the list is read again once the changes are done.
    func overtaken() { rereads = true; readAgainIfSettled() }

    func set(_ video: FeedVideo, saved: Bool) {
        guard VideoLink.canonicalURL(video.id) != nil else { return }
        wishes[video.id] = (video, saved)
        guard !changing.contains(video.id) else { return }
        revision &+= 1
        changing.insert(video.id)
        let epoch = epoch
        Task {
            var failed = false
            do {
                try await account.setWatchLater(videoID: video.id, saved: saved)
                guard epoch == self.epoch else { return }
                if !saved { page.videos.removeAll { $0.id == video.id } }
                else if let index = page.videos.firstIndex(where: { $0.id == video.id }) { page.videos[index] = video }
                else { page.videos.insert(video, at: 0) }
                page.read = nil
                tell(.changed)
            } catch {
                guard epoch == self.epoch else { return }
                failed = true; tell(.failed(error))
            }
            revision &+= 1; changing.remove(video.id)
            // Asked otherwise while this was on its way: that's the answer now. A failure drops what was waiting with it.
            if let wish = wishes.removeValue(forKey: video.id), !failed, wish.saved != contains(video.id) { set(wish.video, saved: wish.saved) }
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
        changing.removeAll(); wishes.removeAll(); rereads = false
    }
}
