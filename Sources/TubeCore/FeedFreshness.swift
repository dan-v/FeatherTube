import Foundation

/// A feed says when it was updated only when that's worth reading: it failed, or it's old enough to doubt.
public enum FeedFreshness {
    static let staleAfter: TimeInterval = 3600

    public static func label(updated: Date?, failed: Bool, refreshing: Bool, now: Date = Date()) -> String? {
        guard !refreshing else { return nil }
        let age = updated.map { date -> String in
            let formatter = RelativeDateTimeFormatter(); formatter.dateTimeStyle = .named; formatter.unitsStyle = .full
            return formatter.localizedString(for: date, relativeTo: now)
        }
        if failed { return age.map { "Couldn’t update · Updated \($0)" } ?? "Couldn’t update" }
        guard let updated, let age, now.timeIntervalSince(updated) >= staleAfter else { return nil }
        return "Updated " + age
    }
}
