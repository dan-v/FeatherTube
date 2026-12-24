import AVFoundation

/// A resolved stream as something AVPlayer can play: its files by their indexes, YouTube's own manifest, or its sound alone.
@MainActor
enum NativeMedia {
    static let audioOnlyPath = "audio_only"

    static func item(for stream: Stream, adaptive: Bool = true, patience: TimeInterval = IndexedMedia.startLimit) async throws -> PreparedMedia {
        guard let formats = stream.requested_formats, formats.count > 1 else {
            guard let url = stream.url else { throw AppFailure(message: "YouTube did not return a playable stream.") }
            return PreparedMedia(item: AVPlayerItem(url: url), resources: nil, path: "native_hls_or_muxed")
        }
        guard let video = formats.first(where: { $0.vcodec != nil && $0.vcodec != "none" }),
              let audio = formats.first(where: { $0.acodec != nil && $0.acodec != "none" && ($0.vcodec == nil || $0.vcodec == "none") }) else {
            throw AppFailure(message: "A video or audio track was missing from the selected stream.")
        }
        return try await IndexedMedia.prepare(video: video, audio: audio, stream: stream, adaptive: adaptive, patience: patience)
    }

    /// Sound only, with no video track for anything to decode: the m4a by its index where it has one.
    static func audioOnlyItem(_ audio: MediaFormat, duration: Double?) async throws -> PreparedMedia {
        do { return try await IndexedMedia.prepareAudioOnly(audio, duration: duration) }
        catch {
            try Task.checkCancellation()
            // Unindexed: the file played directly, stopped at the listed length, which may be misreported past that (see IndexedPlaylists).
            let item = AVPlayerItem(url: audio.url)
            if let duration, duration.isFinite, duration > 0 { item.forwardPlaybackEndTime = CMTime(seconds: duration, preferredTimescale: 600) }
            return PreparedMedia(item: item, resources: nil, path: audioOnlyPath)
        }
    }
}
