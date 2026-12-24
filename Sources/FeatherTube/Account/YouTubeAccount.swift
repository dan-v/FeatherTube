import CryptoKit
import Foundation
import TubeCore

/// The signed-in YouTube account. What it reads is in `AccountFeeds`, what it changes in `AccountEdits`, and what watching asks of
/// it in `AccountWatching`; every request goes through its session's `YouTubeClient`. No browser is embedded.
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

    /// Whether cookies copied again from the remembered browser profile are still the signed-in account's. The profile may
    /// have been signed in to someone else since: saved, their session would take over quietly, with the old account's name,
    /// lists and caches still showing, and Watch Later, subscriptions and watch reports going to them.
    /// The same sign-in (SAPISID unchanged) needs no request; otherwise both sessions' account menus are read and compared
    /// (the saved one's may have expired: then the name and handle remembered at sign-in). Only `.same` is saved.
    enum CopiedAccount { case same, other, unknown }
    static func copiedAccount(_ copied: Data) async -> CopiedAccount {
        guard let saved = PremiumSession.read() else { return .unknown }
        if let current = SessionCookies(saved)?.secret, current == SessionCookies(copied)?.secret { return .same }
        guard let fresh = try? await identity(cookies: copied) else { return .unknown }
        let known = try? await identity(cookies: saved)
        let name = known?.name ?? PremiumSession.preferences.string(forKey: PreferenceKey.accountName)
        let handle = known?.handle ?? PremiumSession.preferences.string(forKey: PreferenceKey.accountHandle)
        if let handle, let freshHandle = fresh.handle { return handle == freshHandle ? .same : .other }
        guard let name else { return .unknown }
        return name == fresh.name ? .same : .other
    }
}
