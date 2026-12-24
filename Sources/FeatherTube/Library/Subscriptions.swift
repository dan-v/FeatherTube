import Foundation
import Observation
import TubeCore

/// The channels the account follows: the list as last read, and the changes to it on their way to YouTube: one at a time for each channel,
/// followed by the newest wish if that has changed meanwhile, as Watch Later's are. What a change means for the pages is the library's to say.
@MainActor @Observable
final class Subscriptions {
    enum Event {
        /// The list was read: the channels no longer in it, and whether it has any that weren't in the one before.
        case read(left: [Channel], joined: Bool)
        /// YouTube took a change, and the list has it.
        case changed(Channel, subscribed: Bool)
        /// A change is over, taken or not.
        case settled
        case failed(any Error)
    }
    @ObservationIgnored var tell: (Event) -> Void = { _ in }

    /// By name.
    private(set) var channels: [Channel] = [] { didSet {
        byID = Dictionary(channels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    } }
    /// Cards look up avatars constantly; never a scan of the list.
    private var byID: [String: Channel] = [:]
    private(set) var syncing = false
    private(set) var changing = Set<String>()
    /// The newest wish for each channel with a change on its way.
    @ObservationIgnored private var wishes: [String: (channel: Channel, subscribed: Bool)] = [:]
    /// When the list was read; nil when it's to be read at the next chance.
    @ObservationIgnored private var read: Date?
    /// The account it was read for. Another account signing in doesn't get it: the sidebar, Latest, backups and "already subscribed"
    /// would all be the last account's until a read replaced them.
    @ObservationIgnored private var owner: String?
    /// Moves as a change begins and as it ends: a read begun during one is out of date after it, too.
    @ObservationIgnored private(set) var revision: UInt64 = 0
    /// Until the account changes: what was on its way for the last one is nobody's.
    @ObservationIgnored private var epoch = UUID()
    @ObservationIgnored private let account: any LibraryAccount
    @ObservationIgnored private let requests: FeedRequests
    @ObservationIgnored private let now: () -> Date

    init(account: any LibraryAccount, requests: FeedRequests, now: @escaping () -> Date = Date.init) {
        self.account = account; self.requests = requests; self.now = now
    }

    subscript(id: String) -> Channel? { byID[id] }

    /// Whether what was read at `revision` still goes by the channels followed.
    func isCurrent(_ revision: UInt64) -> Bool { revision == self.revision && changing.isEmpty }

    // MARK: Reading the list

    /// Read again when it hasn't been for a day.
    func syncIfDue() {
        guard read.map({ now().timeIntervalSince($0) > 86_400 || $0 > now() }) ?? true else { return }
        syncQuietly()
    }
    func syncIfMissing() { if channels.isEmpty { syncQuietly() } }
    /// Says nothing if it fails, and then waits as long as a page that failed does.
    private func syncQuietly() { if requests.backoff.allows("channels", now: now()) { sync(quietly: true) } }

    func sync(quietly: Bool = false) {
        guard !syncing else { return }
        syncing = true
        let epoch = epoch, revision = revision
        Task {
            defer { if epoch == self.epoch { syncing = false } }
            do {
                let fresh = try await requests.makeResolver().accountSubscriptions()
                guard epoch == self.epoch, isCurrent(revision) else { return }
                guard !fresh.isEmpty else { throw AppFailure(message: "YouTube returned no subscriptions. Your current channel list was kept.") }
                requests.backoff.recordSuccess("channels")
                take(fresh)
            } catch {
                guard epoch == self.epoch else { return }
                requests.backoff.recordFailure("channels", now: now())
                if quietly { FailureLog.note("The channel list", error) } else if isCurrent(revision) { tell(.failed(error)) }
            }
        }
    }

    private func take(_ fresh: [Channel]) {
        let before = channels
        var seen = Set<String>()
        channels = Self.sorted(fresh.filter { seen.insert($0.id).inserted }.map {
            Channel(id: $0.id, title: $0.title, avatarURL: $0.avatarURL ?? self[$0.id]?.avatarURL)
        })
        read = now()
        // Filling an empty list changes nothing Latest shows, so a refresh under way still counts.
        let left = before.filter { !seen.contains($0.id) }, joined = !before.isEmpty && !seen.isSubset(of: before.map(\.id))
        if joined || !left.isEmpty { revision &+= 1 }
        tell(.read(left: left, joined: joined))
    }

    // MARK: Changing it

    /// Followed as asked: the newest wish while one is on its way, otherwise as YouTube last said.
    func wants(_ id: String) -> Bool { wishes[id]?.subscribed ?? (self[id] != nil) }

    /// Subscribes or unsubscribes on YouTube.
    func change(_ channel: Channel, subscribed: Bool) {
        wishes[channel.id] = (channel, subscribed)
        guard !changing.contains(channel.id) else { return }
        revision &+= 1
        changing.insert(channel.id)
        let epoch = epoch
        Task {
            var failure: (any Error)?
            do { try await account.changeSubscription(channelID: channel.id, subscribe: subscribed) } catch { failure = error }
            guard epoch == self.epoch else { return }
            if let failure { tell(.failed(failure)) } else {
                channels = Self.sorted(channels.filter { $0.id != channel.id } + (subscribed ? [channel] : []))
                tell(.changed(channel, subscribed: subscribed))
            }
            revision &+= 1; changing.remove(channel.id)
            // Asked otherwise while this was on its way: that's the answer now. A failure drops what was waiting with it.
            if let wish = wishes.removeValue(forKey: channel.id), failure == nil, wish.subscribed != subscribed { change(wish.channel, subscribed: wish.subscribed) }
            tell(.settled)
        }
    }

    /// What a channel's own page says of it, if it's one of these.
    func update(_ details: Channel) {
        guard let index = channels.firstIndex(where: { $0.id == details.id }) else { return }
        var updated = channels
        updated[index] = details
        channels = Self.sorted(updated)
    }

    private static func sorted(_ channels: [Channel]) -> [Channel] {
        channels.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    // MARK: Whose it is

    /// Signed in as `account`, in the session `fingerprint` names. Lists from before this was recorded are taken as this account's, and
    /// so is one recorded under this same session's fingerprint (before handles were used); another account's goes and is read again.
    /// True when it's known to be the account from before, false when it's known to be another, nil when that wasn't recorded.
    @discardableResult func belong(to account: String, fingerprint: String?) -> Bool? {
        defer { owner = account }
        guard let owner else { return nil }
        let same = owner == account || owner == fingerprint
        if !same { channels = []; read = nil }
        return same
    }
    func forget() { channels = []; read = nil; owner = nil }

    /// Another account, or a restore: what was on its way no longer counts here.
    func reset() {
        epoch = UUID(); revision &+= 1
        changing.removeAll(); wishes.removeAll(); syncing = false
    }

    // MARK: Files

    /// The list from a backup.
    func restore(_ incoming: [Channel], merge: Bool) throws {
        guard incoming.allSatisfy({ Channel.isValidID($0.id) }) else { throw AppFailure(message: "The backup has invalid channels.") }
        var all: [String: Channel] = [:]
        for channel in (merge ? channels : []) + incoming { all[channel.id] = channel }
        channels = Self.sorted(Array(all.values))
        // The account's list is YouTube's: what a backup put there (perhaps another account's, or old) is read again on the
        // next chance rather than standing for up to a day.
        if !incoming.isEmpty { read = nil }
    }

    func show(_ saved: FeedCache.Contents) { channels = saved.channels; read = saved.channelsSynced; owner = saved.channelsAccount }
    func save(in contents: inout FeedCache.Contents) {
        contents.channels = channels; contents.channelsSynced = read; contents.channelsAccount = owner
    }
}
