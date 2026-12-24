import Foundation

public enum FailureMessage {
    public static let unreachable = "Couldn’t reach YouTube. Check your connection, then try again."

    /// The connection failed rather than YouTube's answer; POSIX errors are what a firewall returns.
    public static func isUnreachable(domain: String, code: Int) -> Bool {
        if domain == NSPOSIXErrorDomain { return true }
        guard domain == NSURLErrorDomain else { return false }
        return [URLError.notConnectedToInternet, .dataNotAllowed, .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
                .dnsLookupFailed, .secureConnectionFailed, .internationalRoamingOff].map(\.rawValue).contains(code)
    }

    /// What a failure nobody foresaw says. The helper's own words are for the log: they name its options and its bug tracker.
    public static let unexplained = "YouTube sent something this app couldn’t use. Try again in a moment."

    /// The helper's output rather than a sentence of the app's or of YouTube's.
    private static func isHelpers(_ raw: String) -> Bool {
        raw.components(separatedBy: .newlines).contains { line in ["ERROR:", "WARNING:", "Traceback "].contains { line.hasPrefix($0) } }
    }

    /// A feed page's error, beside its cards or in their place.
    public static func pageSummary(_ raw: String) -> String {
        let message = said(raw) ?? unexplained
        if isConnectionMessage(raw) { return unreachable }
        if saysRateLimited(raw) { return rateLimited }
        if saysBotCheck(raw) { return Kind.botCheck.message }
        // YouTube's own notice on the page, passed on by the helper.
        if let notice = message.range(of: "YouTube said: ") { return String(message[notice.upperBound...].prefix(400)) }
        if message.lowercased().contains("does not exist") { return "This page doesn’t exist on YouTube." }
        return isHelpers(raw) ? unexplained : String(message.prefix(400))
    }

    /// YouTube refusing this connection or account for a while, in its words or the helper's. The helper's start "Video
    /// unavailable.", as a removed video's do, but say nothing about the video.
    static func saysRateLimited(_ message: String) -> Bool {
        let lower = message.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        return lower.contains("rate-limited by youtube") || lower.contains("captcha challenge") || lower.contains("content isn't available, try again later")
    }
    /// "Sign in to confirm you're not a bot": asked of a connection, whichever the video.
    static func saysBotCheck(_ message: String) -> Bool {
        message.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").contains("confirm you're not a bot")
    }
    public static let rateLimited = "YouTube is limiting requests from here for now. Try again in a while."

    /// The error's own line, without its prefixes, the video's ID or any address.
    private static func said(_ raw: String) -> String? {
        let lines = raw.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return (lines.last { $0.hasPrefix("ERROR:") } ?? lines.first)?
            .replacingOccurrences(of: "^ERROR:\\s*", with: "", options: .regularExpression)
            .replacingOccurrences(of: "^\\[[^]]+\\]\\s*", with: "", options: .regularExpression)
            .replacingOccurrences(of: "^[A-Za-z0-9_-]{11,24}:\\s+", with: "", options: .regularExpression)
            .replacingOccurrences(of: "https?://[^\\s]+", with: "YouTube", options: .regularExpression)
    }

    /// For the startup log: the cause, or the helper's own words when it's none the app knows. Never an ID or an address.
    public static func logReason(_ raw: String) -> String {
        let message = summary(raw), kind = Kind(message: message)
        return kind == .other ? String((said(raw) ?? message).prefix(160)) : kind.rawValue
    }

    /// What the player says: a check on this connection is got past by signing in, for someone who hasn't.
    public static func summary(_ raw: String, signedIn: Bool) -> String {
        let said = summary(raw)
        return !signedIn && said == Kind.botCheck.message ? Kind.signInNeeded.message : said
    }

    public static func summary(_ raw: String) -> String {
        let message = said(raw) ?? "Playback could not continue. Try again."
        // Ours, naming the channel or the video: kept as it is.
        if message.hasSuffix(paidTail) || message.hasPrefix(skippedHead) { return message }
        let lower = message.lowercased()
        if saysRateLimited(message) { return rateLimited }
        if saysBotCheck(message) { return Kind.botCheck.message }
        // Members-only ahead of paid: a membership's wording can mention a purchase, and a member plays the video.
        if lower.contains("members-only") || lower.contains("members only") || lower.contains("join this channel") { return Kind.membersOnly.message }
        if PaidContent.saysPaid(message) { return Kind.paid.message }
        if lower.contains("private video") || lower.contains("this video is private") { return Kind.privateVideo.message }
        if lower.contains("not connected to the internet") { return Kind.offline.message }
        if lower.contains("confirm your age") || lower.contains("age-restricted") || lower.contains("inappropriate for some users") { return Kind.ageRestricted.message }
        // Ahead of the country: a removal for hate speech ends "Learn more about combating hate speech in your country."
        if lower.contains("has been removed") || lower.contains("account associated with this video has been terminated") { return Kind.removed.message }
        if lower.contains("in your country") || lower.contains("geo restrict") || lower.contains("not available in your") { return Kind.regionBlocked.message }
        if lower.contains("premieres in") || lower.contains("live event will begin") || lower.contains("is upcoming") { return Kind.upcoming.message }
        if lower.contains("no longer available") || lower.contains("this video is unavailable") || lower == "video unavailable" || lower.hasPrefix("video unavailable.") { return Kind.removed.message }
        return isHelpers(raw) ? unexplained : String(message.prefix(400))
    }

    /// Up Next going on past a video: which one, and the first thing its failure says.
    public static func skipped(_ title: String, because message: String) -> String {
        let reason = message.hasSuffix(paidTail) ? paidHeadline(message) : message.components(separatedBy: ". ")[0]
        return skippedHead + title + "”. " + reason + (reason.hasSuffix(".") ? "" : ".")
    }
    private static let skippedHead = "Skipped “"

    /// Why playback failed, read from the message `summary` produced, so the player can offer the one action that helps.
    public enum Kind: String, CaseIterable, Sendable {
        case offline, privateVideo, membersOnly, ageRestricted, regionBlocked, upcoming, justEnded, removed, sessionRejected
        /// YouTube wants a pause before it answers this connection again; signed out, an account.
        case botCheck, signInNeeded
        /// Primetime Channels, a rental or a purchase (`PaidContent`): DRM the app can't play, whoever is signed in.
        case paid
        /// Known only once YouTube has answered: the lists leave out those they can tell (`Stream.isShort`).
        case short
        case other

        /// What the player says; `summary` returns exactly these, which is how `init(message:)` recognises them.
        public var message: String {
            switch self {
            case .offline: "You’re offline. Reconnect, then try again."
            case .privateVideo: "This video is private. Only people its owner invited can watch it."
            case .membersOnly: "This video is for channel members. Only members of this channel can watch it."
            case .ageRestricted: "YouTube asks to confirm your age for this video. Open it on YouTube, signed in to the same account."
            case .regionBlocked: "This video isn’t available in your country."
            case .upcoming: "This video hasn’t started yet. It can play once the premiere or stream begins."
            case .justEnded: "This live stream just ended. YouTube is still preparing the recording, so try again later."
            case .removed: "This video is no longer available on YouTube."
            case .sessionRejected: "YouTube signed you out. Sign in again to keep watching."
            case .botCheck: "YouTube is checking this connection. Try again in a few minutes."
            case .signInNeeded: "YouTube wants you to sign in before it plays this."
            case .paid: FailureMessage.paid(channel: nil, live: false)
            case .short: "This is a Short. FeatherTube doesn’t play square or vertical videos of three minutes or less."
            case .other: ""
            }
        }

        /// Trying again can help: the network, something unexplained, or once signed in. Otherwise the answer won't change.
        public var retryable: Bool { [.offline, .botCheck, .signInNeeded, .sessionRejected, .other].contains(self) }
        /// About this one video (private, removed, members-only, age, region, not started, a Short): every other video still
        /// resolves, so it says nothing about the network or the helper.
        public var videoSpecific: Bool { [.privateVideo, .membersOnly, .ageRestricted, .regionBlocked, .upcoming, .justEnded, .removed, .paid, .short].contains(self) }

        public init(message: String) {
            if message == FailureMessage.unreachable { self = .offline; return }
            if message.hasSuffix(FailureMessage.paidTail) { self = .paid; return }
            self = Self.allCases.first { $0 != .other && $0.message == message } ?? .other
        }
    }
}
