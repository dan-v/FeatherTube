import CryptoKit
import Foundation
import TubeCore

/// The signed-in YouTube account. What it reads is in `AccountFeeds`, what it changes in `AccountEdits`, and what watching asks of
/// it in `AccountWatching`; every request goes through its session's `YouTubeClient`.
@MainActor
enum YouTubeAccount {
    /// Everything read for one sign-in. Signing out or changing account replaces it whole, so nothing of the last one is left.
    @MainActor final class Session {
        let client: YouTubeClient
        let watchAnswers: WatchAnswers
        var playerRead: PlayerRead?
        var historyPaused: (value: Bool?, at: Date)?

        fileprivate init() {
            let client = YouTubeClient(transport: makeTransport())
            self.client = client
            watchAnswers = WatchAnswers { videoID in
                let asked = Date()
                return try await client.ask("next", ["videoId": videoID]) { WatchAnswer($0, videoID: videoID, asked: asked) }
            }
        }
    }
    private(set) static var session = Session()
    static var client: YouTubeClient { session.client }
    /// The network. Tests put their own in its place.
    static var makeTransport: @MainActor () -> any Transport = { YouTubeTransport() }

    static func invalidateSession() {
        session.client.close()
        session = Session()
        AccountContext.forget()
        PremiumSession.preferences.removeObject(forKey: historyPausedKey)
        AccountPlayback.forget()
    }

    // MARK: Whose it is

    /// Who is signed in, for what's kept per account (the sidebar's subscriptions): the handle remembered at sign-in when
    /// there is one, which a fresh sign-in to the same account keeps (its cookies are new); otherwise the session's
    /// fingerprint. A hash either way; nil signed out.
    static var accountKey: String? {
        guard let fingerprint = sessionFingerprint else { return nil }
        guard let handle = PremiumSession.preferences.string(forKey: PreferenceKey.accountHandle), !handle.isEmpty else { return fingerprint }
        return SHA256.hash(data: Data(("handle#" + handle).utf8)).map { String(format: "%02x", $0) }.joined()
    }
    /// This sign-in's fingerprint; nil signed out.
    static var sessionFingerprint: String? { PremiumSession.read().flatMap { SessionCookies($0)?.fingerprint } }

    /// Whose session a browser's copied cookies are, before anything is saved.
    static func identity(cookies: Data) async throws -> AccountIdentity { try await client.identity(cookies: cookies) }
}
