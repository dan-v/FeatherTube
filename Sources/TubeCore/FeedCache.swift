import Foundation

/// YouTube's last answers, in `feeds.sqlite`: the account's channels and each page as it was last read, so a launch draws at once. All of
/// it can be read again, so a file that can't be read is thrown away and begun afresh, and a change that can't be written is let go.
public final class FeedCache: @unchecked Sendable {
    /// A page's cards and when they were read, with the channel and header that came with a channel's.
    public struct Page: Equatable, Sendable {
        public var videos: [FeedVideo]
        public var read: Date?
        public var channel: Channel?
        public var header: ChannelHeader?
        public init(videos: [FeedVideo] = [], read: Date? = nil, channel: Channel? = nil, header: ChannelHeader? = nil) {
            self.videos = videos; self.read = read; self.channel = channel; self.header = header
        }
    }

    public struct Contents: Equatable, Sendable {
        public var channels: [Channel] = []
        /// When the account's channels were last read.
        public var channelsSynced: Date?
        /// Whose they are (a hash).
        public var channelsAccount: String?
        /// Latest is to be read again whatever its age, and, with a channel followed since it was read, over all the days it keeps.
        public var latestStale = false, latestLacksChannel = false
        /// By page key.
        public var pages: [String: Page] = [:]
        public init() {}
    }

    public static let fileName = "feeds.sqlite"
    static let version = 1

    private let url: URL
    private let earlier: URL?
    /// Everything below is only touched here.
    private let queue = DispatchQueue(label: "FeatherTube.feeds", qos: .userInitiated)
    private var database: Database?
    /// What the file has, so that only what differs is written.
    private var stored = Contents()

    /// Starts reading at once; `load` waits for it. `earlier`: the `library.json` from before there was a database, read when the
    /// database is first made, never written, and there until its account goes (`forgetEarlier`).
    public init(url: URL, importing earlier: URL? = nil) {
        self.url = url; self.earlier = earlier
        queue.async { self.open() }
    }

    public func load() -> Contents { queue.sync { stored } }

    /// Everything as it now is; the pages and lists that changed are written, off the main thread.
    public func save(_ contents: Contents) { queue.async { self.write(contents) } }

    /// The earlier file holds an account's lists, too: they go with it.
    public func forgetEarlier() { queue.async { if let earlier = self.earlier { try? FileManager.default.removeItem(at: earlier) } } }

    /// Waits for what's been saved to be in the file.
    public func flush() { queue.sync { try? database?.checkpoint() } }

    private func open() {
        let isNew = !FileManager.default.fileExists(atPath: url.path)
        do { (database, stored) = try Self.read(url) }
        catch {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
            (database, stored) = (try? Self.read(url)) ?? (nil, Contents())
        }
        if isNew, let earlier, let data = try? Data(contentsOf: earlier), let saved = try? JSONDecoder().decode(EarlierLibrary.self, from: data) {
            write(saved.contents)
        }
    }

    private static func read(_ url: URL) throws -> (Database?, Contents) {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = try Database(url: url), version = try database.version()
        // Another version's is as good as none.
        guard version == 0 || version == Self.version else { throw CocoaError(.fileReadUnknown) }
        try database.useLog()
        if version == 0 { try database.transaction { try database.execute(schema) } }
        return (database, try contents(of: database))
    }

    private static let schema = """
        CREATE TABLE channel(place INTEGER PRIMARY KEY, id TEXT NOT NULL, title TEXT NOT NULL, avatar TEXT) STRICT;
        CREATE TABLE page(key TEXT PRIMARY KEY, read REAL, channel BLOB, header BLOB) STRICT, WITHOUT ROWID;
        CREATE TABLE video(page TEXT NOT NULL, place INTEGER NOT NULL, \(FeedVideo.columnTypes), PRIMARY KEY(page, place)) STRICT, WITHOUT ROWID;
        CREATE TABLE facts(only INTEGER PRIMARY KEY CHECK (only = 1), channels_synced REAL, channels_account TEXT, latest_stale INTEGER NOT NULL) STRICT;
        PRAGMA user_version = \(version);
        """

    private static func contents(of database: Database) throws -> Contents {
        var found = Contents()
        found.channels = try database.rows("SELECT id, title, avatar FROM channel ORDER BY place") { Channel($0) }
        if let facts = try database.first("SELECT channels_synced, channels_account, latest_stale FROM facts", [], { row in
            (row.optional(0, row.date), row.optional(1, row.text), row.int(2) > 0, row.int(2) > 1)
        }) { (found.channelsSynced, found.channelsAccount, found.latestStale, found.latestLacksChannel) = facts }
        let decoder = JSONDecoder()
        for (key, page) in try database.rows("SELECT key, read, channel, header FROM page", [], { row in
            (row.text(0), Page(read: row.optional(1, row.date), channel: row.data(2).flatMap { try? decoder.decode(Channel.self, from: $0) },
                               header: row.data(3).flatMap { try? decoder.decode(ChannelHeader.self, from: $0) }))
        }) { found.pages[key] = page }
        for (key, video) in try database.rows("SELECT page, \(FeedVideo.columns.joined(separator: ", ")) FROM video ORDER BY page, place", [], { ($0.text(0), FeedVideo($0, from: 1)) }) {
            found.pages[key]?.videos.append(video)
        }
        return found
    }

    private static let putVideo = "INSERT INTO video(page, place, \(FeedVideo.columns.joined(separator: ", "))) VALUES (?, ?, \(placeholders(FeedVideo.columns.count)))"

    private func write(_ new: Contents) {
        guard new != stored, let database else { return }
        do {
            try database.transaction {
                if new.channels != stored.channels {
                    try database.run("DELETE FROM channel")
                    for (place, channel) in new.channels.enumerated() {
                        try database.run("INSERT INTO channel(place, id, title, avatar) VALUES (?, ?, ?, ?)", [place, channel.id, channel.title, channel.avatarURL])
                    }
                }
                try database.run("INSERT OR REPLACE INTO facts(only, channels_synced, channels_account, latest_stale) VALUES (1, ?, ?, ?)",
                                 [new.channelsSynced, new.channelsAccount, new.latestLacksChannel ? 2 : new.latestStale ? 1 : 0])
                for key in stored.pages.keys where new.pages[key] == nil {
                    try database.run("DELETE FROM page WHERE key = ?", [key]); try database.run("DELETE FROM video WHERE page = ?", [key])
                }
                let encoder = JSONEncoder()
                for (key, page) in new.pages where stored.pages[key] != page {
                    try database.run("INSERT OR REPLACE INTO page(key, read, channel, header) VALUES (?, ?, ?, ?)",
                                     [key, page.read, try page.channel.map(encoder.encode), try page.header.map(encoder.encode)])
                    guard stored.pages[key]?.videos != page.videos else { continue }
                    try database.run("DELETE FROM video WHERE page = ?", [key])
                    for (place, video) in page.videos.enumerated() { try database.run(Self.putVideo, [key, place] + video.values) }
                }
            }
            stored = new
        } catch {
            // `stored` stays what the file has, so the next change writes this one too.
        }
    }
}

/// `library.json`. A field that's missing or no longer reads is left out, and read again from YouTube.
struct EarlierLibrary: Decodable {
    private(set) var contents = FeedCache.Contents()

    private enum Key: String, CodingKey {
        case channels, channelsSynced, channelsAccount, latestStale, videos, refreshed, homeVideos, homeRefreshed, freshVideos, freshBuilt
        case watchLaterVideos, watchLaterRefreshed, accountHistoryVideos, accountHistoryRefreshed, channelPages
    }
    private struct ChannelPage: Decodable { let videos: [FeedVideo]; let refreshed: Date; let channel: Channel?; let header: ChannelHeader? }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        func value<T: Decodable>(_ key: Key) -> T? { (try? values.decodeIfPresent(T.self, forKey: key)) ?? nil }
        contents.channels = value(.channels) ?? []
        contents.channelsSynced = value(.channelsSynced); contents.channelsAccount = value(.channelsAccount)
        contents.latestStale = value(.latestStale) ?? false
        let channelPages: [String: ChannelPage]? = value(.channelPages)
        // The oldest files could have channels' uploads mixed into Latest, and have no pages: Latest is read again then.
        contents.pages["latest"] = FeedCache.Page(videos: value(.videos) ?? [], read: channelPages == nil ? nil : value(.refreshed))
        for (page, videos, read) in [("home", Key.homeVideos, Key.homeRefreshed), ("fresh", .freshVideos, .freshBuilt),
                                     ("watchLater", .watchLaterVideos, .watchLaterRefreshed), ("history", .accountHistoryVideos, .accountHistoryRefreshed)] {
            if let videos: [FeedVideo] = value(videos) { contents.pages[page] = FeedCache.Page(videos: videos, read: value(read)) }
        }
        for (id, page) in channelPages ?? [:] {
            contents.pages[id] = FeedCache.Page(videos: page.videos, read: page.refreshed, channel: page.channel, header: page.header)
        }
    }
}
