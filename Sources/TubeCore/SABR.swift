import Foundation

/// YouTube's server-driven streaming (SABR, "server adaptive bit rate"): a player answer whose formats carry no `url` and no
/// `signatureCipher`, only a `streamingData.serverAbrStreamingUrl` that takes protobuf requests and answers in UMP,
/// YouTube's own framing. The app can't play those today: such an answer is a clean miss, and the resolve moves on to the next client.
///
/// The rule is yt-dlp's (`_video.py`, `_extract_formats_and_subtitles`): a format with neither a URL nor a cipher "is missing a
/// URL", and yt-dlp skips it with "YouTube may have enabled the SABR-only streaming experiment for the current session" (or
/// "is forcing SABR streaming for this client", for web). `serverAbrStreamingUrl` on its own says nothing: the visionOS answer
/// lists one next to plain URLs (`Tests/Fixtures/player-visionos.json`), and plays from those.
public enum SABR {
    /// Whether a player answer's `streamingData` can only be streamed through SABR: no adaptive format with a `url` or a
    /// cipher, or no adaptive formats at all next to a SABR URL. A cipher counts as a URL (the solver can sign it). One format
    /// without either beside others that have one isn't SABR-only: yt-dlp skips that one format and plays the rest, and so does
    /// `InnerTubePlayer.parse`.
    public static func isSABROnly(streamingData streaming: [String: Any]) -> Bool {
        let adaptive = ((streaming["adaptiveFormats"] as? [Any]) ?? []).compactMap { $0 as? [String: Any] }
        if adaptive.isEmpty { return streaming["serverAbrStreamingUrl"] is String }
        return adaptive.allSatisfy(lacksAddress)
    }

    /// A format with neither a URL nor a cipher: what only SABR can stream.
    static func lacksAddress(_ entry: [String: Any]) -> Bool {
        entry["url"] == nil && entry["signatureCipher"] == nil && entry["cipher"] == nil
    }

    /// The same for a whole player answer (nil when it isn't one, or has no `streamingData`).
    public static func isSABROnly(playerResponse data: Data) -> Bool? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let streaming = root["streamingData"] as? [String: Any] else { return nil }
        return isSABROnly(streamingData: streaming)
    }
}
