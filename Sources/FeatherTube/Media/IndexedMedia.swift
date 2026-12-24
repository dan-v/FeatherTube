import AVFoundation
import TubeCore

enum IndexedMedia {
    @MainActor private static var indexes: IndexStore { .shared }
    // Internal injection for deterministic loopback integration tests. Product calls require HTTPS.
    @MainActor static var allowLocalFixtures = false
    /// `--measure-inline-motion`: each lower rung's playlist as the player asks for it (its name, when it was asked, whether it was read).
    @MainActor static var lazyPlaylistObserver: (@MainActor @Sendable (String, Date, Bool) -> Void)?
    /// What media may be fetched from. The one rule, here and for the formats a stream offers.
    @MainActor static func permitted(_ url: URL) -> Bool { url.scheme == "https" || allowLocalFixtures && url.scheme == "http" && url.host == "127.0.0.1" }
    @MainActor static func prepare(video: MediaFormat, audio: MediaFormat, stream: Stream, adaptive: Bool = true, patience: TimeInterval = startLimit) async throws -> PreparedMedia {
        guard let width = stream.width, let height = stream.height,
              let videoCodec = video.vcodec, let audioCodec = audio.acodec,
              permitted(video.url), permitted(audio.url) else { throw FragmentIndex.Failure.unsupported }
        guard adaptive, let plan = ladderPlan(top: video, audio: audio, width: width, height: height, codec: videoCodec, stream: stream) else {
            let (picture, sound) = try await both({ indexes.cached(video.url) }, { try await indexes.index(for: video.url, within: patience, duration: stream.duration) }, audio: audio.url, stream.duration, patience)
            let only = IndexedPlaylists.Variant(index: picture, url: video.url, width: width, height: height, codec: videoCodec, frameRate: stream.fps)
            let served = try ManifestServer.serve(IndexedPlaylists(variants: [only], audioIndex: sound, audioURL: audio.url, audioCodec: audioCodec).resources)
            return PreparedMedia(item: AVPlayerItem(url: served.url), resources: served, path: "native_indexed_hls")
        }
        let ((start, first), sound) = try await both({ inHand(plan) }, { try await opening(plan, within: patience, duration: stream.duration) }, audio: audio.url, stream.duration, patience)
        let manifest = try AdaptiveManifest(rungs: plan.rungs, start: start, startIndex: first, audioIndex: sound, audioURL: audio.url, audioCodec: audioCodec)
        var lazy: [String: ManifestServer.Lazy] = [:]
        for (offset, rung) in plan.rungs.enumerated() where offset != start {
            let name = AdaptiveManifest.playlistName(offset), url = rung.url, duration = stream.duration
            // The picture plays on while this waits, so a slow one joins late. One that can't be read is left out.
            lazy[name] = {
                let asked = Date()
                let playlist = (try? await indexes.persistentIndex(for: url, within: readLimit, duration: duration)).flatMap { try? manifest.playlist(rung: offset, index: $0) }
                await lazyPlaylistObserver?(name, asked, playlist != nil)
                return playlist
            }
        }
        let served = try ManifestServer.serve(["master.m3u8": manifest.master, "audio.m3u8": manifest.audio, AdaptiveManifest.playlistName(start): manifest.startPlaylist], lazy: lazy)
        let item = AVPlayerItem(url: served.url)
        // Left to choose, AVPlayer often opens on the top rung whatever is listed first, and then its start waits for that rung's index
        // to be read (3 s of it, when the read stalls: `bench start`, slow-top) and for as much of it as the line will carry.
        item.startsOnFirstEligibleVariant = true
        measure(item)
        return PreparedMedia(item: item, resources: served, path: "native_adaptive_hls", variantCount: plan.rungs.count)
    }

    /// How fast this item's media came, for choosing where the next start opens. Asked twice: early, for a preview that ends soon.
    @MainActor private static func measure(_ item: AVPlayerItem) {
        Task { [weak item] in
            for wait in [2, 8] {
                try? await Task.sleep(for: .seconds(wait))
                guard let rate = await item?.accessLogEvents().last?.observedBitrate else { return }
                NetworkConditions.shared.note(throughput: rate)
            }
        }
    }

    /// The picture's index and the sound's, read side by side. With both in hand nothing here suspends, so a warm start puts its item in
    /// within the click's own turn.
    @MainActor private static func both<Picture: Sendable>(_ inHand: () -> Picture?, _ read: @escaping @MainActor () async throws -> Picture,
                                                           audio: URL, _ duration: Double?, _ patience: TimeInterval) async throws -> (Picture, FragmentIndex) {
        if let picture = inHand(), let sound = indexes.cached(audio) { return (picture, sound) }
        async let picture = read()
        async let sound = indexes.index(for: audio, within: patience, duration: duration)
        return try await (picture, sound)
    }

    private struct Plan { let rungs: [AdaptiveManifest.Rung], start: Int, modest: Int }

    /// The rung to start on, if its index is in hand. What was fetched ahead was chosen by what was known of the network then, so any
    /// rung from the modest start up to the one that would be chosen now will do.
    @MainActor private static func inHand(_ plan: Plan) -> (Int, FragmentIndex)? {
        let low = plan.rungs[plan.modest].averageBitRate, high = plan.rungs[plan.start].averageBitRate
        let suitable = plan.rungs.indices.filter { (min(low, high)...max(low, high)).contains(plan.rungs[$0].averageBitRate) }
        return suitable.sorted { plan.rungs[$0].averageBitRate > plan.rungs[$1].averageBitRate }.lazy.compactMap { rung in indexes.cached(plan.rungs[rung].url).map { (rung, $0) } }.first
    }

    /// How long the chosen rung has before the one below it is read too: long enough for its own second request to have answered.
    private static let nextRungDelay: TimeInterval = 0.6

    /// The rung to start on and its index. When that index is slow or can't be read, the next rung down starts instead.
    @MainActor private static func opening(_ plan: Plan, within patience: TimeInterval, duration: Double?) async throws -> (Int, FragmentIndex) {
        if let ready = inHand(plan) { return ready }
        let fallback = plan.start + 1 < plan.rungs.count ? plan.start + 1 : plan.start - 1
        return try await withThrowingTaskGroup(of: (Int, Result<FragmentIndex, Error>)?.self) { group in
            func read(_ rung: Int) {
                let url = plan.rungs[rung].url
                group.addTask {
                    do { return (rung, .success(try await indexes.index(for: url, within: patience, duration: duration))) } catch { return (rung, .failure(error)) }
                }
            }
            read(plan.start)
            group.addTask { try? await Task.sleep(for: .seconds(nextRungDelay)); return nil }
            defer { group.cancelAll() }
            var started = false, failure: Error?
            while let answer = try await group.next() {
                switch answer {
                case (let rung, .success(let index))?: return (rung, index)
                case (let rung, .failure(let error))?:
                    try Task.checkCancellation()
                    if rung == plan.start || failure == nil { failure = error }
                    if FailureMessage.saysOffline(error) { throw error }   // nothing else will connect either
                case nil: break
                }
                if !started { started = true; read(fallback) }
            }
            throw failure ?? URLError(.timedOut)
        }
    }

    /// The selected stream on top and its lower encodings below, by their listed bitrates. Nil without a ladder to climb.
    @MainActor private static func ladderPlan(top: MediaFormat, audio: MediaFormat, width: Int, height: Int, codec: String, stream: Stream) -> Plan? {
        let formats = stream.formatSummaries ?? []
        func bits(_ url: URL) -> Double? { formats.first { $0.url == url }?.tbr.map { $0 * 1000 } }
        guard let topBits = bits(top.url) else { return nil }
        var rungs = [AdaptiveManifest.Rung(url: top.url, width: width, height: height, codec: codec, frameRate: stream.fps, averageBitRate: topBits)]
        let lower = AdaptiveVideoFormat.ladder(from: formats, width: width, height: height, codec: codec, frameRate: stream.fps,
                                               lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled, allowLoopback: allowLocalFixtures)
        for format in lower {
            guard let url = format.url, permitted(url), let w = format.width, let h = format.height, let candidate = format.vcodec, let tbr = format.tbr, tbr > 0 else { continue }
            rungs.append(.init(url: url, width: w, height: h, codec: candidate, frameRate: format.fps, averageBitRate: tbr * 1000))
        }
        let sound = bits(audio.url) ?? 130_000
        guard rungs.count > 1, let modest = AdaptiveManifest.startingRung(rungs, audioBitRate: sound),
              let start = AdaptiveManifest.startingRung(rungs, audioBitRate: sound, throughput: NetworkConditions.shared.throughput) else { return nil }
        return Plan(rungs: rungs, start: start, modest: modest)
    }

    @MainActor static func prepareAudioOnly(_ audio: MediaFormat, duration: Double?) async throws -> PreparedMedia {
        guard permitted(audio.url), let codec = audio.acodec else { throw FragmentIndex.Failure.unsupported }
        let served = try ManifestServer.serve(IndexedPlaylists.audioOnly(index: try await indexes.index(for: audio.url, duration: duration), url: audio.url, codec: codec))
        return PreparedMedia(item: AVPlayerItem(url: served.url), resources: served, path: NativeMedia.audioOnlyPath)
    }

    /// How long a start waits for an index before the stream is resolved afresh, once.
    static let startLimit: TimeInterval = 2
    /// How long a read may take with nobody waiting, or with a picture already playing.
    static let readLimit: TimeInterval = 8

    /// What an Auto start reads before it can play: the audio and the rung it starts on, or the selected video.
    @MainActor private static func startURLs(_ stream: Stream) -> [URL]? {
        guard let formats = stream.requested_formats, formats.count > 1 else { return nil }
        guard let video = formats.first(where: { $0.vcodec != nil && $0.vcodec != "none" }),
              let audio = formats.first(where: { $0.acodec != nil && $0.acodec != "none" && ($0.vcodec == nil || $0.vcodec == "none") }),
              let width = stream.width, let height = stream.height, let codec = video.vcodec,
              let plan = ladderPlan(top: video, audio: audio, width: width, height: height, codec: codec, stream: stream) else { return formats.map(\.url) }
        return [plan.rungs[plan.start].url, audio.url]
    }

    /// Whether what a start reads already has its index (the click then needs no network to prepare).
    @MainActor static func isCached(_ stream: Stream) -> Bool? {
        startupIndexState(stream).map { $0 == "cached" }
    }

    @MainActor static func startupIndexState(_ stream: Stream) -> String? {
        guard let urls = startURLs(stream) else { return nil }
        let missing = urls.filter { indexes.cached($0) == nil }
        if missing.isEmpty { return "cached" }
        let loadingCount = missing.filter { indexes.isReading($0) }.count
        if loadingCount == missing.count { return "in_flight" }
        return loadingCount > 0 ? "partly_in_flight" : "cold"
    }

    @MainActor static func warm(_ stream: Stream) async {
        let refused = await withTaskGroup(of: Bool.self) { group in
            for url in startURLs(stream) ?? [] where permitted(url) {
                group.addTask {
                    do { _ = try await indexes.index(for: url, within: readLimit, duration: stream.duration); return false } catch { return error as? FragmentIndex.Failure == .refused }
                }
            }
            var refused = false
            for await answer in group where answer { refused = true }
            return refused
        }
        if refused { _ = NativePremium.refusedAtStart(stream) }   // the click asks someone else
    }

    /// What reading this stream's indexes took, for the start log: by picture height or "audio", the requests each one took.
    @MainActor static func reads(for stream: Stream) -> [String: [[String: any Sendable]]] {
        var result: [String: [[String: any Sendable]]] = [:]
        for format in stream.formatSummaries ?? [] {
            guard let log = format.url.flatMap(indexes.log) else { continue }
            result[format.height.map { "\($0)p" } ?? "audio"] = log.summary
        }
        return result
    }
}

extension AVPlayerItem {
    func accessLogEvents() async -> [AVPlayerItemAccessLogEvent] {
        await withCheckedContinuation { continuation in fetchAccessLog { continuation.resume(returning: $0?.events ?? []) } }
    }
}
