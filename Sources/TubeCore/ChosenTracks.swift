import Foundation

/// The video and audio a stream plays, described from the fields its answer lists for them.
public struct ChosenTracks: Equatable, Sendable {
    public struct Track: Equatable, Sendable {
        public let formatID: String
        public let vcodec: String
        public let width: Int?, height: Int?
        public let tbr: Double?
        public let formatNote: String?

        public init(formatID: String, vcodec: String, width: Int? = nil, height: Int? = nil, tbr: Double? = nil, formatNote: String? = nil) {
            self.formatID = formatID; self.vcodec = vcodec; self.width = width; self.height = height; self.tbr = tbr; self.formatNote = formatNote
        }

        public init?(_ format: AdaptiveVideoFormat) {
            guard let id = format.format_id else { return nil }
            self.init(formatID: id, vcodec: format.vcodec ?? "none", width: format.width, height: format.height, tbr: format.tbr, formatNote: format.format_note)
        }

        /// The smaller side, so a wide 1920×800 is 1080p's.
        public var resolution: Int { [width, height].compactMap { $0 }.filter { $0 > 0 }.min() ?? 0 }
        /// The account-only encodings are noted "1080p Premium".
        public var isPremium: Bool { formatNote?.localizedCaseInsensitiveContains("premium") == true }
        /// `141`, or a language's copy of it ("141-1").
        public var isPremiumAudio: Bool { vcodec == "none" && formatID.split(separator: "-").first == "141" }
        /// "721 1080p Premium", "141 256k".
        public var label: String {
            if vcodec != "none" { return formatID + " " + (formatNote.map { $0.isEmpty ? "\(resolution)p" : $0 } ?? "\(resolution)p") }
            return formatID + (tbr.map { String(format: " %.0fk", $0) } ?? "")
        }
    }

    public let video: Track?, audio: Track?
    public init(video: Track?, audio: Track?) { self.video = video; self.audio = audio }

    /// What of this is the account's Premium, in words for the quality menu: "1080p Premium video, 256 kbps audio". Nil when
    /// neither is. 141 (256 kbps AAC) is the Premium-only audio; 258 (5.1) is served to others too, so it isn't counted.
    public var premiumSummary: String? {
        let video = video.flatMap { $0.isPremium ? "\($0.resolution)p Premium video" : nil }
        let audio = audio.flatMap { $0.isPremiumAudio ? "256 kbps audio" : nil }
        let parts = [video, audio].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}
