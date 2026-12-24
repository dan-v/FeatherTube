import Foundation
import Testing
import TubeCore

/// Recorded, anonymous YouTube answers: Tests/Fixtures, or those in `FEATHERTUBE_FIXTURES`.
enum Fixtures {
    static let folder = ProcessInfo.processInfo.environment["FEATHERTUBE_FIXTURES"].map { URL(filePath: $0) }
        ?? URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "Fixtures")

    static func has(_ name: String) -> Bool { [name, name + ".gz"].contains { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) } }
    /// A fixture's bytes, plain or gzip-compressed (`NAME.gz`).
    static func load(_ name: String) throws -> Data {
        if let plain = try? Data(contentsOf: folder.appending(path: name)) { return plain }
        return try #require(gunzip(Data(contentsOf: folder.appending(path: name + ".gz"))), "\(name) can't be unpacked")
    }

    /// RFC 1952 around raw DEFLATE, which is what Compression's `zlib` reads. Only the header the recorder writes (no extra fields).
    private static func gunzip(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count > 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else { return nil }
        var start = 10
        let flags = bytes[3]
        if flags & 0x04 != 0 { start += 2 + Int(bytes[10]) | Int(bytes[11]) << 8 }
        if flags & 0x08 != 0 { while start < bytes.count, bytes[start] != 0 { start += 1 }; start += 1 }
        if flags & 0x10 != 0 { while start < bytes.count, bytes[start] != 0 { start += 1 }; start += 1 }
        if flags & 0x02 != 0 { start += 2 }
        guard start < bytes.count - 8 else { return nil }
        return try? (Data(bytes[start..<(bytes.count - 8)]) as NSData).decompressed(using: .zlib) as Data
    }

    private static var manifest: [String: Any] { (try? JSONSerialization.jsonObject(with: load("manifest.json"))) as? [String: Any] ?? [:] }
    /// Relative ages ("3 weeks ago") are read against the moment of recording, so dates check the same on any later day.
    static let recorded = Date(timeIntervalSince1970: manifest["recorded"] as? Double ?? Date().timeIntervalSince1970)
    static let ids = manifest["ids"] as? [String: String] ?? [:]
}

/// Every parser that reads an answer of YouTube's, on a real one. These are about shape and stable facts (a channel's name, a
/// video's length), never counts that move, so they hold for a fresh recording too (`scripts/yt fixtures`): what fails there is a
/// parser YouTube's answers have drifted away from.
@Suite struct FixtureTests {
    let recorded = Fixtures.recorded, channelID = id("channel"), nextVideo = id("nextVideo")
    static func id(_ key: String) -> String { Fixtures.ids[key] ?? "" }
    func id(_ key: String) -> String { Self.id(key) }

    func broke(_ what: String, sourceLocation: SourceLocation = #_sourceLocation) { Issue.record("\(what)", sourceLocation: sourceLocation) }
    func json(_ data: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:] }
    func isVideoID(_ value: String) -> Bool { value.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil }
    func isYouTubeImage(_ url: URL?) -> Bool { ["i.ytimg.com", "yt3.ggpht.com", "yt3.googleusercontent.com"].contains(url?.host ?? "") }
    /// What every listing row has to give the app: a real ID, a title, a length unless it's live.
    func expectRows(_ videos: [FeedVideo], atLeast minimum: Int, channelID: String? = nil, dated: Bool = true) {
        #expect(videos.count >= minimum, "\(videos.count) videos, expected at least \(minimum)")
        for video in videos.prefix(8) {
            #expect(isVideoID(video.id), "a row's ID is \(video.id)")
            #expect(!video.title.isEmpty, "\(video.id) has no title")
            // Rows whose largest picture is under 640 px get none here; the card falls back to the video's hqdefault.
            #expect(video.thumbnailURL.map { isYouTubeImage($0) } ?? true, "\(video.id) has a card thumbnail off YouTube's image host")
            #expect(video.live == true || (video.duration ?? 0) > 0, "\(video.id) has no length")
            if let channelID { #expect(video.channelID.isEmpty || video.channelID == channelID, "\(video.id) is from \(video.channelID)") }
            if dated { #expect(video.live == true || video.timestamp.map { $0 <= recorded.timeIntervalSince1970 + 60 } == true, "\(video.id) has no date") }
        }
        #expect(Set(videos.map(\.id)).count == videos.count, "duplicate rows")
    }

    /// "1.2M views" → 1_200_000, "947K" → 947_000.
    func abbreviated(_ text: String) -> Double? {
        let words = text.replacingOccurrences(of: ",", with: "").split(separator: " ")
        guard var number = words.first.map(String.init) else { return nil }
        var scale = 1.0
        if let last = number.last, let multiplier = ["K": 1e3, "M": 1e6, "B": 1e9][String(last)] { scale = multiplier; number.removeLast() }
        return Double(number).map { $0 * scale }
    }

    // MARK: Channel pages (WEB browse, no account)

    @Test func aChannelsPage() throws {
        let data = try Fixtures.load("channel-videos.json")
        let page = ChannelPage.parse(json(data), now: recorded)
        #expect(page.title == id("channelTitle"), "title \(page.title ?? "nil")")
        #expect(isYouTubeImage(page.avatar), "avatar \(page.avatar?.absoluteString ?? "nil")")
        expectRows(page.videos, atLeast: 3)
    }

    @Test func aChannelsFirstUploads() throws {
        let data = try Fixtures.load("channel-videos.json")
        let page = BrowseFeed.parse(json(data), now: recorded)
        #expect(page.recognized, "not recognized")
        #expect(page.continuation?.isEmpty == false, "no continuation for the next page")
    }

    @Test func aChannelsHeader() throws {
        let data = try Fixtures.load("channel-videos.json")
        guard let header = ChannelHeader.parse(json(data)) else { return broke("no header") }
        #expect(!header.banners.isEmpty && header.bannerAspect.map { $0 > 3 && $0 < 9 } == true, "banner \(header.banners.count) sizes, aspect \(header.bannerAspect ?? 0)")
        #expect(header.avatar != nil, "no avatar")
        #expect(header.handle?.lowercased() == id("channelHandle").lowercased(), "handle \(header.handle ?? "nil")")
        #expect(header.subscribers?.hasSuffix("subscribers") == true, "subscribers \(header.subscribers ?? "nil")")
        #expect(header.videos?.hasSuffix("videos") == true, "videos \(header.videos ?? "nil")")
    }

    @Test func aChannelsNextUploads() throws {
        let data = try Fixtures.load("channel-videos-continuation.json")
        let page = BrowseFeed.parse(json(data), now: recorded)
        #expect(page.recognized, "not recognized")
        expectRows(page.videos, atLeast: 3)
        #expect(page.continuation?.isEmpty == false, "no continuation")
    }

    @Test func aChannelsPopularVideos() throws {
        let data = try Fixtures.load("channel-popular.json")
        let page = BrowseFeed.parse(json(data), now: recorded)
        #expect(page.recognized, "not recognized")
        expectRows(page.videos, atLeast: 3)
        // Most viewed first: the first row's count is at least the last's, in YouTube's own abbreviations.
        let counts = page.videos.compactMap { $0.views.flatMap(abbreviated) }
        #expect(counts.count == page.videos.count && counts.first.map { $0 >= counts.last! } == true, "views not most-first: \(page.videos.map { $0.views ?? "nil" })")
    }

    @Test func aChannelsOldestVideos() throws {
        let data = try Fixtures.load("channel-oldest.json")
        let page = BrowseFeed.parse(json(data), now: recorded)
        #expect(page.recognized, "not recognized")
        expectRows(page.videos, atLeast: 3)
        let years = 365 * 86_400.0
        #expect(page.videos.first?.timestamp.map { recorded.timeIntervalSince1970 - $0 > 5 * years } == true, "the oldest upload isn't years old")
    }

    @Test func aChannelsStreams() throws {
        let data = try Fixtures.load("channel-live.json")
        let page = BrowseFeed.parse(json(data), now: recorded)
        #expect(page.recognized, "not recognized")
        expectRows(page.videos, atLeast: 2)
        #expect(page.videos.contains { $0.live == true }, "no stream live now")
        #expect(page.videos.filter { $0.live == true }.allSatisfy { $0.views?.hasSuffix(" watching") == true },
                     "a live row without its audience: \(page.videos.filter { $0.live == true }.map { $0.views ?? "nil" })")
        #expect(page.videos.contains { $0.live == nil && ($0.duration ?? 0) > 1000 * 3600 }, "no past broadcast (Lofi Girl's run for years)")
    }

    @Test func aChannelsPlaylists() throws {
        let data = try Fixtures.load("channel-playlists.json")
        let page = PlaylistList.parse(json(data))
        #expect(page.recognized, "not recognized")
        #expect(page.playlists.count >= 3, "\(page.playlists.count) playlists")
        for playlist in page.playlists.prefix(8) {
            #expect(Playlist.validID(playlist.id) && playlist.id.hasPrefix("PL"), "playlist ID \(playlist.id)")
            #expect(!playlist.title.isEmpty, "\(playlist.id) has no title")
            #expect(playlist.count?.contains("video") == true, "\(playlist.id) count \(playlist.count ?? "nil")")
            #expect(isYouTubeImage(playlist.thumbnailURL), "\(playlist.id) has no thumbnail")
            #expect(playlist.owner == nil, "\(playlist.id) names an owner on the channel's own tab")
        }
    }

    @Test func aSearchWithinAChannel() throws {
        let page = SearchResults.parseChannel(json(try Fixtures.load("channel-search.json")), now: recorded)
        #expect(page.recognized, "not recognized")
        expectRows(page.videos, atLeast: 3, channelID: channelID)
        #expect(page.videos.contains { $0.views?.hasSuffix("views") == true }, "no view counts")
        #expect(page.continuation?.isEmpty == false, "no continuation")
    }

    @Test func moreOfASearchWithinAChannel() throws {
        let page = SearchResults.parseChannel(json(try Fixtures.load("channel-search-continuation.json")), now: recorded)
        #expect(page.recognized, "not recognized")
        expectRows(page.videos, atLeast: 3, channelID: channelID)
        #expect(page.continuation?.isEmpty == false, "no continuation")
    }

    /// Asked to search, YouTube might show the channel's videos instead: those aren't results.
    @Test func anotherTabIsNoAnswerToASearch() throws {
        let page = SearchResults.parseChannel(json(try Fixtures.load("channel-videos.json")), now: recorded)
        #expect(!page.recognized && page.videos.isEmpty && page.continuation == nil)
    }

    @Test func aChannelsAboutPanel() throws {
        let data = try Fixtures.load("channel-about.json")
        guard let about = ChannelAbout.parse(json(data)) else { return broke("no about view model") }
        #expect(about.description.count > 20, "description \(about.description.prefix(40))")
        #expect(about.subscribers?.hasSuffix("subscribers") == true, "subscribers \(about.subscribers ?? "nil")")
        #expect(about.videos?.hasSuffix("videos") == true, "videos \(about.videos ?? "nil")")
        #expect(about.views?.hasSuffix("views") == true, "views \(about.views ?? "nil")")
        #expect(about.joined?.hasPrefix("Joined ") == true, "joined \(about.joined ?? "nil")")
        #expect(!about.links.isEmpty, "no links")
        for link in about.links {
            #expect(link.url.scheme == "https" && link.url.host?.contains("youtube.com") == false, "link \(link.url) went through YouTube's redirect")
        }
    }

    // MARK: Player (VISIONOS, no account)

    @Test func aVideosStreams() throws {
        let data = try Fixtures.load("player-visionos.json")
        guard case .video(let video) = InnerTubePlayer.parse(data, videoID: id("playerVideo")) else {
            return broke("not a video: \(InnerTubePlayer.parse(data, videoID: id("playerVideo")))")
        }
        #expect(video.title == id("playerTitle"), "title \(video.title)")
        #expect(video.channelID == id("playerChannel") && video.channel?.isEmpty == false, "channel \(video.channelID ?? "nil")")
        #expect(String(Int(video.duration)) == id("playerDuration"), "duration \(video.duration)")
        #expect(video.formats.contains { $0.isVideoOnly && $0.height ?? 0 >= 720 && $0.indexRange != nil && $0.initRange != nil }, "no indexed 720p video")
        #expect(video.formats.contains { $0.isAudioOnly && $0.ext == "m4a" && $0.indexRange != nil }, "no indexed m4a audio")
        #expect(video.formats.allSatisfy { $0.url.host?.hasSuffix(".googlevideo.com") == true && $0.contentLength ?? 0 > 0 }, "a format without a stream address or length")
        #expect(!video.subtitles.isEmpty && video.originalAutomatic != nil, "captions: \(video.subtitles.count) tracks, original \(video.originalAutomatic?.key ?? "nil")")
        #expect(!video.storyboards.isEmpty, "no storyboards")
        let choice = InnerTubePlayer.choose(from: video.formats, height: 1080, av1: false, lowPower: false, audioLanguage: nil)
        #expect(choice.map { $0.video.isVideoOnly && $0.audio.isAudioOnly } == true, "no stream choice")
        #expect(choice.flatMap { InnerTubePlayer.helperReply(video, choice: $0) } != nil, "no helper reply")
    }

    @Test func aVideosStoryboard() throws {
        let data = try Fixtures.load("player-visionos.json")
        guard let board = InnerTubePlayer.storyboard(inPlayerResponse: data, videoID: id("playerVideo")) else { return broke("no storyboard") }
        #expect(!board.sheets.isEmpty && board.columns > 0 && board.rows > 0 && board.interval > 0, "storyboard \(board.sheets.count) sheets")
        #expect(board.sheets.allSatisfy { $0.url.host == "i.ytimg.com" }, "a sheet off i.ytimg.com")
        #expect(board.tile(at: 60) != nil, "no tile at one minute")
    }

    @Test func aLiveStreamMissesAsLive() throws {
        let data = try Fixtures.load("player-live.json")
        guard case .miss(.live) = InnerTubePlayer.parse(data, videoID: id("liveVideo")) else {
            return broke("a live stream should miss as live: \(InnerTubePlayer.parse(data, videoID: id("liveVideo")))")
        }
    }

    @Test func removingFromWatchLaterIsWhatYouTubeSends() throws {
        let data = try Fixtures.load("search.json")
        // What the app sends to remove from Watch Later is what YouTube's own toggle on a result sends.
        func endpoints(_ value: Any) -> [[String: Any]] {
            if let dictionary = value as? [String: Any] {
                return (dictionary["playlistEditEndpoint"] as? [String: Any]).map { [$0] } ?? dictionary.values.flatMap(endpoints)
            }
            return (value as? [Any])?.flatMap(endpoints) ?? []
        }
        let removals = endpoints(json(data)).filter { (($0["actions"] as? [[String: Any]])?.first?["action"] as? String) == "ACTION_REMOVE_VIDEO_BY_VIDEO_ID" }
        guard let theirs = removals.first, let id = (theirs["actions"] as? [[String: Any]])?.first?["removedVideoId"] as? String else {
            return broke("no Watch Later toggle on a result")
        }
        #expect(NSDictionary(dictionary: theirs).isEqual(to: WatchLaterEdit.payload(videoID: id, saved: false)), "the app's removal differs from YouTube's: \(theirs)")
    }

    @Test func theSolversRelease() throws {
        let data = try Fixtures.load("solver-release.json")
        guard let release = SolverRelease.parse(data) else { return broke("the solver's release has no scripts with digests") }
        // Recorded on the release the app shipped with (0.9.0): GitHub's digests are its scripts' checksums in versions.json.
        #expect(release.lib.sha256 == "e6fe4b2737342acc9d89fa5f92d396327f70e4eb440502559dd10698db4eeb92"
                     && release.core.sha256 == "0d53402acfb7633a0cef0f7721a4c6afcaf535e69b9929b3735cd91d86b4d304", "digests aren't the scripts' SHA-256")
    }

    @Test func aLiveStreamsManifest() throws {
        let data = try Fixtures.load("player-live.json")
        guard let manifest = LivePlayer.manifest(in: data, videoID: id("liveVideo")) else { return broke("a stream that's on has no manifest") }
        guard let reply = LivePlayer.helperReply(answer: data, manifest: manifest, videoID: id("liveVideo"), height: 1080),
              let line = reply.split(separator: 0x0A).first, let stream = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] else {
            return broke("no reply for a stream that's on")
        }
        #expect(reply.split(separator: 0x0A).count == 3 && stream["url"] as? String == manifest.absoluteString, "the reply plays the manifest")
        #expect((stream["title"] as? String)?.isEmpty == false && (stream["channel"] as? String)?.isEmpty == false, "no title or channel")
        #expect(stream["duration"] == nil && stream["requested_formats"] == nil && stream["width"] as? Int == 1920, "a live stream has no length and no separate formats")
        // Not on: nothing to play yet, a recording still being made (the helper's), another video's answer.
        func edited(_ change: (inout [String: Any]) -> Void) -> Data {
            var root = json(data), details = root["videoDetails"] as? [String: Any] ?? [:]
            change(&details); root["videoDetails"] = details
            return (try? JSONSerialization.data(withJSONObject: root)) ?? Data()
        }
        #expect(LivePlayer.manifest(in: edited { $0["isUpcoming"] = true }, videoID: id("liveVideo")) == nil, "an upcoming stream isn't on")
        #expect(LivePlayer.manifest(in: edited { $0["isPostLiveDvr"] = true }, videoID: id("liveVideo")) == nil, "a just-ended stream isn't on")
        #expect(LivePlayer.manifest(in: data, videoID: "aaaaaaaaaaa") == nil, "another video's answer")
        #expect(!LivePlayer.isManifest(URL(string: "https://manifest.googlevideo.com.example.com/x")!) && !LivePlayer.isManifest(URL(string: "http://manifest.googlevideo.com/x")!), "only YouTube's host")
    }

    @Test(.enabled(if: Fixtures.has("player-bot-check.json"))) func aBotCheck() throws {
        let data = try Fixtures.load("player-bot-check.json")
        // YouTube doesn't always ask; when it did, the answer is kept. Its visitor ID is a stand-in, not the recording's.
        guard case .miss(.botCheck(let visitor)) = InnerTubePlayer.parse(data, videoID: id("playerVideo")) else {
            return broke("not read as a bot check: \(InnerTubePlayer.parse(data, videoID: id("playerVideo")))")
        }
        #expect(visitor.map(InnerTubePlayer.isVisitorData) == true, "no visitor ID to retry with")
    }

    @Test(.enabled(if: Fixtures.has("player-post-live.json"))) func aStreamThatJustEnded() throws {
        let data = try Fixtures.load("player-post-live.json")
        let root = json(data), details = root["videoDetails"] as? [String: Any] ?? [:]
        #expect(details["isPostLiveDvr"] as? Bool == true, "the recording isn't post-live")
        guard case .miss(.justEnded) = InnerTubePlayer.parse(data, videoID: details["videoId"] as? String ?? "") else {
            return broke("a just-ended stream should say so: \(InnerTubePlayer.parse(data, videoID: details["videoId"] as? String ?? ""))")
        }
    }
    // MARK: Player (TVHTML5, signed in to a Premium account: NativePremium)

    // Recorded on purpose (`record_fixtures.py --tv-session`), carried over by a plain re-record. Every format is ciphered and carries
    // an `n` challenge; the challenges are made-up stand-ins of the real ones' shape, so the solver itself isn't exercised here.
    @Test func aPremiumAccountsStreams() throws {
        let data = try Fixtures.load("player-tv.json")
        let videoID = (json(data)["videoDetails"] as? [String: Any])?["videoId"] as? String ?? ""
        #expect(isVideoID(videoID), "no video ID")
        #expect(PlayerChallenge.loggedIn(data) == true, "not read as signed in")
        let challenges = PlayerChallenge.challenges(in: data)
        #expect(!challenges.n.isEmpty && !challenges.sig.isEmpty, "challenges: \(challenges.n.count) n, \(challenges.sig.count) signatures")
        // The TV answer has no title or channel name; the visionOS answer's are merged in.
        let other = try! JSONSerialization.data(withJSONObject: ["videoDetails": ["videoId": videoID, "title": "Title", "author": "Channel"]])
        guard let merged = PlayerChallenge.mergingDetails(data, from: other, videoID: videoID) else { return broke("details not merged") }
        // Unsolved, nothing in it is playable, and one challenge left unsolved is a miss too.
        guard case .miss(.protected) = InnerTubePlayer.parse(merged, videoID: videoID) else {
            return broke("read without solving: \(InnerTubePlayer.parse(merged, videoID: videoID))")
        }
        let solutions = PlayerChallenge.Solutions(n: Dictionary(uniqueKeysWithValues: challenges.n.map { ($0, "solvedN" + $0.suffix(4)) }),
                                                  sig: Dictionary(uniqueKeysWithValues: challenges.sig.map { ($0, "solvedS" + $0.suffix(6)) }))
        var partial = solutions
        partial.n.removeValue(forKey: challenges.n.first ?? "")
        guard case .miss(.protected) = InnerTubePlayer.parse(merged, videoID: videoID, solutions: partial) else { return broke("read with an n unsolved") }
        guard case .video(let video) = InnerTubePlayer.parse(merged, videoID: videoID, solutions: solutions) else {
            return broke("not a video: \(InnerTubePlayer.parse(merged, videoID: videoID, solutions: solutions))")
        }
        #expect(video.title == "Title" && video.channel == "Channel", "details \(video.title) \(video.channel ?? "nil")")
        #expect(video.formats.contains { $0.itag == 721 && $0.isVideoOnly && $0.formatNote.contains("Premium") }, "no 721 1080p Premium")
        #expect(video.formats.contains { $0.itag == 141 && $0.isAudioOnly }, "no 141")
        for format in video.formats {
            let query = URLComponents(url: format.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let n = query.first { $0.name == "n" }?.value ?? ""
            #expect(n.hasPrefix("solvedN") && query.contains { $0.name == "sig" && $0.value?.hasPrefix("solvedS") == true }
                         && query.contains { $0.name == "c" && $0.value == PlayerClient.tvSamsung.name }, "\(format.itag): n or signature not applied")
        }
        // 721 is AV1 here: a Mac that decodes it in hardware gets it, one that doesn't the H.264 1080p.
        let choice = InnerTubePlayer.choose(from: video.formats, height: 1080, av1: true, lowPower: false, audioLanguage: nil)
        #expect(choice?.video.itag == 721 && choice?.audio.itag == 141, "picked \(choice?.video.itag ?? 0) + \(choice?.audio.itag ?? 0), not 721 + 141")
        let h264 = InnerTubePlayer.choose(from: video.formats, height: 1080, av1: false, lowPower: false, audioLanguage: nil)
        #expect(h264?.video.vcodec.hasPrefix("avc1") == true && h264?.audio.itag == 141, "without AV1: \(h264?.video.itag ?? 0) + \(h264?.audio.itag ?? 0)")
        #expect(choice.flatMap { InnerTubePlayer.helperReply(video, choice: $0) } != nil, "no helper reply")
    }
    // MARK: SABR-only answers (the chain moves to the next client)

    // The recorded visionOS answer lists a SABR URL next to its plain ones: not SABR-only, and it plays (above).
    @Test func aSABRAddressBesidePlainOnesIsIgnored() throws {
        let data = try Fixtures.load("player-visionos.json")
        #expect((json(data)["streamingData"] as? [String: Any])?["serverAbrStreamingUrl"] != nil, "the recording has no SABR URL to ignore")
        #expect(SABR.isSABROnly(playerResponse: data) == false, "read as SABR-only")
    }

    // Both recorded answers with their URLs and ciphers taken out, as YouTube answers a client it has moved to SABR (the web
    // client's answer looked like this when probed, 2026-11-15): a clean `sabr` miss, solutions or not.
    @Test(arguments: ["player-visionos.json", "player-tv.json"]) func answersWithOnlySABRMiss(_ fixture: String) throws {
        let data = try Fixtures.load(fixture)
        var root = json(data), streaming = root["streamingData"] as? [String: Any] ?? [:]
        let formats = (streaming["adaptiveFormats"] as? [[String: Any]] ?? []).map { format -> [String: Any] in
            var copy = format
            copy["url"] = nil; copy["signatureCipher"] = nil; copy["cipher"] = nil
            return copy
        }
        #expect(!formats.isEmpty, "no formats to strip")
        streaming["adaptiveFormats"] = formats
        streaming["serverAbrStreamingUrl"] = "https://rr1---sn-test.googlevideo.com/videoplayback?sabr=1"
        root["streamingData"] = streaming
        let videoID = (root["videoDetails"] as? [String: Any])?["videoId"] as? String ?? ""
        if (root["videoDetails"] as? [String: Any])?["title"] == nil {
            root["videoDetails"] = (root["videoDetails"] as? [String: Any] ?? [:]).merging(["title": "Title"]) { old, _ in old }
        }
        let sabr = try! JSONSerialization.data(withJSONObject: root)
        #expect(SABR.isSABROnly(playerResponse: sabr) == true, "not read as SABR-only")
        let challenges = PlayerChallenge.challenges(in: sabr)
        #expect(challenges.n.isEmpty && challenges.sig.isEmpty, "challenges in a SABR-only answer: nothing to solve")
        for solutions in [nil, PlayerChallenge.Solutions(n: ["a": "b"], sig: ["c": "d"])] {
            guard case .miss(.sabr) = InnerTubePlayer.parse(sabr, videoID: videoID, solutions: solutions) else {
                return broke("not a sabr miss: \(InnerTubePlayer.parse(sabr, videoID: videoID, solutions: solutions))")
            }
        }
    }

    @Test func captions() throws {
        let data = try Fixtures.load("captions.vtt")
        let cues = WebVTT.parse(String(decoding: data, as: UTF8.self))
        #expect(cues.count >= 10, "\(cues.count) cues")
        #expect(zip(cues, cues.dropFirst()).allSatisfy { $0.start <= $1.start } && cues.allSatisfy { $0.end > $0.start }, "cues out of order")
        #expect(cues.allSatisfy { !$0.text.isEmpty && !$0.text.contains("<") }, "a cue with tags or no text")
        #expect(WebVTT.active(in: cues, at: cues[min(5, max(cues.count - 1, 0))].start + 0.01) != nil, "no active cue")
    }

    // MARK: Search (WEB, no account)

    @Test func searchResults() throws {
        let data = try Fixtures.load("search.json")
        let page = SearchResults.parse(json(data), now: recorded)
        #expect(page.recognized, "not recognized")
        expectRows(page.videos, atLeast: 3)
        #expect(page.videos.contains { $0.channelID == channelID && $0.channelTitle == id("channelTitle") }, "no video from \(id("channelTitle"))")
        #expect(page.videos.contains { $0.views?.hasSuffix("views") == true }, "no view counts")
        #expect(page.continuation?.isEmpty == false, "no continuation")
    }

    @Test func aChannelAmongTheResults() throws {
        let data = try Fixtures.load("search-extras.json")
        let extras = SearchExtras.parse(json(data))
        guard let channel = extras.channels.first(where: { $0.channel.id == channelID }) else { return broke("\(id("channelTitle")) isn't among the channels") }
        #expect(channel.channel.title == id("channelTitle"), "title \(channel.channel.title)")
        #expect(channel.handle?.lowercased() == id("channelHandle").lowercased(), "handle \(channel.handle ?? "nil")")
        #expect(channel.subscribers?.contains("subscribers") == true, "subscribers \(channel.subscribers ?? "nil")")
        #expect(isYouTubeImage(channel.channel.avatarURL), "avatar \(channel.channel.avatarURL?.absoluteString ?? "nil")")
    }

    @Test func playlistsAmongTheResults() throws {
        let data = try Fixtures.load("search-playlists.json")
        let extras = SearchExtras.parse(json(data))
        #expect(!extras.playlists.isEmpty, "no playlists")
        for playlist in extras.playlists.prefix(6) {
            #expect(Playlist.validID(playlist.id) && !playlist.id.hasPrefix("RD"), "playlist ID \(playlist.id)")
            #expect(!playlist.title.isEmpty && playlist.owner?.isEmpty == false, "\(playlist.id) title or owner missing")
        }
    }

    @Test func moreSearchResults() throws {
        let data = try Fixtures.load("search-continuation.json")
        let page = SearchResults.parse(json(data), now: recorded)
        #expect(page.recognized, "not recognized")
        expectRows(page.videos, atLeast: 3)
    }

    @Test func searchSuggestions() throws {
        let data = try Fixtures.load("suggestions.txt")
        let suggestions = SearchSuggestions.parse(String(decoding: data, as: UTF8.self), query: id("suggestQuery"))
        #expect(suggestions.count >= 3, "\(suggestions.count) suggestions")
        #expect(suggestions.allSatisfy { $0.lowercased().contains(id("suggestQuery").lowercased().prefix(4)) }, "unrelated suggestions \(suggestions)")
    }

    // MARK: Watch page (WEB next, no account)

    @Test func relatedVideos() throws {
        let data = try Fixtures.load("next.json")
        let related = RelatedVideos.parse(json(data), excluding: nextVideo, now: recorded)
        #expect(related.count >= 3, "\(related.count) suggestions")
        #expect(!related.contains { $0.video.id == nextVideo }, "suggests the video itself")
        expectRows(related.map(\.video), atLeast: 3)
        #expect(related.allSatisfy { !$0.video.channelTitle.isEmpty }, "a suggestion without its channel")
        #expect(related.contains { !$0.facts.isEmpty }, "no facts line")
    }

    @Test func relatedVideosChannels() throws {
        let data = try Fixtures.load("next.json")
        // Each suggestion's channel: its ID, name and avatar (the channel link and avatar beside it).
        let related = RelatedVideos.parse(json(data), excluding: nextVideo, now: recorded).map(\.video)
        let identified = related.filter { Channel.isValidID($0.channelID) && !$0.channelTitle.isEmpty }
        #expect(identified.count >= related.count - 2 && identified.count >= 3, "\(identified.count) of \(related.count) suggestions name their channel")
        #expect(identified.contains { $0.avatarURL != nil }, "no channel avatars")
    }

    @Test func theVideosChannelPicture() throws {
        let data = try Fixtures.load("next.json")
        #expect(isYouTubeImage(RelatedVideos.ownerAvatar(inWatchNext: json(data))), "no owner avatar")
    }

    @Test func chaptersAndHeat() throws {
        let data = try Fixtures.load("next.json")
        let marks = WatchMarks.parse(inWatchNext: json(data))
        #expect(marks.chapters.count >= 3 && marks.chapters.first?.start == 0, "chapters \(marks.chapters.map(\.start))")
        #expect(zip(marks.chapters, marks.chapters.dropFirst()).allSatisfy { $0.start < $1.start }, "chapters out of order")
        #expect(!marks.heat.isEmpty && marks.heat.allSatisfy { $0.value >= 0 && $0.value <= 1 && $0.end > $0.start }, "heat \(marks.heat.count) segments")
        #expect(marks.channelTitle == id("channelTitle"), "channel \(marks.channelTitle ?? "nil")")
    }

    @Test func whereCommentsStart() throws {
        let data = try Fixtures.load("next.json")
        guard case .token(let token) = Comments.opening(inWatchNext: json(data)) else { return broke("no comments token") }
        #expect(!token.isEmpty, "empty token")
    }

    @Test func aLiveStreamHasNoComments() throws {
        let data = try Fixtures.load("next-live.json")
        let opening = Comments.opening(inWatchNext: json(data))
        #expect(opening != .turnedOff, "a live stream's comments read as turned off")
        if case .token = opening { broke("a live stream offers a comments token") }
    }

    @Test func comments() throws {
        let data = try Fixtures.load("comments.json")
        let page = Comments.page(json(data))
        #expect(page.recognized, "not recognized")
        #expect(page.comments.count >= 3, "\(page.comments.count) comments")
        #expect(page.count?.isEmpty == false, "no total")
        #expect(page.next?.isEmpty == false, "no next page")
        // Top and Newest, in YouTube's words, with the first page in the first order.
        #expect(page.sorts.count >= 2 && page.sorts.first?.selected == true && page.sorts.filter(\.selected).count == 1, "sorts \(page.sorts.map { "\($0.title) \($0.selected)" })")
        #expect(Set(page.sorts.map(\.token)).count == page.sorts.count && !page.sorts.contains { $0.token == page.next }, "sort tokens repeat")
        // The creator hearts top comments here, and a heart is rare: most comments aren't.
        #expect(page.comments.contains(where: \.hearted) && page.comments.contains { !$0.hearted }, "hearts \(page.comments.map(\.hearted))")
        // Every thread kept in the fixture has replies; each comment whose thread is there carries its own continuation.
        #expect(page.comments.contains { $0.repliesToken != nil }, "no replies continuation")
        #expect(page.comments.allSatisfy { $0.repliesToken == nil || $0.repliesLabel != nil }, "a replies continuation on a comment with no replies")
        #expect(Set(page.comments.compactMap(\.repliesToken)).count == page.comments.compactMap(\.repliesToken).count, "replies continuations repeat")
        for comment in page.comments {
            #expect(!comment.id.isEmpty && !comment.author.isEmpty && !comment.text.isEmpty, "comment \(comment.id) incomplete")
            #expect(comment.age.hasSuffix("ago") || comment.age.contains("(edited)"), "comment \(comment.id) age \(comment.age)")
        }
    }

    @Test func moreComments() throws {
        let data = try Fixtures.load("comments-continuation.json")
        let page = Comments.page(json(data))
        #expect(page.recognized && page.comments.count >= 3, "\(page.comments.count) comments, recognized \(page.recognized)")
        #expect(page.sorts.isEmpty, "a later page offers sorts")
    }

    @Test func repliesToAComment() throws {
        let data = try Fixtures.load("comments-replies.json")
        let page = Comments.page(json(data), replies: true)
        #expect(page.recognized && page.comments.count >= 3, "\(page.comments.count) replies, recognized \(page.recognized)")
        #expect(page.next?.isEmpty == false, "no Show more replies")
        for reply in page.comments {
            #expect(!reply.author.isEmpty && !reply.text.isEmpty && reply.repliesToken == nil, "reply \(reply.id) incomplete or threaded")
            #expect(reply.age.hasSuffix("ago") || reply.age.contains("(edited)"), "reply \(reply.id) age \(reply.age)")
        }
        // Read as a section page, a thread's replies aren't top-level comments.
        #expect(Comments.page(json(data)).comments.isEmpty, "replies read as comments")
    }

    // MARK: Playlist page (WEB browse VL…, no account) and RSS

    @Test func aPlaylistsVideos() throws {
        let data = try Fixtures.load("playlist.json")
        let page = AccountList.parse(json(data), now: recorded)
        #expect(page.recognized, "not recognized")
        expectRows(page.videos, atLeast: 3, channelID: channelID, dated: false)
        #expect(page.videos.allSatisfy { $0.channelTitle == id("channelTitle") }, "rows from other channels: \(Set(page.videos.map(\.channelTitle)))")
    }

    @Test func aPlaylistsDetails() throws {
        let data = try Fixtures.load("playlist.json")
        let details = PlaylistDetails.parse(json(data))
        #expect(details?.title.isEmpty == false, "no title")
        #expect(details?.owner == id("channelTitle"), "owner \(details?.owner ?? "nil")")
        #expect((PlaylistTotals.videoCount(details?.count) ?? 0) >= 3, "count \(details?.count ?? "nil")")
    }

    /// The request tokens TubeCore builds, for the recorder.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FEATHERTUBE_FIXTURE_TOKENS"] != nil)) func writesTheRecordersTokens() throws {
        let environment = ProcessInfo.processInfo.environment
        let file = try #require(environment["FEATHERTUBE_FIXTURE_TOKENS"]), channel = try #require(environment["FEATHERTUBE_FIXTURE_CHANNEL"])
        let tokens: [String: String] = [
            "about": ChannelAbout.continuation(channelID: channel),
            "popular": ChannelSort.continuation(channelID: channel, sort: .popular),
            "oldest": ChannelSort.continuation(channelID: channel, sort: .oldest),
            "searchParams": SearchFilter().params,
            "todayParams": SearchFilter(uploaded: .today).params,
        ]
        try JSONSerialization.data(withJSONObject: tokens).write(to: URL(filePath: file))
    }
}
