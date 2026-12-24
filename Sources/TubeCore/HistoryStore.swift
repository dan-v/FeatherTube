import Foundation
import SQLite3

/// What this Mac has that YouTube doesn't: everything watched and where it stopped, the queue, dismissed videos and hidden channels, in
/// `history.sqlite`. Each change is one small write off the main thread, in the file for good as soon as it's made, so neither a crash nor
/// a kill costs more than the change being made.
///
/// A file that can't be read (damaged, or a newer version's) is never written to: the app goes on without it, says so, and tries it
/// again when it's come back to. Only a restore sets a file aside, and it keeps it.
///
/// A new file is begun when there's none. The daily copies beside it tell a first launch from a file that went missing: then it's said,
/// the copies stay, and what they had brought over from earlier files isn't brought over again.
public final class HistoryStore: @unchecked Sendable {
    public struct Contents: Sendable {
        public var playback: PlaybackState
        public var personal: PersonalState
        public init(playback: PlaybackState = PlaybackState(), personal: PersonalState = PersonalState()) { self.playback = playback; self.personal = personal }
        /// This with another's, this one's first (`PlaybackState.merged`).
        public func merged(with other: Contents) -> Contents { Contents(playback: playback.merged(with: other.playback), personal: personal.merged(with: other.personal)) }
    }

    public enum Change: Sendable {
        case watched(WatchRecord)
        case forgotten(id: String)
        /// The whole queue as it now is; only the places that differ are written.
        case queue([FeedVideo])
        /// Newest first.
        case dismissed([String])
        case undismissed([String])
        case hidden(Channel)
        case shown(id: String)
    }

    /// How things stand: something to tell the user, and whether changes are being kept.
    public struct Condition: Sendable, Equatable {
        public var message: String?
        /// The file that couldn't be read, while changes aren't being saved.
        public var unsaved: URL?
        /// Something couldn't be read that may be later: `retry` is worth calling.
        public var retries = false
        public init(message: String? = nil, unsaved: URL? = nil, retries: Bool = false) { self.message = message; self.unsaved = unsaved; self.retries = retries }
    }

    public static let fileName = "history.sqlite"
    static let version = 1

    public let url: URL
    /// The folder `playback.json` and `personal.json` are in, if they're to be brought over.
    private let earlier: URL?
    /// Everything below is only touched here.
    private let queue = DispatchQueue(label: "FeatherTube.history", qos: .userInitiated)
    private var database: Database?
    private var contents = Contents()
    private var condition = Condition()
    /// The queue as the file has it.
    private var storedQueue: [FeedVideo] = []
    /// Changes that couldn't be written (a full disk), tried again before the next one and on `flush`.
    private var waiting: [Change] = []
    private var failing = false
    private var failed: (@Sendable (String) -> Void)?
    /// Runs as the earlier files' contents are about to be made permanent; tests stop it there.
    private let beforeImportCommits: (@Sendable () throws -> Void)?

    /// Starts reading at once, beside whatever else the launch does; `load` waits for it.
    public convenience init(folder: URL) { self.init(url: folder.appendingPathComponent(Self.fileName), earlierFilesIn: folder) }

    /// One file and nothing else, for a benchmark's own.
    public convenience init(only file: URL) { self.init(url: file, earlierFilesIn: nil) }

    init(url: URL, earlierFilesIn earlier: URL?, beforeImportCommits: (@Sendable () throws -> Void)? = nil) {
        self.url = url; self.earlier = earlier; self.beforeImportCommits = beforeImportCommits
        queue.async { self.open() }
    }

    // MARK: For the app

    /// What was saved. The store doesn't keep history once it's handed over, so ask for that once.
    public func load() -> (contents: Contents, condition: Condition) {
        queue.sync {
            defer { contents.playback = PlaybackState() }
            return (contents, condition)
        }
    }

    /// `message` hears about a change that couldn't be written, once until one can be again.
    public func onFailure(_ message: @escaping @Sendable (String) -> Void) { queue.async { self.failed = message } }

    public func save(_ change: Change) {
        queue.async { [self] in
            // With no file to write to, what's in memory joins it once there is one (`retry`).
            guard database != nil else { return }
            // One place per video is enough to wait with.
            if case .watched(let record) = change, !waiting.isEmpty {
                waiting.removeAll { if case .watched(let earlier) = $0 { earlier.id == record.id } else { false } }
            }
            waiting.append(change)
            writeWaiting()
        }
    }

    /// Waits for every change made so far to be in the file.
    public func flush() {
        queue.sync {
            writeWaiting()
            try? database?.checkpoint()
        }
    }

    /// Tries again what couldn't be read, `mine` being what the app has in memory. Returns everything there is now, already saved, or
    /// nil when nothing came of it.
    public func retry(mine: Contents) -> (contents: Contents, condition: Condition)? {
        queue.sync {
            writeWaiting()
            guard condition.retries, waiting.isEmpty else { return nil }
            let wasOpen = database != nil, before = (database, condition, storedQueue)
            open()
            defer { contents.playback = PlaybackState() }
            // Nothing came of it: a store that was being saved to still is.
            guard database != nil else { (database, condition, storedQueue) = before; return nil }
            guard !wasOpen else {
                // Only an earlier file was missing; what's in memory was being saved all along.
                return condition == before.1 ? nil : (contents, condition)
            }
            contents = mine.merged(with: contents)
            do { try database?.transaction { try replaceEverything(with: contents) } }
            catch { (database, condition, storedQueue) = before; return nil }
            return (contents, condition)
        }
    }

    /// Everything replaced at once, for a restore, what was there kept in `folder`. If it fails nothing has changed. This is also the way
    /// out of a damaged file, whether it can't be read or only turns out so here: it's moved to `folder` and a new one begun. `merged`: `new` holds what was here too, so an
    /// earlier file still to be brought over is; otherwise it stays out.
    public func replace(with new: Contents, merged: Bool, keepingOldIn folder: URL) throws {
        try queue.sync {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let kept = folder.appendingPathComponent(url.lastPathComponent)
            if database == nil {
                try beginAgain(with: new, merged: merged, keepingOldAt: kept)
            } else {
                do {
                    writeWaiting()
                    try database?.copy(to: kept)
                    try fill(with: new, merged: merged)
                } catch let failure as Database.Failure where failure.isDamage {
                    try? FileManager.default.removeItem(at: kept)
                    try beginAgain(with: new, merged: merged, keepingOldAt: kept)
                }
            }
            waiting = []; failing = false
            condition = Condition(retries: merged && condition.retries)
        }
    }

    private func fill(with new: Contents, merged: Bool) throws {
        let queue = storedQueue
        do {
            try database?.transaction {
                try replaceEverything(with: new)
                if !merged { try leaveEarlierFiles() }
                try database?.run("DELETE FROM brought_over WHERE file = ?", [Self.lost])
            }
        } catch { storedQueue = queue; throw error }
    }

    /// The file moved to `kept` and a new one begun in its place. If that fails the old one is back, open if it was.
    private func beginAgain(with new: Contents, merged: Bool, keepingOldAt kept: URL) throws {
        let wasOpen = database != nil
        database = nil   // closed before it's moved
        do {
            try Self.move(url, to: kept)
            do {
                database = try openFile()
                try fill(with: new, merged: merged)
            } catch {
                database = nil
                // All of the new one first: its log beside the old file would be read as the old file's.
                for part in Self.parts(of: url) { try? FileManager.default.removeItem(at: part) }
                try? Self.move(kept, to: url)
                throw error
            }
        } catch {
            if wasOpen { database = try? openFile() }
            throw error
        }
    }

    // MARK: Opening

    private func open() {
        do {
            condition = Condition()
            if database == nil {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                database = try openFile { day in
                    self.say("Your history was missing, so a new one was begun. Settings ▸ Your Data ▸ Restore brings it back from Daily Backups; the last copy is \(day)’s.")
                }
            }
            contents = try database.map(Self.stored) ?? Contents()
        } catch {
            database = nil; contents = Contents()
            let reason = (error as? NewerVersion) != nil ? "was saved by a newer version of the app" : "couldn’t be read"
            condition = Condition(message: "Your history and Up Next \(reason), so changes won’t be saved. The file has been kept.", unsaved: url, retries: true)
            return
        }
        if let earlier { bringOver(from: earlier) }
        storedQueue = contents.playback.queue
    }

    struct NewerVersion: LocalizedError { var errorDescription: String? { "It was saved by a newer version of the app." } }

    /// `foundGone`: told the last copy's day when a new file is begun although there was one before; nil when a restore begins it.
    private func openFile(foundGone: ((String) -> Void)? = nil) throws -> Database {
        let database = try Database(url: url)
        let version = try database.version()
        guard version <= Self.version else { throw NewerVersion() }
        try database.useLog()
        guard version == 0 else { return database }
        let last = lastCopy()
        try database.transaction {
            try database.execute(Self.schema)
            guard let last else { return }
            for (file, outcome, size, modified) in last.broughtOver { try note(file, outcome, size: size, modified: modified, in: database) }
            if foundGone != nil { try note(Self.lost, Self.lost, size: 0, modified: Date().timeIntervalSinceReferenceDate, in: database) }
        }
        if let last { foundGone?(last.day) }
        return database
    }

    /// `brought_over`'s note that this file was begun in place of one that went missing, until something is restored.
    private static let lost = "lost"

    /// The newest daily copy that opens, and what it had brought over.
    private func lastCopy() -> (day: String, broughtOver: [(String, String, Int, Double)])? {
        guard let earlier else { return nil }
        let folder = DailyBackups.folder(in: earlier)
        for day in DailyBackups.snapshots((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).reversed() {
            let copy = folder.appendingPathComponent(day).appendingPathComponent(Self.fileName)
            if let database = try? Database(url: copy, .readOnly),
               let broughtOver = try? database.rows("SELECT file, outcome, size, modified FROM brought_over WHERE file <> ?", [Self.lost], { ($0.text(0), $0.text(1), $0.int(2), $0.double(3)) }) {
                return (day, broughtOver)
            }
        }
        return nil
    }

    private static let schema = """
        CREATE TABLE watched(\(FeedVideo.columnTypes), seconds REAL NOT NULL, completed INTEGER NOT NULL, finished REAL, settled INTEGER,
            updated REAL NOT NULL, PRIMARY KEY(id)) STRICT;
        CREATE TABLE queue(place INTEGER PRIMARY KEY, \(FeedVideo.columnTypes)) STRICT;
        CREATE TABLE dismissed(number INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE) STRICT;
        CREATE TABLE hidden(number INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE, title TEXT NOT NULL, avatar TEXT) STRICT;
        CREATE TABLE brought_over(file TEXT PRIMARY KEY, outcome TEXT NOT NULL, size INTEGER NOT NULL, modified REAL NOT NULL) STRICT;
        PRAGMA user_version = \(version);
        """

    private static func stored(in database: Database) throws -> Contents {
        let videoColumns = FeedVideo.columns.joined(separator: ", "), next = Int32(FeedVideo.columns.count)
        let history = try database.rows("SELECT \(videoColumns), seconds, completed, finished, settled, updated FROM watched ORDER BY updated DESC") { row in
            WatchRecord(video: FeedVideo(row), seconds: row.double(next), completed: row.int(next + 1) != 0, finishedAt: row.optional(next + 2, row.date),
                        completionEligible: row.bool(next + 3), updatedAt: row.date(next + 4))
        }
        let queue = try database.rows("SELECT \(videoColumns) FROM queue ORDER BY place") { FeedVideo($0) }
        let dismissed = try database.rows("SELECT id FROM dismissed ORDER BY number DESC") { $0.text(0) }
        var personal = PersonalState()
        personal.hiddenChannels = try database.rows("SELECT id, title, avatar FROM hidden ORDER BY number") { Channel($0) }
        return Contents(playback: PlaybackState(storedQueue: queue, history: history, dismissed: dismissed), personal: personal)
    }

    // MARK: The files from before there was a database

    private enum EarlierFile: String, CaseIterable { case playback = "playback.json", personal = "personal.json" }
    private enum Outcome: String {
        case done
        /// Damaged. Looked at again only if the file changes, so it's said once and a good copy put in its place is taken up.
        case refused
        /// A restore replaced everything while the file couldn't be read.
        case left
    }
    private struct ImportFailure: LocalizedError { let errorDescription: String? }

    /// Reads `playback.json` and `personal.json` once, joins them to what's stored in one transaction and checks what went in against what
    /// was read. The files themselves are only ever read. If anything stops it the store is as it was, and the next launch does it again.
    private func bringOver(from folder: URL) {
        guard let database else { return }
        var found = Contents(), read: [(EarlierFile, size: Int, modified: Double)] = [], unreadable = 0
        for file in EarlierFile.allCases {
            let source = folder.appendingPathComponent(file.rawValue)
            guard let facts = Self.facts(of: source) else { continue }
            let known: (String, Int, Double)?
            // Not knowing isn't a no: brought over twice, what was removed since would be back.
            do { known = try database.first("SELECT outcome, size, modified FROM brought_over WHERE file = ?", [file.rawValue]) { ($0.text(0), $0.int(1), $0.double(2)) } }
            catch { condition.retries = true; continue }
            if let known, known.1 == facts.size && known.2 == facts.modified { continue }
            // Brought over before and written since, by an older version used again: only what was watched since then is news.
            let since = known.flatMap { $0.0 == Outcome.refused.rawValue ? nil : Date(timeIntervalSinceReferenceDate: $0.2) }
            if since != nil, file != .playback { continue }
            let data: Data
            do { data = try Data(contentsOf: source) }
            catch {
                // Locked, or not ours to read just now: nothing is known about it, so it's tried again.
                say("Your earlier \(Self.describe(file)) can’t be read right now. The file is kept, and it’s tried again when you come back to the app.")
                condition.retries = true
                continue
            }
            do {
                switch file {
                case .playback:
                    let saved = try JSONDecoder().decode(PlaybackState.Saved.self, from: data)
                    found.playback = since.map { since in PlaybackState(history: saved.state.history.filter { $0.updatedAt > since }) } ?? saved.state
                    unreadable += saved.unreadable
                case .personal:
                    found.personal = try JSONDecoder().decode(PersonalState.self, from: data)
                    found.personal.validate()
                }
                read.append((file, facts.size, facts.modified))
            } catch {
                say("Your earlier \(Self.describe(file)) couldn’t be read: \(file.rawValue) is damaged. The file has been kept.")
                try? note(file.rawValue, since == nil ? Outcome.refused.rawValue : Outcome.done.rawValue, size: facts.size, modified: facts.modified, in: database)
            }
        }
        guard !read.isEmpty else { return }
        let joined = contents.merged(with: found)
        do {
            try database.transaction {
                try replaceEverything(with: joined)
                for file in read { try note(file.0.rawValue, Outcome.done.rawValue, size: file.size, modified: file.modified, in: database) }
                try Self.compare(try Self.stored(in: database), with: joined, including: found)
                try beforeImportCommits?()
            }
            try? database.checkpoint()
            contents = joined
            if unreadable > 0 {
                say("\(unreadable) \(unreadable == 1 ? "entry" : "entries") of your earlier history and Up Next couldn’t be read. Everything else is here, and the file has been kept.")
            }
        } catch {
            // What was read still shows. Saving to a store without it would leave it behind, so nothing is saved until this works.
            self.database = nil
            contents = joined
            condition = Condition(message: "Your earlier history couldn’t be moved to where it’s kept now, so changes won’t be saved. The files have been kept. \(error.localizedDescription)",
                                  unsaved: folder.appendingPathComponent(read[0].0.rawValue), retries: true)
        }
    }

    /// Every record, place, date and order as it was read.
    private static func compare(_ stored: Contents, with expected: Contents, including found: Contents) throws {
        func check(_ same: Bool, _ what: String) throws { if !same { throw ImportFailure(errorDescription: "The \(what) didn’t come back the same.") } }
        try check(stored.playback.history.count == expected.playback.history.count
                  && expected.playback.history.allSatisfy { stored.playback.record(for: $0.id) == $0 }, "history")
        try check(found.playback.history.allSatisfy { stored.playback.record(for: $0.id) != nil }, "history")
        try check(stored.playback.queue == expected.playback.queue, "queue")
        try check(stored.playback.dismissed == expected.playback.dismissed, "list of dismissed videos")
        try check(stored.personal.hiddenChannels == expected.personal.hiddenChannels, "list of hidden channels")
    }

    /// After a restore, a file that was never brought over stays out.
    private func leaveEarlierFiles() throws {
        guard let earlier, let database else { return }
        for file in EarlierFile.allCases {
            guard let facts = Self.facts(of: earlier.appendingPathComponent(file.rawValue)) else { continue }
            try note(file.rawValue, Outcome.left.rawValue, size: facts.size, modified: facts.modified, in: database)
        }
    }

    private func note(_ file: String, _ outcome: String, size: Int, modified: Double, in database: Database) throws {
        try database.run("INSERT OR REPLACE INTO brought_over(file, outcome, size, modified) VALUES (?, ?, ?, ?)", [file, outcome, size, modified])
    }

    private static func facts(of url: URL) -> (size: Int, modified: Double)? {
        guard let facts = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return ((facts[.size] as? Int) ?? 0, (facts[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0)
    }

    private static func describe(_ file: EarlierFile) -> String { file == .playback ? "history and Up Next" : "list of hidden channels" }
    private func say(_ message: String) { condition.message = [condition.message, message].compactMap { $0 }.joined(separator: " ") }

    // MARK: Writing

    /// Said when a file that opened turns out damaged.
    public static let damaged = "the file is damaged. Restore a copy from Daily Backups in Settings ▸ Your Data, with Merge, and what’s here stays."

    private func writeWaiting() {
        while let change = waiting.first {
            do {
                try write(change)
                waiting.removeFirst(); failing = false
            } catch {
                if !failing { failing = true; failed?((error as? Database.Failure)?.isDamage == true ? Self.damaged : error.localizedDescription) }
                // A change the store will never take mustn't keep every later one waiting behind it.
                guard let failure = error as? Database.Failure, [SQLITE_CONSTRAINT, SQLITE_MISMATCH, SQLITE_TOOBIG].contains(failure.primary) else { return }
                waiting.removeFirst()
            }
        }
    }

    private func write(_ change: Change) throws {
        guard let database else { return }
        switch change {
        case .watched(let record): try put(record, in: database)
        case .forgotten(let id): try database.run("DELETE FROM watched WHERE id = ?", [id])
        case .queue(let videos):
            try database.transaction { try put(queue: videos, over: storedQueue, in: database) }
            storedQueue = videos
        case .dismissed(let ids):
            try database.transaction {
                for id in ids.reversed() { try database.run("INSERT OR IGNORE INTO dismissed(id) VALUES (?)", [id]) }
                try database.run("DELETE FROM dismissed WHERE number <= (SELECT number FROM dismissed ORDER BY number DESC LIMIT 1 OFFSET ?)", [PlaybackState.dismissedLimit])
            }
        case .undismissed(let ids):
            try database.transaction { for id in ids { try database.run("DELETE FROM dismissed WHERE id = ?", [id]) } }
        case .hidden(let channel): try put(hidden: channel, in: database)
        case .shown(let id): try database.run("DELETE FROM hidden WHERE id = ?", [id])
        }
    }

    private static let putRecord: String = {
        let columns = FeedVideo.columns + ["seconds", "completed", "finished", "settled", "updated"]
        return "INSERT INTO watched(\(columns.joined(separator: ", "))) VALUES (\(placeholders(columns.count))) ON CONFLICT(id) DO UPDATE SET "
            + columns.dropFirst().map { "\($0) = excluded.\($0)" }.joined(separator: ", ")
    }()
    private func put(_ record: WatchRecord, in database: Database) throws {
        try database.run(Self.putRecord, record.video.values + [record.seconds, record.completed, record.finishedAt, record.completionEligible, record.updatedAt] as [any DatabaseValue])
    }

    private static let putQueued = "INSERT OR REPLACE INTO queue(place, \(FeedVideo.columns.joined(separator: ", "))) VALUES (?, \(placeholders(FeedVideo.columns.count)))"
    private func put(queue videos: [FeedVideo], over old: [FeedVideo], in database: Database) throws {
        for (place, video) in videos.enumerated() where place >= old.count || old[place] != video {
            try database.run(Self.putQueued, [place] + video.values)
        }
        if videos.count < old.count { try database.run("DELETE FROM queue WHERE place >= ?", [videos.count]) }
    }

    /// Hidden again, a channel goes to the end, as it does in the list.
    private func put(hidden channel: Channel, in database: Database) throws {
        try database.run("INSERT OR REPLACE INTO hidden(id, title, avatar) VALUES (?, ?, ?)", [channel.id, channel.title, channel.avatarURL])
    }

    /// Inside a transaction.
    private func replaceEverything(with new: Contents) throws {
        guard let database else { return }
        try database.execute("DELETE FROM watched; DELETE FROM queue; DELETE FROM dismissed; DELETE FROM hidden")
        for record in new.playback.history { try put(record, in: database) }
        try put(queue: new.playback.queue, over: [], in: database)
        for id in new.playback.dismissed.reversed() { try database.run("INSERT INTO dismissed(id) VALUES (?)", [id]) }
        for channel in new.personal.hiddenChannels { try put(hidden: channel, in: database) }
        storedQueue = new.playback.queue
    }

    // MARK: Copies

    /// A database and the log files that belong to it.
    private static func parts(of url: URL) -> [URL] { ["", "-wal", "-shm"].map { URL(fileURLWithPath: url.path + $0) } }

    /// All its parts, or none.
    private static func move(_ url: URL, to destination: URL) throws {
        var moved: [(from: URL, to: URL)] = []
        do {
            for (from, to) in zip(parts(of: url), parts(of: destination)) where FileManager.default.fileExists(atPath: from.path) {
                try FileManager.default.moveItem(at: from, to: to)
                moved.append((from, to))
            }
        } catch {
            for part in moved { try? FileManager.default.moveItem(at: part.to, to: part.from) }
            throw error
        }
    }

    /// What a copy holds (a daily one, or one a restore set aside), for restoring it. The copy isn't changed.
    public static func read(_ copy: URL) throws -> Contents {
        let database = try Database(url: copy, .readOnly), version = try database.version()
        guard version <= Self.version else { throw Database.Failure(code: SQLITE_MISMATCH, message: "This copy was saved by a newer version of the app.") }
        guard version > 0 else { throw Database.Failure(code: SQLITE_MISMATCH, message: "This isn’t a copy of FeatherTube’s history.") }
        return try stored(in: database)
    }

    public struct Damaged: LocalizedError { public var errorDescription: String? { HistoryStore.damaged } }

    /// A whole, checked copy of the store at `url`, made beside whatever is using it. Throws, leaving nothing, when it doesn't read right:
    /// `Damaged` when that's the file's own fault, `NewerVersion` when it's this app's. Returns when the store was begun in place of one that went missing, if it was.
    public static func copy(_ url: URL, to destination: URL) throws -> Date? {
        do {
            let database = try Database(url: url, .existing)
            let verdict = try database.first("PRAGMA quick_check(1)") { $0.text(0) }
            guard verdict == "ok" else { throw Damaged() }
            // What this version can't read, it can't restore: such a copy would only push out one that it can.
            guard try database.version() <= Self.version else { throw NewerVersion() }
            _ = try stored(in: database)
            try database.copy(to: destination)
            return try database.first("SELECT modified FROM brought_over WHERE file = ?", [lost]) { $0.date(0) }
        } catch let failure as Database.Failure where failure.isDamage { throw Damaged() }
    }
}

extension Database {
    /// One file with everything in it and no log.
    func copy(to destination: URL) throws {
        try run("VACUUM INTO ?", [destination.path])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
    }
}
