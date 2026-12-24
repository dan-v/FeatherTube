import Foundation

public struct IndexedPlaylists: Sendable {
    public enum Failure: LocalizedError, Equatable {
        case incompatible
        /// The picture and the sound last this long, in seconds: too far apart to be the same video's.
        case lengths(picture: Double, sound: Double)
        public var errorDescription: String? { "This video’s picture and sound don’t match, so the app can’t play it." }
    }
    public struct Variant: Sendable {
        public let index: FragmentIndex
        public let url: URL
        public let width: Int
        public let height: Int
        public let codec: String
        public let frameRate: Double?

        public init(index: FragmentIndex, url: URL, width: Int, height: Int, codec: String, frameRate: Double? = nil) {
            self.index = index; self.url = url; self.width = width; self.height = height
            self.codec = codec; self.frameRate = frameRate
        }
    }
    public let master: Data
    public let videos: [Data]
    public let audio: Data
    public var resources: [String: Data] {
        var result = ["master.m3u8": master, "audio.m3u8": audio]
        for (index, data) in videos.enumerated() { result[Self.videoName(index)] = data }
        return result
    }

    /// The forward buffer the player keeps, seconds of which absorb a burst in the media.
    public static let forwardBuffer = 6.0

    /// The first variant is the selected ceiling. Reject unsafe or misaligned ladders rather than
    /// advertising variants that could jump in time, change colour, or fail when AVPlayer switches.
    public init(variants: [Variant], audioIndex: FragmentIndex, audioURL: URL, audioCodec: String) throws {
        func safeAttribute(_ value: String) -> Bool {
            !value.isEmpty && value.utf8.count < 16_384 && !value.utf8.contains(where: { $0 == 0x22 || $0 < 0x20 || $0 == 0x7F })
        }
        guard let primary = variants.first, variants.count <= 12,
              [audioURL.absoluteString, audioCodec].allSatisfy(safeAttribute),
              !audioIndex.segments.isEmpty,
              audioIndex.segments.allSatisfy({ $0.duration >= 0.001 }) else { throw Failure.incompatible }
        var maximum = audioIndex.segments.map(\.duration).max() ?? 0
        for variant in variants {
            let index = variant.index
            guard variant.width > 0, variant.height > 0,
                  variant.width <= primary.width, variant.height <= primary.height,
                  [variant.url.absoluteString, variant.codec].allSatisfy(safeAttribute),
                  !index.segments.isEmpty, index.segments.allSatisfy({ $0.independent && $0.duration >= 0.001 }),
                  abs(index.earliestPresentationTime - audioIndex.earliestPresentationTime) <= 1 else { throw Failure.incompatible }
            guard abs(index.duration - audioIndex.duration) <= 1 else { throw Failure.lengths(picture: index.duration, sound: audioIndex.duration) }
            maximum = max(maximum, index.segments.map(\.duration).max() ?? 0)
            if variants.count > 1 {
                guard let fps = variant.frameRate, fps.isFinite, fps > 0, fps <= 120,
                      let primaryFPS = primary.frameRate, primaryFPS.isFinite, primaryFPS > 0,
                      variant.codec.split(separator: ".").first == primary.codec.split(separator: ".").first,
                      Self.videoRange(codec: variant.codec) == Self.videoRange(codec: primary.codec),
                      abs((Double(variant.width) / Double(variant.height)) / (Double(primary.width) / Double(primary.height)) - 1) <= 0.02,
                      index.segments.count == primary.index.segments.count else { throw Failure.incompatible }
                let cadence = primaryFPS / fps
                guard abs(cadence - 1) < 0.01 || abs(cadence - 2) < 0.02 else { throw Failure.incompatible }
                // Compare every cumulative boundary, not just durations: rounding drift must never accumulate.
                let tolerance = 1 / min(fps, primaryFPS) + 0.001
                var position = index.earliestPresentationTime, reference = primary.index.earliestPresentationTime
                guard abs(position - reference) <= tolerance else { throw Failure.incompatible }
                for (segment, base) in zip(index.segments, primary.index.segments) {
                    position += segment.duration; reference += base.duration
                    guard abs(position - reference) <= tolerance else { throw Failure.incompatible }
                }
            }
        }
        guard maximum.isFinite, maximum > 0, maximum <= 60 else { throw Failure.incompatible }
        let target = Int(ceil(maximum))
        func playlist(_ index: FragmentIndex, url: URL) -> Data { Self.mediaPlaylist(index, url: url, target: target) }
        func bandwidth(_ value: Double) throws -> Int {
            let rounded = ceil(value)
            guard rounded.isFinite, rounded > 0, rounded < Double(Int.max) else { throw Failure.incompatible }
            return Int(rounded)
        }
        func average(_ index: FragmentIndex) -> Double {
            index.segments.reduce(0.0) { $0 + Double($1.length) * 8 } / index.duration
        }
        var entries: [(peak: Int, average: Int, text: String)] = []
        for (offset, variant) in variants.enumerated() {
            // AVPlayer climbs only when it measures about 1.1 x BANDWIDTH and ignores AVERAGE-BANDWIDTH (measured), so the
            // spec's single-segment peak, 1.4 to 3.7 x the average on YouTube, held a connection that could play a rung below it.
            let peak = try bandwidth(variant.index.sustainedBitRate(buffer: Self.forwardBuffer) + audioIndex.sustainedBitRate(buffer: Self.forwardBuffer))
            let mean = try bandwidth(average(variant.index) + average(audioIndex))
            let range = Self.videoRange(codec: variant.codec).map { ",VIDEO-RANGE=\($0)" } ?? ""
            let rate = variant.frameRate.flatMap { $0.isFinite && $0 > 0 && $0 <= 1000 ? String(format: ",FRAME-RATE=%.3f", locale: Locale(identifier: "en_US_POSIX"), $0) : nil } ?? ""
            entries.append((peak, mean, "#EXT-X-STREAM-INF:BANDWIDTH=\(peak),AVERAGE-BANDWIDTH=\(mean),RESOLUTION=\(variant.width)x\(variant.height),CODECS=\"\(variant.codec),\(audioCodec)\",AUDIO=\"audio\"\(range)\(rate)\n\(Self.videoName(offset))\n"))
        }
        // A modest first variant starts safely before AVPlayer has a throughput estimate. Subsequent
        // decisions belong entirely to AVPlayer; no app polling, re-resolves, or item replacement.
        entries.sort { $0.average < $1.average }
        let initial = entries.lastIndex(where: { $0.average <= 2_000_000 }) ?? 0
        let first = entries.remove(at: initial)
        entries.insert(first, at: 0)
        master = Data(("#EXTM3U\n#EXT-X-VERSION:8\n" +
            (audioIndex.segments.allSatisfy(\.independent) ? "#EXT-X-INDEPENDENT-SEGMENTS\n" : "") +
            "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"Audio\",DEFAULT=YES,AUTOSELECT=YES,URI=\"audio.m3u8\"\n" +
            entries.map(\.text).joined()).utf8)
        videos = variants.map { playlist($0.index, url: $0.url) }
        audio = playlist(audioIndex, url: audioURL)
    }

    private static func mediaPlaylist(_ index: FragmentIndex, url: URL, target: Int) -> Data {
        var text = "#EXTM3U\n#EXT-X-VERSION:8\n#EXT-X-TARGETDURATION:\(target)\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n"
        if index.segments.allSatisfy(\.independent) { text += "#EXT-X-INDEPENDENT-SEGMENTS\n" }
        text += "#EXT-X-DEFINE:NAME=\"media\",VALUE=\"\(url.absoluteString)\"\n"
        text += "#EXT-X-MAP:URI=\"{$media}\",BYTERANGE=\"\(index.initializationLength)@0\"\n"
        for segment in index.segments {
            text += "#EXTINF:\(segment.duration),\n"
            text += "#EXT-X-BYTERANGE:\(segment.length)@\(segment.offset)\n{$media}\n"
        }
        text += "#EXT-X-ENDLIST\n"
        return Data(text.utf8)
    }

    /// One audio track and no video, for listening. Timed by its index: opened directly, YouTube's m4a can report
    /// twice its real length (measured: 944 s for a 472 s video) and then play on in silence.
    public static func audioOnly(index: FragmentIndex, url: URL, codec: String) throws -> [String: Data] {
        let maximum = index.segments.map(\.duration).max() ?? 0
        guard !index.segments.isEmpty, maximum.isFinite, maximum > 0, maximum <= 60, index.duration > 0, index.segments.allSatisfy({ $0.duration >= 0.001 }),
              [url.absoluteString, codec].allSatisfy({ !$0.isEmpty && $0.utf8.count < 16_384 && !$0.utf8.contains { $0 == 0x22 || $0 < 0x20 || $0 == 0x7F } }) else { throw Failure.incompatible }
        let peak = ceil(index.peakBitRate), mean = ceil(index.segments.reduce(0.0) { $0 + Double($1.length) * 8 } / index.duration)
        guard peak.isFinite, peak > 0, mean.isFinite, mean > 0, peak < 1e15, mean < 1e15 else { throw Failure.incompatible }
        let master = "#EXTM3U\n#EXT-X-VERSION:8\n#EXT-X-STREAM-INF:BANDWIDTH=\(Int(peak)),AVERAGE-BANDWIDTH=\(Int(mean)),CODECS=\"\(codec)\"\naudio.m3u8\n"
        return ["master.m3u8": Data(master.utf8), "audio.m3u8": mediaPlaylist(index, url: url, target: Int(ceil(maximum)))]
    }

    fileprivate static func videoName(_ index: Int) -> String { index == 0 ? "video.m3u8" : "video-\(index).m3u8" }

    /// The transfer function of YouTube's HDR AV1 codec strings: 16 is PQ, 18 is HLG.
    public static func videoRange(codec: String) -> String? {
        let fields = codec.split(separator: ".")
        guard fields.first == "av01", fields.count >= 8, let transfer = Int(fields[7]) else { return nil }
        return [16: "PQ", 18: "HLG"][transfer]
    }
}

/// An Auto ladder that needs only its starting rung's index up front. A first read of each rendition takes about 0.2 s on
/// YouTube's side, so the rest are read when the player asks for that playlist.
public struct AdaptiveManifest: Sendable {
    public struct Rung: Sendable {
        public let url: URL
        public let width: Int
        public let height: Int
        public let codec: String
        public let frameRate: Double?
        /// Bits per second over the whole file, as listed by the helper (within 0.2% of the index's, measured).
        public let averageBitRate: Double

        public init(url: URL, width: Int, height: Int, codec: String, frameRate: Double?, averageBitRate: Double) {
            self.url = url; self.width = width; self.height = height; self.codec = codec
            self.frameRate = frameRate; self.averageBitRate = averageBitRate
        }
        fileprivate func variant(_ index: FragmentIndex) -> IndexedPlaylists.Variant {
            .init(index: index, url: url, width: width, height: height, codec: codec, frameRate: frameRate)
        }
    }

    /// The rung to start on: the sharpest that fits, else the smallest. With nothing known of the network, 2 Mbit/s starts safely. Media
    /// that came at `throughput` bits per second lately allows more: the first few seconds have to be in before anything moves, and at
    /// a seventh of that rate they take about 0.3 s (`throughput` counts the waiting between requests, so the line itself is faster),
    /// which is also about where AVPlayer opens when it chooses. On a slow line it allows less, so that the start keeps up.
    public static func startingRung(_ rungs: [Rung], audioBitRate: Double, throughput: Double? = nil) -> Int? {
        let budget = throughput.map { max(min(2_000_000, $0 / 1.5), $0 / 7) } ?? 2_000_000
        let affordable = rungs.indices.filter { rungs[$0].averageBitRate + audioBitRate <= budget }
        return affordable.max { rungs[$0].averageBitRate < rungs[$1].averageBitRate }
            ?? rungs.indices.min { rungs[$0].averageBitRate < rungs[$1].averageBitRate }
    }

    public let rungs: [Rung]
    public let start: Int
    private let startIndex: FragmentIndex
    private let audioIndex: FragmentIndex
    private let audioURL: URL
    private let audioCodec: String
    public let master: Data
    public let audio: Data
    public let startPlaylist: Data
    public static func playlistName(_ rung: Int) -> String { IndexedPlaylists.videoName(rung) }

    public init(rungs: [Rung], start: Int, startIndex: FragmentIndex, audioIndex: FragmentIndex, audioURL: URL, audioCodec: String) throws {
        guard rungs.indices.contains(start), rungs.count <= 12 else { throw IndexedPlaylists.Failure.incompatible }
        // The one-variant builder holds every rule for a playable rung and audio track.
        let single = try IndexedPlaylists(variants: [rungs[start].variant(startIndex)], audioIndex: audioIndex, audioURL: audioURL, audioCodec: audioCodec)
        self.rungs = rungs; self.start = start; self.startIndex = startIndex; self.audioIndex = audioIndex
        self.audioURL = audioURL; self.audioCodec = audioCodec
        audio = single.audio; startPlaylist = single.videos[0]

        func average(_ index: FragmentIndex) -> Double { index.segments.reduce(0.0) { $0 + Double($1.length) * 8 } / index.duration }
        let buffer = IndexedPlaylists.forwardBuffer
        let startAverage = average(startIndex), startSustained = startIndex.sustainedBitRate(buffer: buffer)
        let audioAverage = average(audioIndex), audioSustained = audioIndex.sustainedBitRate(buffer: buffer)
        // BANDWIDTH has to be what a connection must sustain (see IndexedPlaylists). An unread rung is taken to burst as much as the
        // one that was read: on 28 real videos that came within -5% and +23% of the true figure for 8 in 10 rungs, median +4%.
        let burst = startAverage > 0 ? startSustained / startAverage : 1
        var entries: [(rung: Int, text: String)] = []
        for (offset, rung) in rungs.enumerated() {
            guard rung.width > 0, rung.height > 0, rung.averageBitRate.isFinite, rung.averageBitRate > 0,
                  [rung.url.absoluteString, rung.codec].allSatisfy({ !$0.isEmpty && $0.utf8.count < 16_384 && !$0.utf8.contains { $0 == 0x22 || $0 < 0x20 || $0 == 0x7F } }) else {
                throw IndexedPlaylists.Failure.incompatible
            }
            let peak = offset == start ? startSustained + audioSustained : rung.averageBitRate * burst + audioSustained
            let mean = (offset == start ? startAverage : rung.averageBitRate) + audioAverage
            guard peak.isFinite, peak > 0, peak < 1e15, mean.isFinite, mean > 0, mean < 1e15 else { throw IndexedPlaylists.Failure.incompatible }
            let range = IndexedPlaylists.videoRange(codec: rung.codec).map { ",VIDEO-RANGE=\($0)" } ?? ""
            let rate = rung.frameRate.flatMap { $0.isFinite && $0 > 0 && $0 <= 1000 ? String(format: ",FRAME-RATE=%.3f", locale: Locale(identifier: "en_US_POSIX"), $0) : nil } ?? ""
            entries.append((offset, "#EXT-X-STREAM-INF:BANDWIDTH=\(Int(ceil(peak))),AVERAGE-BANDWIDTH=\(Int(ceil(mean))),RESOLUTION=\(rung.width)x\(rung.height),CODECS=\"\(rung.codec),\(audioCodec)\",AUDIO=\"audio\"\(range)\(rate)\n\(Self.playlistName(offset))\n"))
        }
        // AVPlayer starts on the first one listed.
        entries.sort { ($0.rung == start ? -1 : rungs[$0.rung].averageBitRate) < ($1.rung == start ? -1 : rungs[$1.rung].averageBitRate) }
        master = Data(("#EXTM3U\n#EXT-X-VERSION:8\n" +
            (audioIndex.segments.allSatisfy(\.independent) ? "#EXT-X-INDEPENDENT-SEGMENTS\n" : "") +
            "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"Audio\",DEFAULT=YES,AUTOSELECT=YES,URI=\"audio.m3u8\"\n" +
            entries.map(\.text).joined()).utf8)
    }

    /// A rung's playlist once its index has been read, or a failure if it doesn't line up with the start: the player then stays off it.
    public func playlist(rung: Int, index: FragmentIndex) throws -> Data {
        guard rungs.indices.contains(rung) else { throw IndexedPlaylists.Failure.incompatible }
        let other = rungs[rung].variant(index), first = rungs[start].variant(startIndex)
        let larger = rungs[rung].height > rungs[start].height
        let pair = try IndexedPlaylists(variants: larger ? [other, first] : [first, other], audioIndex: audioIndex, audioURL: audioURL, audioCodec: audioCodec)
        return pair.videos[larger ? 0 : 1]
    }
}
