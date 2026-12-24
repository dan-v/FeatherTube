import Foundation

/// What the library asks of the account: whose it is, and the two lists it changes there. Tests stand in one of their own.
@MainActor
protocol LibraryAccount {
    /// Nil when that isn't known: the Keychain didn't answer, which isn't the same as signed out.
    var signedIn: Bool? { get }
    /// The account, the same across its sign-ins.
    var key: String? { get }
    /// This sign-in.
    var fingerprint: String? { get }
    /// Where signing in and out is announced (`FeatherTube.sessionChanged`).
    var announcements: NotificationCenter { get }
    func setWatchLater(videoID: String, saved: Bool) async throws
    func changeSubscription(channelID: String, subscribe: Bool) async throws
}

extension LibraryAccount {
    var announcements: NotificationCenter { .default }
}

struct ConnectedAccount: LibraryAccount {
    nonisolated init() {}
    var signedIn: Bool? { PremiumSession.read() != nil ? true : PremiumSession.unreadable == nil ? false : nil }
    var key: String? { YouTubeAccount.accountKey }
    var fingerprint: String? { YouTubeAccount.sessionFingerprint }
    func setWatchLater(videoID: String, saved: Bool) async throws { try await YouTubeAccount.setWatchLater(videoID: videoID, saved: saved) }
    func changeSubscription(channelID: String, subscribe: Bool) async throws {
        try await YouTubeAccount.changeSubscription(channelID: channelID, subscribe: subscribe)
    }
}
