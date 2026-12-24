import Foundation
import TubeCore

// How much work the parsers and the state code do, offline, on fixtures generated here. What's judged is instructions retired, not
// time: a busy, warm or different Mac runs the same instructions, so the budgets can be tight and still never fail by chance, once
// Swift's hashing is the same in every process too (SWIFT_DETERMINISTIC_HASHING, which scripts/yt sets). The time each
// takes is printed beside them, to know what matters.
//   scripts/yt bench core           against docs/performance/budgets.json; exit 1 when one is over, or so far under that something's missing
//   scripts/yt bench core --write   what this measures, with room, becomes the budget
//   scripts/yt bench start          something else: how AVPlayer's settings change a start (StartBench)

if CommandLine.arguments.dropFirst().first == "start" {
    try await StartBench.run(Array(CommandLine.arguments.dropFirst(2)))
    exit(0)
}
/// `precondition` that says what's wrong in a release build too.
@MainActor func require(_ condition: Bool, _ message: @autoclosure () -> String) { if !condition { print("FAILED: " + message()); exit(1) } }
require(ProcessInfo.processInfo.environment["SWIFT_DETERMINISTIC_HASHING"] != nil, "run it through scripts/yt bench: without the same hashing each time it measures something else")

@MainActor func cpuMicroseconds() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1000 }
@MainActor func instructions() -> Double {
    var usage = rusage_info_v4()
    let answer = withUnsafeMutablePointer(to: &usage) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
    }
    require(answer == 0 && usage.ri_instructions > 0, "This Mac doesn't count instructions")
    return Double(usage.ri_instructions)
}

struct Cost { var kiloinstructions: Double, microseconds: Double }
var results: [String: Cost] = [:]
/// Medians of repeated runs (at least `minimum`, then up to 0.15 s of CPU): one slow outlier can't move them. `right` says whether
/// what came out is what should: a parser that finds nothing is also very quick.
@MainActor func measure<T>(_ name: String, minimum: Int = 9, _ body: () -> T, right: (T) -> Bool) {
    var work: [Double] = [], times: [Double] = [], spent = 0.0
    // What the first run sets up isn't the cost of the next thousand.
    guard right(body()) else { print("\(name) gave a wrong result, so its cost says nothing"); exit(1) }
    repeat {
        let before = instructions(), began = cpuMicroseconds()
        withExtendedLifetime(body()) {}
        let took = cpuMicroseconds() - began
        work.append(instructions() - before); times.append(took); spent += took
    } while times.count < minimum || (spent < 150_000 && times.count < 2_000)
    results[name] = Cost(kiloinstructions: work.sorted()[work.count / 2] / 1000, microseconds: times.sorted()[times.count / 2])
}

let now = Date(timeIntervalSince1970: 1_800_000_000)
@MainActor func videoID(_ index: Int) -> String { "v" + String(format: "%010d", index) }
@MainActor func channelID(_ index: Int) -> String { "UC" + String(format: "%022d", index % 40) }
@MainActor func video(_ index: Int, age: Double = 3600, before end: Date = now) -> FeedVideo {
    FeedVideo(id: videoID(index), title: "A fairly ordinary video title, number \(index)", channelID: channelID(index), channelTitle: "Channel \(index % 40)",
              duration: 600 + Double(index % 1200), timestamp: end.timeIntervalSince1970 - age * Double(index),
              avatarURL: URL(string: "https://yt3.ggpht.com/avatar\(index % 40)"), thumbnailURL: URL(string: "https://i.ytimg.com/vi/\(videoID(index))/hq720.jpg"))
}

if CommandLine.arguments.dropFirst().first == "feel" {
    try await FeelBench.run(CommandLine.arguments)
    exit(0)
}

// MARK: ⌘K palette

// Per keystroke the palette ranks everything loaded: 5,000 videos by title and channel. Preparing them happens once, when it
// opens. Both have to stay far below a 16 ms frame. "Typical" is a few queries that match some or none; "broad" is one letter,
// which matches every title and sorts them all.
let paletteVideos = (0..<5_000).map { video($0) }
let paletteWords = ["restoration", "hammer", "lathe", "review", "build", "garden", "tutorial", "live", "part", "swift"]
@MainActor func paletteCandidates() -> [PaletteCandidate] {
    paletteVideos.enumerated().map { index, video in
        PaletteCandidate(fields: [.init("\(paletteWords[index % 10]) \(video.title) \(paletteWords[(index / 10) % 10])", scattered: false),
                                  .init(video.channelTitle, adjust: -20, scattered: false)], recency: index < 50 ? index : nil)
    }
}
measure("palette_prepare_5000", minimum: 5) { paletteCandidates().count } right: { $0 == 5_000 }
let paletteIndex = paletteCandidates()
let paletteQueries = ["ham", "hammer rest", "channel 3", "number 4999", "zzqx"].map { PaletteMatch.Query($0) }
measure("palette_rank_5000_typical") { paletteQueries.map { PaletteRanking.rank($0, paletteIndex, limit: 30).count } } right: { $0.prefix(3) == [30, 30, 30] && $0[3] > 0 && $0[4] == 0 }
let broadQuery = PaletteMatch.Query("e")
measure("palette_rank_5000_broad") { PaletteRanking.rank(broadQuery, paletteIndex, limit: 30).count } right: { $0 == 30 }

// MARK: Browse and search responses, shaped and padded like the real ones (about 8 KB per item).

@MainActor func lockup(_ index: Int) -> [String: Any] {
    let padding = String(repeating: "x", count: 2_000)
    return ["richItemRenderer": ["trackingParams": padding, "content": ["lockupViewModel": [
        "contentId": videoID(index), "contentType": "LOCKUP_CONTENT_TYPE_VIDEO",
        "contentImage": ["thumbnailViewModel": [
            "image": ["sources": [["url": "https://i.ytimg.com/vi/\(videoID(index))/hqdefault.jpg", "width": 336, "height": 188],
                                  ["url": "https://i.ytimg.com/vi/\(videoID(index))/hq720.jpg", "width": 720, "height": 404]]],
            "overlays": [["thumbnailBottomOverlayViewModel": ["badges": [["thumbnailBadgeViewModel": ["text": "12:34", "badgeStyle": "BADGE_DEFAULT"]]]]]]]],
        "rendererContext": ["loggingContext": ["visualElement": padding], "commandContext": ["onTap": ["innertubeCommand": [
            "clickTrackingParams": padding, "commandMetadata": ["webCommandMetadata": ["url": "/watch?v=\(videoID(index))", "webPageType": "WEB_PAGE_TYPE_WATCH"]], "watchEndpoint": ["videoId": videoID(index)]]]]],
        "metadata": ["lockupMetadataViewModel": [
            "title": ["content": "A fairly ordinary video title, number \(index)"],
            "image": ["decoratedAvatarViewModel": ["avatar": ["avatarViewModel": ["image": ["sources": [["url": "https://yt3.ggpht.com/a\(index)", "width": 68, "height": 68]]]]],
                                                   "rendererContext": ["commandContext": ["onTap": ["innertubeCommand": ["browseEndpoint": ["browseId": channelID(index)]]]]]]],
            "metadata": ["contentMetadataViewModel": ["metadataRows": [["metadataParts": [["text": ["content": "Channel \(index % 40)"]], ["text": ["content": "1.2M views"]], ["text": ["content": "\(index % 23 + 1) hours ago"]]]]]]],
            "menuButton": ["buttonViewModel": ["onTap": ["innertubeCommand": ["clickTrackingParams": padding]]]]]]]]]]
}
@MainActor func videoRenderer(_ index: Int) -> [String: Any] {
    ["itemSectionRenderer": ["contents": [["videoRenderer": [
        "videoId": videoID(index), "title": ["runs": [["text": "A fairly ordinary video title, number \(index)"]]], "lengthText": ["simpleText": "12:34"],
        "ownerText": ["runs": [["text": "Channel", "navigationEndpoint": ["browseEndpoint": ["browseId": channelID(index)]]]]], "publishedTimeText": ["simpleText": "3 days ago"],
        "thumbnail": ["thumbnails": [["url": "https://i.ytimg.com/vi/\(videoID(index))/hq720.jpg", "width": 720]]], "trackingParams": String(repeating: "x", count: 4_000)]]]]]
}
let browseResponse: [String: Any] = ["contents": ["twoColumnBrowseResultsRenderer": ["tabs": [["tabRenderer": ["content": ["richGridRenderer": ["contents": (0..<100).map(lockup) as [Any] + [["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": "next"]]]]]]]]]]]]]
let browseData = try! JSONSerialization.data(withJSONObject: browseResponse)
let searchResponse: [String: Any] = ["contents": ["twoColumnSearchResultsRenderer": ["primaryContents": ["sectionListRenderer": ["contents": (0..<50).map(videoRenderer)]]]]]
let commentResponse: [String: Any] = ["frameworkUpdates": ["entityBatchUpdate": ["mutations": (0..<40).map { index in
    ["payload": ["commentEntityPayload": ["properties": ["commentId": "c\(index)", "content": ["content": String(repeating: "A comment. ", count: 20)], "publishedTime": "2 days ago"], "author": ["displayName": "@someone"], "toolbar": ["likeCountNotliked": "12", "replyCount": "3"]]]]
}]]]

measure("browse_json_decode") { try! JSONSerialization.jsonObject(with: browseData) } right: { ($0 as? [String: Any])?["contents"] != nil }
let decodedBrowse = try! JSONSerialization.jsonObject(with: browseData) as! [String: Any]
measure("browse_parse") { BrowseFeed.parse(decodedBrowse, now: now) } right: { $0.videos.count == 100 && $0.continuation == "next" }
measure("search_parse") { SearchResults.parse(searchResponse, now: now).videos.count } right: { $0 == 50 }
measure("comments_parse") { Comments.page(commentResponse).comments.count } right: { $0 == 40 }

// MARK: Fragment indexes and playlists

@MainActor func integer(_ value: UInt64, _ count: Int) -> Data { Data((0..<count).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }) }
@MainActor func box(_ kind: String, _ payload: Data) -> Data { integer(UInt64(payload.count + 8), 4) + Data(kind.utf8) + payload }
@MainActor func indexFile(segments: Int, bytes: UInt64) -> Data {
    var sidx = integer(0, 4) + integer(1, 4) + integer(1000, 4) + integer(0, 4) + integer(0, 4) + integer(0, 2) + integer(UInt64(segments), 2)
    for _ in 0..<segments { sidx += integer(bytes, 4) + integer(5000, 4) + integer(0x90000000, 4) }
    return box("ftyp", Data("dash".utf8) + integer(0, 4)) + box("moov", box("mvex", Data()) + box("mvhd", Data(count: 800))) + box("sidx", sidx)
}
let fragmentFile = indexFile(segments: 1000, bytes: 1_000_000)
measure("fragment_index_parse") { try! FragmentIndex.parse(fragmentFile).segments.count } right: { $0 == 1000 }
let high = try! FragmentIndex.parse(fragmentFile), low = try! FragmentIndex.parse(indexFile(segments: 1000, bytes: 200_000)), sound = try! FragmentIndex.parse(indexFile(segments: 1000, bytes: 80_000))
let media = URL(string: "https://rr1.googlevideo.com/videoplayback?expire=1800000000&sig=abcdef")!
measure("indexed_playlists") {
    try! IndexedPlaylists(variants: [.init(index: high, url: media, width: 1920, height: 1080, codec: "avc1.640028", frameRate: 30),
                                     .init(index: low, url: media, width: 640, height: 360, codec: "avc1.64001e", frameRate: 30)],
                          audioIndex: sound, audioURL: media, audioCodec: "mp4a.40.2").videos
} right: { $0.count == 2 && $0.allSatisfy { String(decoding: $0, as: UTF8.self).components(separatedBy: "#EXTINF").count == 1001 } }

// MARK: Captions: an hour of auto-captions, inline timing tags and all.

let captionSource: String = {
    var text = "WEBVTT\nKind: captions\nLanguage: en\n\n"
    func time(_ seconds: Double) -> String { String(format: "%02d:%02d:%06.3f", Int(seconds) / 3600, Int(seconds) / 60 % 60, seconds.truncatingRemainder(dividingBy: 60)) }
    for index in 0..<1800 {
        let start = Double(index) * 2
        text += "\(time(start)) --> \(time(start + 2)) align:start position:0%\nso<\(time(start + 0.2))><c> this</c><\(time(start + 0.5))><c> is</c><\(time(start + 0.9))><c> a&amp;b</c>\n\n"
        text += "\(time(start + 2)) --> \(time(start + 2.01)) align:start position:0%\nso this is a&amp;b\n\n"
    }
    return text
}()
measure("webvtt_parse") { WebVTT.parse(captionSource) } right: { $0.count == 1800 }
let cues = WebVTT.parse(captionSource)
measure("webvtt_active_1000_lookups") { (0..<1000).count { WebVTT.active(in: cues, at: Double($0) * 3.3) != nil } } right: { $0 > 900 }

// MARK: Page configuration, cookies

let homepage = String(repeating: "<div class=\"page\">some markup that isn't configuration</div>\n", count: 16_000)
    + "ytcfg.set({\"LOGGED_IN\":true,\"INNERTUBE_CONTEXT\":{\"client\":{\"clientVersion\":\"2.2026\",\"padding\":\"" + String(repeating: "x", count: 50_000) + "\"}}});"
measure("page_json_1mb", minimum: 5) { PageJSON.objects(in: homepage, after: "ytcfg.set(").count } right: { $0 == 1 }

// MARK: Feed state

let followed = Set((0..<40).map(channelID))
let existing = (0..<300).map { video($0, age: 3000) }, fresh = (250..<350).map { video($0, age: 1000) }
measure("feed_merge") { FeedMerge.merge(fresh, into: existing, followed: followed, now: now).count } right: { $0 == min(350, FeedMerge.limit) }
measure("feed_sections") { FeedSections.group(existing, now: now) } right: { $0.count > 3 && $0.reduce(0) { $0 + $1.videos.count } == 300 }
measure("channel_stacks") { ChannelStacks.collapse(existing) } right: { $0.videos.count == 40 && $0.hidden.values.map(\.count).reduce(0, +) == 260 }

let history = (0..<2000).map { WatchRecord(video: video($0), seconds: 100, completed: false, updatedAt: now.addingTimeInterval(-Double($0))) }
var playback = PlaybackState(queue: Array(existing.prefix(100)), history: history)
let encoded = try! JSONEncoder().encode(playback)
measure("playback_encode_2000") { try! JSONEncoder().encode(playback).count } right: { $0 == encoded.count }
measure("playback_decode_2000") { try! JSONDecoder().decode(PlaybackState.self, from: encoded) } right: { $0.history.count == 2000 && $0.queue.count == 100 }
measure("record_watch_2000") {
    playback.recordWatch(history[1000].video, seconds: 200, at: now)
    return playback.history
} right: { $0.count == 2000 && $0.first?.id == history[1000].id && $0.first?.seconds == 200 }

// MARK: What's saved. Off the main thread, so what counts is the work; the time beside it is this thread's alone.

let saved = URL.temporaryDirectory.appending(path: "bench-\(ProcessInfo.processInfo.processIdentifier)")
let longHistory = (0..<50_000).map { WatchRecord(video: video($0), seconds: 100, completed: $0 % 3 == 0, updatedAt: now.addingTimeInterval(-Double($0))) }
let historyFile = saved.appending(path: "history.sqlite")
let store = HistoryStore(only: historyFile)
try! store.replace(with: .init(playback: PlaybackState(history: longHistory)), merged: false, keepingOldIn: saved.appending(path: "before"))
store.flush(); _ = store.load()
// A launch waits for this one: everything ever watched, read and indexed.
measure("history_open_50000", minimum: 5) {
    HistoryStore(only: historyFile).load().contents.playback.history.count
} right: { $0 == 50_000 }
// Every few minutes of watching, whatever is in the file already.
var reached = 100.0
measure("progress_save_50000") {
    reached += 1
    store.save(.watched(WatchRecord(video: longHistory[0].video, seconds: reached, completed: false, updatedAt: now)))
    return store.load().condition   // waits for the write
} right: { $0 == .init() }
require(HistoryStore(only: historyFile).load().contents.playback.history.first { $0.id == longHistory[0].id }?.seconds == reached, "The place reached isn't in the file")
var feeds = FeedCache.Contents()
feeds.channels = (0..<200).map { Channel(id: "UC" + String(format: "%022d", $0), title: "Channel \($0)") }
feeds.pages["latest"] = .init(videos: existing, read: now)
for page in ["home", "watchLater", "history"] { feeds.pages[page] = .init(videos: Array(existing.prefix(100)), read: now) }
for page in 0..<16 { feeds.pages[channelID(page)] = .init(videos: Array(existing.prefix(30)), read: now) }
let feedsFile = saved.appending(path: "feeds.sqlite")
do { let cache = FeedCache(url: feedsFile); cache.save(feeds); cache.flush() }
// The other thing a launch waits for: every page as it was left.
measure("feeds_open") {
    FeedCache(url: feedsFile).load().pages.count
} right: { $0 == 20 }
try? FileManager.default.removeItem(at: saved)

// MARK: Scrolling. The app's grid, every frame of it: what a scrolled feed costs the app itself.

ScrollBench.measureAll(existing)

// MARK: The verdict

let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../docs/performance/budgets.json").standardizedFileURL
if CommandLine.arguments.contains("--write") {
    // A tenth more: enough for the system's own libraries to change a little, not for a regression to hide in.
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try! (encoder.encode(results.mapValues { Int(($0.kiloinstructions * 1.1).rounded(.up)) }) + Data("\n".utf8)).write(to: file)
}
let budgets = (try? JSONDecoder().decode([String: Int].self, from: Data(contentsOf: file))) ?? [:]
func column(_ text: String, _ width: Int) -> String { String(repeating: " ", count: max(0, width - text.count)) + text }
var over: [String] = budgets.keys.filter { results[$0] == nil }.sorted()
// Budgets are a tenth above what was measured. More than a quarter below that is a gain to keep with --write, or work that has gone missing.
let floor = 0.75 / 1.1
print("                                  k instr      budget        time")
for (name, cost) in results.sorted(by: { $0.key < $1.key }) {
    let budget = budgets[name], fits = budget.map { cost.kiloinstructions <= Double($0) } ?? false
    let under = budget.map { cost.kiloinstructions < Double($0) * floor } ?? false
    if !fits || under { over.append(name) }
    print(name + column(String(Int(cost.kiloinstructions.rounded())), 41 - name.count) + column(budget.map(String.init) ?? "none", 12)
          + column(String(Int(cost.microseconds.rounded())) + " us", 12) + (under ? "  FAR UNDER" : fits ? "" : "  OVER"))
}
print(over.isEmpty ? "\(results.count) benchmarks within budget" : "Over budget, far under it or missing: \(over.joined(separator: ", "))")
exit(over.isEmpty ? 0 : 1)
