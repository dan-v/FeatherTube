import Foundation
import Testing
@testable import TubeCore

@Suite struct FeedCacheTests {
    let folder = ScratchFolder()
    var file: URL { folder.file(FeedCache.fileName) }
    let channel = Channel(id: "UC" + String(repeating: "c", count: 22), title: "Channel", avatarURL: URL(string: "https://x.invalid/a"))

    func filled() -> FeedCache.Contents {
        var contents = FeedCache.Contents()
        contents.channels = [channel, Channel(id: "UC" + String(repeating: "b", count: 22), title: "Before it")]
        contents.channelsSynced = Date(timeIntervalSince1970: 1_800_000_000.125); contents.channelsAccount = "account"; contents.latestStale = true
        contents.pages["latest"] = .init(videos: (0..<300).map { .sample($0, timestamp: Double($0)) }, read: Date(timeIntervalSince1970: 1_800_000_001))
        contents.pages["home"] = .init(videos: [.sample(5), .sample(2)])
        contents.pages["watchLater"] = .init(read: Date(timeIntervalSince1970: 1_800_000_002))
        contents.pages[channel.id] = .init(videos: [.sample(9)], read: Date(timeIntervalSince1970: 1_800_000_003), channel: channel,
                                           header: ChannelHeader(handle: "@channel", subscribers: "1M subscribers"))
        return contents
    }

    @Test func everythingComesBackTheSame() {
        let cache = FeedCache(url: file)
        #expect(cache.load() == .init())
        cache.save(filled()); cache.flush()
        #expect(FeedCache(url: file).load() == filled())
    }

    @Test func onlyWhatChangedIsReplacedAndWhatHasGoneGoes() throws {
        let cache = FeedCache(url: file)
        var contents = filled()
        cache.save(contents)
        contents.channels.removeFirst(); contents.channelsAccount = nil; contents.latestLacksChannel = true
        contents.pages["home"]?.videos.insert(.sample(7), at: 0)
        contents.pages["latest"]?.read = Date(timeIntervalSince1970: 1_800_000_900)
        contents.pages[channel.id] = nil
        cache.save(contents); cache.flush()
        #expect(FeedCache(url: file).load() == contents)
        cache.save(.init()); cache.flush()
        #expect(FeedCache(url: file).load() == .init())
        let left = try Database(url: file).first("SELECT (SELECT count(*) FROM video) + (SELECT count(*) FROM page) + (SELECT count(*) FROM channel)") { $0.int(0) }
        #expect(left == 0)
    }

    @Test(arguments: ["not a database, whatever its name says it is. " + String(repeating: "x", count: 4_096), "SQLite format 3\u{0}cut", ""])
    func aDamagedFileIsBegunAgain(_ text: String) {
        folder.write(text, to: FeedCache.fileName)
        let cache = FeedCache(url: file)
        #expect(cache.load() == .init())
        cache.save(filled()); cache.flush()
        #expect(FeedCache(url: file).load() == filled())
    }

    @Test func anotherVersionsFileIsBegunAgain() throws {
        do { let cache = FeedCache(url: file); cache.save(filled()); cache.flush() }
        do { try Database(url: file).execute("PRAGMA user_version = 9") }
        #expect(FeedCache(url: file).load() == .init())
        #expect(try Database(url: file).version() == FeedCache.version)
    }

    /// Nowhere to keep it: the app goes on without.
    @Test func aFolderThatCannotBeMadeCostsOnlyTheCache() {
        folder.write("", to: "a file")
        let cache = FeedCache(url: folder.file("a file").appending(path: FeedCache.fileName))
        cache.save(filled()); cache.flush()
        #expect(cache.load() == .init())
    }

    // MARK: library.json

    let library = """
        {"channels":[{"id":"UCcccccccccccccccccccccc","title":"Channel"}],"channelsSynced":700000000,"channelsAccount":"account","latestStale":true,
         "videos":[{"id":"v0000000001","title":"One","channelID":"UCcccccccccccccccccccccc","channelTitle":"Channel"}],"refreshed":700000001,
         "homeVideos":[],"homeRefreshed":700000002,"missedSince":5,
         "channelPages":{"UCcccccccccccccccccccccc":{"videos":[],"refreshed":700000003}}}
        """

    @Test func theEarlierFileStartsItOnceAndStays() throws {
        folder.write(library, to: "library.json")
        let earlier = folder.file("library.json"), before = try Data(contentsOf: earlier)
        do {
            let cache = FeedCache(url: file, importing: earlier), contents = cache.load()
            #expect(contents.channels.map(\.title) == ["Channel"] && contents.channelsAccount == "account" && contents.latestStale)
            #expect(contents.pages["latest"] == .init(videos: contents.pages["latest"]!.videos, read: Date(timeIntervalSinceReferenceDate: 700_000_001)))
            #expect(contents.pages["latest"]?.videos.map(\.title) == ["One"])
            #expect(contents.pages["home"] == .init(read: Date(timeIntervalSinceReferenceDate: 700_000_002)))
            #expect(contents.pages["UCcccccccccccccccccccccc"]?.read == Date(timeIntervalSinceReferenceDate: 700_000_003))
            cache.save(.init()); cache.flush()
        }
        #expect(FeedCache(url: file, importing: earlier).load() == .init(), "signed out since: the old account's lists don't return")
        #expect(try Data(contentsOf: earlier) == before)
    }

    /// Nor do they when the cache is thrown away for being damaged.
    @Test func aDamagedCacheDoesNotGoBackToTheEarlierFile() {
        folder.write(library, to: "library.json"); folder.write(String(repeating: "damaged", count: 900), to: FeedCache.fileName)
        #expect(FeedCache(url: file, importing: folder.file("library.json")).load() == .init())
    }

    @Test func aFieldThatNoLongerReadsCostsOnlyItself() {
        folder.write(library.replacingOccurrences(of: #""homeVideos":[]"#, with: #""homeVideos":"none""#)
            .replacingOccurrences(of: #""channelPages":{"UC"#, with: #""channelPages":{"x":1,"UC"#), to: "library.json")
        let contents = FeedCache(url: file, importing: folder.file("library.json")).load()
        #expect(contents.channels.count == 1 && contents.pages["home"] == nil)
        #expect(contents.pages["latest"]?.videos.count == 1 && contents.pages["latest"]?.read == nil, "without its pages, Latest is read again")
    }

    @Test func anUnreadableEarlierFileIsNoMatter() {
        folder.write("{", to: "library.json")
        #expect(FeedCache(url: file, importing: folder.file("library.json")).load() == .init())
    }
}
