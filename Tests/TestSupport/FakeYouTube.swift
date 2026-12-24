import AppKit
import Testing
import TubeCore
@testable import FeatherTube

extension FeedVideo {
    /// Video number `n`, with a real-looking ID.
    static func sample(_ n: Int, channel: Channel = .sample(1), duration: Double? = 600, timestamp: Double? = nil) -> FeedVideo {
        FeedVideo(id: "v" + String(repeating: "0", count: 10 - String(n).count) + String(n), title: "Video \(n)", channelID: channel.id,
                  channelTitle: channel.title, duration: duration, timestamp: timestamp)
    }
}

extension Channel {
    static func sample(_ n: Int) -> Channel { Channel(id: "UC" + String(repeating: "0", count: 22 - String(n).count) + String(n), title: "Channel \(n)") }
}

extension PlaybackLibrary {
    /// At the end of the queue, as Q on a card does.
    @discardableResult func enqueue(_ video: FeedVideo) -> Bool { apply(.insert(video, at: queue.count)) }
}

struct Refused: Error {}

/// An answer the test gives when it chooses to: whoever asks waits for it.
@MainActor
final class Answer<Value: Sendable> {
    private var waiting: [CheckedContinuation<Value, any Error>] = []
    private(set) var asked = 0
    private var had = 0
    func callAsFunction() async throws -> Value {
        asked += 1
        defer { had += 1 }   // whoever asked goes on from here in the same turn
        return try await withCheckedThrowingContinuation { waiting.append($0) }
    }
    var isWaiting: Bool { !waiting.isEmpty }
    /// Answers the oldest question.
    func give(_ value: Value, sourceLocation: SourceLocation = #_sourceLocation) { next(sourceLocation)?.resume(returning: value) }
    /// The newest question first: answers needn't come in the order they were asked for.
    func giveNewest(_ value: Value) { waiting.popLast()?.resume(returning: value) }
    func fail(_ error: any Error = Refused(), sourceLocation: SourceLocation = #_sourceLocation) { next(sourceLocation)?.resume(throwing: error) }
    /// For an answer that's to change nothing: returns once whoever asked has had it and gone on.
    func giveLate(_ value: Value, sourceLocation: SourceLocation = #_sourceLocation) async { await answerLate(.success(value), sourceLocation) }
    func failLate(_ error: any Error = Refused(), sourceLocation: SourceLocation = #_sourceLocation) async { await answerLate(.failure(error), sourceLocation) }
    private func answerLate(_ answer: Result<Value, any Error>, _ sourceLocation: SourceLocation) async {
        guard let asker = next(sourceLocation) else { return }
        let before = had
        asker.resume(with: answer)
        await until({ had > before }, sourceLocation: sourceLocation)
    }
    private func next(_ sourceLocation: SourceLocation) -> CheckedContinuation<Value, any Error>? {
        if waiting.isEmpty { Issue.record("Nobody has asked", sourceLocation: sourceLocation); return nil }
        return waiting.removeFirst()
    }
}

/// YouTube's feeds, answered by hand. One stands for every request's resolver.
@MainActor
final class FakeFeeds: FeedResolving {
    let latest = Answer<[FeedVideo]>(), watchLater = Answer<[FeedVideo]>(), history = Answer<[FeedVideo]>(), home = Answer<[FeedVideo]>()
    let search = Answer<[FeedVideo]>(), subscriptions = Answer<[Channel]>(), channel = Answer<ChannelFeed>()
    /// How far back each read of Latest was asked to reach.
    private(set) var latestSince: [Date?] = []
    private(set) var searches: [String] = [], channelsRead: [String] = []
    /// Requests begun, and those cancelled since. A cancelled one still gets its answer: its helper can be slow to stop.
    var begun = 0
    private(set) var cancelled = 0
    /// The page after Home's first, Watch Later's or a search's, and a playlist's first page.
    var homeMore: (@MainActor () async throws -> FeedPage)?, watchLaterMore: (@MainActor () async throws -> FeedPage)?
    var searchMore: (@MainActor () async throws -> FeedPage)?, playlist: (@MainActor () async throws -> FeedPage)?
    /// Shows a first part of Home, or of a search, while its answer is awaited.
    private(set) var homePart: (@MainActor ([FeedVideo]) -> Void)?, searchPart: (@MainActor ([FeedVideo]) -> Void)?

    func cancel() { cancelled += 1 }
    func subscriptionVideos(since: Date?) async throws -> [FeedVideo] { latestSince.append(since); return try await latest() }
    func subscriptionVideos() async throws -> [FeedVideo] { try await subscriptionVideos(since: nil) }
    func watchLaterPage() async throws -> FeedPage { FeedPage(videos: try await watchLater(), more: watchLaterMore) }
    func accountHistory() async throws -> FeedPage { FeedPage(videos: try await history(), more: nil) }
    func homePage(progress: @escaping @MainActor ([FeedVideo]) -> Void) async throws -> FeedPage {
        homePart = progress
        return FeedPage(videos: try await home(), more: homeMore)
    }
    func accountSubscriptions() async throws -> [Channel] { try await subscriptions() }
    func channelFeed(for channel: Channel) async throws -> ChannelFeed { channelsRead.append(channel.id); return try await self.channel() }
    func channelSearchPage(channel: Channel, query: String) async throws -> FeedPage { throw Refused() }
    func playlistPage(id: String) async throws -> FeedPage {
        guard let playlist else { throw Refused() }
        return try await playlist()
    }
    func searchPage(query: String, filter: SearchFilter, progress: @escaping @MainActor ([FeedVideo]) -> Void) async throws -> FeedPage {
        searches.append(query); searchPart = progress
        return FeedPage(videos: try await search(), more: searchMore)
    }
}

/// A signed-in account whose writes are answered by hand.
@MainActor
final class FakeAccount: LibraryAccount {
    var signedIn: Bool? = true, key: String? = "account", fingerprint: String? = "session"
    /// What was asked for, in order: the video or channel, and whether it's to be in the list.
    struct Write: Equatable { let id: String, added: Bool }
    private(set) var writes: [Write] = []
    let announcements = NotificationCenter()
    let watchLaterWrites = Answer<Void>(), subscriptionWrites = Answer<Void>()
    func setWatchLater(videoID: String, saved: Bool) async throws { writes.append(Write(id: videoID, added: saved)); try await watchLaterWrites() }
    func changeSubscription(channelID: String, subscribe: Bool) async throws {
        writes.append(Write(id: channelID, added: subscribe)); try await subscriptionWrites()
    }
}

/// The Mac's connection, lost and returned by hand.
@MainActor
final class FakeNetwork {
    private var path: NetworkPath
    private var listeners: [UUID: @Sendable (NetworkPath) -> Void] = [:]
    init(online: Bool = true) { path = NetworkPath(satisfied: online, interface: "en0") }
    var listening: Int { listeners.count }
    func report(_ online: Bool, over interface: String = "en0") { path = NetworkPath(satisfied: online, interface: interface); for listener in listeners.values { listener(path) } }
    /// Says how things stand at once, as the system does.
    var source: NetworkWait.PathSource {
        { listener in
            MainActor.assumeIsolated {
                let id = UUID()
                self.listeners[id] = listener
                listener(self.path)
                return { MainActor.assumeIsolated { self.listeners[id] = nil } }
            }
        }
    }
}

/// Lets the main actor's work run until `condition` holds. How long that may take is for a Mac busy with other things: AVPlayer's
/// work is done by the system, which can be behind.
@MainActor
func until(_ condition: () -> Bool, _ what: Comment = "", sourceLocation: SourceLocation = #_sourceLocation) async {
    let limit = ContinuousClock.now + .seconds(15)
    while ContinuousClock.now < limit {
        if condition() { return }
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(1))
    }
    Issue.record("Timed out. \(what)", sourceLocation: sourceLocation)
}

/// For seeing that nothing was asked for: what has begun on the main actor goes as far as it can without an answer. Each turn given up
/// lets everything that waits for one have it.
@MainActor func settled() async { for _ in 0..<20 { await Task.yield() } }

extension NSView {
    /// The first view of this kind in it, itself included: what SwiftUI made of a page.
    func first<T: NSView>(_ type: T.Type) -> T? { self as? T ?? subviews.lazy.compactMap { $0.first(type) }.first }
}

extension AppModel {
    /// The whole app's model with nothing behind it: no network, no Keychain, files of its own.
    @MainActor static func quiet(feeds: FakeFeeds = FakeFeeds(), account: FakeAccount = FakeAccount(), playback: PlayerModel? = nil, undo: UndoManager? = nil) -> AppModel {
        let folder = TestMedia.folder
        let history = HistoryStore(folder: folder.appending(path: "\(UUID())"))
        return AppModel(library: Library(cacheURL: folder.appending(path: "\(UUID()).json"), account: account, makeResolver: { feeds }),
                        playback: playback ?? .quiet(stream: { _ in throw Refused() }), session: PremiumSession(), playbackLibrary: PlaybackLibrary(store: history),
                        personal: PersonalLibrary(store: history), undoManager: { undo })
    }
}
