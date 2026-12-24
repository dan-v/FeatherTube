import Foundation
import Testing
@testable import TubeCore

/// A folder of the test's own, gone with it.
final class ScratchFolder: Sendable {
    let url = URL.temporaryDirectory.appending(path: "store-\(UUID())", directoryHint: .isDirectory)
    init() { try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }
    func file(_ name: String) -> URL { url.appending(path: name) }
    func write(_ text: String, to name: String) { try! Data(text.utf8).write(to: file(name)) }
}

extension WatchRecord {
    static func sample(_ n: Int, seconds: Double = 60, duration: Double? = 600) -> WatchRecord {
        WatchRecord(video: .sample(n, duration: duration), seconds: seconds, completed: false, updatedAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(n) / 3))
    }
}

@Suite struct HistoryStoreTests {
    let folder = ScratchFolder()
    var file: URL { folder.file(HistoryStore.fileName) }
    func store() -> HistoryStore { HistoryStore(folder: folder.url) }
    /// What the next launch finds.
    func reopened() -> HistoryStore.Contents { store().load().contents }

    @Test func aNewFolderStartsEmptyAndKept() {
        let (contents, condition) = store().load()
        #expect(contents.playback.history.isEmpty && contents.playback.queue.isEmpty && contents.personal.hiddenChannels.isEmpty)
        #expect(condition == .init())
    }

    @Test func onlyThisUserCanReadIt() throws {
        let store = store()
        store.save(.watched(.sample(1))); store.flush()
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.url.path) where !name.hasSuffix("-shm") {
            let permissions = try FileManager.default.attributesOfItem(atPath: folder.file(name).path)[.posixPermissions] as? Int
            #expect(permissions == 0o600, Comment(rawValue: name))
        }
    }

    // MARK: Every kind of change, across a launch

    @Test func aRecordComesBackExactly() {
        let odd = FeedVideo(id: "dQw4w9WgXcQ", title: "Ünï\u{0}code 🎬 'quoted'; DROP TABLE watched", channelID: "", channelTitle: "", duration: 0.1 + 0.2, timestamp: -1.5,
                            avatarURL: URL(string: "https://yt3.ggpht.com/a%20b?x=1&y=é"), thumbnailURL: nil, timestampResolution: 3_600, membersOnly: false, live: true, views: "1.2M views")
        let records = [WatchRecord(video: odd, seconds: 1 / 3, completed: true, updatedAt: Date(timeIntervalSince1970: 1_712_345_678.123_456), completionEligible: false,
                                   finishedAt: Date(timeIntervalSince1970: 1_712_000_000.987_654)),
                       .sample(2, duration: nil),
                       // As files from before finishing was dated have it.
                       WatchRecord(video: .sample(3), seconds: 5, completed: true, finishedAt: nil, completionEligible: nil, updatedAt: Date(timeIntervalSinceReferenceDate: 0.1))]
        let store = store()
        records.forEach { store.save(.watched($0)) }
        store.flush()
        let history = reopened().playback.history
        #expect(Set(history) == Set(records) && history.count == 3)
        #expect(history.map(\.updatedAt) == history.map(\.updatedAt).sorted(by: >), "newest first")
    }

    @Test func aLaterPlaceReplacesTheEarlierOne() {
        let store = store()
        store.save(.watched(.sample(1, seconds: 60))); store.save(.watched(.sample(2))); store.save(.watched(.sample(1, seconds: 90)))
        store.save(.forgotten(id: FeedVideo.sample(2).id))
        store.flush()
        let playback = reopened().playback
        #expect(playback.history.count == 1 && playback.resumePosition(for: FeedVideo.sample(1).id) == 90)
    }

    @Test func theQueueKeepsItsOrderThroughEveryKindOfEdit() {
        let store = store()
        var state = PlaybackState()
        func saved(_ what: Comment, _ edit: (inout PlaybackState) -> Void) {
            edit(&state); store.save(.queue(state.queue)); store.flush()
            #expect(reopened().playback.queue == state.queue, what)
        }
        saved("added") { state in (1...5).forEach { state.enqueue(.sample($0)) } }
        saved("next") { $0.apply(.insert(.sample(6), at: 0)) }
        saved("moved") { $0.apply(.move(id: FeedVideo.sample(2).id, to: 4)) }
        saved("played") { _ = $0.takeQueuedVideo(id: FeedVideo.sample(6).id) }
        saved("retitled in place") { state in state.replaceQueue(with: state.queue.map { $0.id == FeedVideo.sample(3).id ? .sample(3, duration: 5) : $0 }) }
        saved("cleared") { $0.replaceQueue(with: []) }
        saved("restored") { $0.replaceQueue(with: [.sample(9), .sample(1)]) }
    }

    @Test func dismissedVideosKeepTheirOrderAndLimit() {
        let store = store()
        var state = PlaybackState()
        func dismiss(_ numbers: ClosedRange<Int>) { store.save(.dismissed(state.dismiss(numbers.map { FeedVideo.sample($0).id }))) }
        dismiss(1...3); dismiss(4...5)
        state.undismiss([FeedVideo.sample(2).id]); store.save(.undismissed([FeedVideo.sample(2).id]))
        store.flush()
        #expect(reopened().playback.dismissed == state.dismissed && state.dismissed.first == FeedVideo.sample(4).id)
        dismiss(10...2_100)
        store.flush()
        let kept = reopened().playback
        #expect(kept.dismissed == state.dismissed && kept.dismissed.count == PlaybackState.dismissedLimit)
        #expect(kept.isDismissed(FeedVideo.sample(10).id) && !kept.isDismissed(FeedVideo.sample(1).id))
    }

    @Test func hiddenChannels() {
        let store = store(), one = Channel(id: "UC" + String(repeating: "a", count: 22), title: "One", avatarURL: URL(string: "https://x.invalid/a")), two = Channel(id: "UC" + String(repeating: "b", count: 22), title: "Two")
        store.save(.hidden(one)); store.save(.hidden(two)); store.save(.hidden(one)); store.flush()
        #expect(reopened().personal.hiddenChannels == [two, one])
        store.save(.shown(id: two.id)); store.flush()
        #expect(reopened().personal.hiddenChannels == [one])
    }

    // MARK: Ending at any moment

    /// The files as they are on disk at this moment, which is all a killed app leaves: opened as the next launch would.
    private func asIfKilled(cuttingLogAt length: Int? = nil) throws -> HistoryStore.Contents {
        let after = ScratchFolder()
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.url.path) where !name.hasSuffix("-shm") {
            var bytes = try Data(contentsOf: folder.file(name))
            if let length, name.hasSuffix("-wal") { bytes = bytes.prefix(length) }
            try bytes.write(to: after.file(name))
        }
        let (contents, condition) = HistoryStore(folder: after.url).load()
        #expect(condition == .init())
        return contents
    }

    @Test func aKillLosesNothingAlreadySaved() async throws {
        let store = store()
        for n in 1...50 { store.save(.watched(.sample(n))) }
        _ = store.load()   // the changes ahead of it are made; nothing is flushed or closed
        #expect(try asIfKilled().playback.history.count == 50)
    }

    /// Whatever part of the log reached the disk, what's there is some moment the app was really in: whole queues, records in the order
    /// they were saved, never half a change.
    @Test func aLogCutAnywhereIsAnEarlierMoment() throws {
        let store = store()
        store.flush()
        for n in 1...12 {
            store.save(.watched(.sample(n)))
            store.save(.queue((1...n).map { .sample($0) }))
        }
        _ = store.load()
        let log = try Data(contentsOf: folder.file(HistoryStore.fileName + "-wal")).count
        #expect(log > 100_000)
        var seen = Set<Int>()
        for length in stride(from: 0, through: log, by: 7_919) {
            let playback = try asIfKilled(cuttingLogAt: length).playback, count = playback.history.count
            #expect(playback.history.map(\.id) == (0..<count).map { FeedVideo.sample(count - $0).id })
            #expect(playback.queue.map(\.id) == playback.queue.indices.map { FeedVideo.sample($0 + 1).id })
            #expect(playback.queue.count == count || playback.queue.count == count - 1)
            seen.insert(count)
        }
        #expect(seen.count > 5, "it was cut in many places: \(seen.sorted())")
    }

    @Test func quittingLeavesOneFile() throws {
        do {
            let store = store()
            store.save(.watched(.sample(1))); store.flush()
        }
        #expect(try Data(contentsOf: file).count > 0)
        #expect(((try? Data(contentsOf: folder.file(HistoryStore.fileName + "-wal"))) ?? Data()).isEmpty, "a copy of the file alone has everything")
    }

    // MARK: Failing

    /// A disk that refuses for a while: said once, and everything is there once it can be written.
    @Test func whatCouldNotBeWrittenIsWrittenLater() throws {
        let store = store(), said = Messages()
        store.onFailure { said.add($0) }
        store.save(.watched(.sample(1))); store.flush()
        let other = try Database(url: file)
        // Counts what's written of the second video: places that waited are one write, not forty.
        try other.execute("CREATE TABLE written(id); CREATE TRIGGER one AFTER INSERT ON watched BEGIN INSERT INTO written VALUES (new.id); END; "
                          + "CREATE TRIGGER again AFTER UPDATE ON watched BEGIN INSERT INTO written VALUES (new.id); END; ALTER TABLE watched RENAME TO away")
        for seconds in 1...40 { store.save(.watched(.sample(2, seconds: Double(seconds)))) }
        store.save(.queue([.sample(5)])); store.save(.forgotten(id: FeedVideo.sample(1).id))
        store.flush()
        #expect(said.all.count == 1)
        try other.execute("ALTER TABLE away RENAME TO watched")
        store.flush()
        #expect(try other.rows("SELECT count(*) FROM written") { $0.int(0) } == [1])
        let playback = reopened().playback
        #expect(playback.history == [.sample(2, seconds: 40)] && playback.queue == [.sample(5)])
    }

    /// One the store will never take is said and passed over; the rest are saved.
    @Test func aChangeThatIsRefusedDoesNotHoldUpTheRest() {
        let store = store(), said = Messages()
        store.onFailure { said.add($0) }
        store.save(.watched(.sample(1, seconds: .nan)))   // SQLite keeps no NaN
        store.save(.watched(.sample(2))); store.flush()
        #expect(said.all.count == 1 && reopened().playback.history == [.sample(2)])
    }

    @Test func aFileThatIsNotADatabaseIsLeftAlone() throws {
        folder.write(String(repeating: "not a database ", count: 500), to: HistoryStore.fileName)
        let before = try Data(contentsOf: file), store = store()
        let (contents, condition) = store.load()
        #expect(contents.playback.history.isEmpty && condition.unsaved == file && condition.message != nil && condition.retries)
        store.save(.watched(.sample(1))); store.flush()
        #expect(try Data(contentsOf: file) == before)
        #expect(store.retry(mine: contents) == nil, "still unreadable")
    }

    @Test func aNewerVersionsFileIsLeftAlone() throws {
        do { let store = store(); store.save(.watched(.sample(1))); store.flush() }
        do { try Database(url: file).execute("PRAGMA user_version = 99") }
        let before = try Data(contentsOf: file), store = store()
        let (contents, condition) = store.load()
        #expect(contents.playback.history.isEmpty && condition.unsaved == file && condition.message?.contains("newer version") == true)
        store.save(.watched(.sample(2))); store.flush()
        #expect(try Data(contentsOf: file) == before)
    }

    /// The session goes on while the file can't be read; once it can, what was watched meanwhile joins it.
    @Test func whatWasWatchedMeanwhileJoinsARecoveredFile() throws {
        do { let store = store(); store.save(.watched(.sample(1))); store.save(.queue([.sample(1), .sample(3)])); store.flush() }
        let good = try Data(contentsOf: file)
        folder.write("damaged", to: HistoryStore.fileName)
        let store = store()
        var mine = store.load().contents
        mine.playback.recordWatch(.sample(2), seconds: 30); mine.playback.enqueue(.sample(4))
        try good.write(to: file)
        let recovered = try #require(store.retry(mine: mine))
        #expect(recovered.condition == .init())
        #expect(Set(recovered.contents.playback.history.map(\.id)) == Set([1, 2].map { FeedVideo.sample($0).id }))
        #expect(recovered.contents.playback.queue == [.sample(4), .sample(1), .sample(3)])
        store.save(.watched(.sample(5))); store.flush()
        #expect(reopened().playback.history.count == 3)
        #expect(store.retry(mine: mine) == nil, "nothing left to retry")
    }

    // MARK: Restoring

    @Test func aRestoreReplacesEverythingAndKeepsTheOld() throws {
        let store = store()
        store.save(.watched(.sample(1))); store.save(.queue([.sample(1)])); store.save(.dismissed([FeedVideo.sample(7).id]))
        let kept = folder.file("kept")
        let new = HistoryStore.Contents(playback: PlaybackState(queue: [.sample(2)], history: [.sample(3), .sample(4)]))
        try store.replace(with: new, merged: false, keepingOldIn: kept)
        store.save(.queue([.sample(2), .sample(8)])); store.flush()
        let now = reopened().playback
        #expect(now.history == new.playback.history && now.queue == [.sample(2), .sample(8)] && now.dismissed.isEmpty)
        let old = HistoryStore(folder: kept).load().contents.playback
        #expect(old.history == [.sample(1)] && old.queue == [.sample(1)] && old.dismissed.count == 1)
    }

    @Test func aRestoreThatFailsChangesNothing() throws {
        let store = store()
        store.save(.watched(.sample(1))); store.flush()
        folder.write("in the way", to: "blocked")
        #expect(throws: (any Error).self) { try store.replace(with: .init(), merged: false, keepingOldIn: folder.file("blocked")) }
        store.save(.watched(.sample(2))); store.flush()
        #expect(reopened().playback.history.count == 2, "and saving goes on")
    }

    @Test func aRestoreIsTheWayOutOfADamagedFile() throws {
        folder.write("damaged", to: HistoryStore.fileName)
        let store = store(), kept = folder.file("kept")
        #expect(store.load().condition.unsaved != nil)
        try store.replace(with: .init(playback: PlaybackState(history: [.sample(1)])), merged: false, keepingOldIn: kept)
        store.save(.watched(.sample(2))); store.flush()
        #expect(reopened().playback.history.count == 2)
        #expect(try Data(contentsOf: kept.appending(path: HistoryStore.fileName)) == Data("damaged".utf8))
    }

    /// Its records read, so it opens; an index of theirs is damaged, so nothing can be written.
    private func damageIndex() throws {
        do { let store = store(); for n in 1...3_000 { store.save(.watched(.sample(n))) }; store.flush() }
        try HistoryStoreTests.damageIndex(of: file)
    }
    static func damageIndex(of file: URL) throws {
        let page = try #require(try Database(url: file).first("SELECT rootpage FROM sqlite_schema WHERE name LIKE 'sqlite_autoindex_watched%'") { $0.int(0) })
        var bytes = try Data(contentsOf: file)
        for offset in (page - 1) * 4_096..<page * 4_096 { bytes[offset] = 0x5A }
        try bytes.write(to: file)
    }

    @Test func aRestoreIsTheWayOutOfAFileThatOnlyReads() throws {
        try damageIndex()
        let store = store(), said = Messages(), (contents, condition) = store.load(), before = try Data(contentsOf: file)
        store.onFailure { said.add($0) }
        #expect(contents.playback.history.count == 3_000 && condition == .init())
        store.save(.watched(.sample(5_000))); store.flush()
        #expect(said.all == [HistoryStore.damaged])
        let kept = folder.file("kept")
        var mine = contents
        mine.playback.recordWatch(.sample(5_000), seconds: 50)
        try store.replace(with: mine, merged: true, keepingOldIn: kept)
        store.save(.watched(.sample(5_001))); store.flush()
        #expect(reopened().playback.history.count == 3_002)
        #expect(try Data(contentsOf: kept.appending(path: HistoryStore.fileName)) == before)
        #expect(try HistoryStore.read(kept.appending(path: HistoryStore.fileName)).playback.history.count == 3_000, "what was set aside restores too")
    }

    /// The new file can't be finished (what it's given can't be stored): the old one is back as it was, with nothing of the new beside it.
    @Test(arguments: [false, true]) func aRestoreThatFailsPutsADamagedFileBack(opens: Bool) throws {
        if opens { try damageIndex() } else { folder.write("damaged", to: HistoryStore.fileName) }
        let before = try Data(contentsOf: file), store = store()
        _ = store.load()
        let refused = HistoryStore.Contents(playback: PlaybackState(storedQueue: [], history: [.sample(1), .sample(1, seconds: .nan)], dismissed: []))
        #expect(throws: (any Error).self) { try store.replace(with: refused, merged: false, keepingOldIn: folder.file("kept")) }
        #expect(try Data(contentsOf: file) == before)
        #expect(opens || !FileManager.default.fileExists(atPath: file.path + "-wal"), "the new file's log would be read as the old one's")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.file("kept").path).isEmpty)
        try store.replace(with: .init(playback: PlaybackState(history: [.sample(7)])), merged: false, keepingOldIn: folder.file("again"))
        #expect(reopened().playback.history == [.sample(7)])
    }

    // MARK: Gone missing

    /// Yesterday's copy, as `AutomaticBackup` makes it.
    @discardableResult
    private func copyToday(_ day: String = "2026-12-22") throws -> URL {
        let copy = DailyBackups.folder(in: folder.url).appending(path: day)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        _ = try HistoryStore.copy(file, to: copy.appending(path: HistoryStore.fileName))
        return copy.appending(path: HistoryStore.fileName)
    }
    private func lose(emptied: Bool) throws {
        for name in [HistoryStore.fileName, HistoryStore.fileName + "-wal", HistoryStore.fileName + "-shm"] { try? FileManager.default.removeItem(at: folder.file(name)) }
        if emptied { try Data().write(to: file) }
    }

    @Test(arguments: [false, true]) func aHistoryThatWentMissingIsSaidOnceAndItsCopiesStay(emptied: Bool) throws {
        do { let store = store(); store.save(.watched(.sample(1))); store.flush() }
        let copy = try copyToday(), other = folder.file("other.sqlite")
        #expect(try HistoryStore.copy(file, to: folder.file("first.sqlite")) == nil)
        try lose(emptied: emptied)
        do {
            let store = store(), (contents, condition) = store.load()
            #expect(contents.playback.history.isEmpty && condition.unsaved == nil && !condition.retries)
            #expect(condition.message?.contains("2026-12-22") == true)
            store.save(.watched(.sample(2))); store.flush()
        }
        #expect(store().load().condition == .init(), "once")
        let lost = try #require(try HistoryStore.copy(file, to: other))
        #expect(abs(lost.timeIntervalSinceNow) < 60)
        do {
            let store = store(), mine = store.load().contents
            try store.replace(with: mine.merged(with: HistoryStore.read(copy)), merged: true, keepingOldIn: folder.file("kept"))
            store.flush()
        }
        #expect(reopened().playback.history.count == 2)
        #expect(try HistoryStore.copy(file, to: folder.file("after.sqlite")) == nil, "restored: days run out as usual")
    }

    @Test func readingACopyLeavesItAlone() throws {
        do { let store = store(); store.save(.watched(.sample(1))); store.save(.queue([.sample(2)])); store.flush() }
        let copy = try copyToday(), before = try Data(contentsOf: copy)
        let contents = try HistoryStore.read(copy)
        #expect(contents.playback.history == [.sample(1)] && contents.playback.queue == [.sample(2)])
        #expect(try Data(contentsOf: copy) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: copy.deletingLastPathComponent().path) == [HistoryStore.fileName])
        folder.write("", to: "empty.sqlite"); folder.write("not a database at all", to: "text.sqlite")
        do { try Database(url: folder.file("newer.sqlite")).execute("PRAGMA user_version = 99") }
        for name in ["empty.sqlite", "text.sqlite", "newer.sqlite", "missing.sqlite"] {
            #expect(throws: (any Error).self, Comment(rawValue: name)) { try HistoryStore.read(folder.file(name)) }
        }
    }

    // MARK: Copies

    @Test func aCopyIsWholeWhileTheStoreIsInUse() throws {
        let store = store()
        for n in 1...20 { store.save(.watched(.sample(n))) }
        _ = store.load()
        let copies = ScratchFolder()
        _ = try HistoryStore.copy(file, to: copies.file(HistoryStore.fileName))
        #expect(HistoryStore(folder: copies.url).load().contents.playback.history.count == 20)
    }

    /// An older app over it: a daily copy that it can't read would push out one that it can.
    @Test func aStoreThisVersionCannotReadIsNotCopied() throws {
        do { let store = store(); store.save(.watched(.sample(1))); store.flush() }
        try Database(url: file).execute("PRAGMA user_version = \(HistoryStore.version + 1)")
        #expect(throws: HistoryStore.NewerVersion.self) { try HistoryStore.copy(file, to: folder.file("copy.sqlite")) }
        try Database(url: file).execute("PRAGMA user_version = \(HistoryStore.version); DROP TABLE queue")
        #expect(throws: (any Error).self) { try HistoryStore.copy(file, to: folder.file("copy.sqlite")) }
        #expect(!FileManager.default.fileExists(atPath: folder.file("copy.sqlite").path))
    }

    @Test func aDamagedStoreIsNotCopied() throws {
        do { let store = store(); for n in 1...200 { store.save(.watched(.sample(n))) }; store.flush() }
        var bytes = try Data(contentsOf: file)
        for offset in 4_096..<20_000 { bytes[offset] = 0x5A }
        try bytes.write(to: file)
        #expect(throws: HistoryStore.Damaged.self) { try HistoryStore.copy(file, to: folder.file("copy.sqlite")) }
        #expect(!FileManager.default.fileExists(atPath: folder.file("copy.sqlite").path))
    }
}

/// What a store said, from whichever thread.
final class Messages: @unchecked Sendable {
    private let lock = NSLock()
    private var said: [String] = []
    func add(_ message: String) { lock.withLock { said.append(message) } }
    var all: [String] { lock.withLock { said } }
}
