import Foundation
import TubeCore

/// Whether signed-in starts get the account's own answer, Premium's formats (721 "1080p Premium", 141, 258) included, from this
/// process (`MediaEngine`'s account sources): what Settings ▸ Account says when they don't, kept across launches.
@MainActor
enum NativePremium {
    /// A diagnostics count from any thread.
    nonisolated static func note(_ event: String) { Task { @MainActor in FeedDiagnostics.record(event) } }

    /// A playback error that says 403 (the HTTP status, or CoreMedia's -12660 "HTTP 403: Forbidden") on a stream one of the
    /// player clients gave: URLs refused partway through, the way YouTube enforces a proof-of-origin token.
    static func noteForbiddenIfTV(_ stream: Stream?, statusCodes: [Int], message: String) {
        // The helper's don't say whose they are.
        guard let stream, let source = stream.source ?? (stream.servedByTVClient ? PlayerSource(.tvSamsung, account: true).name : nil),
              statusCodes.contains(where: { $0 == 403 || $0 == -12660 }) || message.contains("403") else { return }
        _ = refused(stream, by: source)
    }

    /// A stream's files refused before anything of them was read. True if it was only just given: that's its source's doing, so
    /// resolving again asks the next one. One from a while ago may be signed for an address the Mac no longer has.
    static func refusedAtStart(_ stream: Stream, now: Date = Date()) -> Bool {
        guard let source = stream.source, now.timeIntervalSince(stream.answeredAt) < 60 else { return false }
        return refused(stream, by: source)
    }

    private static func refused(_ stream: Stream, by source: String) -> Bool {
        // Run-out addresses answer 403 too, whoever asks.
        guard !stream.hasExpired else { return false }
        return MediaEngine.shared.refused(source, fromAccount: !stream.withoutAccount && PremiumSession.read() != nil, answered: stream.answeredAt)
    }

    /// YouTube's current player is one this solver can't read: every signed-in start falls back to formats without Premium's.
    /// Kept until a player is read again, and said in Settings ▸ Account.
    nonisolated static let unreadableKey = "nativePremiumUnreadablePlayer"
    nonisolated static func noteUnreadablePlayer(_ version: String) {
        UserDefaults.standard.set(["version": version, "date": Date()], forKey: unreadableKey)
    }
    /// Since when, if it's so now.
    static var unreadablePlayerSince: Date? {
        guard let entry = UserDefaults.standard.dictionary(forKey: unreadableKey), let date = entry["date"] as? Date else { return nil }
        return date
    }

    /// The path's own answers lately (`PremiumHealth`), kept across launches and said in Settings ▸ Account when it's broken.
    static let healthKey = "nativePremiumHealth"
    static var health: PremiumHealth {
        get { UserDefaults.standard.data(forKey: healthKey).flatMap { try? JSONDecoder().decode(PremiumHealth.self, from: $0) } ?? PremiumHealth() }
        set { if let data = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(data, forKey: healthKey) } }
    }
    /// The last answer counted as served wasn't usable after all.
    static func revokeHealth(_ reason: String) {
        var record = health
        record.revoke(reason, at: Date())
        health = record
    }
    static func noteHealth(failure: String?) {
        var record = health
        if let failure { record.failed(failure, at: Date()) } else { record.served(at: Date()) }
        health = record
    }
}
