import Foundation
import TubeCore

/// Once a day, at launch and when the app comes back (a Mac left running for weeks still gets its days), a copy of what can't be read again
/// from YouTube (`HistoryStore`: history, queue, dismissed videos and hidden channels) goes into
/// Application Support/Daily Backups/yyyy-MM-dd, the newest seven kept.
/// A store that doesn't read right isn't copied, and while it doesn't, old days aren't removed: a damaged file copied
/// day after day would otherwise push every good copy out. Nor are the copies of a store that went missing (`HistoryStore.copy`).
/// Off the main thread.
enum AutomaticBackup {
    static var folder: URL { DailyBackups.folder(in: AppFolders.support) }
    /// Posted, from any thread, when the store turns out damaged.
    static let foundDamage = Notification.Name("FeatherTube.historyDamaged")
    /// One run at a time: two at once could each see the day due, and one's cleanup could remove the other's copy.
    private static let queue = DispatchQueue(label: "FeatherTube.daily-backup", qos: .utility)
    static func runSoon() { queue.async { runIfDue() } }

    /// What Settings says when the copies have stopped, with why the one tried just now couldn't be made. Nil when all's well.
    static func trouble() async -> String? {
        await withCheckedContinuation { answer in queue.async { answer.resume(returning: trouble(in: AppFolders.support, now: Date())) } }
    }
    static func trouble(in support: URL, now: Date) -> String? {
        let failure = runIfDue(in: support, now: now)
        let manager = FileManager.default, folder = DailyBackups.folder(in: support), store = support.appendingPathComponent(HistoryStore.fileName)
        guard let began = try? manager.attributesOfItem(atPath: store.path)[.creationDate] as? Date else { return nil }
        let copies = ((try? manager.contentsOfDirectory(atPath: folder.path)) ?? []).filter {
            manager.fileExists(atPath: folder.appendingPathComponent($0).appendingPathComponent(HistoryStore.fileName).path)
        }
        guard let since = DailyBackups.stoppedSince(existing: copies, began: began, now: now) else { return nil }
        // The folders are named for days in UTC.
        let day = since.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: .gmt))
        return "No daily copy of your history has been made since \(day)" + (failure.map { ": \($0.localizedDescription)" } ?? ".")
    }

    /// Why today's copy couldn't be made; nil when it was, or none is due.
    @discardableResult static func runIfDue(in support: URL = AppFolders.support, now: Date = Date()) -> (any Error)? {
        let manager = FileManager.default, folder = DailyBackups.folder(in: support), store = support.appendingPathComponent(HistoryStore.fileName)
        guard manager.fileExists(atPath: store.path) else { return nil }
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let existing = try manager.contentsOfDirectory(atPath: folder.path)
            guard DailyBackups.isDue(existing: existing, now: now) else { return nil }
            // The day's name only once it's whole: a copy cut short, by a crash or the power, isn't a day's, and the next launch tries again.
            let unfinished = folder.appendingPathComponent("Unfinished", isDirectory: true), today = folder.appendingPathComponent(DailyBackups.name(for: now), isDirectory: true)
            try? manager.removeItem(at: unfinished)
            defer { try? manager.removeItem(at: unfinished) }
            try manager.createDirectory(at: unfinished, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let lost = try HistoryStore.copy(store, to: unfinished.appendingPathComponent(HistoryStore.fileName))
            try manager.moveItem(at: unfinished, to: today)
            for old in DailyBackups.expired(existing + [today.lastPathComponent], lost: lost) {
                try? manager.removeItem(at: folder.appendingPathComponent(old))
            }
            return nil
        } catch {
            // A missed day isn't worth interrupting anyone for: tomorrow tries again, and Settings says so if they go on (`trouble`).
            FailureLog.note("A daily backup", error)
            if error is HistoryStore.Damaged { NotificationCenter.default.post(name: foundDamage, object: nil) }
            return error
        }
    }
}
