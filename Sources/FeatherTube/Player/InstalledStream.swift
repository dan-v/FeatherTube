import CoreGraphics
import TubeCore

/// The stream whose item is in the player, with everything that came with it: what the quality and audio menus offer, and what plays.
/// Nil with no item, or one from a file: letting go of the stream lets go of all of it.
struct InstalledStream {
    let stream: Stream
    /// Sound alone went in, with no picture to choose a quality of.
    let listening: Bool
    let audioChoices: [Stream.AudioChoice]
    /// Tiers the video offers that play natively, highest first.
    let qualityTiers: [Int]
    /// Tiers whose encoding here is the account's Premium one ("1080p Premium"), so the menu says so.
    let premiumTiers: Set<Int>
    /// The top video is that Premium encoding (in Auto, lower rungs may be playing).
    let playingPremium: Bool
    /// What of it is the account's Premium, in words ("1080p Premium video, 256 kbps audio"); nil when none is.
    let premiumSummary: String?
    /// How many sizes the player has to choose from.
    let variantCount: Int

    @MainActor init(_ stream: Stream, _ prepared: PreparedMedia, av1: Bool) {
        let formats = stream.formatSummaries ?? [], tracks = stream.chosenTracks
        self.stream = stream
        listening = prepared.path == NativeMedia.audioOnlyPath
        audioChoices = stream.audioChoices
        qualityTiers = VideoQuality.available(in: formats, allowAV1: av1)
        premiumTiers = VideoQuality.premium(in: formats, allowAV1: av1)
        playingPremium = tracks.video?.isPremium == true
        premiumSummary = tracks.premiumSummary
        variantCount = prepared.variantCount
    }

    /// The tier it opens on; the picture says which one plays after that (`PlayerModel.playingTier`).
    var openingTier: Int? { stream.height.flatMap(VideoQuality.tier(for:)) }
    /// Its own largest picture, which the item is held to; nil when it doesn't say.
    var ceiling: CGSize? {
        guard let width = stream.width, let height = stream.height, width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }
    static let usualFrameRate = 30.0
    /// For frame steps.
    var frameRate: Double { stream.fps.flatMap { $0 > 0 ? $0 : nil } ?? Self.usualFrameRate }
    /// The video codec to blame if the item fails; none when there's only sound.
    var codec: String { listening ? "" : stream.vcodec ?? "" }

    /// The audio it asked for, among the choices. By language: the menu lists each language's best encoding, which needn't be that one.
    var requestedAudioID: String? {
        let requested = Set(stream.requested_formats?.map(\.url) ?? [])
        let language = stream.formatSummaries?.first { $0.vcodec == "none" && $0.url.map(requested.contains) == true }?.language
        return audioChoices.first { $0.format.language == language }?.id
    }
}
