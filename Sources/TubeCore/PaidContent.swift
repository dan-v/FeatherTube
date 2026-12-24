import Foundation

/// Paid YouTube content: Primetime Channels (Peacock, Max, NFL Sunday Ticket…), rentals and purchases. YouTube streams these
/// only with DRM, to someone who has paid, so the app can play none of it. Lists leave it out where the card says so; a player
/// answer that says so is the end of the resolve (no helper, no retry).
public enum PaidContent {
    /// A player answer's `playabilityStatus`, not OK, that says the video wants payment. Seen (2026-11-15, a live Peacock NFL game,
    /// anonymous WEB, visionOS and TVHTML5 alike): `UNPLAYABLE`, "This video requires payment to watch"; WEB adds an `errorScreen`
    /// holding `playerLegacyDesktopYpcOfferRenderer`. A rental's or a purchase's answer has the same reason (a "Buy or rent" movie).
    /// Not a membership or a Premium offer: those use the same offer screen (`playerLegacyDesktopYpcOfferRenderer`, a
    /// members-only video's with `offerId` "sponsors_only_video"), and an account with the membership or Premium plays them.
    public static func isPaid(playability: [String: Any]) -> Bool {
        guard let status = playability["status"] as? String, status != "OK" else { return false }
        let reason = playability["reason"] as? String ?? ""
        if saysMembershipOrPremium(reason) { return false }
        if saysPaid(reason) { return true }
        // YPC is YouTube's paid-content system: its offer and trailer screens are what a paid video shows instead of playing.
        guard let screen = playability["errorScreen"] as? [String: Any],
              let key = screen.keys.first(where: { $0.lowercased().contains("ypc") }) else { return false }
        return !isMembershipOrPremiumOffer(screen[key])
    }

    /// A whole player answer that says payment: its `playabilityStatus` (above), or, not OK, a Primetime Channels title's own
    /// marks whatever the reason says. Seen (2026-11-16, a film on Cinemax's channel): every client
    /// (WEB, visionOS, TVHTML5, signed in or not) answered `UNPLAYABLE` "Unavailable with a VPN or proxy", with no offer screen;
    /// its `videoDetails.isUnpluggedCorpus` was true (YouTube's TV catalogue, where Primetime Channels live) and WEB's
    /// `microformat.hasYpcMetadata` true. A members-only upload and two "Free with ads" movies had both false.
    public static func isPaid(playerResponse root: [String: Any]) -> Bool {
        let playability = root["playabilityStatus"] as? [String: Any] ?? [:]
        if isPaid(playability: playability) { return true }
        guard let status = playability["status"] as? String, status != "OK",
              !saysMembershipOrPremium(playability["reason"] as? String ?? "") else { return false }
        let details = root["videoDetails"] as? [String: Any]
        let microformat = (root["microformat"] as? [String: Any])?["playerMicroformatRenderer"] as? [String: Any]
        return details?["isUnpluggedCorpus"] as? Bool == true || microformat?["hasYpcMetadata"] as? Bool == true
    }

    /// A reason that names a channel membership or YouTube (Music) Premium: someone with either plays the video.
    static func saysMembershipOrPremium(_ text: String) -> Bool {
        let lower = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        return ["members-only", "members only", "join this channel", "channel's members", "channel members", "membership",
                "youtube premium", "music premium", "premium members", "premium subscribers"].contains { lower.contains($0) }
    }

    /// An offer screen for a membership (`offerId` "sponsors_only_video") or for Premium: its ID, or any of its text, says so.
    static func isMembershipOrPremiumOffer(_ offer: Any?) -> Bool {
        JSONTree.first(in: offer as Any) { object -> Bool? in
            for (key, value) in object {
                for text in (value as? [Any] ?? [value]).compactMap({ $0 as? String }) {
                    if key as? String == "offerId", ["sponsor", "member", "premium"].contains(where: text.lowercased().contains) { return true }
                    if saysMembershipOrPremium(text) { return true }
                }
            }
            return nil
        } == true
    }

    /// Whether a paid answer ends the resolve. Signed out, any answer's does: no account can do better. Signed in, only the
    /// account's own answer (`PlayerSource`'s, the helper's): a cookieless one can't see a membership or Premium the account
    /// has, so it goes on to them.
    public static func isFinal(signedIn: Bool, fromAccount: Bool) -> Bool { !signedIn || fromAccount }

    /// The wording YouTube and the helper use for paid content (the helper passes YouTube's reason through, or says DRM).
    static func saysPaid(_ text: String) -> Bool {
        let lower = text.lowercased()
        return ["requires payment", "drm protected", "drm-protected", "available for purchase", "purchase this video", "rent this video",
                "buy or rent", "primetime channel"].contains { lower.contains($0) }
    }

    /// A browse lockup (`lockupViewModel`) for paid content: a commerce badge among its metadata rows that offers the title
    /// ("Try now" on the Peacock game, beside "YouTube featured"), or the older YPC badge style; never one that says "Free…"
    /// ("Free with ads"), as the older row's rule has it. A commerce badge is also a creator's "Fundraiser" on an ordinary video
    /// (seen the same day), so it counts only with an offer's words.
    public static func isPaid(lockup: [String: Any]) -> Bool {
        let rows = (((lockup["metadata"] as? [String: Any])?["lockupMetadataViewModel"] as? [String: Any])?["metadata"] as? [String: Any])
        let metadataRows = (rows?["contentMetadataViewModel"] as? [String: Any])?["metadataRows"] as? [[String: Any]] ?? []
        return metadataRows.contains { row in
            (row["badges"] as? [[String: Any]] ?? []).contains { badge in
                let model = badge["badgeViewModel"] as? [String: Any]
                let style = model?["badgeStyle"] as? String
                guard style == "BADGE_COMMERCE" || style == "BADGE_STYLE_TYPE_YPC" else { return false }
                let text = ((model?["badgeText"] as? String) ?? "").lowercased()
                if text.hasPrefix("free") { return false }
                return style == "BADGE_STYLE_TYPE_YPC" || offersTitle(text)
            }
        }
    }

    /// A commerce badge's words for paying to watch: a trial, a purchase, a rental, a channel to add.
    static func offersTitle(_ lower: String) -> Bool {
        ["try now", "try it", "free trial", "buy", "rent", "purchase", "subscribe", "primetime", "watch with", "$", "€", "£"].contains { lower.contains($0) }
    }

    /// The older row (`videoRenderer`, search and some feeds): a YPC badge ("Buy or rent", "Try now"), except "Free with ads",
    /// which costs nothing (seen on YouTube Movies' rows in search, 2026-11-15).
    public static func isPaid(renderer: [String: Any]) -> Bool {
        (renderer["badges"] as? [[String: Any]] ?? []).contains { badge in
            guard let metadata = badge["metadataBadgeRenderer"] as? [String: Any], metadata["style"] as? String == "BADGE_STYLE_TYPE_YPC" else { return false }
            return !((metadata["label"] as? String)?.lowercased().hasPrefix("free") ?? false)
        }
    }
}

extension FailureMessage {
    /// Every paid message ends with this; it's how `Kind(message:)` knows one, whatever channel it names.
    public static let paidTail = "FeatherTube can’t play paid channels, rentals or purchases."

    /// "This is a paid Peacock broadcast. FeatherTube can’t play…": the channel's own name when it's known.
    public static func paid(channel: String?, live: Bool) -> String {
        let name = (channel ?? "").components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let lead: String
        if name.isEmpty || name.count > 80 { lead = live ? "This is a paid broadcast." : "This video requires payment." }
        else { lead = live ? "This is a paid \(name) broadcast." : "This is a paid video from \(name)." }
        return lead + " " + paidTail
    }

    /// The stage's title for a paid message: its first sentence, without the period ("This is a paid Peacock broadcast").
    public static func paidHeadline(_ message: String) -> String {
        guard message.hasSuffix(paidTail) else { return message }
        return String(message.dropLast(paidTail.count)).trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
    }

    /// The helper's paid message names no channel; the player knows the card's, so it says it.
    public static func naming(_ message: String, channel: String?, live: Bool) -> String {
        guard message == paid(channel: nil, live: false) || message == paid(channel: nil, live: true) else { return message }
        return paid(channel: channel, live: live)
    }
}
