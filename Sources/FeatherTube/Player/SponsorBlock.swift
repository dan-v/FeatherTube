import AVFoundation
import CryptoKit
import TubeCore

/// A sponsor segment as drawn on the scrubber; `skips` is false once Undo let it play.
struct SponsorSpan: Equatable {
    let range: Range<Double>
    let skips: Bool
    /// What it holds, as a short name: "sponsor", "intro and sponsor".
    var label = "sponsor"
}

/// Event-driven skipping. No timer, heartbeat, account cookies, or playback telemetry.
@MainActor
final class SponsorBlock {
    private let player: AVPlayer
    private let skipped: (String) -> Void
    private let performSeek: (Double, @escaping @MainActor (Bool) -> Void) -> Void
    private var fetch: Task<Void, Never>?
    private var boundary: Any?
    private var jumped: NSObjectProtocol?
    private var segments: [SkipRange] = []
    private var ranges: [Range<Double>] { segments.map(\.range) }
    private var ignored = Set<Int>()
    private var lastSkipped: Int?
    private var seeking = false
    private var request = UUID()
    static var cache: [String: [SponsorSegment]] = [:]
    private let session = URLSession(configuration: .ephemeral)
    /// The segments to draw. Kept through stop/start of the same video (a quality switch) so they don't flicker.
    var spansChanged: (([SponsorSpan]) -> Void)?
    /// Community chapters and the highlight, kept the same way.
    var marksChanged: ((CommunityMarks) -> Void)?
    private var markedVideo: String?
    /// Where playback is, or where a seek on its way will land: a new item's clock reads 0 until its seek to the resume position does.
    var position: () -> Double = { .nan }
    /// A segment that plays anyway for now, such as one holding the start of a loop.
    var keepsPlaying: (Range<Double>) -> Bool = { _ in false }
    var categories: () -> Set<String> = { ["sponsor"] }

    init(player: AVPlayer, seek: @escaping (Double, @escaping @MainActor (Bool) -> Void) -> Void, skipped: @escaping (String) -> Void) {
        self.player = player; performSeek = seek; self.skipped = skipped
    }

    func start(videoID: String, duration: Double?) {
        stop(preservingChoices: videoID == markedVideo)
        if videoID != markedVideo { markedVideo = nil; spansChanged?([]); marksChanged?(.none) }
        let current = request
        fetch = Task { [self] in
            let segments: [SponsorSegment]
            if let cached = Self.cache[videoID] { segments = cached }
            else {
                let prefix = SHA256.hash(data: Data(videoID.utf8)).map { String(format: "%02x", $0) }.joined().prefix(4)
                let url = URL(string: "https://sponsor.ajay.app/api/skipSegments/\(prefix)?" + SponsorRanges.lookupQuery)!
                var query = URLRequest(url: url)
                query.timeoutInterval = 6
                guard let (data, response) = try? await session.data(for: query), !Task.isCancelled,
                      (response as? HTTPURLResponse)?.statusCode == 200,
                      let found = try? SponsorRanges.segments(in: data, videoID: videoID) else { return }
                segments = found
                if Self.cache.count >= 100 { Self.cache.removeAll(keepingCapacity: true) }
                Self.cache[videoID] = segments
            }
            guard !Task.isCancelled, request == current, let item = player.currentItem else { return }
            self.segments = SponsorRanges.skipRanges(segments, duration: duration, categories: categories())
            markedVideo = videoID
            publishSpans()
            marksChanged?(CommunityMarks(segments, duration: duration))
            guard !ranges.isEmpty else { return }
            let times = ranges.map { NSValue(time: CMTime(seconds: max(0.01, $0.lowerBound), preferredTimescale: 600)) }
            boundary = player.addBoundaryTimeObserver(forTimes: times, queue: .main) { [weak self] in
                Task { @MainActor [weak self] in self?.skipIfNeeded() }
            }
            jumped = NotificationCenter.default.addObserver(forName: AVPlayerItem.timeJumpedNotification, object: item, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.skipIfNeeded() }
            }
            skipIfNeeded()
        }
    }

    func stop(preservingChoices: Bool = false) {
        request = UUID(); fetch?.cancel(); fetch = nil
        if let boundary { player.removeTimeObserver(boundary); self.boundary = nil }
        if let jumped { NotificationCenter.default.removeObserver(jumped); self.jumped = nil }
        segments = []
        if !preservingChoices { ignored = []; lastSkipped = nil }
        seeking = false
    }

    /// Stops and clears the drawn segments (the video closed, or skipping was turned off).
    func reset(keepingMarks: Bool = false) {
        stop()
        markedVideo = nil; spansChanged?([])
        if !keepingMarks { marksChanged?(.none) }
    }

    private func publishSpans() {
        spansChanged?(segments.indices.map { SponsorSpan(range: segments[$0].range, skips: !ignored.contains($0), label: segments[$0].label) })
    }

    private func skipIfNeeded() {
        guard !seeking else { return }
        let time = position(), ranges = ranges
        // The item's real length can fall short of the listed duration: a segment reaching the end is done at the
        // item's end, or each landing there would count as being inside it and skip again.
        let itemEnd = player.currentItem?.duration.seconds ?? .nan
        let end = itemEnd.isFinite && itemEnd > 0 ? itemEnd - 0.05 : Double.greatestFiniteMagnitude
        guard time.isFinite, time < end, let index = ranges.indices.first(where: {
            !ignored.contains($0) && !keepsPlaying(ranges[$0]) && time + 0.05 >= ranges[$0].lowerBound && time < ranges[$0].upperBound
        }) else { return }
        lastSkipped = index
        seek(to: ranges[index].upperBound + 0.03, label: segments[index].label)
    }

    func undo() {
        guard let index = lastSkipped, ranges.indices.contains(index) else { return }
        ignored.insert(index)
        publishSpans()
        seek(to: max(0, ranges[index].lowerBound - 0.1), label: nil)
        lastSkipped = nil
    }

    private func seek(to seconds: Double, label: String?) {
        let currentRequest = request, item = player.currentItem
        seeking = true
        performSeek(seconds) { [weak self] finished in
            guard let self, self.request == currentRequest, self.player.currentItem === item else { return }
            self.seeking = false
            if finished, let label { self.skipped(label) }
        }
    }
}
